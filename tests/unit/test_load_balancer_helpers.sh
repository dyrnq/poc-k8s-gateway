#!/usr/bin/env bash
#
# tests/unit/test_load_balancer_helpers.sh
#
# Offline unit test for the two helpers of the load balancer case that
# can be checked without a cluster:
#
#   lb_cluster_policy  — the load balancing policy of a cluster, as it
#                        is in the config dump
#   lb_burst           — a burst of requests that overlap in time
#
# The other two helpers of the case (lb_wait_endpoints, which reads
# the endpoints of a Service, and lb_cluster_weights, which reads the
# admin endpoint of the gateway) need a running cluster.
#
#   bash tests/unit/test_load_balancer_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck source=../e2e/gateway/poc.sh
. "${REPO_ROOT}/tests/e2e/gateway/poc.sh"

fail=0
check() {
    local what="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  ok   ${what}"
    else
        echo "  FAIL ${what}: expected '${expected}', got '${actual}'"
        fail=$((fail + 1))
    fi
}

# A config dump with three clusters — the shape the case expects from
# the clusters of the five routes.
DUMP='{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ClustersConfigDump",
      "dynamic_active_clusters": [
        {
          "cluster": {
            "name": "httproute/eg-poc/lb-rr/rule/0",
            "load_balancing_policy": {
              "policies": [
                {
                  "typed_extension_config": {
                    "name": "envoy.load_balancing_policies.round_robin",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.load_balancing_policies.round_robin.v3.RoundRobin"
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "cluster": {
            "name": "httproute/eg-poc/lb-lr/rule/0",
            "load_balancing_policy": {
              "policies": [
                {
                  "typed_extension_config": {
                    "name": "envoy.load_balancing_policies.least_request",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.load_balancing_policies.least_request.v3.LeastRequest"
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "cluster": {
            "name": "httproute/eg-poc/lb-orca/rule/0",
            "load_balancing_policy": {
              "policies": [
                {
                  "typed_extension_config": {
                    "name": "envoy.load_balancing_policies.client_side_weighted_round_robin",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.load_balancing_policies.client_side_weighted_round_robin.v3.ClientSideWeightedRoundRobin",
                      "blackout_period": "1s",
                      "weight_update_period": "0.500s"
                    }
                  }
                }
              ]
            }
          }
        }
      ]
    }
  ]
}'

echo "== the load balancing policy of a cluster =="
check "the round robin cluster" "envoy.load_balancing_policies.round_robin" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-rr/rule/0" | jq -r '.name')"
check "the least request cluster" "envoy.load_balancing_policies.least_request" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-lr/rule/0" | jq -r '.name')"
check "the ORCA cluster" "envoy.load_balancing_policies.client_side_weighted_round_robin" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-orca/rule/0" | jq -r '.name')"
check "the blackout period of the ORCA cluster" "1s" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-orca/rule/0" | jq -r '.typed_config.blackout_period')"
check "the weight update period of the ORCA cluster" "0.500s" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-orca/rule/0" | jq -r '.typed_config.weight_update_period')"
check "a cluster that is not there" "" \
    "$(lb_cluster_policy "${DUMP}" "httproute/eg-poc/lb-nope/rule/0")"

# A backend that answers "backend-v1", so that the burst has something
# to count.
SERVER="$(mktemp -d)"
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
cat > "${SERVER}/server.py" <<'PY'
import http.server, socketserver, sys

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "10")
        self.end_headers()
        self.wfile.write(b"backend-v1")

    def log_message(self, *args):
        pass

socketserver.TCPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
PY
python3 "${SERVER}/server.py" "${PORT}" &
SERVER_PID=$!
trap 'kill "${SERVER_PID}" 2>/dev/null; rm -rf "${SERVER}"' EXIT
sleep 1

echo "== a burst of requests that overlap =="
out="$(lb_burst "http://127.0.0.1:${PORT}/" 3 50)"
check "one line per request" "3" "$(printf '%s\n' "${out}" | wc -l | tr -d ' ')"
check "the body and the status code" "backend-v1|200" \
    "$(printf '%s\n' "${out}" | head -1)"
count_responses "${out}"
check "the requests that reached the first backend" "3" "${RESP_V1}"
check "the requests that failed" "0" "${RESP_BAD}"

echo "== the requests of a burst are spread over time =="
start="$(date +%s%N)"
lb_burst "http://127.0.0.1:${PORT}/" 4 100 >/dev/null
elapsed_ms=$(( ( $(date +%s%N) - start ) / 1000000 ))
# The last of the four requests waits 300 ms before it is sent.
if [ "${elapsed_ms}" -lt 300 ]; then
    echo "  FAIL the burst of four requests with a gap of 100 ms took only ${elapsed_ms} ms"
    fail=$((fail + 1))
else
    echo "  ok   the burst of four requests with a gap of 100 ms took ${elapsed_ms} ms"
fi

echo "== a backend that is not there =="
out="$(lb_burst "http://127.0.0.1:1/" 2 10)"
count_responses "${out}"
check "the requests that failed" "2" "${RESP_BAD}"
check "the requests that reached a backend" "0" "${RESP_V1}"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh load balancer helpers: ALL TESTS PASSED"
else
    echo "poc.sh load balancer helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
