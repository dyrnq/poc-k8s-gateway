#!/usr/bin/env bash
#
# tests/unit/test_security_policy_helpers.sh
#
# Offline unit test for the helpers of the two security policy cases:
#
#   udproute_securitypolicy_client_log — the log of the client pod
#   udproute_securitypolicy_udp_send   — one datagram, and its answer
#
# The UDP case sends a datagram to a route that is *supposed* to drop
# it, and it decides "the datagram was dropped" from the empty answer.
# A helper that swallowed the answer of a datagram that *was* answered
# would turn that into a false pass — so the helper is checked against
# a datagram that really comes back.
#
#   bash tests/unit/test_security_policy_helpers.sh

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

# The stub of kubectl: the helper only asks for the log of a pod.
KUBECTL_LOG=""
kubectl() {
    printf '%s' "${KUBECTL_LOG}"
}

echo "== the log of the client pod =="
KUBECTL_LOG="attempt 0: no reply
reply=[poc-udp-policy]
client-done"
LOG="$(udproute_securitypolicy_client_log "poc-udp-policy-client" 10)"
RC=$?
check "the pod finished" "0" "${RC}"
check "the log comes back" "reply=[poc-udp-policy]" \
    "$(printf '%s' "${LOG}" | grep -o 'reply=\[poc-udp-policy\]')"

echo "== a client pod that never finishes =="
KUBECTL_LOG="attempt 0: no reply"
udproute_securitypolicy_client_log "poc-udp-policy-client" 3 >/dev/null
check "the helper gives up" "1" "$?"

echo "== a datagram that nobody answers =="
# Port 1 on the loopback: nothing listens there, so the datagram is
# lost and the answer is empty. That is what a denied datagram looks
# like — the case must not confuse "no answer" with "no datagram".
REPLY="$(udproute_securitypolicy_udp_send "127.0.0.1" "1" "poc-udp-denied")"
check "the answer of a lost datagram" "" "${REPLY}"

echo "== a datagram that comes back =="
if ! command -v python3 >/dev/null 2>&1; then
    echo "  skip no python3 on this machine — the echo server cannot be started"
else
    PORT_FILE="$(mktemp)"
    python3 - "${PORT_FILE}" <<'PY' &
import socket, sys

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("127.0.0.1", 0))
with open(sys.argv[1], "w") as handle:
    handle.write(str(sock.getsockname()[1]))
while True:
    payload, peer = sock.recvfrom(4096)
    sock.sendto(payload, peer)
PY
    ECHO_PID=$!
    PORT=""
    for _ in $(seq 1 20); do
        PORT="$(cat "${PORT_FILE}" 2>/dev/null)"
        [ -n "${PORT}" ] && break
        sleep 0.2
    done
    if [ -z "${PORT}" ]; then
        echo "  FAIL the echo server did not start"
        fail=$((fail + 1))
    else
        REPLY="$(udproute_securitypolicy_udp_send "127.0.0.1" "${PORT}" "poc-udp-policy")"
        check "the answer of a datagram" "poc-udp-policy" "${REPLY}"
    fi
    kill "${ECHO_PID}" >/dev/null 2>&1 || true
    rm -f "${PORT_FILE}"
fi

echo
if [ "${fail}" -eq 0 ]; then
    echo "security policy helpers: ALL TESTS PASSED"
else
    echo "security policy helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
