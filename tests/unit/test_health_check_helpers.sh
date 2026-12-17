#!/usr/bin/env bash
#
# tests/unit/test_health_check_helpers.sh
#
# Offline unit test for the helper the active health check case relies
# on:
#
#   hc_counters — the counters of the two health checked clusters, out
#                 of the text of the admin endpoint's /stats
#
# The case watches the counters of a cluster while the backend of the
# route breaks and comes back. The numbers it reads have to be the
# numbers of the right cluster: the names of the two clusters of the
# case are nearly the same ("eg-poc-active-health-check" is a prefix
# of "eg-poc-active-health-check-tcp"), and a matcher that stops at
# the prefix reads the counters of the TCP cluster as the ones of the
# HTTP cluster.
#
#   bash tests/unit/test_health_check_helpers.sh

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

# The stats of a proxy that has one host in the HTTP cluster (which is
# out of the pool: five probes failed, one of them without an answer)
# and one host in the TCP cluster (which is healthy).
STATS='cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.attempt: 12
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.degraded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.failure: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.healthy: 1
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.network_failure: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.passive_failure: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.health_check.success: 12
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.membership_change: 1
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.membership_degraded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.membership_excluded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.membership_healthy: 1
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.membership_total: 1
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.upstream_rq_total: 3
cluster.httproute/eg-poc/eg-poc-active-health-check-tcp/rule/0.version_text: "579"
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.attempt: 14
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.degraded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.failure: 5
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.healthy: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.network_failure: 1
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.passive_failure: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.health_check.success: 9
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.membership_change: 1
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.membership_degraded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.membership_excluded: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.membership_healthy: 0
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.membership_total: 1
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.upstream_rq_total: 7
cluster.httproute/eg-poc/eg-poc-active-health-check/rule/0.version_text: "579"'

echo "== the counters of the HTTP cluster =="
hc_counters "${STATS}"
check "the probes" "14" "${HC_HTTP_ATTEMPT}"
check "the probes that succeeded" "9" "${HC_HTTP_SUCCESS}"
check "the probes that failed" "5" "${HC_HTTP_FAILURE}"
check "the probes that failed without an answer" "1" "${HC_HTTP_NETWORK_FAILURE}"
check "the hosts in the pool" "0" "${HC_HTTP_HEALTHY}"
check "the hosts of the cluster" "1" "${HC_HTTP_TOTAL}"
check "the hosts the outlier detection excluded" "0" "${HC_HTTP_EXCLUDED}"
check "the requests the cluster answered" "7" "${HC_HTTP_UPSTREAM_RQ}"

echo "== the counters of the TCP cluster =="
# The name of the TCP cluster starts with the name of the HTTP one:
# a matcher that stops at the prefix reads the wrong numbers.
check "the probes" "12" "${HC_TCP_ATTEMPT}"
check "the probes that succeeded" "12" "${HC_TCP_SUCCESS}"
check "the probes that failed" "0" "${HC_TCP_FAILURE}"
check "the hosts in the pool" "1" "${HC_TCP_HEALTHY}"
check "the requests the cluster answered" "3" "${HC_TCP_UPSTREAM_RQ}"

echo "== no counters at all =="
hc_counters ""
check "the probes" "0" "${HC_HTTP_ATTEMPT}"
check "the probes that failed" "0" "${HC_HTTP_FAILURE}"
check "the hosts in the pool" "0" "${HC_HTTP_HEALTHY}"
check "the probes of the TCP cluster" "0" "${HC_TCP_ATTEMPT}"
check "the hosts in the pool of the TCP cluster" "0" "${HC_TCP_HEALTHY}"

echo "== a proxy that does not have the clusters yet =="
hc_counters 'cluster.httproute/eg-poc/eg-poc-canary/rule/0.health_check.attempt: 3'
check "the probes" "0" "${HC_HTTP_ATTEMPT}"
check "the probes of the TCP cluster" "0" "${HC_TCP_ATTEMPT}"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh health check helpers: ALL TESTS PASSED"
else
    echo "poc.sh health check helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
