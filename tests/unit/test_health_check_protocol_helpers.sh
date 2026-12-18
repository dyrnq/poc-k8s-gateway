#!/usr/bin/env bash
#
# tests/unit/test_health_check_protocol_helpers.sh
#
# Offline unit test for the helpers the health check protocol case
# relies on:
#
#   hc_proto_stat         — one counter of one cluster, out of the text
#                           of the admin endpoint's /stats
#   hc_proto_delta        — the difference of one counter between two
#                           samples
#   hc_proto_codec        — the protocol of the probe, out of the health
#                           check of a cluster
#   hc_proto_reuse        — the reuse of the connection of the probe
#   hc_proto_health_check — the health check of a cluster, out of the
#                           config dump
#
# The case compares five clusters, and the names of two of them begin
# with one another ("eg-poc-hc-proto-auto" is the beginning of
# "eg-poc-hc-proto-auto-ws"), so a matcher that stops at the prefix
# reads the counters of the wrong cluster. The dump is read the same
# way: the name of a cluster shows up in more than one place of it.
#
#   bash tests/unit/test_health_check_protocol_helpers.sh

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

AUTO="httproute/eg-poc/eg-poc-hc-proto-auto/rule/0"
AUTOWS="httproute/eg-poc/eg-poc-hc-proto-auto-ws/rule/0"
NOREUSE="httproute/eg-poc/eg-poc-hc-proto-noreuse/rule/0"

# The stats of a proxy with three of the clusters of the case: the
# cluster of the h2c backend (which is healthy), the cluster of the
# HTTP/1.1 backend (whose host is out of the pool) and the cluster
# without the reuse of the connection.
STATS="cluster.${AUTO}.health_check.attempt: 12
cluster.${AUTO}.health_check.failure: 0
cluster.${AUTO}.health_check.network_failure: 0
cluster.${AUTO}.health_check.success: 12
cluster.${AUTO}.http2.nghttp2_upstream_connections: 2
cluster.${AUTO}.membership_excluded: 0
cluster.${AUTO}.membership_healthy: 1
cluster.${AUTO}.membership_total: 1
cluster.${AUTO}.upstream_cx_total: 1
cluster.${AUTO}.upstream_rq_total: 5
cluster.${AUTOWS}.health_check.attempt: 30
cluster.${AUTOWS}.health_check.failure: 30
cluster.${AUTOWS}.health_check.network_failure: 0
cluster.${AUTOWS}.health_check.success: 0
cluster.${AUTOWS}.membership_excluded: 0
cluster.${AUTOWS}.membership_healthy: 0
cluster.${AUTOWS}.membership_total: 1
cluster.${AUTOWS}.upstream_cx_total: 1
cluster.${AUTOWS}.upstream_rq_total: 3
cluster.${NOREUSE}.health_check.attempt: 8
cluster.${NOREUSE}.health_check.failure: 0
cluster.${NOREUSE}.health_check.network_failure: 0
cluster.${NOREUSE}.health_check.success: 8
cluster.${NOREUSE}.http2.nghttp2_upstream_connections: 9
cluster.${NOREUSE}.membership_excluded: 0
cluster.${NOREUSE}.membership_healthy: 1
cluster.${NOREUSE}.membership_total: 1
cluster.${NOREUSE}.upstream_cx_total: 1
cluster.${NOREUSE}.upstream_rq_total: 2"

echo "== one counter of one cluster =="
check "the probes of the h2c cluster" "12" "$(hc_proto_stat "${STATS}" "${AUTO}" "health_check.attempt")"
check "the probes that succeeded" "12" "$(hc_proto_stat "${STATS}" "${AUTO}" "health_check.success")"
check "the hosts in the pool" "1" "$(hc_proto_stat "${STATS}" "${AUTO}" "membership_healthy")"
check "the connections of the probes" "2" "$(hc_proto_stat "${STATS}" "${AUTO}" "http2.nghttp2_upstream_connections")"
check "the connections of the pool" "1" "$(hc_proto_stat "${STATS}" "${AUTO}" "upstream_cx_total")"

echo "== the name of a cluster is the beginning of the name of another one =="
# The name of the cluster of the HTTP/1.1 backend starts with the name
# of the cluster of the h2c backend: a matcher that stops at the prefix
# reads the wrong numbers.
check "the probes of the HTTP/1.1 cluster" "30" "$(hc_proto_stat "${STATS}" "${AUTOWS}" "health_check.attempt")"
check "the probes that failed" "30" "$(hc_proto_stat "${STATS}" "${AUTOWS}" "health_check.failure")"
check "the hosts in the pool" "0" "$(hc_proto_stat "${STATS}" "${AUTOWS}" "membership_healthy")"
check "the requests the cluster answered" "3" "$(hc_proto_stat "${STATS}" "${AUTOWS}" "upstream_rq_total")"

echo "== a counter the proxy does not have =="
check "a counter that is not there" "0" "$(hc_proto_stat "${STATS}" "${AUTO}" "health_check.degraded")"
check "a cluster that is not there" "0" "$(hc_proto_stat "${STATS}" "httproute/eg-poc/eg-poc-canary/rule/0" "health_check.attempt")"
check "no stats at all" "0" "$(hc_proto_stat "" "${AUTO}" "health_check.attempt")"

echo "== the difference between two samples =="
check "the difference of a sample with itself" "0" "$(hc_proto_delta "${STATS}" "${STATS}" "${AUTO}" "health_check.attempt")"
AFTER="${STATS/cluster.${AUTO}.health_check.attempt: 12/cluster.${AUTO}.health_check.attempt: 15}"
check "the probes that came in between" "3" "$(hc_proto_delta "${STATS}" "${AFTER}" "${AUTO}" "health_check.attempt")"
check "the successes that came in between" "0" "$(hc_proto_delta "${STATS}" "${AFTER}" "${AUTO}" "health_check.success")"
check "the connections that came in between" "0" "$(hc_proto_delta "${STATS}" "${AFTER}" "${AUTO}" "http2.nghttp2_upstream_connections")"

echo "== the protocol of the probe =="
# The dump leaves the field out when the probe goes out as HTTP/1.1.
check "a probe that is sent with HTTP/2" "HTTP2" \
    "$(hc_proto_codec '{"http_health_check":{"path":"/probe","codec_client_type":"HTTP2"}}')"
check "a probe that is sent with HTTP/1.1" "HTTP1" \
    "$(hc_proto_codec '{"http_health_check":{"path":"/probe"}}')"

echo "== the reuse of the connection of the probe =="
check "a health check that says nothing about it" "unset" \
    "$(hc_proto_reuse '{"http_health_check":{"path":"/probe"}}')"
check "a health check that switches it off" "false" \
    "$(hc_proto_reuse '{"reuse_connection":false,"http_health_check":{"path":"/probe"}}')"
check "a health check that switches it on" "true" \
    "$(hc_proto_reuse '{"reuse_connection":true,"http_health_check":{"path":"/probe"}}')"

echo "== the health check out of the config dump =="
# The name of the cluster shows up twice in the dump, and only one of
# the two places carries health checks.
DUMP='{"configs":[{"clusters":[
  {"name":"httproute/eg-poc/eg-poc-hc-proto-auto/rule/0","type":"EDS"},
  {"name":"httproute/eg-poc/eg-poc-hc-proto-auto/rule/0","health_checks":[
     {"timeout":"1s","interval":"5s","unhealthy_threshold":3,"healthy_threshold":1,
      "reuse_connection":false,
      "http_health_check":{"host":"*","path":"/probe",
        "expected_statuses":[{"start":"200","end":"201"}],
        "codec_client_type":"HTTP2"}}]}]}]}'
HC="$(hc_proto_health_check "${DUMP}" "${AUTO}")"
check "the path of the probe" "/probe" "$(printf '%s' "${HC}" | jq -r '.http_health_check.path')"
check "the protocol of the probe" "HTTP2" "$(hc_proto_codec "${HC}")"
check "the reuse of the connection" "false" "$(hc_proto_reuse "${HC}")"
check "a cluster that is not in the dump" "" "$(hc_proto_health_check "${DUMP}" "${AUTOWS}")"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh health check protocol helpers: ALL TESTS PASSED"
else
    echo "poc.sh health check protocol helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
