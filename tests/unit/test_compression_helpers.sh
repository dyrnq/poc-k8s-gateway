#!/usr/bin/env bash
#
# tests/unit/test_compression_helpers.sh
#
# Offline unit test for the helpers of the compression case:
#
#   compress_path          — the path that makes the answer of the
#                            backend exactly <size> bytes long
#   compress_probe         — the headers of an answer and the size of
#                            its body
#   compress_filters       — the compressor filters of a listener
#   compress_route_library — the tuning of an algorithm, per route
#
# The case reads the configuration of the proxy to tell two listeners
# apart: the chain of the filters says which algorithm wins the tie
# between two of them with the same q-value. A helper that reads the
# chain wrong would make both listeners look the same — and the case
# would pass on the answers of one of them.
#
#   bash tests/unit/test_compression_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck source=../e2e/gateway/poc.sh
. "${REPO_ROOT}/tests/e2e/gateway/poc.sh"

fail=0
check() {
    local what="$1" expected="$2" actual="$3"
    if [ "${expected}" = "${actual}" ]; then
        echo "  ok   ${what}"
    else
        echo "  FAIL ${what}: expected '${expected}', got '${actual}'"
        fail=$((fail + 1))
    fi
}

echo "== the path that makes the answer a given size =="
# The answer of the backend is "len=" + the path + a newline.
check "the path of a 200 byte answer" "195" \
    "$(compress_path 200 | tr -d '\n' | wc -c | tr -d ' ')"
check "the path of a 30 byte answer" "25" \
    "$(compress_path 30 | tr -d '\n' | wc -c | tr -d ' ')"
check "the path of a 10 byte answer" "5" \
    "$(compress_path 10 | tr -d '\n' | wc -c | tr -d ' ')"
check "the path is made of one character" "1" \
    "$(compress_path 6 | tr -d '\n' | fold -w1 | sort -u | tr -d '\n' | wc -c | tr -d ' ')"

echo "== the answer of the gateway =="
if ! command -v python3 >/dev/null 2>&1; then
    echo "  skip no python3 on this machine — the test server cannot be started"
else
    PORT_FILE="$(mktemp)"
    python3 - "${PORT_FILE}" <<'PY' &
import gzip, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

BODY = b"len=/aaaa\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = gzip.compress(BODY)
        self.send_response(200)
        if self.path.startswith("/strong"):
            self.send_header("ETag", '"poc-strong-etag"')
        elif self.path.startswith("/weak"):
            self.send_header("ETag", 'W/"poc-weak-etag"')
        self.send_header("Content-Encoding", "gzip")
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as handle:
    handle.write("%d %d" % (server.server_address[1], len(gzip.compress(BODY))))
server.serve_forever()
PY
    SERVER_PID=$!
    PORT=""
    BODY_SIZE=""
    for _ in $(seq 1 20); do
        PORT="$(cut -d' ' -f1 "${PORT_FILE}" 2>/dev/null)"
        BODY_SIZE="$(cut -d' ' -f2 "${PORT_FILE}" 2>/dev/null)"
        [ -n "${PORT}" ] && break
        sleep 0.2
    done
    if [ -z "${PORT}" ]; then
        echo "  FAIL the test server did not start"
        fail=$((fail + 1))
    else
        compress_probe "http://127.0.0.1:${PORT}/plain" "gzip"
        check "the content-encoding" "gzip" "${COMP_ENCODING}"
        check "the size of the body" "${BODY_SIZE}" "${COMP_SIZE}"
        check "no ETag" "" "${COMP_ETAG}"

        compress_probe "http://127.0.0.1:${PORT}/strong" "gzip"
        check "a strong ETag" '"poc-strong-etag"' "${COMP_ETAG}"

        compress_probe "http://127.0.0.1:${PORT}/weak" "gzip"
        check "a weak ETag" 'W/"poc-weak-etag"' "${COMP_ETAG}"
    fi
    kill "${SERVER_PID}" >/dev/null 2>&1 || true
    rm -f "${PORT_FILE}"
fi

echo "== the compressor filters of a listener =="
# The dump of the two listeners of the case: the one with the three
# algorithms and the one with the two of them in the other order. The
# chain is always written in the same order (brotli, gzip, zstd) —
# the list of the policy decides which filter wins the tie, and that
# one carries `choose_first`.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "active_state": {
            "listener": {
              "address": {"socket_address": {"port_value": 8113}},
              "default_filter_chain": {
                "filters": [
                  {
                    "name": "envoy.filters.network.http_connection_manager",
                    "typed_config": {
                      "http_filters": [
                        {
                          "name": "envoy.filters.http.compressor.brotli",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor",
                            "choose_first": true,
                            "compressor_library": {
                              "name": "envoy.compression.brotli.compressor"
                            }
                          }
                        },
                        {
                          "name": "envoy.filters.http.compressor.gzip",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor",
                            "compressor_library": {
                              "name": "envoy.compression.gzip.compressor"
                            }
                          }
                        },
                        {
                          "name": "envoy.filters.http.compressor.zstd",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor",
                            "compressor_library": {
                              "name": "envoy.compression.zstd.compressor"
                            }
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        },
        {
          "active_state": {
            "listener": {
              "address": {"socket_address": {"port_value": 8114}},
              "default_filter_chain": {
                "filters": [
                  {
                    "name": "envoy.filters.network.http_connection_manager",
                    "typed_config": {
                      "http_filters": [
                        {
                          "name": "envoy.filters.http.compressor.brotli",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor",
                            "compressor_library": {
                              "name": "envoy.compression.brotli.compressor"
                            }
                          }
                        },
                        {
                          "name": "envoy.filters.http.compressor.gzip",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor",
                            "choose_first": true,
                            "compressor_library": {
                              "name": "envoy.compression.gzip.compressor"
                            }
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
      ]
    },
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "virtual_hosts": [
              {
                "name": "eg-poc-compress/*",
                "routes": [
                  {
                    "name": "httproute/eg-poc/eg-poc-compress-all/rule/0/match/0/*",
                    "typed_per_filter_config": {
                      "envoy.filters.http.compressor.gzip": {
                        "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.CompressorPerRoute",
                        "overrides": {
                          "response_direction_config": {},
                          "compressor_library": {
                            "name": "envoy.compression.gzip.compressor",
                            "typed_config": {
                              "@type": "type.googleapis.com/envoy.extensions.compression.gzip.compressor.v3.Gzip",
                              "compression_level": "BEST_SPEED"
                            }
                          }
                        }
                      }
                    }
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-compress-gzip-first/rule/0/match/0/*",
                    "typed_per_filter_config": {
                      "envoy.filters.http.compressor.gzip": {
                        "@type": "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.CompressorPerRoute",
                        "overrides": {
                          "response_direction_config": {}
                        }
                      }
                    }
                  }
                ]
              }
            ]
          }
        }
      ]
    }
  ]
}
DUMP
)"
check "the filters of the listener with three algorithms" \
    "brotli=true gzip=false zstd=false" \
    "$(compress_filters "${DUMP}" 8113)"
check "the filters of the listener with two algorithms" \
    "brotli=false gzip=true" \
    "$(compress_filters "${DUMP}" 8114)"
check "a listener that is not there" "" \
    "$(compress_filters "${DUMP}" 9999)"
check "a dump without a listener" "" \
    "$(compress_filters '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ListenersConfigDump","dynamic_listeners":[]}]}' 8113)"

echo "== the tuning of an algorithm =="
check "the level of the route that asks for it" "BEST_SPEED" \
    "$(compress_route_library "${DUMP}" "eg-poc-compress-all" "envoy.filters.http.compressor.gzip" |
        grep -o 'BEST_SPEED')"
check "the route without a level" "{}" \
    "$(compress_route_library "${DUMP}" "eg-poc-compress-gzip-first" "envoy.filters.http.compressor.gzip")"
check "a route that is not there" "{}" \
    "$(compress_route_library "${DUMP}" "eg-poc-compress-nothing" "envoy.filters.http.compressor.gzip")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "compression helpers: ALL TESTS PASSED"
else
    echo "compression helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
