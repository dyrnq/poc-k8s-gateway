#!/usr/bin/env bash
#
# tests/unit/test_sds_helpers.sh
#
# Offline unit test for the helpers of the SDS case (T67) in
# tests/e2e/gateway/poc.sh.
#
# Two things are worth testing without a cluster:
#
#   * the fingerprint parsing — the whole case compares certificates by
#     their SHA-256 fingerprint, and a parser that returns the wrong
#     string makes the comparison fail for a reason that has nothing to
#     do with SDS
#   * the URL of the SDS listener — it points at the proxy fleet of the
#     second Gateway, which lives in another namespace
#
#   bash tests/unit/test_sds_helpers.sh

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

# The fake kubectl knows one Service: the one of the SDS gateway's
# proxy fleet. It lives in the controller namespace — Envoy Gateway
# does not put the proxy infrastructure into the Gateway's namespace.
cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
args="$*"
ns=""
prev=""
for a in $args; do
    if [ "$prev" = "-n" ]; then ns="$a"; fi
    prev="$a"
done
if [ "$ns" = "envoy-gateway-system" ]; then
    case "$args" in
      *eg-poc-sds*) echo "envoy-eg-poc-sds-eg-poc-sds-1a2b3c" ;;
    esac
fi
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

echo "== the fingerprint of a certificate =="
if ! command -v openssl >/dev/null 2>&1; then
    echo "::error::openssl not found — cannot generate a certificate"
    exit 1
fi
openssl req -x509 -nodes -newkey rsa:2048 \
    -keyout "${FAKE_DIR}/tls.key" -out "${FAKE_DIR}/tls.crt" \
    -days 1 -subj "/CN=sds.example.com" >/dev/null 2>&1 || {
    echo "::error::openssl failed to generate the certificate"
    exit 1
}

expected="$(openssl x509 -in "${FAKE_DIR}/tls.crt" -noout -fingerprint -sha256 \
    | sed 's/^.*=//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]')"
actual="$(_cert_fingerprint_of_pem < "${FAKE_DIR}/tls.crt")"
check "the fingerprint of a PEM" "${expected}" "${actual}"

# The same certificate in the other spelling (lowercase, with spaces)
# has to end up as the same string — the two sides of the comparison
# come from different openssl invocations.
lower="$(openssl x509 -in "${FAKE_DIR}/tls.crt" -noout -fingerprint -sha256 \
    | tr '[:upper:]' '[:lower:]' | sed 's/^.*=//')"
check "the fingerprint is the same in either spelling" \
    "$(printf '%s' "${lower}" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')" \
    "$(_cert_fingerprint_of_pem < "${FAKE_DIR}/tls.crt")"

check "garbage is not a fingerprint" "" "$(printf 'not a certificate' | _cert_fingerprint_of_pem)"
check "an empty input is not a fingerprint" "" "$(printf '' | _cert_fingerprint_of_pem)"

echo "== the URL of the SDS listener =="
check "the listener URL points at the SDS proxy fleet" \
    "https://envoy-eg-poc-sds-eg-poc-sds-1a2b3c.envoy-gateway-system.svc.cluster.local:8446" \
    "$(sds_gateway_service_url)"

echo
if [ "$fail" -eq 0 ]; then
    echo "SDS helpers: ALL TESTS PASSED"
else
    echo "SDS helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
