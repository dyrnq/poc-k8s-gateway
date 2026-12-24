#!/usr/bin/env bash
#
# tests/unit/test_cors_helpers.sh
#
# Offline unit test for the helpers of the CORS case of the standard
# API (T135):
#
#   header_value       — the value of one header of a response
#   route_cors_policy  — the CORS settings of a route, as they are in
#                        the configuration of the gateway
#
# Two ways to read the headers wrong, and the case still passes:
#
#   * the name of a header is the beginning of the name of another one
#     (`access-control-allow-origin` and
#     `access-control-allow-origin-extra`) — read without the colon,
#     the value of the wrong header would answer;
#   * the headers of a response are printed on CRLF lines — the
#     carriage return at the end of the line belongs to the value
#     unless it is taken off, and every comparison would fail.
#
# The second helper is about the other half of the case: the CORS
# settings of a route hang on the route itself, so the route with both
# of the CORS configurations can be read out of the configuration of
# the gateway — and the settings of the loser are not there at all.
#
#   bash tests/unit/test_cors_helpers.sh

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

# The headers of a preflight of the gateway, as curl prints them: on
# CRLF lines.
PREFLIGHT_HEADERS=$'HTTP/2 200 \r\naccess-control-allow-origin: https://std.example.com\r\naccess-control-allow-methods: GET, POST\r\naccess-control-allow-headers: x-std-header\r\naccess-control-max-age: 111\r\naccess-control-expose-headers: x-std-exposed\r\n\r\n'
# The headers of an answer without a CORS header of that name — but
# with one whose name begins with it.
OTHER_HEADERS=$'HTTP/2 200 \r\naccess-control-allow-origin-extra: nope\r\naccess-control-max-age:111\r\n\r\n'
# The same header twice: the last one is the one that counts.
TWICE_HEADERS=$'HTTP/2 200 \r\naccess-control-max-age: 111\r\naccess-control-max-age: 222\r\n\r\n'

echo "== the value of one header =="
check "the origin" "https://std.example.com" \
    "$(header_value "${PREFLIGHT_HEADERS}" access-control-allow-origin)"
check "the name of the header does not have to be spelled the same way" \
    "https://std.example.com" \
    "$(header_value "${PREFLIGHT_HEADERS}" Access-Control-Allow-Origin)"
check "the methods" "GET, POST" \
    "$(header_value "${PREFLIGHT_HEADERS}" access-control-allow-methods)"
check "the max age" "111" \
    "$(header_value "${PREFLIGHT_HEADERS}" access-control-max-age)"
check "the value of a header that is not there" "" \
    "$(header_value "${PREFLIGHT_HEADERS}" access-control-allow-credentials)"
check "a header whose name begins with the name of another one" "" \
    "$(header_value "${OTHER_HEADERS}" access-control-allow-origin)"
check "a value without a space after the colon" "111" \
    "$(header_value "${OTHER_HEADERS}" access-control-max-age)"
check "the last of the two headers of the same name" "222" \
    "$(header_value "${TWICE_HEADERS}" access-control-max-age)"
check "no headers at all" "" \
    "$(header_value "" access-control-allow-origin)"

# A cut down config dump: the three routes of the case. The route with
# both of the CORS configurations carries the ones of the filter of the
# standard API — the settings of the SecurityPolicy are not in it.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "virtual_hosts": [
              {
                "name": "eg-poc",
                "routes": [
                  {
                    "name": "httproute/eg-poc/eg-poc-cors-standard/rule/0/match/0/*",
                    "typed_per_filter_config": {
                      "envoy.filters.http.cors": {
                        "@type": "type.googleapis.com/envoy.extensions.filters.http.cors.v3.CorsPolicy",
                        "allow_origin_string_match": [
                          { "exact": "https://std.example.com" }
                        ],
                        "allow_methods": "GET, POST",
                        "allow_headers": "x-std-header",
                        "expose_headers": "x-std-exposed",
                        "max_age": "111",
                        "allow_credentials": false,
                        "forward_not_matching_preflights": false
                      }
                    }
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-cors-both/rule/0/match/0/*",
                    "typed_per_filter_config": {
                      "envoy.filters.http.cors": {
                        "@type": "type.googleapis.com/envoy.extensions.filters.http.cors.v3.CorsPolicy",
                        "allow_origin_string_match": [
                          { "exact": "https://std.example.com" }
                        ],
                        "allow_methods": "GET",
                        "allow_headers": "x-std-header",
                        "expose_headers": "x-std-exposed",
                        "max_age": "111",
                        "allow_credentials": false,
                        "forward_not_matching_preflights": false
                      }
                    }
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-cors-policy/rule/0/match/0/*",
                    "typed_per_filter_config": {
                      "envoy.filters.http.cors": {
                        "@type": "type.googleapis.com/envoy.extensions.filters.http.cors.v3.CorsPolicy",
                        "allow_origin_string_match": [
                          { "exact": "https://policy.example.com" }
                        ],
                        "allow_methods": "PUT",
                        "allow_headers": "x-policy-header",
                        "expose_headers": "x-policy-exposed",
                        "max_age": "222",
                        "allow_credentials": false,
                        "forward_not_matching_preflights": false
                      }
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

echo "== the CORS settings of a route =="
# The settings of a route, one per line, in the order they are read:
# the origin, the methods, the request headers, the exposed headers and
# the max age.
cors_settings() {
    local cors="$1"
    echo "$(grep -oE '"exact": *"[^"]*"' <<<"${cors}" | cut -d'"' -f4) \
$(grep -oE '"allow_methods": *"[^"]*"' <<<"${cors}" | cut -d'"' -f4) \
$(grep -oE '"allow_headers": *"[^"]*"' <<<"${cors}" | cut -d'"' -f4) \
$(grep -oE '"expose_headers": *"[^"]*"' <<<"${cors}" | cut -d'"' -f4) \
$(grep -oE '"max_age": *"[^"]*"' <<<"${cors}" | cut -d'"' -f4)"
}

check "the route with the filter of the standard API" \
    "https://std.example.com GET, POST x-std-header x-std-exposed 111" \
    "$(cors_settings "$(route_cors_policy "${DUMP}" eg-poc-cors-standard)")"
check "the route with both of them carries the settings of the filter" \
    "https://std.example.com GET x-std-header x-std-exposed 111" \
    "$(cors_settings "$(route_cors_policy "${DUMP}" eg-poc-cors-both)")"
check "the route with both of them carries nothing of the policy" "" \
    "$(route_cors_policy "${DUMP}" eg-poc-cors-both |
       grep -oE 'policy\.example\.com|x-policy-header|x-policy-exposed|"222"|PUT' || true)"
check "the control carries the settings of the policy" \
    "https://policy.example.com PUT x-policy-header x-policy-exposed 222" \
    "$(cors_settings "$(route_cors_policy "${DUMP}" eg-poc-cors-policy)")"
check "a route that is not there" "{}" \
    "$(route_cors_policy "${DUMP}" eg-poc-cors-nothing)"
check "a dump without a route configuration" "{}" \
    "$(route_cors_policy '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ClustersConfigDump"}]}' eg-poc-cors-both)"
check "a dump that is not a dump" "{}" \
    "$(route_cors_policy 'not json atall' eg-poc-cors-both)"

echo
if [ "${fail}" -eq 0 ]; then
    echo "cors helpers: ALL TESTS PASSED"
else
    echo "cors helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
