#!/usr/bin/env bash
#
# tests/unit/test_cluster_endpoints.sh
#
# Offline unit test for the Envoy cluster endpoint counting in
# tests/e2e/gateway/poc.sh.
#
# The admin endpoint's text form is one line per endpoint, but a cluster
# also produces lines that are not endpoints (observability_name, weight,
# circuit breaker settings ...). Only "<cluster>::<ip>:<port>" lines count
# as endpoints, and each endpoint appears in several lines.
#
#   bash tests/unit/test_cluster_endpoints.sh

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

# A trimmed-down but structurally faithful excerpt of Envoy's
# `GET /clusters` text output.
SAMPLE='httproute/eg-poc/eg-poc/rule/0::observability_name::httproute/eg-poc/eg-poc/rule/0
httproute/eg-poc/eg-poc/rule/0::10.42.0.9:8080::health_flags::healthy::weight::1
httproute/eg-poc/eg-poc/rule/0::10.42.0.10:8080::health_flags::healthy::weight::1
httproute/eg-poc/eg-poc/rule/0::10.42.0.9:8080::weight::1
tcproute/eg-poc/eg-poc-tcp/rule/-1::observability_name::tcproute/eg-poc/eg-poc-tcp/rule/-1
tcproute/eg-poc/eg-poc-tcp/rule/-1::10.42.0.13:8080::health_flags::healthy::weight::1
tcproute/eg-poc/eg-poc-tcp/rule/-1::10.42.0.14:8080::health_flags::healthy::weight::1
tcproute/eg-poc/eg-poc-tcp/rule/-1::10.42.0.14:8080::weight::1
tcproute/eg-poc/eg-poc-tcp/rule/-1::10.42.0.13:8080::health_flags::healthy::weight::1'

echo "== the TCP cluster has two distinct endpoints =="
check "tcp endpoints" "2" \
    "$(envoy_cluster_endpoint_count "$SAMPLE" "tcproute/eg-poc/eg-poc-tcp")"

echo "== the HTTP cluster is counted separately =="
check "http endpoints" "2" \
    "$(envoy_cluster_endpoint_count "$SAMPLE" "httproute/eg-poc/eg-poc")"

echo "== an unknown cluster has none =="
check "unknown cluster" "0" \
    "$(envoy_cluster_endpoint_count "$SAMPLE" "tcproute/eg-poc/does-not-exist")"

echo "== an empty answer has none =="
check "empty output" "0" "$(envoy_cluster_endpoint_count "" "tcproute/eg-poc/eg-poc-tcp")"

echo
if [ "$fail" -eq 0 ]; then
    echo "cluster endpoint counting: ALL TESTS PASSED"
else
    echo "cluster endpoint counting: ${fail} TEST(S) FAILED"
    exit 1
fi
