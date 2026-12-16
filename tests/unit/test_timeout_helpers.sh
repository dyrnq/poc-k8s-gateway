#!/usr/bin/env bash
#
# tests/unit/test_timeout_helpers.sh
#
# Offline unit test for the helpers the timeout / query-parameter /
# cookie-filter / UDP cases rely on:
#
#   stat_sum         — the sum of a counter over the whole proxy fleet
#   envoy_route      — one route out of a config dump, by name fragment
#   gw_request_timed — the status code and the time a request took
#
# A fake kubectl answers with a canned `curl -w` output, so the helpers
# are exercised without a cluster. Run with:
#
#   bash tests/unit/test_timeout_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAKEBIN="$(mktemp -d)"
FAKE_DIR="$(mktemp -d)"
export PATH="${FAKEBIN}:${PATH}"
export FAKE_DIR

cleanup() {
    rm -rf "$FAKEBIN" "$FAKE_DIR"
}
trap cleanup EXIT

cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
# Fake kubectl: emulates the two `curl -w` formats the helpers use.
#
#   "%{http_code} %{time_total}"  → the status code and the time
#   "\n<marker>%{http_code}"      → the body and the status code
args="$*"
if [[ "$args" == *"%{http_code} %{time_total}"* ]]; then
    printf '%s %s' "$(cat "$FAKE_DIR/code")" "$(cat "$FAKE_DIR/time")"
    exit 0
fi
body="$(cat "$FAKE_DIR/body")"
code="$(cat "$FAKE_DIR/code")"
marker="$(cat "$FAKE_DIR/marker")"
printf '%s' "$body"
printf '\n'
printf '%s' "$marker" | sed 's/%%/%/g'
printf '%s' "$code"
FAKE
chmod +x "${FAKEBIN}/kubectl"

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

echo "== the sum of a counter =="
STATS='cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/0.upstream_rq_timeout: 2
cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/0.upstream_rq_per_try_timeout: 0
cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/1.upstream_rq_timeout: 0
cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/1.upstream_rq_per_try_timeout: 3
udp.service.downstream_sess_rx_datagrams: 1
udp.service.downstream_sess_no_route: 0'

# Two replicas of the fleet answer with their own counters: the sum is
# what the case compares.
check "the counters of both replicas are added up" "2" \
    "$(stat_sum "${STATS}" "cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/0.upstream_rq_timeout")"
check "a counter of the other rule is not counted" "0" \
    "$(stat_sum "${STATS}" "cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/1.upstream_rq_timeout")"
check "the per-try timeout is a counter of its own" "3" \
    "$(stat_sum "${STATS}" "cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/1.upstream_rq_per_try_timeout")"
check "a counter that is not there reads as 0" "0" \
    "$(stat_sum "${STATS}" "cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/0.upstream_rq_retry")"
check "a counter of another listener is not counted" "1" \
    "$(stat_sum "${STATS}" "udp.service.downstream_sess_rx_datagrams")"

# The counters of the two timeout kinds must not be mixed up: the
# per-try counter of one rule must not answer for the route counter of
# another.
check "the per-try counter of the other rule is not counted" "0" \
    "$(stat_sum "${STATS}" "cluster.httproute/eg-poc/eg-poc-timeout-backend/rule/0.upstream_rq_per_try_timeout")"

echo "== a stat that is not a number =="
# A stat that is not a number (a version string, a text stat) must not
# turn the sum into a syntax error.
MIXED='cluster.eg-poc/eg-poc-udp.version_text: "305"
cluster.eg-poc/eg-poc-udp.total_match_count: 2'
check "a text stat is skipped" "2" \
    "$(stat_sum "${MIXED}" "cluster.eg-poc/eg-poc-udp.total_match_count")"
check "no stats at all read as 0" "0" \
    "$(stat_sum "" "cluster.eg-poc/eg-poc-udp.total_match_count")"

echo "== one route out of a config dump =="
cat > "${FAKE_DIR}/dump.json" <<'JSON'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.config.route.v3.RouteConfiguration",
      "virtual_hosts": [
        {
          "name": "eg-poc/eg-poc/http",
          "routes": [
            {
              "name": "httproute/eg-poc/eg-poc-timeout-request/rule/0/match/0/*",
              "match": {"path_separated_prefix": "/timeout-request"},
              "route": {"cluster": "httproute/eg-poc/eg-poc-timeout-request/rule/0", "timeout": "2s"}
            },
            {
              "name": "httproute/eg-poc/eg-poc-timeout-request/rule/1/match/0/*",
              "match": {"path_separated_prefix": "/timeout-disabled"},
              "route": {"cluster": "httproute/eg-poc/eg-poc-timeout-request/rule/1", "timeout": "0s"}
            },
            {
              "name": "httproute/eg-poc/eg-poc-timeout-backend/rule/1/match/0/*",
              "match": {"path_separated_prefix": "/timeout-retry"},
              "route": {
                "cluster": "httproute/eg-poc/eg-poc-timeout-backend/rule/1",
                "retry_policy": {"num_retries": 2, "per_try_timeout": "2s"}
              }
            },
            {
              "name": "httproute/eg-poc/eg-poc-cookie-filter/rule/0/match/0/*",
              "match": {
                "path_separated_prefix": "/cookie-filter",
                "cookies": [{"name": "session", "string_match": {"exact": "v1"}}]
              },
              "direct_response": {"status": 418}
            }
          ]
        }
      ]
    },
    {
      "@type": "type.googleapis.com/envoy.config.cluster.v3.Cluster",
      "name": "httproute/eg-poc/eg-poc-timeout-request/rule/0",
      "connect_timeout": "10s"
    }
  ]
}
JSON
DUMP="$(cat "${FAKE_DIR}/dump.json")"

check "the timeout of the first rule" "2s" \
    "$(envoy_route "${DUMP}" "eg-poc-timeout-request/rule/0" | jq -r '.route.timeout // ""')"
check "the timeout of the second rule" "0s" \
    "$(envoy_route "${DUMP}" "eg-poc-timeout-request/rule/1" | jq -r '.route.timeout // ""')"
# The cluster carries the same name as the route — but it has no match,
# so it must not be picked.
check "the cluster is not mistaken for the route" "/timeout-request" \
    "$(envoy_route "${DUMP}" "eg-poc-timeout-request/rule/0" | jq -r '.match.path_separated_prefix')"
check "a route without a timeout of its own" "" \
    "$(envoy_route "${DUMP}" "eg-poc-timeout-backend/rule/1" | jq -r '.route.timeout // ""')"
check "the per-try timeout of the retry policy" "2s" \
    "$(envoy_route "${DUMP}" "eg-poc-timeout-backend/rule/1" | jq -r '.route.retry_policy.per_try_timeout // ""')"
check "the cookie match of the filter route" "session" \
    "$(envoy_route "${DUMP}" "eg-poc-cookie-filter" | jq -r '.match.cookies[0].name // ""')"
check "the status code of the direct response" "418" \
    "$(envoy_route "${DUMP}" "eg-poc-cookie-filter" | jq -r '.direct_response.status // ""')"
check "a fragment that matches nothing finds no route" "" \
    "$(envoy_route "${DUMP}" "eg-poc-does-not-exist")"

echo "== the status code and the time of a request =="
printf '504' > "${FAKE_DIR}/code"
printf '2.004' > "${FAKE_DIR}/time"
gw_request_timed "http://gateway/timeout-request"
check "the status code" "504" "$REQ_CODE"
check "the time in milliseconds" "2004" "$REQ_MILLIS"

printf '200' > "${FAKE_DIR}/code"
printf '0.123' > "${FAKE_DIR}/time"
gw_request_timed "http://gateway/query-param"
check "the status code of a fast request" "200" "$REQ_CODE"
check "the time of a fast request" "123" "$REQ_MILLIS"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh timeout helpers: ALL TESTS PASSED"
else
    echo "poc.sh timeout helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
