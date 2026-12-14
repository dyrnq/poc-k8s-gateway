// The SDS server behind the T67 case.
//
// Envoy's SDS (Secret Discovery Service) is the xDS protocol for
// secrets: the client asks for a resource by name and the server
// answers with the secret. Envoy Gateway speaks it too — but only
// against itself, serving the certificates it reads from Kubernetes.
//
// With `extensionApis.enableSDSSecretRef` turned on, a listener may
// instead point at an *external* SDS server: the Secret of type
// `gateway.envoyproxy.io/sds` carries the address of that server and
// the name of the resource to ask for, and Envoy goes there itself.
//
// This program is that external server. It is deliberately small:
//
//   - it generates a self-signed certificate at startup and serves it,
//   - it writes the certificate next to the socket so the test can
//     compare what Envoy presents with what the server holds,
//   - it watches a marker file: when the marker appears, it generates a
//     new certificate and pushes a new snapshot version, which Envoy
//     picks up without a restart.
//
// Envoy Gateway ships an example of the same thing
// (examples/sds-test-server), but that one reads the certificate once
// at startup and never rotates it — the rotation is the interesting
// part of SDS, so this one is a little different.
//
// The protocol side is go-control-plane's xDS server, the same library
// the Envoy Gateway example uses.
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"log"
	"math/big"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	corev3 "github.com/envoyproxy/go-control-plane/envoy/config/core/v3"
	tlsv3 "github.com/envoyproxy/go-control-plane/envoy/extensions/transport_sockets/tls/v3"
	secretservicev3 "github.com/envoyproxy/go-control-plane/envoy/service/secret/v3"
	cachetypes "github.com/envoyproxy/go-control-plane/pkg/cache/types"
	cachev3 "github.com/envoyproxy/go-control-plane/pkg/cache/v3"
	logv3 "github.com/envoyproxy/go-control-plane/pkg/log"
	resourcev3 "github.com/envoyproxy/go-control-plane/pkg/resource/v3"
	serverv3 "github.com/envoyproxy/go-control-plane/pkg/server/v3"
	"google.golang.org/grpc"
)

const (
	// The snapshot key every client shares. The node hash below maps
	// every Envoy to this one key, so there is a single snapshot.
	snapshotKey = "poc-sds"

	// The file the test writes to ask for a new certificate.
	rotateMarker = "rotate"

	// The certificate and its key, next to the socket.
	certFile = "tls.crt"
	keyFile  = "tls.key"

	// How often the marker file is looked at.
	pollInterval = 500 * time.Millisecond
)

func main() {
	socketPath := flag.String("socket-path", "", "Unix socket to listen on")
	secretName := flag.String("secret-name", "poc-sds-cert", "name of the secret to serve")
	workDir := flag.String("work-dir", "", "directory for the certificate and the rotation marker")
	commonName := flag.String("common-name", "sds.example.com", "common name of the generated certificate")
	flag.Parse()

	if *socketPath == "" || *workDir == "" {
		log.Fatalf("--socket-path and --work-dir are required")
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	srv, err := newServer(ctx, *socketPath, *secretName, *commonName, *workDir)
	if err != nil {
		log.Fatalf("SDS server failed: %v", err)
	}
	defer srv.listener.Close()

	go srv.watchForRotation(ctx)

	// SIGTERM must stop the server, otherwise the pod waits for the
	// grace period before it is killed.
	go func() {
		<-ctx.Done()
		srv.grpcServer.GracefulStop()
	}()

	if err := srv.grpcServer.Serve(srv.listener); err != nil {
		log.Fatalf("serve SDS requests: %v", err)
	}
}

// The SDS server: a gRPC server on a Unix socket, backed by a snapshot
// cache that holds exactly one secret.
type server struct {
	grpcServer *grpc.Server
	listener   net.Listener
	cache      cachev3.SnapshotCache
	secretName string
	commonName string
	workDir    string
	version    int
	mu         sync.Mutex
}

func newServer(ctx context.Context, socketPath, secretName, commonName, workDir string) (*server, error) {
	certPEM, keyPEM, err := generateCertificate(commonName)
	if err != nil {
		return nil, fmt.Errorf("generate certificate: %w", err)
	}
	if err := writeCertificate(workDir, certPEM, keyPEM); err != nil {
		return nil, fmt.Errorf("write certificate: %w", err)
	}

	srv := &server{
		cache:      cachev3.NewSnapshotCache(false, staticNodeHash{}, logv3.NewDefaultLogger()),
		secretName: secretName,
		commonName: commonName,
		workDir:    workDir,
		version:    1,
	}

	snapshot, err := newSnapshot(srv.versionString(), secretName, certPEM, keyPEM)
	if err != nil {
		return nil, err
	}
	if err := srv.cache.SetSnapshot(ctx, snapshotKey, snapshot); err != nil {
		return nil, fmt.Errorf("store SDS snapshot: %w", err)
	}
	log.Printf("serving certificate %s as %q (version %s)",
		fingerprint(certPEM), secretName, srv.versionString())

	// A stale socket from a previous run would make Listen fail.
	if err := os.Remove(socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("remove stale socket: %w", err)
	}
	listener, err := net.Listen("unix", socketPath)
	if err != nil {
		return nil, fmt.Errorf("listen on SDS socket: %w", err)
	}
	// Envoy runs as a non-root user and has to be able to connect to
	// the socket this sidecar created.
	if err := os.Chmod(socketPath, 0o666); err != nil {
		listener.Close()
		return nil, fmt.Errorf("set SDS socket permissions: %w", err)
	}

	srv.listener = listener
	srv.grpcServer = grpc.NewServer()
	secretservicev3.RegisterSecretDiscoveryServiceServer(
		srv.grpcServer,
		serverv3.NewServer(ctx, srv.cache, nil),
	)
	return srv, nil
}

// A new certificate, a new snapshot version, and Envoy picks it up
// without a restart.
func (s *server) watchForRotation(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(pollInterval):
		}

		marker := filepath.Join(s.workDir, rotateMarker)
		if _, err := os.Stat(marker); err != nil {
			continue
		}
		// The marker is consumed: the next rotation needs a new one.
		if err := os.Remove(marker); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Printf("remove the rotation marker: %v", err)
		}

		certPEM, keyPEM, err := generateCertificate(s.commonName)
		if err != nil {
			log.Printf("generate a new certificate: %v", err)
			continue
		}
		if err := writeCertificate(s.workDir, certPEM, keyPEM); err != nil {
			log.Printf("write the new certificate: %v", err)
			continue
		}

		s.mu.Lock()
		s.version++
		version := s.currentVersion()
		s.mu.Unlock()

		snapshot, err := newSnapshot(version, s.secretName, certPEM, keyPEM)
		if err != nil {
			log.Printf("build the new snapshot: %v", err)
			continue
		}
		if err := s.cache.SetSnapshot(ctx, snapshotKey, snapshot); err != nil {
			log.Printf("store the new snapshot: %v", err)
			continue
		}
		log.Printf("rotated the certificate: %s (version %s)", fingerprint(certPEM), version)
	}
}

// The version of the snapshot currently served. The mutex is held by
// the caller in the rotation path, so the locking happens there.
func (s *server) currentVersion() string {
	return fmt.Sprintf("%d", s.version)
}

func (s *server) versionString() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.currentVersion()
}

// One secret, one snapshot.
func newSnapshot(version, secretName string, certPEM, keyPEM []byte) (*cachev3.Snapshot, error) {
	secret := &tlsv3.Secret{
		Name: secretName,
		Type: &tlsv3.Secret_TlsCertificate{
			TlsCertificate: &tlsv3.TlsCertificate{
				CertificateChain: inlineBytes(certPEM),
				PrivateKey:       inlineBytes(keyPEM),
			},
		},
	}
	snapshot, err := cachev3.NewSnapshot(version, map[resourcev3.Type][]cachetypes.Resource{
		resourcev3.SecretType: {secret},
	})
	if err != nil {
		return nil, fmt.Errorf("create SDS snapshot: %w", err)
	}
	if err := snapshot.Consistent(); err != nil {
		return nil, fmt.Errorf("validate SDS snapshot: %w", err)
	}
	return snapshot, nil
}

func inlineBytes(data []byte) *corev3.DataSource {
	return &corev3.DataSource{
		Specifier: &corev3.DataSource_InlineBytes{InlineBytes: data},
	}
}

// A self-signed certificate. The test only compares fingerprints, so a
// plain self-signed leaf is enough.
func generateCertificate(commonName string) (certPEM, keyPEM []byte, err error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return nil, nil, err
	}
	template := x509.Certificate{
		SerialNumber: serial,
		Subject: pkix.Name{
			CommonName:   commonName,
			Organization: []string{"Envoy Gateway POC"},
		},
		NotBefore:   time.Now().Add(-time.Hour),
		NotAfter:    time.Now().Add(24 * time.Hour),
		KeyUsage:    x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:    []string{commonName},
	}
	der, err := x509.CreateCertificate(rand.Reader, &template, &template, &key.PublicKey, key)
	if err != nil {
		return nil, nil, err
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, nil, err
	}
	certPEM = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM = pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	return certPEM, keyPEM, nil
}

// The certificate is written next to the socket so the test can read it
// out of the pod and compare it with what Envoy presents.
func writeCertificate(workDir string, certPEM, keyPEM []byte) error {
	if err := os.WriteFile(filepath.Join(workDir, certFile), certPEM, 0o644); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(workDir, keyFile), keyPEM, 0o600)
}

// The SHA-256 fingerprint of the certificate, the way openssl prints it.
func fingerprint(certPEM []byte) string {
	block, _ := pem.Decode(certPEM)
	if block == nil {
		return "<not a certificate>"
	}
	sum := sha256.Sum256(block.Bytes)
	return "SHA256:" + hex.EncodeToString(sum[:])
}

// Every Envoy maps to the same snapshot: there is only one server and
// one secret, so the node identity does not matter.
type staticNodeHash struct{}

func (staticNodeHash) ID(*corev3.Node) string {
	return snapshotKey
}
