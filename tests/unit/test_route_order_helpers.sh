#!/usr/bin/env bash
#
# tests/unit/test_route_order_helpers.sh
#
# Offline unit test for the helper the route-order case relies on:
#
#   order_route_position — where a route sits in the virtual host of a
#                          config dump
#
# The case compares two config dumps: in the virtual host of the main
# gateway the rule with the header match has to come first, in the
# virtual host of the Gateway with `preserveRouteOrder` the catch-all
# rule has to. The position of a route is never an absolute index — the
# virtual host of the main gateway holds the routes of every HTTPRoute
# of the POC — so the helper has to find the route by its path and by
# the number of its rule.
#
#   bash tests/unit/test_route_order_helpers.sh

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

# A config dump with one virtual host — the one of the main gateway.
# It holds the routes of every HTTPRoute of the POC, and the two
# routes of this case are somewhere in the middle of them.
DUMP='{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "name": "eg-poc/eg-poc/http",
            "virtual_hosts": [
              {
                "name": "eg-poc/eg-poc/http/*",
                "domains": ["*"],
                "routes": [
                  {
                    "name": "httproute/eg-poc/eg-poc/rule/0/match/0/*",
                    "match": {"path_separated_prefix": "/v1"},
                    "route": {"cluster": "httproute/eg-poc/eg-poc/rule/0"}
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-order-default/rule/1/match/0/*",
                    "match": {
                      "path_separated_prefix": "/order",
                      "headers": [{"name": "x-canary", "string_match": {"exact": "true"}}]
                    },
                    "route": {"cluster": "httproute/eg-poc/eg-poc-order-default/rule/1"}
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-order-default/rule/0/match/0/*",
                    "match": {"path_separated_prefix": "/order"},
                    "route": {"cluster": "httproute/eg-poc/eg-poc-order-default/rule/0"}
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-many-rules/rule/10/match/0/*",
                    "match": {"path_separated_prefix": "/many"},
                    "route": {"cluster": "httproute/eg-poc/eg-poc-many-rules/rule/10"}
                  }
                ]
              }
            ]
          }
        }
      ],
      "static_route_configs": []
    }
  ]
}'

echo "== the position of a route in a virtual host =="
# The header rule of the main gateway comes first (it is at 1), the
# catch-all rule second (at 2) — the route before them belongs to
# another HTTPRoute of the POC.
check "the header rule of the main gateway" "1" \
    "$(order_route_position "${DUMP}" eg-poc-order-default /order 1)"
check "the catch-all rule of the main gateway" "2" \
    "$(order_route_position "${DUMP}" eg-poc-order-default /order 0)"

echo "== the number of the rule is matched in full =="
# "rule/1" must not find "rule/10" — the number of the rule is a
# segment of the name, not a prefix of it.
check "the tenth rule of another route" "3" \
    "$(order_route_position "${DUMP}" eg-poc-many-rules /many 10)"
check "the first rule of that route is not the tenth" "" \
    "$(order_route_position "${DUMP}" eg-poc-many-rules /many 1)"

echo "== a route that is not there =="
check "a rule that does not exist" "" \
    "$(order_route_position "${DUMP}" eg-poc-order-default /order 7)"
check "a route of another HTTPRoute" "" \
    "$(order_route_position "${DUMP}" eg-poc-order /order 0)"
check "another path" "" \
    "$(order_route_position "${DUMP}" eg-poc-order-default /orders 0)"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh route order helpers: ALL TESTS PASSED"
else
    echo "poc.sh route order helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
