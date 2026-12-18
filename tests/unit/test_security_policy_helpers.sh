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
# The second half of the UDP case changes the rule of the policy while
# it runs: the rule has to name the address of a client that only the
# runtime knows. The helpers that do the changing are checked here
# against a fake config dump and a fake kubectl.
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

# The stub of kubectl: the helpers ask for the log of a pod, for the
# address of a pod, and they change the rule of the policy. Everything
# they ask is recorded, so the test can look at it.
KUBECTL_LOG=""
KUBECTL_CALLS=""
KUBECTL_STDIN=""
kubectl() {
    KUBECTL_CALLS="${KUBECTL_CALLS}|$(printf '%s ' "$@")"
    if printf '%s ' "$@" | grep -q -- "-f -"; then
        KUBECTL_STDIN="$(cat)"
    fi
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

echo "== the CIDRs of the matcher of the UDP listener =="
# The listener of the UDP case, as the config dump shows it. The dump
# comes in two shapes: the whole thing, and the listeners alone.
LISTENER="$(cat <<'DUMP'
{
  "name": "udp",
  "active_state": {
    "listener": {
      "address": {"socket_address": {"port_value": 8111}},
      "listener_filters": [
        {
          "name": "envoy.filters.udp_listener.udp_proxy",
          "typed_config": {
            "matcher": {
              "matcher_list": {
                "matchers": [
                  {
                    "predicate": {
                      "single_predicate": {
                        "custom_match": {
                          "typed_config": {
                            "cidr_ranges": [
                              {"address_prefix": "10.42.0.0", "prefix_len": 16}
                            ]
                          }
                        }
                      }
                    }
                  }
                ]
              }
            }
          }
        }
      ]
    }
  }
}
DUMP
)"
FULL_DUMP="$(jq -cn --argjson listener "${LISTENER}" \
    '{configs: [{"@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
                 "dynamic_listeners": [$listener]}]}')"
FILTERED_DUMP="$(jq -cn --argjson listener "${LISTENER}" '{configs: [$listener]}')"
check "the matcher of the whole dump" "10.42.0.0/16" \
    "$(udproute_securitypolicy_matcher_cidrs "${FULL_DUMP}" 8111)"
check "the matcher of the listeners alone" "10.42.0.0/16" \
    "$(udproute_securitypolicy_matcher_cidrs "${FILTERED_DUMP}" 8111)"
check "a listener that is not there" "" \
    "$(udproute_securitypolicy_matcher_cidrs "${FILTERED_DUMP}" 9999)"
check "a dump without a matcher" "" \
    "$(udproute_securitypolicy_matcher_cidrs '{"configs":[{"active_state":{"listener":{"address":{"socket_address":{"port_value":8111}}}}}]}' 8111)"

echo "== the rule of the policy =="
KUBECTL_CALLS=""
udproute_securitypolicy_set_rule "eg-poc-udp-policy-authz" "192.0.2.1/32" >/dev/null
check "the rule is changed" "1" \
    "$(printf '%s' "${KUBECTL_CALLS}" | grep -c -- '"value":\["192.0.2.1/32"\]')"
check "the rule of the right policy" "1" \
    "$(printf '%s' "${KUBECTL_CALLS}" | grep -c 'securitypolicy eg-poc-udp-policy-authz')"

echo "== the address of a client =="
KUBECTL_LOG="10.42.0.126"
check "the address of the pod" "10.42.0.126" \
    "$(udproute_securitypolicy_pod_ip "poc-udp-policy-client-probe" 4)"

echo "== the log of a client =="
KUBECTL_LOG="attempt 0: no reply
reply=[poc-udp-policy]"
LOG="$(udproute_securitypolicy_wait_for_log "poc-udp-policy-client-probe" "no reply" 4)"
check "the dropped datagram is in the log" "1" \
    "$(printf '%s' "${LOG}" | grep -c 'no reply')"
LOG="$(udproute_securitypolicy_wait_for_log "poc-udp-policy-client-probe" "reply=\[poc-udp-policy\]" 4)"
check "the answered datagram is in the log" "1" \
    "$(printf '%s' "${LOG}" | grep -c 'reply=\[poc-udp-policy\]')"
KUBECTL_LOG="nothing to see here"
udproute_securitypolicy_wait_for_log "poc-udp-policy-client-probe" "no reply" 3 >/dev/null
check "the helper gives up" "1" "$?"

echo "== the client of the case =="
KUBECTL_LOG=""
KUBECTL_CALLS=""
KUBECTL_STDIN=""
udproute_securitypolicy_probe_client "poc-udp-policy-client-probe" >/dev/null
check "the client is created" "1" \
    "$(printf '%s' "${KUBECTL_STDIN}" | grep -c 'name: poc-udp-policy-client-probe')"
check "the client sends datagrams" "1" \
    "$(printf '%s' "${KUBECTL_STDIN}" | grep -c 'UDP4-DATAGRAM')"
check "the client of an earlier run is gone first" "1" \
    "$(printf '%s' "${KUBECTL_CALLS}" | grep -c 'delete pod poc-udp-policy-client-probe')"

echo
if [ "${fail}" -eq 0 ]; then
    echo "security policy helpers: ALL TESTS PASSED"
else
    echo "security policy helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
