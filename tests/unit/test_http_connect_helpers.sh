#!/usr/bin/env bash
#
# tests/unit/test_http_connect_helpers.sh
#
# Offline unit test for the helpers of the HTTP CONNECT case:
#
#   route_upgrade_configs — the upgrade config of a route (CONNECT,
#                           CONNECT with the connect_config next to it,
#                           or the default websocket)
#   route_match_kind      — whether a route takes CONNECT requests
#   http_status_code      — the status code of a raw answer
#
# Read them wrong and the case measures the wrong object: the upgrade
# config of one route read as the upgrade config of another one, or the
# CONNECT route read as an ordinary route — and the case still passes.
#
#   bash tests/unit/test_http_connect_helpers.sh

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

# A cut down config dump: the three routes of the CONNECT case.
#
# The first one proxies the CONNECT (the upgrade config is the type
# alone), the second one makes the gateway terminate the CONNECT (the
# connect_config is next to the upgrade type), and the third one is the
# control: it keeps the default upgrade config and matches a path.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "name": "eg-poc/eg-poc-connect",
            "virtual_hosts": [
              {
                "name": "eg-poc/eg-poc-connect/connect",
                "domains": ["*"],
                "routes": [
                  {
                    "name": "eg-poc/eg-poc-conn-proxy",
                    "match": {"connect_matcher": {}},
                    "route": {
                      "cluster": "httproute/eg-poc/eg-poc-conn-proxy/rule/0",
                      "upgrade_configs": [{"upgrade_type": "CONNECT"}]
                    }
                  },
                  {
                    "name": "eg-poc/eg-poc-conn-term",
                    "match": {"connect_matcher": {}},
                    "route": {
                      "cluster": "httproute/eg-poc/eg-poc-conn-term/rule/0",
                      "upgrade_configs": [
                        {"upgrade_type": "CONNECT", "connect_config": {}}
                      ]
                    }
                  },
                  {
                    "name": "eg-poc/eg-poc-conn-plain",
                    "match": {"path": {"prefix": "/"}},
                    "route": {
                      "cluster": "httproute/eg-poc/eg-poc-conn-plain/rule/0",
                      "upgrade_configs": [{"upgrade_type": "websocket"}]
                    }
                  }
                ]
              }
            ]
          }
        }
      ]
    }
  ]
}
DUMP
)"

echo "== the upgrade config of a route =="
check "the route that proxies the CONNECT" "CONNECT" \
    "$(route_upgrade_configs "${DUMP}" "eg-poc-conn-proxy")"
check "the route that terminates the CONNECT" "CONNECT:terminate" \
    "$(route_upgrade_configs "${DUMP}" "eg-poc-conn-term")"
check "the route without the policy" "websocket" \
    "$(route_upgrade_configs "${DUMP}" "eg-poc-conn-plain")"
check "a route that is not there" "" \
    "$(route_upgrade_configs "${DUMP}" "eg-poc-conn-nothing")"
check "a dump without a route configuration" "" \
    "$(route_upgrade_configs '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ListenersConfigDump"}]}' "eg-poc-conn-proxy")"
check "a dump that is not a dump" "" \
    "$(route_upgrade_configs 'not json at all' "eg-poc-conn-proxy")"

echo "== the match of a route =="
check "the route that takes CONNECT requests" "connect" \
    "$(route_match_kind "${DUMP}" "eg-poc-conn-proxy")"
check "the route that terminates the CONNECT" "connect" \
    "$(route_match_kind "${DUMP}" "eg-poc-conn-term")"
check "the ordinary route" "path" \
    "$(route_match_kind "${DUMP}" "eg-poc-conn-plain")"
check "a route that is not there" "" \
    "$(route_match_kind "${DUMP}" "eg-poc-conn-nothing")"

echo "== the status code of a raw answer =="
check "the 101 of the backend that terminates the CONNECT" "101" \
    "$(http_status_code "$(printf 'HTTP/1.1 101 Switching Protocols\r\n\r\nPING-POC\n')")"
check "the 200 the gateway makes up" "200" \
    "$(http_status_code "$(printf 'HTTP/1.1 200 OK\r\ncontent-length: 8\r\n\r\nPING-POC\n')")"
check "the 404 of a request that matched no route" "404" \
    "$(http_status_code "$(printf 'HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\n\r\n')")"
check "the 403 of a route that does not allow the upgrade" "403" \
    "$(http_status_code "$(printf 'HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\n\r\n')")"
check "an answer that is not there" "" \
    "$(http_status_code "")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "HTTP CONNECT helpers: ALL TESTS PASSED"
else
    echo "HTTP CONNECT helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
