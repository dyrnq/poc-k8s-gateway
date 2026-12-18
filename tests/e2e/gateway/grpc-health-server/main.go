// The backend behind the T116 case: a server that speaks the gRPC
// health protocol and plain HTTP on the same port.
//
// The active health check of Envoy Gateway has three probe types: HTTP,
// TCP and GRPC. The GRPC one asks the backend the question the gRPC
// health protocol defines — `grpc.health.v1.Health/Check` — and the
// answer is a status: SERVING or NOT_SERVING. None of the backends of
// this repository implements that protocol, so this program is one.
//
// The trick of the case is the one of the HTTP case (T113): the backend
// changes its own answer without changing its address and without
// restarting. A request to "/control/break" makes the health service
// answer NOT_SERVING from then on, a request to "/control/heal" makes
// it answer SERVING again. The host stays the same host — its
// counters are not reset, and the thresholds of the policy can be
// watched.
//
// One port, two protocols: a gRPC request is told apart from an HTTP
// one by its content type ("application/grpc"), which is how a server
// that speaks both has to do it. The port speaks HTTP/1.1 and HTTP/2
// cleartext, because the gateway talks to it with h2c (the appProtocol
// of the Service port) and the probe has to be answered the same way.
package main

import (
	"flag"
	"io"
	"log"
	"net/http"
	"strings"

	"golang.org/x/net/http2"
	"golang.org/x/net/http2/h2c"
	"google.golang.org/grpc"
	"google.golang.org/grpc/health"
	"google.golang.org/grpc/health/grpc_health_v1"
)

func main() {
	listen := flag.String("listen", ":8080", "the address to listen on")
	flag.Parse()

	// The health service. The name of the service is the empty string:
	// the policy does not name one, so the probe asks for the health
	// of the whole server.
	healthServer := health.NewServer()
	healthServer.SetServingStatus("", grpc_health_v1.HealthCheckResponse_SERVING)

	grpcServer := grpc.NewServer()
	grpc_health_v1.RegisterHealthServer(grpcServer, healthServer)

	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// A gRPC request is an HTTP/2 request whose content type is
		// "application/grpc". Everything else is ordinary HTTP.
		if strings.HasPrefix(r.Header.Get("Content-Type"), "application/grpc") {
			grpcServer.ServeHTTP(w, r)
			return
		}
		serveHTTP(healthServer, w, r)
	})

	srv := &http.Server{
		Addr: *listen,
		// h2c.NewHandler serves HTTP/1.1 and HTTP/2 cleartext on the
		// same port: the gateway's ordinary traffic and the gRPC probe
		// both arrive here.
		Handler: h2c.NewHandler(handler, &http2.Server{}),
	}

	log.Printf("serving HTTP and the gRPC health service on %s", *listen)
	if err := srv.ListenAndServe(); err != nil {
		log.Fatalf("serve: %v", err)
	}
}

// The HTTP part of the server: the control endpoints of the case, and
// a 200 for everything else — the traffic of the route has to work.
//
// The control endpoints are matched by their suffix: the request goes
// through the gateway, so the path it arrives with is the path of the
// route plus the one of the endpoint ("/health/grpc/control/break").
func serveHTTP(healthServer *health.Server, w http.ResponseWriter, r *http.Request) {
	log.Printf("%s %s (%s)", r.Method, r.URL.Path, r.Proto)

	switch {
	case strings.HasSuffix(r.URL.Path, "/control/break"):
		healthServer.SetServingStatus("", grpc_health_v1.HealthCheckResponse_NOT_SERVING)
		log.Print("the health service answers NOT_SERVING from now on")
	case strings.HasSuffix(r.URL.Path, "/control/heal"):
		healthServer.SetServingStatus("", grpc_health_v1.HealthCheckResponse_SERVING)
		log.Print("the health service answers SERVING from now on")
	}

	w.WriteHeader(http.StatusOK)
	io.WriteString(w, "ok\n")
}
