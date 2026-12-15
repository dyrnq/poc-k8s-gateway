#!/usr/bin/env bash
#
# tests/unit/test_envoyproxy_helpers.sh
#
# Offline unit test for the helpers of the EnvoyProxy cases (T96–T98):
#
#   * the shutdown settings of the EnvoyProxy have to reach the proxy
#     — a search that is too loose passes when the default is in use
#   * the lookup of the proxy fleet of a merged class — the fleet
#     carries the class and not a single Gateway
#   * the state of a listener — "accepted" and "not accepted" have to
#     be told apart from "the condition was not read at all"
#   * the number of clusters that point at a backend — the clusters of
#     a route are EDS clusters, so their endpoints live in the
#     endpoint section of the config dump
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
cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
args="$*"
ns=""
prev=""
for a in $args; do
    if [ "$prev" = "-n" ]; then ns="$a"; fi
    prev="$a"
done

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

case "$args" in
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

echo "== the state of a listener =="
cat > "${FAKE_DIR}/gw-eg-poc-merge-accepted.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Accepted", "status": "True", "reason": "Accepted"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "True", "reason": "Accepted"}
    ]
  }
}
JSON
cat > "${FAKE_DIR}/gw-eg-poc-merge-rejected.json" <<'JSON'
{
  "status": {
    "listeners": [
      {
        "name": "http",
        "conditions": [
          {"type": "Accepted", "status": "False", "reason": "ListenerConflict"}
        ]
      }
    ],
    "conditions": [
      {"type": "Accepted", "status": "True", "reason": "Accepted"}
    ]
  }
}
JSON
cat > "${FAKE_DIR}/gw-eg-poc-merge-nowhere.json" <<'JSON'
{
  "status": {}
}
JSON
cat > "${FAKE_DIR}/gw-eg-poc-merge-gatewayonly.json" <<'JSON'
{
  "status": {
    "conditions": [
      {"type": "Accepted", "status": "False", "reason": "Invalid"}
    ]
  }
}
JSON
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

check "an accepted listener" "True" \
    "$(gateway_listener_accepted eg-poc-merge-accepted http)"
check "a rejected listener" "False" \
    "$(gateway_listener_accepted eg-poc-merge-rejected http)"
check "a Gateway without any condition" "unknown" \
    "$(gateway_listener_accepted eg-poc-merge-nowhere http)"
check "a Gateway that is rejected as a whole" "False" \
    "$(gateway_listener_accepted eg-poc-merge-gatewayonly http)"
check "a listener without an Accepted condition" "unknown" \
    "$(gateway_listener_accepted eg-poc-merge-nocondition http)"
check "a Gateway that does not exist" "unknown" \
    "$(gateway_listener_accepted eg-poc-merge-ghost http)"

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

echo
if [ "$fail" -eq 0 ]; then
    echo "envoyproxy helpers: ALL TESTS PASSED"
else
    echo "envoyproxy helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
