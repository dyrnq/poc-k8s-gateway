#!/usr/bin/env bash
#
# tests/unit/test_setup_helpers.sh
#
# Offline unit test for the setup-phase helpers in
# tests/e2e/gateway/poc.sh.
#
# The helpers that gate the whole POC are exactly the ones whose bugs
# are invisible until a full cluster run: a helper that returns the
# wrong exit code aborts the setup before a single assertion runs (or,
# worse, lets a broken setup continue).
#
#   bash tests/unit/test_setup_helpers.sh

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
# Fake kubectl:
#   * "wait"  → exits with $FAKE_DIR/wait_rc (0 = everything ready)
#   * "get"   → prints the canned JSON of the matching resource
args="$*"
case "$args" in
  *wait*) exit "$(cat "$FAKE_DIR/wait_rc")" ;;
  *gatewayclass*) cat "$FAKE_DIR/gatewayclass.json" ;;
  *httproute*)    cat "$FAKE_DIR/httproute.json" ;;
  *gateway*)      cat "$FAKE_DIR/gateway.json" ;;
  *) echo "fake kubectl: unsupported args: $args" >&2; exit 1 ;;
esac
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

echo "== wait_for_workloads =="
echo 0 > "${FAKE_DIR}/wait_rc"
wait_for_workloads >/dev/null 2>&1; rc=$?
check "all workloads ready returns 0" "0" "$rc"

echo 1 > "${FAKE_DIR}/wait_rc"
wait_for_workloads >/dev/null 2>&1; rc=$?
check "a workload not ready returns non-zero" "1" "$rc"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh setup helpers: ALL TESTS PASSED"
else
    echo "poc.sh setup helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
