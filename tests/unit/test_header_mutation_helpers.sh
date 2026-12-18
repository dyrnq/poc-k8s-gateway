#!/usr/bin/env bash
#
# tests/unit/test_header_mutation_helpers.sh
#
# Offline unit test for the helpers of the header mutations case in
# tests/e2e/gateway/poc.sh.
#
# The case of the ordered header operations reads two things out of a
# config dump: the limit of the request headers and the list of the
# operations, in the order the policy wrote them. A parser that picks
# the wrong field would compare the wrong list — the one of the
# readiness listener, or the operations of the response instead of the
# ones of the request — and the case would still pass.
#
#   bash tests/unit/test_header_mutation_helpers.sh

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

echo "== the fields of the answer of the echo backend =="
body="seq=A, B;reset=C;drop=;flat=F"
check "a field with two values" "A, B" "$(t120_field "${body}" seq)"
check "a field with one value" "C" "$(t120_field "${body}" reset)"
check "a field that is not there" "" "$(t120_field "${body}" drop)"
check "the last field" "F" "$(t120_field "${body}" flat)"
check "a field that the answer does not have" "" "$(t120_field "${body}" nope)"

echo "== the operations of the listener =="
dump="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "name": "envoy-gateway-proxy-ready-0.0.0.0-19003",
          "active_state": {
            "listener": {
              "default_filter_chain": {
                "filters": [
                  {
                    "name": "envoy.filters.network.http_connection_manager",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager",
                      "http_filters": [
                        {"name": "envoy.filters.http.health_check"},
                        {"name": "envoy.filters.http.router"}
                      ]
                    }
                  }
                ]
              }
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-hdr-mutations/http",
          "active_state": {
            "listener": {
              "default_filter_chain": {
                "filters": [
                  {
                    "name": "envoy.filters.network.http_connection_manager",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager",
                      "max_request_headers_kb": 1,
                      "http_filters": [
                        {
                          "name": "envoy.filters.http.header_mutation",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.filters.http.header_mutation.v3.HeaderMutation",
                            "mutations": {
                              "response_mutations": [
                                {"append": {"header": {"key": "x-late", "value": "L"}, "append_action": "OVERWRITE_IF_EXISTS_OR_ADD"}},
                                {"append": {"header": {"key": "x-late", "value": "M"}}}
                              ]
                            }
                          }
                        },
                        {"name": "envoy.filters.http.router"}
                      ],
                      "early_header_mutation_extensions": [
                        {
                          "name": "envoy.http.early_header_mutation.header_mutation",
                          "typed_config": {
                            "@type": "type.googleapis.com/envoy.extensions.http.early_header_mutation.header_mutation.v3.HeaderMutation",
                            "mutations": [
                              {"append": {"header": {"key": "x-seq", "value": "A"}, "append_action": "OVERWRITE_IF_EXISTS_OR_ADD"}},
                              {"append": {"header": {"key": "x-seq", "value": "B"}}},
                              {"remove": "x-reset"},
                              {"append": {"header": {"key": "x-reset", "value": "C"}, "append_action": "OVERWRITE_IF_EXISTS_OR_ADD"}},
                              {"remove_on_match": {"key_matcher": {"prefix": "x-drop"}}},
                              {"append": {"header": {"key": "x-flat", "value": "F"}}}
                            ]
                          }
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
      ]
    }
  ]
}
DUMP
)"

check "the limit of the request headers" "1" \
    "$(t120_max_request_headers_kb "${dump}" "eg-poc-hdr-mutations")"
check "the operations of the request, in order" \
    "set:x-seq add:x-seq remove:x-reset set:x-reset match:x-drop add:x-flat" \
    "$(t120_request_mutations "${dump}" "eg-poc-hdr-mutations")"
check "the operations of the response, in order" "set:x-late add:x-late" \
    "$(t120_response_mutations "${dump}" "eg-poc-hdr-mutations")"

echo "== a listener that is not the one of the case =="
check "the limit of another gateway" "none" \
    "$(t120_max_request_headers_kb "${dump}" "eg-poc-nothing")"
check "the operations of another gateway" "" \
    "$(t120_request_mutations "${dump}" "eg-poc-nothing")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "header mutation helpers: ALL TESTS PASSED"
else
    echo "header mutation helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
