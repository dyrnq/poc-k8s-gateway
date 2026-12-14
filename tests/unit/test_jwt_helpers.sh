#!/usr/bin/env bash
#
# tests/unit/test_jwt_helpers.sh
#
# Offline unit test for the JWT material of the jwt case (T70).
#
# The case only proves something if the token and the JWKS agree: the
# gateway verifies the signature against the key in the JWKS, and the
# whole chain is generated here — openssl signs, python encodes the
# modulus for the JWKS. A mismatch between the two is invisible until
# a cluster run, where it looks like "the gateway rejects the token".
#
#   bash tests/unit/test_jwt_helpers.sh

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
#   * "create configmap" → keeps the JWKS where the test can read it
#   * "apply -f -"        → stores the manifest, exits 0
args="$*"
case "$args" in
  *create\ configmap*)
    for a in "$@"; do
      case "$a" in
        *jwks=*) printf '%s' "${a#*jwks=}" > "${FAKE_DIR}/jwks.txt" ;;
      esac
    done
    echo "apiVersion: v1"
    echo "kind: ConfigMap"
    exit 0
    ;;
  *apply*) cat > "${FAKE_DIR}/applied.yaml"; exit 0 ;;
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

# Decode one part of a JWT.
jwt_part() {
    local token="$1" part="$2"
    printf '%s' "$token" | cut -d. -f"${part}" | python3 -c '
import base64, sys
s = sys.stdin.read().strip()
sys.stdout.write(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)).decode())
'
}

# Read one claim of a JWT payload.
jwt_claim() {
    local token="$1" claim="$2"
    printf '%s' "$token" | cut -d. -f2 | python3 -c '
import base64, json, sys
s = sys.stdin.read().strip()
payload = json.loads(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)))
sys.stdout.write(str(payload[sys.argv[1]]))
' "${claim}"
}

# Check a token's signature against a public key.
# 0 = the signature is good, 1 = it does not match.
verify_token() {
    local token="$1" signing
    signing="$(printf '%s' "$token" | cut -d. -f1,2)"
    printf '%s' "$token" | cut -d. -f3 | python3 -c '
import base64, sys
s = sys.stdin.read().strip()
sys.stdout.buffer.write(base64.urlsafe_b64decode(s + "=" * (-len(s) % 4)))
' > "${FAKE_DIR}/sig.bin"
    printf '%s' "$signing" > "${FAKE_DIR}/signing.txt"
    openssl rsa -in "${POC_JWT_DIR}/key.pem" -pubout -out "${FAKE_DIR}/pub.pem" 2>/dev/null
    openssl dgst -sha256 -verify "${FAKE_DIR}/pub.pem" \
        -signature "${FAKE_DIR}/sig.bin" "${FAKE_DIR}/signing.txt" >/dev/null 2>&1
}

# The JWT material goes into the fake directory, not into /tmp.
POC_JWT_DIR="${FAKE_DIR}/jwt"

echo "== setup_jwt_material =="
setup_jwt_material >/dev/null 2>&1; rc=$?
check "the JWT material is generated" "0" "$rc"

check "the token has three parts" "3" "$(awk -F. '{print NF}' <<<"${POC_JWT_TOKEN}")"
check "the header names the key" \
    "{\"alg\":\"RS256\",\"typ\":\"JWT\",\"kid\":\"${POC_JWT_KEY_ID}\"}" \
    "$(jwt_part "${POC_JWT_TOKEN}" 1)"
check "the payload carries the issuer" \
    "${POC_JWT_ISSUER}" \
    "$(jwt_claim "${POC_JWT_TOKEN}" iss)"
check "the payload carries the subject" \
    "${POC_JWT_SUBJECT}" \
    "$(jwt_claim "${POC_JWT_TOKEN}" sub)"
check "the payload carries the audience" \
    "${POC_JWT_AUDIENCE}" \
    "$(jwt_claim "${POC_JWT_TOKEN}" aud)"

verify_token "${POC_JWT_TOKEN}" >/dev/null 2>&1; rc=$?
check "the token verifies against the signing key" "0" "$rc"

verify_token "${POC_JWT_BAD_TOKEN}" >/dev/null 2>&1; rc=$?
check "the token signed by another key does not verify" "1" "$rc"

# The JWKS has to carry the very key the token was signed with.
modulus="$(openssl rsa -in "${POC_JWT_DIR}/key.pem" -noout -modulus 2>/dev/null)"
modulus="${modulus#Modulus=}"
modulus="$(printf '%s' "${modulus}" | tr 'A-F' 'a-f')"
jwks_modulus="$(python3 -c '
import base64, json, sys
key = json.load(open(sys.argv[1]))["keys"][0]
n = key["n"]
sys.stdout.write(base64.urlsafe_b64decode(n + "=" * (-len(n) % 4)).hex())
' "${FAKE_DIR}/jwks.txt")"
check "the JWKS carries the modulus of the signing key" "$modulus" "$jwks_modulus"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh JWT helpers: ALL TESTS PASSED"
else
    echo "poc.sh JWT helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
