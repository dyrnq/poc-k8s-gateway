#!/usr/bin/env bash
#
# tests/unit/test_health_check_log_helpers.sh
#
# Offline unit test for the helpers of the health check log case:
#
#   health_check_events          — the events of a cluster in a log
#   health_check_event_count     — the events of one kind
#   health_check_event_total     — the events of every kind
#   health_check_event_summary   — the kinds of the events, with their number
#   health_check_event_types     — the type of the checker of the events
#   health_check_malformed_events — the events that are not well formed
#   cluster_health_check         — the health check of the cluster of a route
#
# Read them wrong and the case measures the wrong object: the events of
# one cluster read as the events of another one, a broken line hiding
# the events that follow it, or a count that stops at the first line
# that is not JSON — and the case still passes.
#
#   bash tests/unit/test_health_check_log_helpers.sh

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

# The log of a proxy.
#
# It holds the events of the two clusters of the case, the events of a
# cluster of another gateway, the lines of Envoy that are not events,
# and a line that is not JSON at all — the log of a container is not a
# file of this case.
LOG="$(cat <<'LOG'
2026-12-19T08:30:00.100Z 12 http.cc:1] [warning][main] [C123] some message of Envoy
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:01.000Z","add_healthy_event":{"first_check":true}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:03.000Z","successful_health_check_event":{}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:05.000Z","successful_health_check_event":{}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:07.000Z","successful_health_check_event":{}}
2026-12-19T08:30:08.000Z this line is not JSON at all
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:09.000Z","health_check_failure_event":{"failure_type":"ACTIVE","first_check":false}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:11.000Z","health_check_failure_event":{"failure_type":"ACTIVE","first_check":false}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-transitions/rule/0","timestamp":"2026-12-19T08:30:01.000Z","add_healthy_event":{"first_check":true}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-transitions/rule/0","timestamp":"2026-12-19T08:30:09.000Z","health_check_failure_event":{"failure_type":"ACTIVE","first_check":false}}
{"health_checker_type":"HTTP","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.77","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-active-health-check/rule/0","timestamp":"2026-12-19T08:30:09.000Z","successful_health_check_event":{}}
LOG
)"

echo "== the events of a cluster =="
check "the events of the cluster of the gateway" "6" \
    "$(health_check_event_total "${LOG}" "eg-poc-hc-log-every")"
check "the events of the cluster with its own setting" "2" \
    "$(health_check_event_total "${LOG}" "eg-poc-hc-log-transitions")"
check "the events of another cluster" "1" \
    "$(health_check_event_total "${LOG}" "eg-poc-active-health-check")"
check "the events of a cluster that is not there" "0" \
    "$(health_check_event_total "${LOG}" "eg-poc-hc-log-nothing")"
check "a log without an event" "0" \
    "$(health_check_event_total "some message of Envoy" "eg-poc-hc-log-every")"
check "an empty log" "0" \
    "$(health_check_event_total "" "eg-poc-hc-log-every")"
# The line that is not JSON is in the middle of the log: the events
# after it are still read.
check "the events after a broken line" "2" \
    "$(health_check_events "${LOG}" "eg-poc-hc-log-every" |
        jq -r 'select(has("health_check_failure_event")) | .timestamp' | wc -l | tr -d ' ')"

echo "== the events of one kind =="
check "the successful probes of the cluster of the gateway" "3" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-every" "successful_health_check_event")"
check "the failed probes of the cluster of the gateway" "2" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-every" "health_check_failure_event")"
check "the host that was added" "1" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-every" "add_healthy_event")"
check "the successful probes of the cluster with its own setting" "0" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-transitions" "successful_health_check_event")"
check "the failed probes of the cluster with its own setting" "1" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-transitions" "health_check_failure_event")"
check "a kind that is not there" "0" \
    "$(health_check_event_count "${LOG}" "eg-poc-hc-log-every" "eject_unhealthy_event")"

echo "== the kinds of the events =="
check "the summary of the cluster of the gateway" \
    "add_healthy_event=1 successful_health_check_event=3 health_check_failure_event=2" \
    "$(health_check_event_summary "${LOG}" "eg-poc-hc-log-every")"
check "the summary of the cluster with its own setting" \
    "add_healthy_event=1 health_check_failure_event=1" \
    "$(health_check_event_summary "${LOG}" "eg-poc-hc-log-transitions")"
check "the summary of a cluster that is not there" "" \
    "$(health_check_event_summary "${LOG}" "eg-poc-hc-log-nothing")"

echo "== the type of the checker =="
check "the checker of the events" "GRPC" \
    "$(health_check_event_types "${LOG}" "eg-poc-hc-log-every")"
check "the checker of the events of the other cluster" "HTTP" \
    "$(health_check_event_types "${LOG}" "eg-poc-active-health-check")"
check "the checker of a cluster that is not there" "" \
    "$(health_check_event_types "${LOG}" "eg-poc-hc-log-nothing")"

echo "== the events that are not well formed =="
check "the well formed events" "0" \
    "$(health_check_malformed_events "${LOG}" "eg-poc-hc-log-every")"
# An event without a timestamp, and an event with two kinds of event —
# the kind is a oneof in the message of Envoy.
BROKEN="$(cat <<'BROKEN'
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","add_healthy_event":{"first_check":true}}
{"health_checker_type":"GRPC","host":{"socket_address":{"protocol":"TCP","address":"10.42.0.31","port_value":8080}},"cluster_name":"httproute/eg-poc/eg-poc-hc-log-every/rule/0","timestamp":"2026-12-19T08:30:09.000Z","add_healthy_event":{"first_check":true},"health_check_failure_event":{"failure_type":"ACTIVE"}}
BROKEN
)"
check "an event without a timestamp and an event with two kinds" "2" \
    "$(health_check_malformed_events "${BROKEN}" "eg-poc-hc-log-every")"

echo "== the health check of the cluster of a route =="
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ClustersConfigDump",
      "dynamic_active_clusters": [
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-hc-log-every/rule/0",
            "health_checks": [
              {
                "timeout": "1s",
                "interval": "2s",
                "unhealthy_threshold": 10,
                "healthy_threshold": 1,
                "grpc_health_check": {},
                "always_log_health_check_failures": true,
                "always_log_health_check_success": true
              }
            ]
          }
        },
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-hc-log-transitions/rule/0",
            "health_checks": [
              {
                "timeout": "1s",
                "interval": "2s",
                "unhealthy_threshold": 10,
                "healthy_threshold": 1,
                "grpc_health_check": {}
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
check "the health check of the cluster of the gateway" \
    '{"timeout":"1s","interval":"2s","unhealthy_threshold":10,"healthy_threshold":1,"grpc_health_check":{},"always_log_health_check_failures":true,"always_log_health_check_success":true}' \
    "$(cluster_health_check "${DUMP}" "eg-poc-hc-log-every")"
check "the health check of the cluster with its own setting" \
    '{"timeout":"1s","interval":"2s","unhealthy_threshold":10,"healthy_threshold":1,"grpc_health_check":{}}' \
    "$(cluster_health_check "${DUMP}" "eg-poc-hc-log-transitions")"
check "the health check of a route that is not there" "" \
    "$(cluster_health_check "${DUMP}" "eg-poc-hc-log-nothing")"
check "the health check of a dump that is not a dump" "" \
    "$(cluster_health_check 'not json at all' "eg-poc-hc-log-every")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "health check log helpers: ALL TESTS PASSED"
else
    echo "health check log helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
