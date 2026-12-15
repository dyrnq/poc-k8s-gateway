#!/usr/bin/env bash
#
# tests/e2e/common/gateway-dump-failure.sh
#
# Dump Envoy Gateway / Gateway API state when a POC job fails. Used as
# the "Dump on failure" step in the workflow.
#
# Usage:
#   . tests/e2e/common/gateway-dump-failure.sh
#   gateway_dump_failure [namespace] [gateway-name] [out_dir]
#
#   # defaults: namespace=eg-poc, gateway=eg-poc, out_dir=/tmp/eg-poc-dump
#
# Everything is written to $out_dir *and* echoed to stdout, so a single
# upload-artifact step (pointing at $out_dir) captures the whole
# post-mortem without a second step per resource.
#
# All kubectl calls are `|| true` because the resources may not exist
# yet if the failure happened during the Envoy Gateway install.

# Guard against double-include.
if [[ -n "${__GATEWAY_DUMP_FAILURE_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__GATEWAY_DUMP_FAILURE_LOADED=1

# What the node can give, and what the Pods ask for.
#
# The scheduler looks at the *requests* of a Pod, not at what it really
# uses. A Pod that does not fit stays Pending — no node, and no error
# anywhere except the event of the Pod. These two numbers (the
# allocatable resources of the node, the sum of the requests) are what
# tell "the scheduler ran out of room" apart from "the Pod is broken".
_node_capacity() {
    kubectl get nodes \
        -o custom-columns=NAME:.metadata.name,CPU:.status.allocatable.cpu,MEMORY:.status.allocatable.memory \
        2>/dev/null
    echo
    echo "=== the CPU every Pod asks the scheduler for ==="
    kubectl get pods -A -o json 2>/dev/null | python3 -c '
import json, sys

def cpu(value):
    if not value:
        return 0.0
    value = str(value)
    if value.endswith("m"):
        return float(value[:-1]) / 1000
    return float(value)

data = json.load(sys.stdin)
rows = []
total = 0.0
for pod in data.get("items", []):
    asked = sum(cpu(c.get("resources", {}).get("requests", {}).get("cpu"))
                for c in pod.get("spec", {}).get("containers", []))
    total += asked
    name = pod["metadata"]["namespace"] + "/" + pod["metadata"]["name"]
    rows.append((name, asked, pod.get("status", {}).get("phase", "")))
for name, asked, phase in sorted(rows):
    print("%7.3f  %-10s %s" % (asked, phase, name))
print()
print("total: %.3f CPU" % total)
'
}

gateway_dump_failure() {
    local ns="${1:-eg-poc}"
    local gw="${2:-eg-poc}"
    local out_dir="${3:-/tmp/eg-poc-dump}"
    local eg_ns="${EG_NAMESPACE:-envoy-gateway-system}"

    mkdir -p "$out_dir"

    _dump() {
        local file="$1"; shift
        echo
        echo "=== ${file} ==="
        "$@" > "${out_dir}/${file}" 2>&1 || true
        cat "${out_dir}/${file}"
    }

    _dump "nodes.txt" kubectl get nodes -o wide
    _dump "eg-pods.txt" kubectl -n "$eg_ns" get pods -o wide
    # The CRDs decide which fields a manifest may carry: a field the
    # schema does not know is rejected outright ("unknown field"), and
    # the schema that is actually installed is invisible in every
    # object dumped below. Without this, a manifest the cluster
    # rejected looks like a manifest that was simply never applied.
    # The channel (standard / experimental) is what says which schema
    # the cluster ended up serving.
    _dump "crd-versions.txt" kubectl get crd \
        -o custom-columns=NAME:.metadata.name,VERSIONS:.spec.versions[*].name,STORED:.status.storedVersions,CHANNEL:.metadata.annotations.gateway\\.networking\\.k8s\\.io/channel
    # The schema the API server validates against (OpenAPI v3 of the
    # Gateway API group-version): "sessionPersistence" shows up here
    # only when the installed schema knows the field.
    _dump "crd-gatewayapi-schema.txt" bash -c '
        kubectl get --raw /openapi/v3/apis/gateway.networking.k8s.io/v1 |
            tr "," "\n" |
            grep -o "\"sessionPersistence\"\|\"io.k8s.gateway.networking.v1.HTTPRouteRule\"" |
            sort -u'
    _dump "eg-deployment.txt" kubectl -n "$eg_ns" get deploy,svc -o wide
    _dump "eg-controller.log" \
        kubectl -n "$eg_ns" logs deployment/envoy-gateway --tail=200
    # The events of the namespace the proxy fleet lives in: a proxy
    # Pod that never got a node says why in its event ("Insufficient
    # cpu"), and that event is nowhere else.
    _dump "eg-events.txt" kubectl -n "$eg_ns" get events --sort-by=.lastTimestamp
    # What the node has to give, and what the pods ask for. A Pod that
    # stays Pending without a node is a scheduler that ran out of
    # room — the requests of the whole cluster add up against the
    # allocatable resources of the node, and only these two numbers
    # say whether they still fit.
    _dump "node-capacity.txt" _node_capacity
    _dump "poc-pods.txt" kubectl -n "$ns" get pods -o wide
    # The backend logs say which ports the echo server actually
    # listens on ("listening on port 8443 (https)") — that is what tells
    # a TLS backend from a plain HTTP one.
    for pod in $(kubectl -n "$ns" get pods -o name 2>/dev/null | cut -d/ -f2); do
        echo "=== ${pod} log ===" >> "${out_dir}/poc-pod-logs.txt"
        kubectl -n "$ns" logs "$pod" --tail=50 >> "${out_dir}/poc-pod-logs.txt" 2>&1 || true
    done
    _dump "poc-services.txt" kubectl -n "$ns" get svc,endpoints -o wide
    # The gateway Service with its targetPorts — a wrong port mapping
    # here is invisible in `kubectl get svc` (which only shows nodePorts).
    _dump "gateway-service.yaml" kubectl -n "$eg_ns" get svc \
        -l gateway.envoyproxy.io/owning-gateway-name="$gw" -o yaml
    # The Deployment of the proxy: the settings of the EnvoyProxy are
    # rendered into it (the graceful shutdown settings, the number of
    # replicas), and a case that fails on them can only be explained
    # with the manifest at hand.
    _dump "gateway-deployment.yaml" kubectl -n "$eg_ns" get deploy \
        -l gateway.envoyproxy.io/owning-gateway-name="$gw" -o yaml
    _dump "gatewayclass.yaml" kubectl -n "$ns" get gatewayclass "$gw" -o yaml
    _dump "gateway.yaml" kubectl -n "$ns" get gateway "$gw" -o yaml
    # Every Gateway, not just the one under test: the SDS case has a
    # Gateway of its own, and its listener status says whether Envoy
    # got the certificate from the SDS server.
    _dump "gateways.yaml" kubectl -n "$ns" get gateway -o yaml
    # The SDS reference Secret: it carries the address of the SDS
    # server, not a certificate.
    _dump "sds-secret.yaml" kubectl -n "$ns" get secret eg-poc-sds-cert -o yaml
    _dump "httproute.yaml" kubectl -n "$ns" get httproute -o yaml
    _dump "grpcroute.yaml" kubectl -n "$ns" get grpcroute -o yaml
    _dump "tlsroute.yaml" kubectl -n "$ns" get tlsroute -o yaml
    _dump "tcproute.yaml" kubectl -n "$ns" get tcproute -o yaml
    _dump "envoyproxy.yaml" kubectl -n "$ns" get envoyproxy -o yaml
    # The EnvoyPatchPolicy status is where "the patch did not apply" and
    # "the patch named an xDS resource that does not exist" tell each
    # other apart (the latter is reported as ResourceNotFound, not as
    # an error).
    _dump "envoypatchpolicy.yaml" kubectl -n "$ns" get envoypatchpolicy -o yaml
    # The EnvoyExtensionPolicy status is where "the control plane
    # refused the policy" and "the policy never reached the proxy"
    # tell each other apart — the Lua validation refuses a script
    # before it is translated, and the status says so.
    _dump "envoyextensionpolicy.yaml" kubectl -n "$ns" get envoyextensionpolicy -o yaml
    _dump "events.txt" kubectl -n "$ns" get events --sort-by=.lastTimestamp

    # Envoy proxy logs — the actual reason a request failed (upstream
    # connection refused, TLS handshake error, no healthy upstream).
    #
    # The proxy fleet lives in the namespace where Envoy Gateway put its
    # infrastructure (the controller namespace by default), which is not
    # necessarily the namespace of the Gateway — look in both.
    #
    # Every Gateway gets a fleet of its own, and the case that failed
    # may well be about a Gateway other than the main one (the PROXY
    # protocol listener, the SDS listener), so all the fleets are
    # dumped, not only the one of the Gateway under test.
    #
    # Envoy's access log is written through a buffered file sink, so the
    # last requests can still be sitting in the buffer when the dump
    # runs. Give it a moment and then take everything the pod has.
    sleep 5
    local fleet_rows="" row_ns row_gw row_pod
    for row_ns in "$ns" "$eg_ns"; do
        fleet_rows="${fleet_rows}$(kubectl -n "$row_ns" get pods \
            -l gateway.envoyproxy.io/owning-gateway-name \
            -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.labels.gateway\.envoyproxy\.io/owning-gateway-name}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
"
    done
    while read -r row_ns row_gw row_pod; do
        [ -n "${row_pod:-}" ] || continue
        _dump "envoy-${row_pod}.log" kubectl -n "$row_ns" logs "$row_pod" -c envoy --tail=-1
    done <<< "$fleet_rows"

    # The SDS case has a proxy fleet of its own, with the SDS server
    # running next to Envoy. Its log says whether the server came up
    # and whether it rotated the certificate; Envoy's log says whether
    # it could fetch the certificate at all.
    local sds_gw="${POC_SDS_GATEWAY:-eg-poc-sds}"
    while read -r row_ns row_gw row_pod; do
        [ "${row_gw:-}" = "$sds_gw" ] || continue
        _dump "sds-server-${row_pod}.log" kubectl -n "$row_ns" logs "$row_pod" -c sds-server --tail=-1
    done <<< "$fleet_rows"

    # The shutdown manager runs next to Envoy and is the one that
    # drains the connections when a proxy Pod goes away. Its log says
    # which settings it got — the graceful shutdown case is about
    # exactly those.
    while read -r row_ns row_gw row_pod; do
        [ -n "${row_pod:-}" ] || continue
        _dump "shutdown-${row_pod}.log" kubectl -n "$row_ns" logs "$row_pod" -c shutdown-manager --tail=-1
    done <<< "$fleet_rows"

    # A merged GatewayClass has one fleet for all of its Gateways, so
    # its Pods carry the class and not a single Gateway — the loop
    # above does not see them. Their configuration is dumped as well:
    # it is where the listeners of all the Gateways of the class show
    # up.
    local class_rows="" class_ns class_cls class_pod
    class_rows="$(kubectl -n "$eg_ns" get pods \
        -l gateway.envoyproxy.io/owning-gatewayclass \
        -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.labels.gateway\.envoyproxy\.io/owning-gatewayclass}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
"

    # Envoy's own view of the configuration it was given (routes,
    # clusters, listeners). One file per Gateway: every Gateway has a
    # fleet of its own, with a configuration of its own.
    local seen_gws="" port=19000
    while read -r row_ns row_gw row_pod; do
        [ -n "${row_pod:-}" ] || continue
        case " ${seen_gws} " in *" ${row_gw} "*) continue ;; esac
        seen_gws="${seen_gws} ${row_gw}"
        _envoy_config_dump "$row_ns" "$row_pod" "$row_gw" "$gw" "$out_dir" "$port"
        port=$((port + 1))
    done <<< "$fleet_rows"

    while read -r class_ns class_cls class_pod; do
        [ -n "${class_pod:-}" ] || continue
        _envoy_config_dump "$class_ns" "$class_pod" "${class_cls}" "$gw" "$out_dir" "$port"
        port=$((port + 1))
    done <<< "$class_rows"

    echo
    echo "=== dump written to ${out_dir} ==="
    ls -la "$out_dir"
}

# Envoy's own view of the configuration it was given (routes, clusters,
# listeners). Fetched through the admin endpoint via a port-forward so
# no in-container tooling is required.
#
# Usage: _envoy_config_dump <namespace> <pod> <gateway> <main-gateway> <out_dir> <local-port>
_envoy_config_dump() {
    local pod_ns="$1" pod="$2" gw="$3" main_gw="$4" out_dir="$5" port="$6"
    local file="envoy-config-dump-${gw}.json"
    # The Gateway under test keeps the historic file name.
    if [ "${gw}" = "${main_gw}" ]; then
        file="envoy-config-dump.json"
    fi
    echo
    echo "=== ${file} ==="
    kubectl -n "$pod_ns" port-forward "pod/${pod}" "${port}:19000" >/dev/null 2>&1 &
    local pf_pid=$!
    local i
    for i in $(seq 1 20); do
        # The probe runs in a subshell: bash reports a refused
        # connection itself, and that message would show up in the log
        # every time — the port-forward is simply not up yet.
        if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
            break
        fi
        sleep 1
    done
    # include_eds adds the resolved endpoints of every cluster —
    # without them a post-mortem cannot tell which pod a route
    # actually pointed at.
    curl -fsS --max-time 20 "http://127.0.0.1:${port}/config_dump?include_eds" \
        > "${out_dir}/${file}" 2>&1 || true
    head -c 20000 "${out_dir}/${file}" 2>/dev/null
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    gateway_dump_failure "$@"
fi
