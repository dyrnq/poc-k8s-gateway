#!/usr/bin/env bash
#
# tests/unit/test_grpc_timeout_helpers.sh
#
# Offline unit test for the helpers of the gRPC timeout case:
#
#   route_timeouts      — the timeouts of a route (the request timeout,
#                         the maximum duration of a stream, the idle
#                         timeout)
#   route_has_timeout   — whether a route has one of those fields
#   grpc_result_field   — a field of the report of the gRPC client
#   duration_in_range   — whether a duration is between two values
#
# Read them wrong and the case measures the wrong object: the timeouts
# of one route read as the timeouts of another one, or a report read
# with the wrong field — and the case still passes.
#
#   bash tests/unit/test_grpc_timeout_helpers.sh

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

# A cut down config dump: the four routes of the gRPC timeout case.
#
# The control has no timeout of its own — Envoy's defaults apply then
# — the second one has its request timeout turned off, the third one
# has a maximum duration for its streams and the fourth one reclaims
# the streams that stand still.
#
# The shape is the one of the config dump of Envoy: the timeouts are
# in the action of the route, and the maximum duration of a stream is a
# message of its own.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "name": "eg-poc/eg-poc-grpc-timeout",
            "virtual_hosts": [
              {
                "name": "eg-poc/eg-poc-grpc-timeout/grpc-request",
                "domains": ["*"],
                "routes": [
                  {
                    "name": "grpcroute/eg-poc/eg-poc-grpc-timeout-control/rule/0/match/0/*",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "grpcroute/eg-poc/eg-poc-grpc-timeout-control/rule/0"
                    }
                  },
                  {
                    "name": "grpcroute/eg-poc/eg-poc-grpc-timeout-request/rule/0/match/0/*",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "grpcroute/eg-poc/eg-poc-grpc-timeout-request/rule/0",
                      "timeout": "0s",
                      "idle_timeout": "0s"
                    }
                  },
                  {
                    "name": "grpcroute/eg-poc/eg-poc-grpc-timeout-stream/rule/0/match/0/*",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "grpcroute/eg-poc/eg-poc-grpc-timeout-stream/rule/0",
                      "max_stream_duration": {"max_stream_duration": "5s"}
                    }
                  },
                  {
                    "name": "grpcroute/eg-poc/eg-poc-grpc-timeout-idle/rule/0/match/0/*",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "grpcroute/eg-poc/eg-poc-grpc-timeout-idle/rule/0",
                      "idle_timeout": "2s"
                    }
                  },
                  {
                    "name": "grpcroute/eg-poc/a-route-of-another-name/rule/0/match/0/*",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "grpcroute/eg-poc/eg-poc-grpc-timeout-cluster/rule/0",
                      "idle_timeout": "3s"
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

echo "== the timeouts of a route =="
check "the route without a policy" "" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-control")"
check "the route whose request timeout is off" "timeout=0s,idle_timeout=0s" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-request")"
check "the route with a maximum stream duration" "max_stream_duration=5s" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-stream")"
check "the route with an idle timeout" "idle_timeout=2s" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-idle")"
check "the route that is only known by its cluster" "idle_timeout=3s" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-cluster")"
check "a route that is not there" "" \
    "$(route_timeouts "${DUMP}" "eg-poc-grpc-timeout-nothing")"
check "a dump without a route configuration" "" \
    "$(route_timeouts '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ListenersConfigDump"}]}' "eg-poc-grpc-timeout-request")"
check "a dump that is not a dump" "" \
    "$(route_timeouts 'not json at all' "eg-poc-grpc-timeout-request")"

echo "== a field of the timeouts of a route =="
# The fields are a comma separated list, so a field has to be looked up
# as a whole: "timeout=0s" is a substring of "idle_timeout=0s", and
# reading the request timeout off the idle timeout would pass the case
# for the wrong reason.
check "the request timeout of the route" "0" \
    "$(route_has_timeout "timeout=0s,idle_timeout=0s" "timeout=0s" && echo 0 || echo 1)"
check "the idle timeout of the route" "0" \
    "$(route_has_timeout "timeout=0s,idle_timeout=0s" "idle_timeout=0s" && echo 0 || echo 1)"
check "the request timeout is not the idle timeout" "1" \
    "$(route_has_timeout "idle_timeout=0s" "timeout=0s" && echo 0 || echo 1)"
check "the idle timeout is not the request timeout" "1" \
    "$(route_has_timeout "timeout=0s" "idle_timeout=0s" && echo 0 || echo 1)"
check "a timeout that is not there" "1" \
    "$(route_has_timeout "timeout=0s,idle_timeout=0s" "max_stream_duration=5s" && echo 0 || echo 1)"
check "no timeout at all" "1" \
    "$(route_has_timeout "" "timeout=0s" && echo 0 || echo 1)"
check "a timeout of another route" "0" \
    "$(route_has_timeout "timeout=0s,idle_timeout=0s" "timeout=0s" && echo 0 || echo 1)"

echo "== a field of the report of the client =="
REPORT="RESULT frames=0 elapsed=15.01 grpc_status=14 http_status=200 error=stream error: INTERNAL_ERROR"
check "the frames" "0" "$(grpc_result_field "${REPORT}" frames)"
check "the time the call took" "15.01" "$(grpc_result_field "${REPORT}" elapsed)"
check "the status of the call" "14" "$(grpc_result_field "${REPORT}" grpc_status)"
check "the HTTP status" "200" "$(grpc_result_field "${REPORT}" http_status)"
check "the error" "stream error: INTERNAL_ERROR" "$(grpc_result_field "${REPORT}" error)"
check "a field that is not there" "" "$(grpc_result_field "${REPORT}" nothing)"
check "a report that is not there" "" "$(grpc_result_field "" frames)"
check "the error of a call that went through" "" \
    "$(grpc_result_field "RESULT frames=1 elapsed=20.01 grpc_status=0 http_status=200 error=" error)"

echo "== a duration between two values =="
check "a duration inside the range" "0" \
    "$(duration_in_range "5.02" 4 7 && echo 0 || echo 1)"
check "a duration below the range" "1" \
    "$(duration_in_range "3.99" 4 7 && echo 0 || echo 1)"
check "a duration above the range" "1" \
    "$(duration_in_range "7.01" 4 7 && echo 0 || echo 1)"
check "a duration on the lower bound" "0" \
    "$(duration_in_range "4" 4 7 && echo 0 || echo 1)"
check "a duration on the upper bound" "0" \
    "$(duration_in_range "7" 4 7 && echo 0 || echo 1)"
check "a duration that is not a number" "1" \
    "$(duration_in_range "abc" 4 7 && echo 0 || echo 1)"
check "a duration that is not there" "1" \
    "$(duration_in_range "" 4 7 && echo 0 || echo 1)"

echo
if [ "${fail}" -eq 0 ]; then
    echo "gRPC timeout helpers: ALL TESTS PASSED"
else
    echo "gRPC timeout helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
