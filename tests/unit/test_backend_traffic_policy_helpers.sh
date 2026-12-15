#!/usr/bin/env bash
#
# tests/unit/test_backend_traffic_policy_helpers.sh
#
# Offline unit test for the helpers of the BackendTrafficPolicy cases
# in tests/e2e/gateway/poc.sh.
#
# Three of the cases read what Envoy did, not what Kubernetes says:
# the upstream address of a request out of the access log, the
# counters of a cluster out of the admin endpoint, and the state of a
# policy out of its status. A parser that picks the wrong field would
# quietly compare the wrong things — the address of the other route,
# the counter of the other cluster — and the case would still pass.
#
#   bash tests/unit/test_backend_traffic_policy_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAKEBIN="$(mktemp -d)"
FAKE_DIR="$(mktemp -d)"
export PATH="${FAKEBIN}:${PATH}"
export FAKE_DIR
export POC_ACCESS_LOG_TRIES=2

cleanup() {
    rm -rf "$FAKEBIN" "$FAKE_DIR"
}
trap cleanup EXIT

cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
# Fake kubectl:
#   * "get svc"   → the proxy Service of the Gateway (the namespace
#                   lookup of the helpers needs it)
#   * "get pods"  → the proxy Pod of the Gateway
#   * "logs"      → the canned access log of the proxy
#   * "get backendtrafficpolicy" → the canned status of the policy
args="$*"
case "$args" in
  *logs*)                    cat "$FAKE_DIR/access.log" 2>/dev/null; exit 0 ;;
  *backendtrafficpolicy*)    cat "$FAKE_DIR/btp_value" 2>/dev/null; exit 0 ;;
  *"get svc"*)               echo "envoy-eg-poc-eg-poc-routing-abc123"; exit 0 ;;
  *"get pods"*)              echo "envoy-eg-poc-eg-poc-routing-abc123-11111"; exit 0 ;;
esac
exit 0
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

echo "== the counter of the cluster of a route =="
stats="cluster.httproute/eg-poc/eg-poc-preconnect/rule/0.upstream_cx_total: 3
cluster.httproute/eg-poc/eg-poc-preconnect/rule/0.upstream_cx_active: 1
cluster.httproute/eg-poc/eg-poc-preconnect-plain/rule/0.upstream_cx_total: 1
cluster.httproute/eg-poc/eg-poc-preconnect-plain/rule/0.upstream_cx_active: 1"

check "the counter of the route with the policy" "3" \
    "$(route_cluster_stat "${stats}" "eg-poc-preconnect" "upstream_cx_total")"
check "the counter of the route without the policy" "1" \
    "$(route_cluster_stat "${stats}" "eg-poc-preconnect-plain" "upstream_cx_total")"
check "a second counter of the same cluster" "1" \
    "$(route_cluster_stat "${stats}" "eg-poc-preconnect" "upstream_cx_active")"
check "a route without a cluster reports zero" "0" \
    "$(route_cluster_stat "${stats}" "eg-poc-nothing" "upstream_cx_total")"

echo "== the upstream address out of the access log =="
cat > "${FAKE_DIR}/access.log" <<'LOG'
[2026-12-15T10:00:00Z] warning: the proxy writes warnings to the same stream
{"start_time":"2026-12-15T10:00:01Z","method":"GET","x-envoy-origin-path":"/routing-endpoint","upstream_host":"10.42.1.7:8080","upstream_cluster":"httproute/eg-poc/eg-poc-routing-endpoint/rule/0"}
{"start_time":"2026-12-15T10:00:02Z","method":"GET","x-envoy-origin-path":"/routing-service","upstream_host":"10.43.0.21:8080","upstream_cluster":"httproute/eg-poc/eg-poc-routing-service/rule/0"}
LOG

check "the address of the Endpoint route" "10.42.1.7:8080" \
    "$(envoy_access_log_upstream_host eg-poc-routing "/routing-endpoint")"
check "the address of the Service route" "10.43.0.21:8080" \
    "$(envoy_access_log_upstream_host eg-poc-routing "/routing-service")"
envoy_access_log_upstream_host eg-poc-routing "/not-in-the-log" >/dev/null 2>&1; rc=$?
check "a path that is not in the log fails" "1" "$rc"

echo "== the state of a policy =="
echo "True" > "${FAKE_DIR}/btp_value"
check "the status of an accepted policy" "True" \
    "$(backend_traffic_policy_accepted eg-poc-routing-service status)"
echo "Accepted" > "${FAKE_DIR}/btp_value"
check "the reason of an accepted policy" "Accepted" \
    "$(backend_traffic_policy_accepted eg-poc-routing-service reason)"

echo "== the counter of the admission control filter =="
# The filter does not use the listener as its stat prefix: Envoy
# Gateway gives it the name of the cluster the policy belongs to.
adm="cluster.httproute/eg-poc/eg-poc-admission/rule/0.admission_control.rq_failure: 5
cluster.httproute/eg-poc/eg-poc-admission/rule/0.admission_control.rq_rejected: 15
cluster.httproute/eg-poc/eg-poc-admission/rule/0.admission_control.rq_success: 0"

check "the rejections the filter counted" "15" \
    "$(admission_control_stat "${adm}" "eg-poc-admission" "rq_rejected")"
check "the failures the filter counted" "5" \
    "$(admission_control_stat "${adm}" "eg-poc-admission" "rq_failure")"
check "the successes the filter counted" "0" \
    "$(admission_control_stat "${adm}" "eg-poc-admission" "rq_success")"
check "a route without the filter reports zero" "0" \
    "$(admission_control_stat "${adm}" "eg-poc-nothing" "rq_rejected")"

echo
if [ "$fail" -eq 0 ]; then
    echo "BackendTrafficPolicy helpers: ALL TESTS PASSED"
else
    echo "BackendTrafficPolicy helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
