#!/usr/bin/env bash
#
# tests/unit/test_gateway_api_metadata_helpers.sh
#
# Offline unit test for the helpers of the metadata case:
#
#   gw_meta      — the metadata of an xDS resource (the origin of it
#                  and the policies attached to it)
#   gw_meta_vhost — the metadata of a listener (it sits on the virtual
#                  host of the route configuration)
#
# The case tells two things apart with these helpers: the origin of a
# route (which carries the annotations) and the origin of a listener
# (which carries the section name). A helper that mixes the two up
# would make the route look like the listener — and the case would
# pass on the wrong object.
#
#   bash tests/unit/test_gateway_api_metadata_helpers.sh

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

# A cut down config dump: the cluster of the route, the route itself
# and the virtual hosts of two listeners of the same gateway — plus the
# noise of the objects that carry no metadata at all.
DUMP="$(cat <<'DUMP'
{
  "configs": [
    {
      "@type": "type.googleapis.com/envoy.admin.v3.ClustersConfigDump",
      "dynamic_active_clusters": [
        {
          "cluster": {
            "name": "httproute/eg-poc/eg-poc-metadata/rule/0",
            "metadata": {
              "filter_metadata": {
                "envoy-gateway": {
                  "resources": [
                    {
                      "name": "eg-poc-metadata",
                      "kind": "HTTPRoute",
                      "namespace": "eg-poc",
                      "annotations": {"poc-metadata": "poc"}
                    }
                  ]
                }
              }
            }
          }
        }
      ]
    },
    {
      "@type": "type.googleapis.com/envoy.admin.v3.RoutesConfigDump",
      "dynamic_route_configs": [
        {
          "route_config": {
            "name": "eg-poc/eg-poc/http",
            "virtual_hosts": [
              {
                "name": "eg-poc/eg-poc/http/*",
                "metadata": {
                  "filter_metadata": {
                    "envoy-gateway": {
                      "resources": [
                        {
                          "name": "eg-poc",
                          "kind": "Gateway",
                          "namespace": "eg-poc",
                          "sectionName": "http"
                        }
                      ]
                    }
                  }
                },
                "routes": [
                  {
                    "name": "httproute/eg-poc/eg-poc-metadata/rule/0/match/0/*",
                    "metadata": {
                      "filter_metadata": {
                        "envoy-gateway": {
                          "resources": [
                            {
                              "name": "eg-poc-metadata",
                              "kind": "HTTPRoute",
                              "namespace": "eg-poc",
                              "annotations": {"poc-metadata": "poc"}
                            }
                          ],
                          "policies": [
                            {
                              "name": "eg-poc-metadata",
                              "kind": "BackendTrafficPolicy",
                              "namespace": "eg-poc"
                            }
                          ]
                        }
                      }
                    }
                  },
                  {
                    "name": "httproute/eg-poc/eg-poc-plain/rule/0/match/0/*"
                  }
                ]
              }
            ]
          }
        },
        {
          "route_config": {
            "name": "eg-poc/eg-poc/grpc",
            "virtual_hosts": [
              {
                "name": "eg-poc/eg-poc/grpc/*",
                "metadata": {
                  "filter_metadata": {
                    "envoy-gateway": {
                      "resources": [
                        {
                          "name": "eg-poc",
                          "kind": "Gateway",
                          "namespace": "eg-poc",
                          "sectionName": "grpc"
                        }
                      ]
                    }
                  }
                }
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

echo "== the metadata of a route =="
check "the kind of the origin" "HTTPRoute" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].kind')"
check "the name of the origin" "eg-poc-metadata" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].name')"
check "the namespace of the origin" "eg-poc" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].namespace')"
check "the annotation of the origin" "poc" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].annotations["poc-metadata"]')"
check "an annotation that is not there" "" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].annotations["not-prefixed"] // ""')"
check "the section name of the route" "" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '.resources[0].sectionName // ""')"
check "the policies of the cluster" "" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0$" | jq -r '[.policies[]?] | join(",")')"
check "the policies of the route" "BackendTrafficPolicy/eg-poc-metadata" \
    "$(gw_meta "${DUMP}" "/eg-poc-metadata/rule/0/match/" | jq -r '[.policies[]? | .kind + "/" + .name] | join(",")')"
check "a route without metadata" "{}" \
    "$(gw_meta "${DUMP}" "/eg-poc-plain/rule/0/match/")"
check "a route that is not there" "{}" \
    "$(gw_meta "${DUMP}" "/eg-poc-nothing/rule/0$")"

echo "== the metadata of a listener =="
check "the kind of the origin" "Gateway" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc" "http" | jq -r '.resources[0].kind')"
check "the name of the origin" "eg-poc" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc" "http" | jq -r '.resources[0].name')"
check "the section name of the listener" "http" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc" "http" | jq -r '.resources[0].sectionName')"
check "the section name of the other listener" "grpc" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc" "grpc" | jq -r '.resources[0].sectionName')"
check "a listener that is not there" "{}" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc" "https")"
check "a gateway that is not there" "{}" \
    "$(gw_meta_vhost "${DUMP}" "eg-poc-nothing" "http")"
check "a dump without a route configuration" "{}" \
    "$(gw_meta_vhost '{"configs":[{"@type":"type.googleapis.com/envoy.admin.v3.ListenersConfigDump","dynamic_listeners":[]}]}' "eg-poc" "http")"

echo
if [ "${fail}" -eq 0 ]; then
    echo "gateway api metadata helpers: ALL TESTS PASSED"
else
    echo "gateway api metadata helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
