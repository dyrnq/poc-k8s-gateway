#!/usr/bin/env bash
#
# tests/unit/test_http3_helpers.sh
#
# Offline unit test for the helpers of the two HTTP/3 cases:
#
#   alt_svc_ports         — the ports the `alt-svc` headers name
#   alt_svc_has_port      — does the list name one port
#   cluster_alt_svc_cache — the alt-svc cache of a cluster
#   cluster_http3_configured — the HTTP/3 settings of a cluster
#
# Two ways to read the header wrong, and the case still passes:
#
#   * the `3` of the protocol name `h3` is not a port — read as one, the
#     list of ports of a response that has no advertisement at all
#     would not be empty, and the check "no advertisement" would break;
#   * the advertisement of the backend and the one of the Gateway look
#     the same — a list that keeps both would say that the port of the
#     backend reached the client, but only because the parser found
#     the wrong one of the two.
#
# The other helper is about the other half of HTTP/3: a cluster that
# carries an `auto_config` but no HTTP/3 in it is a cluster whose
# HTTP/3 was left off — the shape of the route whose backend skips the
# verification of its certificate.
#
#   bash tests/unit/test_http3_helpers.sh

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

# The headers of a response of the Gateway with HTTP/3: the
# advertisement of the Gateway, on a CRLF line (that is how curl
# prints them).
GATEWAY_HEADERS=$'HTTP/2 200 \r\nx-app-name: http-echo\r\nalt-svc: h3=":8453"; ma=86400\r\n\r\n'
# The headers of the same answer when the backend advertises HTTP/3 as
# well — the advertisement of the backend is stripped, so only the one
# of the Gateway is left.
BACKEND_HEADERS=$'HTTP/2 200 \r\nalt-svc: h3=":8453"; ma=86400\r\n\r\n'
# The headers of a listener without HTTP/3: no advertisement at all.
PLAIN_HEADERS=$'HTTP/2 200 \r\nx-app-name: http-echo\r\n\r\n'
# A response of a proxy that forwards the advertisement of the backend
# unchanged — the case must not be able to tell it from the good one
# by the shape of the header alone.
LEAKED_HEADERS=$'HTTP/2 200 \r\nalt-svc: h3=":8443"; ma=86400\r\n\r\n'

echo "== the ports the advertisement names =="
check "the port of the listener" "8453" "$(alt_svc_ports "${GATEWAY_HEADERS}")"
check "no advertisement at all" "" "$(alt_svc_ports "${PLAIN_HEADERS}")"
check "the port of the backend" "8443" "$(alt_svc_ports "${LEAKED_HEADERS}")"
check "a header without a port" "" "$(alt_svc_ports 'alt-svc: clear')"
check "the header of another kind" "" "$(alt_svc_ports 'x-alt-svc: h3=":8453"')"
check "the advertisement of the backend and the one of the Gateway" "8453
8443" "$(alt_svc_ports "${BACKEND_HEADERS}"$'\n''alt-svc: h3=":8443"; ma=86400')"

echo "== does the list name a port =="
check "the port is in the list" "yes" \
    "$(alt_svc_has_port "8453" "8453" && echo yes || echo no)"
check "the port is not in the list" "no" \
    "$(alt_svc_has_port "8453" "8443" && echo yes || echo no)"
check "an empty list names nothing" "no" \
    "$(alt_svc_has_port "" "8443" && echo yes || echo no)"

# A cut down config dump: the cluster of the route to the backend that
# advertises HTTP/3 — it has an `auto_config` with an alt-svc cache —
# and the cluster of the route to a backend that says nothing.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ClustersConfigDump",
      "dynamic_active_clusters": [
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-http3-alt/rule/0",
            "typed_extension_protocol_options": {
              "envoy.extensions.upstreams.http.v3.HttpProtocolOptions": {
                "@type": "type.googleapis.com/envoy.extensions.upstreams.http.v3.HttpProtocolOptions",
                "auto_config": {
                  "http_protocol_options": {},
                  "http2_protocol_options": {
                    "initial_stream_window_size": 65536,
                    "initial_connection_window_size": 1048576
                  },
                  "http3_protocol_options": {},
                  "alternate_protocols_cache_options": {
                    "name": "Service-eg-poc-echo-http3-alt-0beaa43f"
                  }
                }
              }
            }
          }
        },
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-http3/rule/0"
          }
        },
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-http3-off-skip/rule/0",
            "typed_extension_protocol_options": {
              "envoy.extensions.upstreams.http.v3.HttpProtocolOptions": {
                "@type": "type.googleapis.com/envoy.extensions.upstreams.http.v3.HttpProtocolOptions",
                "auto_config": {
                  "http_protocol_options": {},
                  "http2_protocol_options": {
                    "initial_stream_window_size": 65536,
                    "initial_connection_window_size": 1048576
                  }
                }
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

echo "== the alt-svc cache of a cluster =="
check "the cache of the cluster that speaks HTTP/3" "Service-eg-poc-echo-http3-alt-0beaa43f" \
    "$(cluster_alt_svc_cache "${DUMP}" "httproute/eg-poc/eg-poc-http3-alt/rule/0")"
check "a cluster without HTTP/3 has no cache" "" \
    "$(cluster_alt_svc_cache "${DUMP}" "httproute/eg-poc/eg-poc-http3/rule/0")"
check "a cluster that is not there has no cache" "" \
    "$(cluster_alt_svc_cache "${DUMP}" "httproute/eg-poc/nothing/rule/0")"
check "a dump without a cluster configuration" "" \
    "$(cluster_alt_svc_cache '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.RoutesConfigDump"}]}' "httproute/eg-poc/eg-poc-http3-alt/rule/0")"
check "a dump that is not a dump" "" \
    "$(cluster_alt_svc_cache 'not json at all' "httproute/eg-poc/eg-poc-http3-alt/rule/0")"

echo "== the HTTP/3 settings of a cluster =="
check "the cluster that speaks HTTP/3" "1" \
    "$(cluster_http3_configured "${DUMP}" "httproute/eg-poc/eg-poc-http3-alt/rule/0")"
check "a cluster without HTTP/3" "0" \
    "$(cluster_http3_configured "${DUMP}" "httproute/eg-poc/eg-poc-http3/rule/0")"
check "a cluster with an auto_config but without HTTP/3" "0" \
    "$(cluster_http3_configured "${DUMP}" "httproute/eg-poc/eg-poc-http3-off-skip/rule/0")"
check "a cluster that is not there" "0" \
    "$(cluster_http3_configured "${DUMP}" "httproute/eg-poc/nothing/rule/0")"
check "a dump without a cluster configuration" "0" \
    "$(cluster_http3_configured '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.RoutesConfigDump"}]}' "httproute/eg-poc/eg-poc-http3-alt/rule/0")"
check "a dump that is not a dump" "" \
    "$(cluster_http3_configured 'not json at all' "httproute/eg-poc/eg-poc-http3-alt/rule/0")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "http3 helpers: ALL TESTS PASSED"
else
    echo "http3 helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
