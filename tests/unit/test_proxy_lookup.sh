#!/usr/bin/env bash
#
# tests/unit/test_proxy_lookup.sh
#
# Offline unit test for the Envoy proxy infrastructure lookup in
# tests/e2e/common/wait-for-gateway.sh.
#
# The lookup has to cope with the fact that Envoy Gateway does NOT
# create the proxy Deployment/Service in the Gateway's namespace: by
# default they live in the controller namespace (envoy-gateway-system).
# Getting this wrong makes every request-level assertion fail with
# "gateway service not found" — so it gets its own test.
#
#   bash tests/unit/test_proxy_lookup.sh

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

# The fake kubectl answers proxy-infrastructure lookups only in the
# namespace named in $FAKE_DIR/infra_ns, which is how the test simulates
# "the proxy lives in the controller namespace".
cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
args="$*"
ns=""
prev=""
for a in $args; do
    if [ "$prev" = "-n" ]; then ns="$a"; fi
    prev="$a"
done

case "$args" in
  *gatewayclass*) cat "$FAKE_DIR/gatewayclass.json" 2>/dev/null; exit 0 ;;
  *httproute*)    cat "$FAKE_DIR/httproute.json" 2>/dev/null; exit 0 ;;
esac

if [ "$ns" != "$(cat "$FAKE_DIR/infra_ns" 2>/dev/null)" ]; then
    # Nothing here — kubectl prints nothing for an empty list.
    exit 0
fi

case "$args" in
  *"get svc"*)   cat "$FAKE_DIR/svc_name" 2>/dev/null; echo ;;
  *"get pods"*)  cat "$FAKE_DIR/pod_name" 2>/dev/null; echo ;;
  *"get deploy"*) echo "envoy-eg-poc-eg-poc-406388cc" ;;
esac
exit 0
FAKE
chmod +x "${FAKEBIN}/kubectl"

# shellcheck source=../e2e/common/wait-for-gateway.sh
. "${REPO_ROOT}/tests/e2e/common/wait-for-gateway.sh"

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

echo "== proxy infrastructure in the controller namespace (default) =="
echo "envoy-gateway-system" > "${FAKE_DIR}/infra_ns"
echo "envoy-eg-poc-eg-poc-406388cc" > "${FAKE_DIR}/svc_name"
echo "envoy-eg-poc-eg-poc-406388cc-6fccd4b4bf-6zltt" > "${FAKE_DIR}/pod_name"

out="$(envoy_proxy_namespace eg-poc 2>&1)"; rc=$?
check "proxy namespace is the controller namespace" "envoy-gateway-system" "$out"
check "proxy namespace lookup succeeds" "0" "$rc"

check "service ref carries the namespace" \
    "envoy-gateway-system/envoy-eg-poc-eg-poc-406388cc" "$(envoy_service_ref eg-poc)"
check "pod ref carries the namespace" \
    "envoy-gateway-system/envoy-eg-poc-eg-poc-406388cc-6fccd4b4bf-6zltt" "$(envoy_pod_ref eg-poc)"
check "service name without namespace" \
    "envoy-eg-poc-eg-poc-406388cc" "$(envoy_service_name eg-poc)"

echo "== proxy infrastructure in the gateway namespace (GatewayNamespace mode) =="
echo "eg-poc" > "${FAKE_DIR}/infra_ns"
check "proxy namespace follows the deployment" "eg-poc" "$(envoy_proxy_namespace eg-poc)"

echo "== nothing deployed yet =="
echo "nowhere" > "${FAKE_DIR}/infra_ns"
envoy_proxy_namespace eg-poc >/dev/null 2>&1; rc=$?
check "lookup fails when the proxy does not exist" "1" "$rc"
envoy_service_ref eg-poc >/dev/null 2>&1; rc=$?
check "service ref fails when the proxy does not exist" "1" "$rc"

echo
if [ "$fail" -eq 0 ]; then
    echo "proxy infrastructure lookup: ALL TESTS PASSED"
else
    echo "proxy infrastructure lookup: ${fail} TEST(S) FAILED"
    exit 1
fi
