#!/usr/bin/env bash
#
# tests/unit/test_wait_helpers.sh
#
# Offline unit test for the Gateway API status parsers in
# tests/e2e/common/wait-for-gateway.sh.
#
# A fake `kubectl` returns canned status JSON, so the jq filters are
# exercised without a cluster. Run with:
#
#   bash tests/unit/test_wait_helpers.sh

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
# Fake kubectl: prints the canned JSON matching the requested resource.
args="$*"
case "$args" in
  *gatewayclass*) cat "$FAKE_DIR/gatewayclass.json" ;;
  *httproute*)    cat "$FAKE_DIR/httproute.json" ;;
  *envoypatchpolicy*) cat "$FAKE_DIR/envoypatchpolicy.json" ;;
  *gateway*)      cat "$FAKE_DIR/gateway.json" ;;
  *) echo "fake kubectl: unsupported args: $args" >&2; exit 1 ;;
esac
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

echo "== GatewayClass =="
cat > "${FAKE_DIR}/gatewayclass.json" <<'JSON'
{"status":{"conditions":[{"type":"Accepted","status":"True","reason":"Accepted"}]}}
JSON
out="$(_gatewayclass_accepted eg-poc eg-poc 2>&1)"; rc=$?
check "accepted gatewayclass returns 0" "0" "$rc"
check "accepted gatewayclass message" "Accepted=True" "$out"

cat > "${FAKE_DIR}/gatewayclass.json" <<'JSON'
{"status":{"conditions":[{"type":"Accepted","status":"False","reason":"InvalidParameters"}]}}
JSON
out="$(_gatewayclass_accepted eg-poc eg-poc 2>&1)"; rc=$?
check "rejected gatewayclass returns 1" "1" "$rc"

echo "== Gateway =="
cat > "${FAKE_DIR}/gateway.json" <<'JSON'
{"status":{
  "addresses":[{"type":"IPAddress","value":"10.43.10.1"}],
  "conditions":[{"type":"Accepted","status":"True"},{"type":"Programmed","status":"True"}],
  "listeners":[
    {"name":"http","attachedRoutes":2,"conditions":[{"type":"Programmed","status":"True"}]},
    {"name":"https","attachedRoutes":2,"conditions":[{"type":"Programmed","status":"True"}]}
  ]}}
JSON
out="$(_gateway_programmed eg-poc eg-poc 2>&1)"; rc=$?
check "programmed gateway returns 0" "0" "$rc"
check "programmed gateway reports the address" "Programmed=True addresses=10.43.10.1" "$out"

cat > "${FAKE_DIR}/gateway.json" <<'JSON'
{"status":{
  "conditions":[{"type":"Programmed","status":"True"}],
  "listeners":[
    {"name":"http","conditions":[{"type":"Programmed","status":"True"}]},
    {"name":"https","conditions":[{"type":"Programmed","status":"False","reason":"Invalid"}]}
  ]}}
JSON
out="$(_gateway_programmed eg-poc eg-poc 2>&1)"; rc=$?
check "gateway with an unprogrammed listener returns 1" "1" "$rc"
case "$out" in
  *"listeners not programmed: https"*) echo "  ok   unprogrammed listener is named" ;;
  *) echo "  FAIL unprogrammed listener not named: $out"; fail=$((fail + 1)) ;;
esac

echo "== HTTPRoute =="
cat > "${FAKE_DIR}/httproute.json" <<'JSON'
{"status":{"parents":[{"controllerName":"gateway.envoyproxy.io/gatewayclass-controller",
  "conditions":[{"type":"Accepted","status":"True"},{"type":"ResolvedRefs","status":"True"}]}]}}
JSON
out="$(_httproute_accepted eg-poc eg-poc 2>&1)"; rc=$?
check "accepted httproute returns 0" "0" "$rc"
check "accepted httproute message" "Accepted=True ResolvedRefs=True" "$out"

cat > "${FAKE_DIR}/httproute.json" <<'JSON'
{"status":{"parents":[{"controllerName":"gateway.envoyproxy.io/gatewayclass-controller",
  "conditions":[{"type":"Accepted","status":"True"},{"type":"ResolvedRefs","status":"False","reason":"BackendNotFound"}]}]}}
JSON
out="$(_httproute_accepted eg-poc eg-poc 2>&1)"; rc=$?
check "httproute with unresolved refs returns 1" "1" "$rc"

echo "== EnvoyPatchPolicy =="
# The conditions of a policy live under status.ancestors[], not under
# status.conditions[] like the Gateway API resources.
cat > "${FAKE_DIR}/envoypatchpolicy.json" <<'JSON'
{"status":{"ancestors":[{"ancestorRef":{"group":"gateway.networking.k8s.io","kind":"Gateway","name":"eg-poc"},
  "conditions":[{"type":"Programmed","status":"True","reason":"Programmed","message":"Patches have been successfully applied."}]}]}}
JSON
out="$(_envoypatchpolicy_programmed eg-poc eg-poc-patch-policy 2>&1)"; rc=$?
check "programmed envoypatchpolicy returns 0" "0" "$rc"
check "programmed envoypatchpolicy message" "Programmed=True" "$out"

# A patch that names an xDS resource that does not exist is not an
# error — the policy reports ResourceNotFound instead.
cat > "${FAKE_DIR}/envoypatchpolicy.json" <<'JSON'
{"status":{"ancestors":[{"conditions":[{"type":"Programmed","status":"False","reason":"ResourceNotFound",
  "message":"Unable to find xds resources: type.googleapis.com/envoy.config.route.v3.RouteConfiguration/eg-poc/eg-poc/nope"}]}]}}
JSON
out="$(_envoypatchpolicy_programmed eg-poc eg-poc-patch-policy 2>&1)"; rc=$?
check "envoypatchpolicy with a missing xds resource returns 1" "1" "$rc"
case "$out" in
  *"ResourceNotFound"*) echo "  ok   the missing xds resource is named" ;;
  *) echo "  FAIL the missing xds resource is not named: $out"; fail=$((fail + 1)) ;;
esac

# A policy that has not been reconciled yet has no conditions at all.
cat > "${FAKE_DIR}/envoypatchpolicy.json" <<'JSON'
{"status":{}}
JSON
out="$(_envoypatchpolicy_programmed eg-poc eg-poc-patch-policy 2>&1)"; rc=$?
check "envoypatchpolicy without a status returns 1" "1" "$rc"

echo
if [ "$fail" -eq 0 ]; then
    echo "wait-for-gateway: ALL TESTS PASSED"
else
    echo "wait-for-gateway: ${fail} TEST(S) FAILED"
    exit 1
fi
