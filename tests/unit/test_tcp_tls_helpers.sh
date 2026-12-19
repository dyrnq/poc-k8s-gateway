#!/usr/bin/env bash
#
# tests/unit/test_tcp_tls_helpers.sh
#
# Offline unit test for the helpers of the TLS termination case:
#
#   tls_listener_cert  — the certificate a listener holds
#   route_cluster_name — the Envoy cluster of a route
#   cluster_stat       — a counter of that cluster
#
# Read them wrong and the case measures the wrong object: the
# certificate of one listener read as the certificate of another one, or
# the cluster of one route read as the cluster of another one — and the
# case still passes.
#
#   bash tests/unit/test_tcp_tls_helpers.sh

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

# A cut down config dump: a listener that terminates TLS (it holds a
# certificate) and a passthrough listener (it holds none — the backend
# terminates the TLS itself).
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "name": "eg-poc/eg-poc-tls-term/tls-terminate",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls-term/tls-terminate",
                  "transport_socket": {
                    "name": "envoy.transport_sockets.tls",
                    "typed_config": {
                      "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
                      "common_tls_context": {
                        "tls_params": {
                          "tls_minimum_protocol_version": "TLSv1_2",
                          "tls_maximum_protocol_version": "TLSv1_3"
                        },
                        "tls_certificate_sds_secret_configs": [
                          {"name": "eg-poc/eg-poc-tls", "sds_config": {"ads": {}, "resource_api_version": "V3"}}
                        ]
                      }
                    }
                  }
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls-term/tls-passthrough",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls-term/tls-passthrough",
                  "filter_chain_match": {"server_names": ["pass.poc.local"]},
                  "filters": [
                    {"name": "envoy.filters.network.tcp_proxy", "typed_config": {}}
                  ]
                }
              ]
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-tls-term/http",
          "active_state": {
            "listener": {
              "filter_chains": [
                {
                  "name": "eg-poc/eg-poc-tls-term/http",
                  "filters": [
                    {"name": "envoy.filters.network.http_connection_manager", "typed_config": {}}
                  ]
                }
              ]
            }
          }
        }
      ]
    }
  ]
}
DUMP
)"

echo "== the certificate of a listener =="
check "the listener that terminates TLS" "eg-poc/eg-poc-tls" \
    "$(tls_listener_cert "${DUMP}" "tls-terminate")"
check "the passthrough listener" "" \
    "$(tls_listener_cert "${DUMP}" "tls-passthrough")"
check "a listener without TLS" "" \
    "$(tls_listener_cert "${DUMP}" "http")"
check "a listener that is not there" "" \
    "$(tls_listener_cert "${DUMP}" "nothing")"
check "a dump without a listener configuration" "" \
    "$(tls_listener_cert '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.RoutesConfigDump"}]}' "tls-terminate")"
check "a dump that is not a dump" "" \
    "$(tls_listener_cert 'not json at all' "tls-terminate")"

# The /clusters output: one line per cluster, the name first and the
# rest of the line separated by "::".
#
# The names are copied from a real proxy: a TCPRoute and a TLSRoute have
# no rules of their own, so their cluster ends in "rule/-1" — an
# HTTPRoute has rules and gets their number ("rule/0").
CLUSTERS="$(cat <<'CLUSTERS'
tcproute/eg-poc/eg-poc-tls-term/rule/-1::observability_name::tcproute/eg-poc/eg-poc-tls-term/rule/-1
tcproute/eg-poc/eg-poc-tls-term/rule/-1::added_via_api::true
tlsroute/eg-poc/eg-poc-tls-sni-a/rule/-1::observability_name::tlsroute/eg-poc/eg-poc-tls-sni-a/rule/-1
tlsroute/eg-poc/eg-poc-tls-sni-b/rule/-1::observability_name::tlsroute/eg-poc/eg-poc-tls-sni-b/rule/-1
tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1::observability_name::tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1
httproute/eg-poc/eg-poc-tls-term-http/rule/0::observability_name::httproute/eg-poc/eg-poc-tls-term-http/rule/0
CLUSTERS
)"

echo "== the cluster of a route =="
check "the cluster of the TCP route" "tcproute/eg-poc/eg-poc-tls-term/rule/-1" \
    "$(route_cluster_name "${CLUSTERS}" "eg-poc-tls-term")"
check "the cluster of the passthrough route" "tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1" \
    "$(route_cluster_name "${CLUSTERS}" "eg-poc-tls-term-pass")"
check "the cluster of the SNI route" "tlsroute/eg-poc/eg-poc-tls-sni-a/rule/-1" \
    "$(route_cluster_name "${CLUSTERS}" "eg-poc-tls-sni-a")"
check "the cluster of a route with rules" "httproute/eg-poc/eg-poc-tls-term-http/rule/0" \
    "$(route_cluster_name "${CLUSTERS}" "eg-poc-tls-term-http")"
check "a route without a cluster" "" \
    "$(route_cluster_name "${CLUSTERS}" "eg-poc-nothing")"
check "no clusters at all" "" \
    "$(route_cluster_name "" "eg-poc-tls-term")"

# The stats output: one line per counter, the name first and the value
# after a colon.
STATS="$(cat <<'STATS'
cluster.tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1.upstream_cx_active: 0
cluster.tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1.upstream_cx_total: 3
cluster.tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1.upstream_rq_total: 0
STATS
)"

echo "== a counter of a cluster =="
check "the connections to the backend" "3" \
    "$(cluster_stat "${STATS}" "tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1" "upstream_cx_total")"
check "a counter that is not there" "0" \
    "$(cluster_stat "${STATS}" "tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1" "upstream_cx_connect_fail")"
check "a cluster that is not there" "0" \
    "$(cluster_stat "${STATS}" "tlsroute/eg-poc/eg-poc-nothing/rule/-1" "upstream_cx_total")"
check "no stats at all" "0" \
    "$(cluster_stat "" "tlsroute/eg-poc/eg-poc-tls-term-pass/rule/-1" "upstream_cx_total")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "tls termination helpers: ALL TESTS PASSED"
else
    echo "tls termination helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
