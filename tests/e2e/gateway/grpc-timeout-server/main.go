// The backend and the client of the gRPC timeout case.
//
// Envoy's default request timeout is 15 seconds, and it covers the
// whole upstream response — a streaming RPC that runs longer is cut in
// the middle. The BackendTrafficPolicy has three timeouts for that,
// and the case wants to measure each of them:
//
//   requestTimeout      the whole response (the default is 15s)
//   maxStreamDuration   the whole stream (the streaming calls only)
//   streamIdleTimeout   the silence between two events of the stream
//
// So the case needs a backend that takes its time and a client that
// says what came back.
//
// The program speaks just enough gRPC: HTTP/2 over cleartext (h2c) and
// the gRPC framing — one byte of compression flag, four bytes of
// length, then the message. The messages are empty, so the framing is
// all there is. Envoy does not look inside the frames: it proxies the
// HTTP/2 stream.
//
// Two modes:
//
//   server  the backend. Three methods:
//     /poc.Timeout/Sleep?seconds=N           one message, N seconds late
//     /poc.Timeout/Stream?seconds=N&count=M  M messages, one every N seconds
//     /poc.Timeout/Idle?seconds=N             one message, then N seconds of silence
//
//   client  the caller: it calls one method and reports what came back.
//
//     FRAME 1 at 0.00s
//     RESULT frames=3 elapsed=5.02 grpc_status=4 http_status=504 error=...
package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/http2"
	"golang.org/x/net/http2/h2c"
)

// The deadline of the client: long enough for the slowest call of the
// case, short enough that the pod does not hang forever.
const clientDeadline = 120 * time.Second

// The limits of the reader.
//
// The messages of this program are empty, so a frame is five bytes long.
// The limits keep a broken answer (a text answer where a frame was
// expected, for instance) from being read as a frame of two gigabytes.
const (
	maxFrameSize  = 1 << 20 // 1 MiB
	maxTextLength = 4096    // the text of an answer the gateway made up
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	switch os.Args[1] {
	case "server":
		addr := ":8080"
		if len(os.Args) > 2 {
			addr = os.Args[2]
		}
		if err := serve(addr); err != nil {
			log.Fatalf("serve: %v", err)
		}
	case "client":
		if len(os.Args) < 4 {
			usage()
		}
		fmt.Println(doCall(os.Args[2], os.Args[3]))
	default:
		usage()
	}
}

func usage() {
	log.Fatalf("usage: %s server [address] | %s client <host:port> <path>",
		os.Args[0], os.Args[0])
}

// The backend of the case.
//
// The port speaks HTTP/2 cleartext, because that is what the gateway
// talks to it with: the appProtocol of the Service port says h2c.
func serve(addr string) error {
	mux := http.NewServeMux()
	mux.HandleFunc("/", serveRPC)

	srv := &http.Server{
		Addr: addr,
		// h2c.NewHandler serves HTTP/1.1 and HTTP/2 cleartext on the
		// same port.
		Handler: h2c.NewHandler(mux, &http2.Server{}),
	}

	log.Printf("serving gRPC on %s", addr)
	return srv.ListenAndServe()
}

// One gRPC call.
//
// The three methods differ in when the frames arrive, and that is what
// the timeouts of the gateway watch:
//
//   Sleep   nothing until the end — the call is a unary one that takes
//           its time. The request timeout bounds it.
//   Stream  a frame every N seconds — the answer is streamed. The
//           maximum duration of the stream bounds it.
//   Idle    one frame, then silence — the stream is idle. The idle
//           timeout bounds it.
func serveRPC(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	seconds := intParam(query.Get("seconds"))
	count := intParam(query.Get("count"))
	if count < 1 {
		count = 1
	}

	w.Header().Set("Content-Type", "application/grpc")
	// The trailer of a gRPC answer carries the status of the call. It
	// is sent with the last frame — and never, if the stream is cut
	// before the last frame.
	w.Header().Set(http.TrailerPrefix+"Grpc-Status", "0")

	log.Printf("%s %s (seconds=%d count=%d)", r.Method, r.URL.Path, seconds, count)

	switch {
	case strings.HasSuffix(r.URL.Path, "/Sleep"):
		time.Sleep(time.Duration(seconds) * time.Second)
		writeFrame(w)
	case strings.HasSuffix(r.URL.Path, "/Stream"):
		for i := 0; i < count; i++ {
			if i > 0 {
				time.Sleep(time.Duration(seconds) * time.Second)
			}
			writeFrame(w)
			flush(w)
		}
	case strings.HasSuffix(r.URL.Path, "/Idle"):
		writeFrame(w)
		flush(w)
		time.Sleep(time.Duration(seconds) * time.Second)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

// A gRPC frame: one byte of compression flag, four bytes of length,
// then the message. The messages of this program are empty.
func writeFrame(w http.ResponseWriter) {
	w.Write([]byte{0, 0, 0, 0, 0})
}

// flush pushes what was written out, so that the frames arrive one by
// one instead of in one piece at the end of the call.
func flush(w http.ResponseWriter) {
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
}

// The result of a call: what came back, in the words of the case.
type result struct {
	frames     int
	elapsed    time.Duration
	grpcStatus string
	httpStatus int
	failure    string
}

// The report of the client.
//
// One line, so that the case can read it without parsing:
//
//   RESULT frames=3 elapsed=5.02 grpc_status=4 http_status=504 error=...
//
// The error is the last field: it may hold spaces, and it is empty
// when the call went through.
func (r result) String() string {
	return fmt.Sprintf("RESULT frames=%d elapsed=%.2f grpc_status=%s http_status=%d error=%s",
		r.frames, r.elapsed.Seconds(), r.grpcStatus, r.httpStatus, r.failure)
}

// The caller: it calls one method and reports what came back.
func doCall(target, path string) result {
	transport := &http2.Transport{
		// h2c: the gateway's listener speaks cleartext, so the
		// connection is a plain TCP one.
		AllowHTTP: true,
		DialTLSContext: func(ctx context.Context, network, addr string, _ *tls.Config) (net.Conn, error) {
			var dialer net.Dialer
			return dialer.DialContext(ctx, network, addr)
		},
	}
	client := &http.Client{Transport: transport}

	// The request is one gRPC frame: the empty message the client
	// sends.
	request, err := http.NewRequest(http.MethodPost, "http://"+target+path,
		bytes.NewReader([]byte{0, 0, 0, 0, 0}))
	if err != nil {
		return result{failure: err.Error()}
	}
	request.Header.Set("content-type", "application/grpc")
	request.Header.Set("te", "trailers")

	ctx, cancel := context.WithTimeout(context.Background(), clientDeadline)
	defer cancel()

	start := time.Now()
	response, err := client.Do(request.WithContext(ctx))
	if err != nil {
		return result{elapsed: time.Since(start), failure: err.Error()}
	}

	frames := 0
	failure := ""

	if response.StatusCode == http.StatusOK &&
		strings.HasPrefix(response.Header.Get("Content-Type"), "application/grpc") {
		frames, failure = readFrames(response.Body, start)
	} else {
		// Not a gRPC answer: the gateway answered the call itself (a
		// 504 of the request timeout, for instance). The body is the
		// text of that answer, not gRPC framing.
		body, _ := io.ReadAll(io.LimitReader(response.Body, maxTextLength))
		// One line: the report is one line, and the case reads it
		// without parsing.
		failure = strings.Join(strings.Fields(string(body)), " ")
	}

	// The status of the call is in the trailer of a gRPC answer, and
	// in the headers of an answer the gateway made up itself.
	grpcStatus := response.Trailer.Get("Grpc-Status")
	if grpcStatus == "" {
		grpcStatus = response.Header.Get("Grpc-Status")
	}
	if grpcStatus == "" {
		grpcStatus = "-"
	}

	return result{
		frames:     frames,
		elapsed:    time.Since(start),
		grpcStatus: grpcStatus,
		httpStatus: response.StatusCode,
		failure:    failure,
	}
}

// readFrames reads the gRPC frames of an answer.
//
// The frames are counted as they arrive, and the time of each one is
// printed: the case can then see not only how many frames came back
// but when they came.
func readFrames(body io.Reader, start time.Time) (int, string) {
	frames := 0
	header := make([]byte, 5)
	for {
		if _, err := io.ReadFull(body, header); err != nil {
			if err != io.EOF && err != io.ErrUnexpectedEOF {
				return frames, err.Error()
			}
			return frames, ""
		}
		length := binary.BigEndian.Uint32(header[1:5])
		if length > maxFrameSize {
			return frames, fmt.Sprintf("the frame announces %d bytes — that is not a gRPC frame", length)
		}
		payload := make([]byte, length)
		if _, err := io.ReadFull(body, payload); err != nil {
			return frames, err.Error()
		}
		frames++
		fmt.Printf("FRAME %d at %.2fs length=%d\n",
			frames, time.Since(start).Seconds(), length)
	}
}

// A number of the query string, zero when it is not a number.
func intParam(value string) int {
	number, err := strconv.Atoi(value)
	if err != nil {
		return 0
	}
	return number
}
