#!/usr/bin/env bash
#
# tests/unit/test_weight_helpers.sh
#
# Offline unit test for the helper the weight case relies on:
#
#   weight_count_responses — the answers of a request loop, counted by
#                             backend
#
# The case sends five hundred requests through the gateway and has to
# say afterwards how many of them the first backend answered, how many
# the second one answered and how many answered with something else.
# The counting is done on the output of the loop, so it is worth
# checking on its own — a parser that counts a failed request as
# nothing at all would let the case pass with the wrong numbers.
#
# The empty body matters twice: the rule whose only backendRef has the
# weight 0 answers with a 500 and *no* body, and the case has to see
# both the status code and the emptiness.
#
#   bash tests/unit/test_weight_helpers.sh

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

echo "== the answers of a request loop =="
# One line per request: the body of the answer and its status code.
OUT='backend-w1|200
backend-w2|200
backend-w1|200
backend-w2|200'
weight_count_responses "${OUT}"
check "the requests of the first backend" "2" "${RESP_W1}"
check "the requests of the second backend" "2" "${RESP_W2}"
check "the requests that answered with something else" "0" "${RESP_BAD}"
check "there is no line to complain about" "" "${RESP_BAD_LINE}"

echo "== a request that did not reach a backend =="
# A 500 with an empty body: the body alone would say nothing, so the
# status code has to be part of the line.
OUT='backend-w1|200
|500'
weight_count_responses "${OUT}"
check "the requests of the first backend" "1" "${RESP_W1}"
check "the requests of the second backend" "0" "${RESP_W2}"
check "the failed request is counted" "1" "${RESP_BAD}"
check "the failed request is the one to complain about" "|500" "${RESP_BAD_LINE}"

echo "== an answer of a third backend =="
OUT='backend-w3|200
backend-w1|200'
weight_count_responses "${OUT}"
check "the requests of the first backend" "1" "${RESP_W1}"
check "the requests of the second backend" "0" "${RESP_W2}"
check "the answer of the third backend is counted" "1" "${RESP_BAD}"
check "the answer of the third backend is the one to complain about" "backend-w3|200" "${RESP_BAD_LINE}"

echo "== a line without a status code =="
# A line that curl wrote without the `-w` (a request that never got
# an answer) must not pass for a good one.
OUT='backend-w1'
weight_count_responses "${OUT}"
check "the request is not counted as answered" "0" "${RESP_W1}"
check "the request is counted as failed" "1" "${RESP_BAD}"

echo "== no requests at all =="
weight_count_responses ""
check "the requests of the first backend" "0" "${RESP_W1}"
check "the requests of the second backend" "0" "${RESP_W2}"
check "the requests that answered with something else" "0" "${RESP_BAD}"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh weight helpers: ALL TESTS PASSED"
else
    echo "poc.sh weight helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
