#!/usr/bin/env bash
#
# tests/unit/test_request_helpers.sh
#
# Offline unit test for the request helpers in tests/e2e/gateway/poc.sh:
# the body/status-code split must survive empty bodies, multi-line
# bodies and failed requests.
#
#   bash tests/unit/test_request_helpers.sh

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

MARK="%%EGPOC_CODE%%"

echo "== single line body =="
_split_response "hello${MARK}200"
check "code" "200" "$REQ_CODE"
check "body" "hello" "$REQ_BODY"

echo "== multi line body =="
_split_response "line1
line2${MARK}404"
check "code" "404" "$REQ_CODE"
check "body" "line1
line2" "$REQ_BODY"

echo "== empty body =="
_split_response "${MARK}204"
check "code" "204" "$REQ_CODE"
check "body" "" "$REQ_BODY"

echo "== body containing the marker text =="
_split_response "a${MARK}b${MARK}500"
check "code" "500" "$REQ_CODE"
check "body" "a${MARK}b" "$REQ_BODY"

echo "== no code at all (connection failure) =="
_split_response "curl: (7) Failed to connect"
check "code falls back to 000" "000" "$REQ_CODE"

echo "== empty response =="
_split_response ""
check "code falls back to 000" "000" "$REQ_CODE"
check "body is empty" "" "$REQ_BODY"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh request helpers: ALL TESTS PASSED"
else
    echo "poc.sh request helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
