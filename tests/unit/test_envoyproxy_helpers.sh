#!/usr/bin/env bash
#
# tests/unit/test_envoyproxy_helpers.sh
#
# Offline unit test for the helpers of the EnvoyProxy cases (T96–T98):
#
#   * the shutdown settings of the EnvoyProxy have to reach the proxy
#     — a search that is too loose passes when the default is in use
#   * the lookup of the proxy fleet of a merged class — the fleet
#     carries the class and not a single Gateway, and its name has to
#     be read apart from its namespace
#   * the state of a listener — a listener that collides with another
#     one is not reported as "Accepted=False", and "not accepted yet"
#     is not the same as "not accepted"
#   * the number of clusters that point at a backend — the clusters of
#     a route are EDS clusters, so their endpoints live in the
#     endpoint section of the config dump
#   * the route configurations in the data plane — a proxy that lost
#     its route configuration keeps its listeners and answers
#     "route_not_found", so the name of the route configuration is
#     what tells the two apart
#   * the requests that are in flight — a pod that is draining keeps
#     its counters at zero, so the count has to be taken over every
#     pod of the fleet
#
# All of them go wrong the same way: the case reports a difference that
# is not there (or hides one that is).
#
#   bash tests/unit/test_envoyproxy_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAKEBIN="$(mktemp -d)"
FAKE_DIR="$(mktemp -d)"
export PATH="${FAKEBIN}:${PATH}"
export FAKE_DIR

cleanup() {
    rm -rf "$FAKEBIN" "$FAKE_DIR"
}
trap cleanup EXIT

# The fake kubectl answers the lookups of the merged class. The fleet
# lives in the namespace named in $FAKE_DIR/infra_ns — by default the
# controller namespace.
#
# It is strict about one thing on purpose: a resource that is read by
# name is not found when the name still carries the namespace. That is
# how kubectl behaves, and a helper that gets it wrong waits for a
# fleet that is ready all along.
cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
args="$*"
ns=""
prev=""
for a in $args; do
    if [ "$prev" = "-n" ]; then ns="$a"; fi
    prev="$a"
done

# The name of the resource, if the call has one: the word right after
# the kind. A flag is not a name.
name=""
prev=""
for a in $args; do
    if [ "$prev" = "deploy" ] || [ "$prev" = "svc" ]; then name="$a"; fi
    prev="$a"
done
case "${name}" in
    -*) name="" ;;
esac

# The status of a Gateway: the file is named after the Gateway.
case "$args" in
  *"get gateway "*)
      for a in $args; do
          case "$a" in
            eg-poc-merge-*) cat "${FAKE_DIR}/gw-${a}.json" 2>/dev/null; exit 0 ;;
          esac
      done
      exit 0 ;;
esac

if [ "$ns" != "$(cat "$FAKE_DIR/infra_ns" 2>/dev/null)" ]; then
    exit 0
fi

# A resource that is read by name.
if [ -n "${name}" ]; then
    case "${name}" in
        # kubectl does not find a resource whose name carries the
        # namespace: the answer is empty and the command fails.
        */*) exit 1 ;;
    esac
    case "$args" in
        *readyReplicas*) cat "$FAKE_DIR/ready_replicas" 2>/dev/null ;;
    esac
    exit 0
fi

# The fleet of a merged class, found by the class label.
case "$args" in
  # The pods of a fleet, with the timestamp of their deletion: the
  # helper that reads it skips the pods that are going away.
  *"get pods"*) cat "$FAKE_DIR/pods" 2>/dev/null; exit 0 ;;
  *owning-gatewayclass*)
      case "$args" in
        *"-o name"*)
            case "$args" in
              *"get svc"*)    cat "$FAKE_DIR/class_svc_names" 2>/dev/null ;;
              *"get deploy"*) cat "$FAKE_DIR/class_deploy_names" 2>/dev/null ;;
            esac ;;
        *"get svc"*)    cat "$FAKE_DIR/class_svc" 2>/dev/null ;;
        *"get deploy"*) cat "$FAKE_DIR/class_deploy" 2>/dev/null ;;
      esac
      exit 0 ;;
  *"get svc -o name"*)    cat "$FAKE_DIR/class_svc_names" 2>/dev/null; exit 0 ;;
  *"get deploy -o name"*) cat "$FAKE_DIR/class_deploy_names" 2>/dev/null; exit 0 ;;
  *"get svc"*)            cat "$FAKE_DIR/class_svc" 2>/dev/null; exit 0 ;;
  *"get deploy"*)         cat "$FAKE_DIR/class_deploy" 2>/dev/null; exit 0 ;;
esac
exit 0
FAKE
chmod +x "${FAKEBIN}/kubectl"

# shellcheck source=../e2e/common/wait-for-gateway.sh
. "${REPO_ROOT}/tests/e2e/common/wait-for-gateway.sh"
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

echo "== the fleet of a merged class is found by the class label =="
echo "envoy-gateway-system" > "${FAKE_DIR}/infra_ns"
echo "envoy-eg-poc-merged-406388cc" > "${FAKE_DIR}/class_svc"
echo "envoy-eg-poc-merged-406388cc" > "${FAKE_DIR}/class_deploy"
echo "service/envoy-eg-poc-merged-406388cc" > "${FAKE_DIR}/class_svc_names"
echo "deployment/envoy-eg-poc-merged-406388cc" > "${FAKE_DIR}/class_deploy_names"

check "service ref carries the namespace" \
    "envoy-gateway-system/envoy-eg-poc-merged-406388cc" \
    "$(envoy_class_service_ref eg-poc-merged)"
check "proxy namespace is the controller namespace" \
    "envoy-gateway-system" "$(envoy_class_proxy_namespace eg-poc-merged)"
check "deployment ref carries the namespace" \
    "envoy-gateway-system/envoy-eg-poc-merged-406388cc" \
    "$(envoy_class_deployment_ref eg-poc-merged)"
check "one fleet for the class" "1" \
    "$(envoy_class_deployment_count eg-poc-merged)"

echo "== the fleet is ready =="
# The number of the ready replicas of the fleet.
echo "1" > "${FAKE_DIR}/ready_replicas"
check "a ready fleet is ready" "0" \
    "$(_envoy_class_proxy_ready eg-poc-merged >/dev/null 2>&1; echo $?)"
check "the fleet is named without its namespace" \
    "Deployment/envoy-gateway-system/envoy-eg-poc-merged-406388cc readyReplicas=1" \
    "$(_envoy_class_proxy_ready eg-poc-merged 2>/dev/null)"

# A fleet that is not ready yet.
echo "0" > "${FAKE_DIR}/ready_replicas"
check "a fleet that is not ready is not ready" "1" \
    "$(_envoy_class_proxy_ready eg-poc-merged >/dev/null 2>&1; echo $?)"

echo "== the fleet is found by its name when the label is missing =="
: > "${FAKE_DIR}/class_svc"
: > "${FAKE_DIR}/class_deploy"
check "service ref falls back to the name" \
    "envoy-gateway-system/envoy-eg-poc-merged-406388cc" \
    "$(envoy_class_service_ref eg-poc-merged)"
check "deployment ref falls back to the name" \
    "envoy-gateway-system/envoy-eg-poc-merged-406388cc" \
    "$(envoy_class_deployment_ref eg-poc-merged)"
check "the count falls back to the name" "1" \
    "$(envoy_class_deployment_count eg-poc-merged)"

echo "== two fleets for one class are two =="
printf 'deployment/envoy-eg-poc-merged-406388cc\ndeployment/envoy-eg-poc-merged-11223344\n' \
    > "${FAKE_DIR}/class_deploy_names"
: > "${FAKE_DIR}/class_deploy"
check "the count sees both" "2" "$(envoy_class_deployment_count eg-poc-merged)"

echo "== the shutdown settings reach the proxy =="
# The flags of the shutdown manager.
manifest='{"spec":{"template":{"spec":{"containers":[
  {"name":"envoy","lifecycle":{"preStop":{"exec":{"command":[
    "envoy-gateway","envoy","shutdown",
    "--drain-timeout=20s","--min-drain-duration=5s",
    "--health-check-failure-delay=2s"]}}}},
  {"name":"shutdown-manager","args":[
    "envoy-gateway","envoy","shutdown","--ready-timeout=30s"]}]}}}}'
check "the settings of the case are there" "0" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# The same settings written as the fields of a configuration.
manifest='{"drainTimeout":"20s","minDrainDuration":"5s","healthCheckFailureDelay":"2s"}'
check "the settings as fields" "0" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# The defaults — the EnvoyProxy of the case did not reach the proxy.
manifest='{"drainTimeout":"60s","minDrainDuration":"10s","healthCheckFailureDelay":"0s"}'
check "the defaults are not the settings of the case" "1" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# One setting is missing.
manifest='{"drainTimeout":"20s","minDrainDuration":"5s"}'
check "a missing setting is reported" "1" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# A value that is close to the one of the case is not the one of the
# case: 25s is not 20s.
manifest='{"drainTimeout":"25s","minDrainDuration":"5s","healthCheckFailureDelay":"2s"}'
check "another value is not the value of the case" "1" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# The number of the value must not be found in the middle of another
# one: 2s is not 12s.
manifest='{"healthCheckFailureDelay":"12s","drainTimeout":"20s","minDrainDuration":"5s"}'
check "a longer number is not the number of the case" "1" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# The settings as environment variables.
manifest='{"env":[{"name":"DRAIN_TIMEOUT","value":"20s"},
                  {"name":"MIN_DRAIN_DURATION","value":"5s"},
                  {"name":"HEALTH_CHECK_FAILURE_DELAY","value":"2s"}]}'
check "the settings as environment variables" "0" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# The same durations in milliseconds.
manifest='{"drainTimeout":"20000ms","minDrainDuration":"5000ms","healthCheckFailureDelay":"2000ms"}'
check "the settings in milliseconds" "0" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

# A value without the name of the setting in front of it is not the
# setting: a Deployment that happens to carry "20s" somewhere else
# does not count.
manifest='{"terminationGracePeriodSeconds":20,"someOtherField":"2s"}'
check "a value without its name is not the setting" "1" \
    "$(shutdown_settings_present "${manifest}" "20s" "5s" "2s" >/dev/null 2>&1; echo $?)"

echo "== the state of a listener =="
# A listener that was accepted.
cat > "${FAKE_DIR}/gw-eg-poc-merge-accepted.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Accepted", "status": "True", "reason": "Accepted"},
          {"type": "Programmed", "status": "True", "reason": "Programmed"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "True", "reason": "Accepted"}
    ]
  }
}
JSON
# A listener that was refused with "Accepted=False".
cat > "${FAKE_DIR}/gw-eg-poc-merge-rejected.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Accepted", "status": "False", "reason": "Invalid"},
          {"type": "Programmed", "status": "False", "reason": "Invalid"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "True", "reason": "Accepted"}
    ]
  }
}
JSON
# A listener that collides with another one — this is how Envoy
# Gateway reports it: "Conflicted" on the listener, the Gateway as a
# whole is not accepted, and the listener has no "Accepted" condition
# of its own.
cat > "${FAKE_DIR}/gw-eg-poc-merge-conflict.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Conflicted", "status": "True", "reason": "HostnameConflict"},
          {"type": "Programmed", "status": "False", "reason": "Invalid"},
          {"type": "ResolvedRefs", "status": "True", "reason": "ResolvedRefs"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "False", "reason": "ListenersNotValid"},
      {"type": "Programmed", "status": "True", "reason": "Programmed"}
    ]
  }
}
JSON
# A Gateway that has no status at all.
cat > "${FAKE_DIR}/gw-eg-poc-merge-nowhere.json" <<'JSON'
{
  "status": {}
}
JSON
# A Gateway that is rejected as a whole.
cat > "${FAKE_DIR}/gw-eg-poc-merge-gatewayonly.json" <<'JSON'
{
  "status": {
    "conditions": [
      {"type": "Accepted", "status": "False", "reason": "Invalid"}
    ]
  }
}
JSON
# A listener that has a status but no verdict yet.
cat > "${FAKE_DIR}/gw-eg-poc-merge-nocondition.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Programmed", "status": "False", "reason": "Pending"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "True", "reason": "Accepted"}
    ]
  }
}
JSON

check "an accepted listener" "accepted" \
    "$(gateway_listener_state eg-poc-merge-accepted http)"
check "a rejected listener" "rejected" \
    "$(gateway_listener_state eg-poc-merge-rejected http)"
check "a listener that conflicts with another one" "rejected" \
    "$(gateway_listener_state eg-poc-merge-conflict http)"
check "a Gateway without any condition" "unknown" \
    "$(gateway_listener_state eg-poc-merge-nowhere http)"
check "a Gateway that is rejected as a whole" "rejected" \
    "$(gateway_listener_state eg-poc-merge-gatewayonly http)"
check "a listener without a verdict yet" "pending" \
    "$(gateway_listener_state eg-poc-merge-nocondition http)"
check "a Gateway that does not exist" "unknown" \
    "$(gateway_listener_state eg-poc-merge-ghost http)"

echo "== the clusters that point at a backend =="
cat > "${FAKE_DIR}/dump.json" <<'JSON'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.EndpointsConfigDump",
      "dynamic_endpoint_configs": [
        {
          "endpoint_config": {
            "cluster_name": "httproute/eg-poc/eg-poc-mb-a/rule/0",
            "endpoints": [
              {
                "lb_endpoints": [
                  {
                    "endpoint": {
                      "address": {
                        "socket_address": {"address": "10.42.0.5", "port_value": 8080}
                      }
                    }
                  }
                ]
              }
            ]
          }
        },
        {
          "endpoint_config": {
            "cluster_name": "httproute/eg-poc/eg-poc-mb-b/rule/0",
            "endpoints": [
              {
                "lb_endpoints": [
                  {
                    "endpoint": {
                      "address": {
                        "socket_address": {"address": "10.42.0.5", "port_value": 8080}
                      }
                    }
                  }
                ]
              }
            ]
          }
        },
        {
          "endpoint_config": {
            "cluster_name": "httproute/eg-poc/eg-poc-other/rule/0",
            "endpoints": [
              {
                "lb_endpoints": [
                  {
                    "endpoint": {
                      "address": {
                        "socket_address": {"address": "10.42.0.9", "port_value": 8080}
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
JSON

dump="$(cat "${FAKE_DIR}/dump.json")"
check "two clusters for the backend" "2" \
    "$(cluster_count_for_address "${dump}" "10.42.0.5")"
check "one cluster for the other backend" "1" \
    "$(cluster_count_for_address "${dump}" "10.42.0.9")"
check "no cluster for an address that is not there" "0" \
    "$(cluster_count_for_address "${dump}" "10.42.0.99")"
check "no cluster in an empty dump" "0" \
    "$(cluster_count_for_address '{"configs":[]}' "10.42.0.5")"

echo "== the endpoints of the clusters that point at a backend =="
# The hostname of an endpoint is what the automatic SNI follows. It is
# empty for an endpoint that is only an IP address — the endpoint of a
# Service is a Pod IP — and set for an endpoint that has one.
cat > "${FAKE_DIR}/endpoints.json" <<'JSON'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.EndpointsConfigDump",
      "dynamic_endpoint_configs": [
        {
          "endpoint_config": {
            "cluster_name": "httproute/eg-poc/eg-poc-k8ssvc/rule/0",
            "endpoints": [
              {
                "lb_endpoints": [
                  {
                    "endpoint": {
                      "address": {
                        "socket_address": {"address": "10.42.0.5", "port_value": 8443}
                      }
                    }
                  }
                ]
              }
            ]
          }
        },
        {
          "endpoint_config": {
            "cluster_name": "httproute/eg-poc/eg-poc-dns/rule/0",
            "endpoints": [
              {
                "lb_endpoints": [
                  {
                    "endpoint": {
                      "hostname": "echo-sni.eg-poc.svc.cluster.local",
                      "address": {
                        "socket_address": {"address": "10.42.0.9", "port_value": 8443}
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
JSON

endpoints="$(cat "${FAKE_DIR}/endpoints.json")"
check "the endpoint of a Pod IP has no hostname" \
    "httproute/eg-poc/eg-poc-k8ssvc/rule/0 10.42.0.5:8443 hostname=" \
    "$(cluster_endpoints_for_address "${endpoints}" "10.42.0.5")"
check "the endpoint with a hostname reports it" \
    "httproute/eg-poc/eg-poc-dns/rule/0 10.42.0.9:8443 hostname=echo-sni.eg-poc.svc.cluster.local" \
    "$(cluster_endpoints_for_address "${endpoints}" "10.42.0.9")"
check "no endpoint for an address that is not there" "" \
    "$(cluster_endpoints_for_address "${endpoints}" "10.42.0.99")"
check "no endpoint in an empty dump" "" \
    "$(cluster_endpoints_for_address '{"configs":[]}' "10.42.0.5")"

echo "== the route configurations in the data plane =="
# Envoy Gateway names a route configuration after the Gateway and the
# listener it belongs to ("<namespace>/<gateway>/<listener>"), while
# Envoy's own routes are called "local_route" and "ready_route" — they
# are in every proxy, healthy or not. The name is what tells the two
# apart.
cat > "${FAKE_DIR}/routes.json" <<'JSON'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "name": "eg-poc/eg-poc-shutdown/http",
            "virtual_hosts": [
              {
                "name": "*",
                "domains": ["*"],
                "routes": [
                  {
                    "name": "httproute/eg-poc/eg-poc-shutdown/rule/0/match/0/*",
                    "match": {"prefix": "/shutdown"},
                    "route": {"cluster": "httproute/eg-poc/eg-poc-shutdown/rule/0"}
                  }
                ]
              }
            ]
          }
        },
        {
          "route_config": {
            "name": "eg-poc/eg-poc-shutdown-opt/http"
          }
        }
      ],
      "static_route_configs": [
        { "route_config": { "name": "local_route" } },
        { "route_config": { "name": "ready_route" } }
      ]
    }
  ]
}
JSON
routes="$(cat "${FAKE_DIR}/routes.json")"
check "the names of the route configurations" \
    "eg-poc/eg-poc-shutdown/http eg-poc/eg-poc-shutdown-opt/http local_route ready_route" \
    "$(route_config_names "${routes}" | tr '\n' ' ' | sed 's/ $//')"
# The routes of Envoy itself ("local_route", "ready_route") are in every
# proxy: they must not be mistaken for the route configuration of a
# Gateway.
check "the route configuration of the Gateway is there" "0" \
    "$(route_config_present "${routes}" "eg-poc/eg-poc-shutdown/http"; echo $?)"
# The name of another Gateway must not match: the name of the Gateway
# is part of the name of the route configuration.
check "the route configuration of another Gateway is not there" "1" \
    "$(route_config_present "${routes}" "eg-poc/eg-poc-shutdown-opt"; echo $?)"
check "no route configuration in an empty dump" "1" \
    "$(route_config_present '{"configs":[]}' "eg-poc/eg-poc-shutdown/http"; echo $?)"
check "no route configuration without a dump" "1" \
    "$(route_config_present "" "eg-poc/eg-poc-shutdown/http"; echo $?)"
check "a dump without a route section has none" "" \
    "$(route_config_names '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ClustersConfigDump"}]}' |
        tr '\n' ' ' | sed 's/ $//')"
check "a dump that is not a dump has none" "" \
    "$(route_config_names "not a dump" | tr '\n' ' ' | sed 's/ $//')"

echo "== the requests that are in flight =="
stats_fixture() {
    cat <<'JSON'
cluster.httproute/eg-poc/eg-poc-shutdown/rule/0.upstream_rq_active: 1
cluster.httproute/eg-poc/eg-poc-shutdown/rule/0.upstream_rq_total: 4
cluster.httproute/eg-poc/eg-poc-shutdown-opt/rule/0.upstream_rq_active: 0
cluster.httproute/eg-poc/eg-poc-shutdown-plain/rule/0.upstream_rq_active: 0
JSON
}
check "the request of the route is in flight" "1" \
    "$(in_flight_requests "$(stats_fixture)" "eg-poc-shutdown")"
# The counter of another route must not be counted: the name of the
# route is part of the name of the cluster.
check "another route is not the route" "0" \
    "$(in_flight_requests "$(stats_fixture)" "eg-poc-shutdown-none")"
# A pod that is draining holds no request any more: the count has to
# be taken over every pod of the fleet, not over the first one.
check "the count is taken over every pod" "2" \
    "$(in_flight_requests "$(stats_fixture)
cluster.httproute/eg-poc/eg-poc-shutdown/rule/0.upstream_rq_active: 1" \
        "eg-poc-shutdown")"
check "no request in flight" "0" \
    "$(in_flight_requests "cluster.httproute/eg-poc/eg-poc-shutdown/rule/0.upstream_rq_total: 4" \
        "eg-poc-shutdown")"
check "no stats at all" "0" \
    "$(in_flight_requests "" "eg-poc-shutdown")"

echo "== the pods that are still there =="
# The pods of a fleet, as the helper sees them: the pod that is being
# deleted carries the timestamp of its deletion.
cat > "${FAKE_DIR}/pods" <<'JSON'
{
  "items": [
    { "metadata": { "name": "envoy-eg-poc-shutdown-abc" } },
    { "metadata": { "name": "envoy-eg-poc-shutdown-def",
                    "deletionTimestamp": "2026-12-15T10:00:00Z" } }
  ]
}
JSON
check "the pod of the fleet" "envoy-eg-poc-shutdown-abc" \
    "$(live_fleet_pods "envoy-gateway-system" \
        "gateway.envoyproxy.io/owning-gateway-name=eg-poc-shutdown" | tr '\n' ' ' | sed 's/ $//')"
# A pod that is being deleted keeps its admin endpoint while it
# drains — it does not serve the requests any more, and its counters
# are the ones of the fleet before the deletion.
cat > "${FAKE_DIR}/pods" <<'JSON'
{
  "items": [
    { "metadata": { "name": "envoy-eg-poc-shutdown-abc",
                    "deletionTimestamp": "2026-12-15T10:00:00Z" } },
    { "metadata": { "name": "envoy-eg-poc-shutdown-def" } }
  ]
}
JSON
check "the pod that is going away is skipped" "envoy-eg-poc-shutdown-def" \
    "$(live_fleet_pods "envoy-gateway-system" \
        "gateway.envoyproxy.io/owning-gateway-name=eg-poc-shutdown" | tr '\n' ' ' | sed 's/ $//')"

echo
if [ "$fail" -eq 0 ]; then
    echo "envoyproxy helpers: ALL TESTS PASSED"
else
    echo "envoyproxy helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
