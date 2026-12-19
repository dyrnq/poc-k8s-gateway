#!/usr/bin/env bash
#
# tests/unit/test_overload_manager_helpers.sh
#
# Offline unit test for the helpers of the overload manager case:
#
#   overload_manager_of         — the overload manager of a config dump
#   overload_monitor_value      — a field of a resource monitor
#   overload_monitor_names      — the names of the resource monitors
#   overload_action_threshold   — the threshold of an overload action
#   overload_action_names       — the names of the overload actions
#   overload_listener_bypass    — whether a listener bypasses the manager
#
# Read them wrong and the case measures the wrong object: the monitor of
# the heap of one proxy read as the monitor of the other one, the
# threshold of an action read as the threshold of another one, or the
# listener of the data plane read as the listener of the readiness probe
# — and the case still passes.
#
#   bash tests/unit/test_overload_manager_helpers.sh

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

# The config dump of the proxy with a memory limit.
#
# The shape is the one of the config dump of Envoy: the bootstrap is the
# first element, and the numbers of the protobuf are strings in the
# JSON.
DUMP_LIMIT="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.BootstrapConfigDump",
      "bootstrap": {
        "overload_manager": {
          "refresh_interval": "0.250s",
          "resource_monitors": [
            {
              "name": "envoy.resource_monitors.global_downstream_max_connections",
              "typed_config": {
                "@type": "type.googleapis.com/envoy.extensions.resource_monitors.downstream_connections.v3.DownstreamConnectionsConfig",
                "max_active_downstream_connections": "50000"
              }
            },
            {
              "name": "envoy.resource_monitors.fixed_heap",
              "typed_config": {
                "@type": "type.googleapis.com/envoy.extensions.resource_monitors.fixed_heap.v3.FixedHeapConfig",
                "max_heap_size_bytes": "214748364"
              }
            }
          ],
          "actions": [
            {
              "name": "envoy.overload_actions.shrink_heap",
              "triggers": [
                {
                  "name": "envoy.resource_monitors.fixed_heap",
                  "threshold": {"value": 0.95}
                }
              ]
            },
            {
              "name": "envoy.overload_actions.stop_accepting_requests",
              "triggers": [
                {
                  "name": "envoy.resource_monitors.fixed_heap",
                  "threshold": {"value": 0.98}
                }
              ]
            }
          ]
        },
        "static_resources": {
          "listeners": [
            {
              "name": "envoy-gateway-proxy-stats-0.0.0.0-19001",
              "bypass_overload_manager": true
            }
          ]
        }
      }
    },
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "name": "envoy-gateway-proxy-ready-0.0.0.0-19003",
          "active_state": {
            "listener": {
              "name": "envoy-gateway-proxy-ready-0.0.0.0-19003",
              "bypass_overload_manager": true
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-overload/http",
          "active_state": {
            "listener": {
              "name": "eg-poc/eg-poc-overload/http"
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-overload-nolimit/http",
          "active_state": {
            "listener": {
              "name": "eg-poc/eg-poc-overload-nolimit/http"
            }
          }
        }
      ]
    }
  ]
}
DUMP
)"

# The config dump of the proxy without a memory limit: the monitor of
# the heap and the actions of the heap are not there at all.
DUMP_NOLIMIT="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.BootstrapConfigDump",
      "bootstrap": {
        "overload_manager": {
          "refresh_interval": "0.250s",
          "resource_monitors": [
            {
              "name": "envoy.resource_monitors.global_downstream_max_connections",
              "typed_config": {
                "@type": "type.googleapis.com/envoy.extensions.resource_monitors.downstream_connections.v3.DownstreamConnectionsConfig",
                "max_active_downstream_connections": "50000"
              }
            }
          ]
        },
        "static_resources": {
          "listeners": [
            {
              "name": "envoy-gateway-proxy-stats-0.0.0.0-19001",
              "bypass_overload_manager": true
            }
          ]
        }
      }
    },
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ListenersConfigDump",
      "dynamic_listeners": [
        {
          "name": "envoy-gateway-proxy-ready-0.0.0.0-19003",
          "active_state": {
            "listener": {
              "name": "envoy-gateway-proxy-ready-0.0.0.0-19003",
              "bypass_overload_manager": true
            }
          }
        },
        {
          "name": "eg-poc/eg-poc-overload-nolimit/http",
          "active_state": {
            "listener": {
              "name": "eg-poc/eg-poc-overload-nolimit/http"
            }
          }
        }
      ]
    }
  ]
}
DUMP
)"

LIMITED="$(overload_manager_of "${DUMP_LIMIT}")"
NOLIMIT="$(overload_manager_of "${DUMP_NOLIMIT}")"

echo "== the overload manager of a config dump =="
check "the manager of the proxy with a memory limit" "2" \
    "$(printf '%s' "${LIMITED}" | jq -r '(.resource_monitors // []) | length')"
check "the manager of the proxy without a memory limit" "1" \
    "$(printf '%s' "${NOLIMIT}" | jq -r '(.resource_monitors // []) | length')"
check "a dump without a bootstrap" "" \
    "$(overload_manager_of '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ListenersConfigDump"}]}')"
check "a dump that is not a dump" "" \
    "$(overload_manager_of 'not json at all')"

echo "== the monitors of the manager =="
check "the limit of the connections" "50000" \
    "$(overload_monitor_value "${LIMITED}" \
        "envoy.resource_monitors.global_downstream_max_connections" \
        "max_active_downstream_connections")"
check "the limit of the connections of the other proxy" "50000" \
    "$(overload_monitor_value "${NOLIMIT}" \
        "envoy.resource_monitors.global_downstream_max_connections" \
        "max_active_downstream_connections")"
check "the maximum heap" "214748364" \
    "$(overload_monitor_value "${LIMITED}" \
        "envoy.resource_monitors.fixed_heap" "max_heap_size_bytes")"
check "the maximum heap of the proxy without a memory limit" "" \
    "$(overload_monitor_value "${NOLIMIT}" \
        "envoy.resource_monitors.fixed_heap" "max_heap_size_bytes")"
check "a monitor that is not there" "" \
    "$(overload_monitor_value "${LIMITED}" "envoy.resource_monitors.nothing" "max_heap_size_bytes")"
check "a field that is not there" "" \
    "$(overload_monitor_value "${LIMITED}" \
        "envoy.resource_monitors.fixed_heap" "nothing")"
check "the names of the monitors of the proxy with a memory limit" \
    "envoy.resource_monitors.global_downstream_max_connections
envoy.resource_monitors.fixed_heap" \
    "$(overload_monitor_names "${LIMITED}")"
check "the names of the monitors of the proxy without a memory limit" \
    "envoy.resource_monitors.global_downstream_max_connections" \
    "$(overload_monitor_names "${NOLIMIT}")"

echo "== the actions of the manager =="
check "the threshold of shrink_heap" "0.95" \
    "$(overload_action_threshold "${LIMITED}" "envoy.overload_actions.shrink_heap")"
check "the threshold of stop_accepting_requests" "0.98" \
    "$(overload_action_threshold "${LIMITED}" "envoy.overload_actions.stop_accepting_requests")"
check "the threshold of an action that is not there" "" \
    "$(overload_action_threshold "${LIMITED}" "envoy.overload_actions.nothing")"
check "the threshold of an action of the proxy without a memory limit" "" \
    "$(overload_action_threshold "${NOLIMIT}" "envoy.overload_actions.shrink_heap")"
check "the names of the actions of the proxy with a memory limit" \
    "envoy.overload_actions.shrink_heap
envoy.overload_actions.stop_accepting_requests" \
    "$(overload_action_names "${LIMITED}")"
check "the names of the actions of the proxy without a memory limit" "" \
    "$(overload_action_names "${NOLIMIT}")"

echo "== the listeners that bypass the manager =="
check "the listener of the readiness probe" "true" \
    "$(overload_listener_bypass "${DUMP_LIMIT}" "envoy-gateway-proxy-ready")"
check "the listener of the metrics" "true" \
    "$(overload_listener_bypass "${DUMP_LIMIT}" "envoy-gateway-proxy-stats")"
check "the listener of the data plane" "false" \
    "$(overload_listener_bypass "${DUMP_LIMIT}" "eg-poc/eg-poc-overload/")"
check "the listener of the data plane of the other proxy" "false" \
    "$(overload_listener_bypass "${DUMP_LIMIT}" "eg-poc/eg-poc-overload-nolimit/")"
check "a listener that is not there" "" \
    "$(overload_listener_bypass "${DUMP_LIMIT}" "envoy-gateway-proxy-nothing")"
check "a dump that is not a dump" "" \
    "$(overload_listener_bypass 'not json at all' "envoy-gateway-proxy-ready")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "overload manager helpers: ALL TESTS PASSED"
else
    echo "overload manager helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
