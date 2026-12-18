#!/usr/bin/env bash
#
# tests/unit/test_grpc_health_check_helpers.sh
#
# Offline unit test for the helper the GRPC health check case relies
# on:
#
#   grpc_hc_counters — the counters of the GRPC health checked cluster,
#                      out of the text of the admin endpoint's /stats
#
# The case watches the counters of a cluster while the backend of the
# route breaks and comes back. The numbers it reads have to be the
# numbers of the right cluster: the name of the GRPC cluster of the
# case and the name of the HTTP cluster of the T113 case share a
# prefix ("eg-poc-active-health-check"), and a matcher that stops at
# the prefix reads the counters of the wrong cluster.
#
#   bash tests/unit/test_grpc_health_check_helpers.sh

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

GRPC_CLUSTER="httproute/eg-poc/eg-poc-active-health-check-grpc/rule/0"
HTTP_CLUSTER="httproute/eg-poc/eg-poc-active-health-check/rule/0"

# The stats of a proxy whose GRPC cluster has one host that is out of
# the pool (five probes failed, none of them without an answer) and
# whose HTTP cluster — the one of the T113 case — has one host that is
# healthy.
STATS="cluster.${GRPC_CLUSTER}.health_check.attempt: 21
cluster.${GRPC_CLUSTER}.health_check.degraded: 0
cluster.${GRPC_CLUSTER}.health_check.failure: 5
cluster.${GRPC_CLUSTER}.health_check.healthy: 0
cluster.${GRPC_CLUSTER}.health_check.network_failure: 0
cluster.${GRPC_CLUSTER}.health_check.passive_failure: 0
cluster.${GRPC_CLUSTER}.health_check.success: 16
cluster.${GRPC_CLUSTER}.membership_change: 1
cluster.${GRPC_CLUSTER}.membership_degraded: 0
cluster.${GRPC_CLUSTER}.membership_excluded: 0
cluster.${GRPC_CLUSTER}.membership_healthy: 0
cluster.${GRPC_CLUSTER}.membership_total: 1
cluster.${GRPC_CLUSTER}.upstream_cx_total: 1
cluster.${GRPC_CLUSTER}.upstream_rq_total: 4
cluster.${GRPC_CLUSTER}.version_text: \"730\"
cluster.${HTTP_CLUSTER}.health_check.attempt: 12
cluster.${HTTP_CLUSTER}.health_check.failure: 0
cluster.${HTTP_CLUSTER}.health_check.network_failure: 0
cluster.${HTTP_CLUSTER}.health_check.success: 12
cluster.${HTTP_CLUSTER}.membership_healthy: 1
cluster.${HTTP_CLUSTER}.membership_total: 1
cluster.${HTTP_CLUSTER}.upstream_cx_total: 3
cluster.${HTTP_CLUSTER}.upstream_rq_total: 7"

echo "== the counters of the GRPC cluster =="
grpc_hc_counters "${STATS}" "${GRPC_CLUSTER}"
check "the probes" "21" "${GRPC_HC_ATTEMPT}"
check "the probes that succeeded" "16" "${GRPC_HC_SUCCESS}"
check "the probes that failed" "5" "${GRPC_HC_FAILURE}"
check "the probes that failed without an answer" "0" "${GRPC_HC_NETWORK_FAILURE}"
check "the hosts in the pool" "0" "${GRPC_HC_HEALTHY}"
check "the hosts of the cluster" "1" "${GRPC_HC_TOTAL}"
check "the hosts the outlier detection excluded" "0" "${GRPC_HC_EXCLUDED}"
check "the requests the cluster answered" "4" "${GRPC_HC_UPSTREAM_RQ}"

echo "== the counters of the HTTP cluster of the T113 case =="
# The name of the GRPC cluster starts with the name of the HTTP one:
# a matcher that stops at the prefix reads the wrong numbers.
grpc_hc_counters "${STATS}" "${HTTP_CLUSTER}"
check "the probes" "12" "${GRPC_HC_ATTEMPT}"
check "the probes that failed" "0" "${GRPC_HC_FAILURE}"
check "the hosts in the pool" "1" "${GRPC_HC_HEALTHY}"
check "the requests the cluster answered" "7" "${GRPC_HC_UPSTREAM_RQ}"

echo "== no counters at all =="
grpc_hc_counters "" "${GRPC_CLUSTER}"
check "the probes" "0" "${GRPC_HC_ATTEMPT}"
check "the probes that failed" "0" "${GRPC_HC_FAILURE}"
check "the hosts in the pool" "0" "${GRPC_HC_HEALTHY}"

echo "== a proxy that does not have the cluster yet =="
grpc_hc_counters 'cluster.httproute/eg-poc/eg-poc-canary/rule/0.health_check.attempt: 3' \
    "${GRPC_CLUSTER}"
check "the probes" "0" "${GRPC_HC_ATTEMPT}"
check "the hosts in the pool" "0" "${GRPC_HC_HEALTHY}"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh GRPC health check helpers: ALL TESTS PASSED"
else
    echo "poc.sh GRPC health check helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
