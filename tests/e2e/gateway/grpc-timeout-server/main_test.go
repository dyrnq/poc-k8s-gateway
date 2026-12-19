// The offline test of the program: the backend and the client talk to
// each other, without a gateway in between.
//
// The client is the piece the case reads its numbers from, so a
// broken client would make the whole case meaningless — and a broken
// client is easy to miss: it would report a call that failed, and the
// case would read that as the gateway cutting the stream.
//
//   go test ./tests/e2e/gateway/grpc-timeout-server/...
package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"golang.org/x/net/http2"
	"golang.org/x/net/http2/h2c"
)

// The server of the tests: the same handler the backend of the case
// uses, on a port of its own.
func testServer(t *testing.T) *httptest.Server {
	t.Helper()
	server := httptest.NewServer(
		h2c.NewHandler(http.HandlerFunc(serveRPC), &http2.Server{}))
	t.Cleanup(server.Close)
	return server
}

// The address of the server without the scheme: that is what the
// client expects.
func testTarget(server *httptest.Server) string {
	return strings.TrimPrefix(server.URL, "http://")
}

// The report of a call that went through: three frames, no failure,
// the status of the call in the trailer.
func TestCallStream(t *testing.T) {
	server := testServer(t)

	result := doCall(testTarget(server), "/poc.Timeout/Stream?seconds=0&count=3")

	if result.frames != 3 {
		t.Errorf("the answer holds %d frames, want 3: %s", result.frames, result)
	}
	if result.failure != "" {
		t.Errorf("the call failed: %s", result)
	}
	if result.grpcStatus != "0" {
		t.Errorf("the status of the call is %q, want 0: %s", result.grpcStatus, result)
	}
	if result.httpStatus != http.StatusOK {
		t.Errorf("the HTTP status is %d, want 200: %s", result.httpStatus, result)
	}
}

// The unary call: one frame, and it comes late.
func TestCallSleep(t *testing.T) {
	server := testServer(t)

	result := doCall(testTarget(server), "/poc.Timeout/Sleep?seconds=1")

	if result.frames != 1 {
		t.Errorf("the answer holds %d frames, want 1: %s", result.frames, result)
	}
	if result.failure != "" {
		t.Errorf("the call failed: %s", result)
	}
	if result.grpcStatus != "0" {
		t.Errorf("the status of the call is %q, want 0: %s", result.grpcStatus, result)
	}
}

// The idle call: one frame, and then the server keeps the stream open
// without sending anything. The client waits for the end of the
// answer — the frame count is what tells the case that the stream was
// cut.
func TestCallIdle(t *testing.T) {
	server := testServer(t)

	result := doCall(testTarget(server), "/poc.Timeout/Idle?seconds=1")

	if result.frames != 1 {
		t.Errorf("the answer holds %d frames, want 1: %s", result.frames, result)
	}
	if result.failure != "" {
		t.Errorf("the call failed: %s", result)
	}
}

// A method that does not exist: the answer is not a gRPC answer, and
// the client says so instead of counting frames of an HTML page.
func TestCallUnknownMethod(t *testing.T) {
	server := testServer(t)

	result := doCall(testTarget(server), "/poc.Timeout/Nothing")

	if result.frames != 0 {
		t.Errorf("the answer holds %d frames, want 0: %s", result.frames, result)
	}
	if result.httpStatus != http.StatusNotFound {
		t.Errorf("the HTTP status is %d, want 404: %s", result.httpStatus, result)
	}
}

// The answer the gateway makes up itself: the 504 of the request
// timeout, with the status of the call in the header and a text body.
//
// The client has to read that answer as text. The body of such an
// answer is not gRPC framing — read as framing, its first five bytes
// would announce a frame of two gigabytes, and the case would report a
// broken stream instead of the 504 of the gateway.
func TestCallGatewayAnswer(t *testing.T) {
	server := httptest.NewServer(h2c.NewHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/grpc")
		w.Header().Set("Grpc-Status", "4")
		w.WriteHeader(http.StatusGatewayTimeout)
		w.Write([]byte("upstream request timeout"))
	}), &http2.Server{}))
	t.Cleanup(server.Close)

	result := doCall(testTarget(server), "/poc.Timeout/Sleep?seconds=20")

	if result.httpStatus != http.StatusGatewayTimeout {
		t.Errorf("the HTTP status is %d, want 504: %s", result.httpStatus, result)
	}
	if result.grpcStatus != "4" {
		t.Errorf("the status of the call is %q, want 4: %s", result.grpcStatus, result)
	}
	if result.frames != 0 {
		t.Errorf("the answer holds %d frames, want 0: %s", result.frames, result)
	}
	if result.failure != "upstream request timeout" {
		t.Errorf("the failure is %q, want the text of the answer: %s", result.failure, result)
	}
}

// The answer the gateway really sends when it cuts a gRPC call: a
// trailers-only answer — HTTP 200, the status of the call in the
// header, and no body at all.
//
// The status of the call is in the trailer, not in the HTTP status:
// the client has to read it there, and the HTTP status (200) says
// nothing about the call having failed.
func TestCallGatewayTrailersOnly(t *testing.T) {
	server := httptest.NewServer(h2c.NewHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/grpc")
		w.Header().Set("Grpc-Status", "14")
		w.WriteHeader(http.StatusOK)
	}), &http2.Server{}))
	t.Cleanup(server.Close)

	result := doCall(testTarget(server), "/poc.Timeout/Sleep?seconds=20")

	if result.httpStatus != http.StatusOK {
		t.Errorf("the HTTP status is %d, want 200: %s", result.httpStatus, result)
	}
	if result.grpcStatus != "14" {
		t.Errorf("the status of the call is %q, want 14: %s", result.grpcStatus, result)
	}
	if result.frames != 0 {
		t.Errorf("the answer holds %d frames, want 0: %s", result.frames, result)
	}
	if result.failure != "" {
		t.Errorf("the failure is %q, want nothing: %s", result.failure, result)
	}
}
