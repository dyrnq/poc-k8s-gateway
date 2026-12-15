#!/usr/bin/env bash
#
# tests/e2e/common/wait-for-gateway.sh
#
# Wait helpers for the Gateway API objects created by the Envoy Gateway
# POC. Every helper polls until a status condition flips to True (or the
# timeout expires) and prints the observed status on failure — a bare
# "timed out" is useless during post-mortem.
#
# Usage:
#   . tests/e2e/common/wait-for-gateway.sh
#   wait_for_gatewayclass_accepted <namespace> <name> [timeout]
#   wait_for_gateway_programmed    <namespace> <name> [timeout]
#   wait_for_httproute_accepted    <namespace> <name> [timeout]
#   wait_for_envoy_proxy_ready     <namespace> <gateway-name> [timeout]
#   wait_for_envoy_proxy_class_ready <gatewayclass-name> [timeout]
#   wait_for_envoypatchpolicy_programmed <namespace> <name> [timeout]
#   wait_for_loadbalancer_address  <namespace> <service-name> [timeout]
#   wait_for_ratelimit_service     [timeout]
#   envoy_service_name             <namespace> <gateway-name>
#   gateway_address                <namespace> <gateway-name>

# Guard against double-include.
if [[ -n "${__WAIT_FOR_GATEWAY_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__WAIT_FOR_GATEWAY_LOADED=1

# Namespaces involved. The POC script overrides these before sourcing
# this file, so the defaults only matter when it is used standalone.
POC_NAMESPACE="${POC_NAMESPACE:-eg-poc}"
EG_NAMESPACE="${EG_NAMESPACE:-envoy-gateway-system}"

# Poll a shell condition until it succeeds or the timeout expires.
#
# Usage: wait_until <timeout-seconds> <description> <command...>
wait_until() {
    local timeout="$1"; shift
    local desc="$1"; shift
    local deadline=$(( $(date +%s) + timeout ))
    local output

    while :; do
        if output="$("$@" 2>&1)"; then
            echo "[wait] ${desc}: OK${output:+ — ${output}}"
            return 0
        fi
        if [ "$(date +%s)" -ge "$deadline" ]; then
            echo "::error::timed out after ${timeout}s waiting for ${desc}"
            [ -n "$output" ] && echo "${output}" | tail -20
            return 1
        fi
        sleep 3
    done
}

# ---------------------------------------------------------------------------
# Condition helpers
# ---------------------------------------------------------------------------

# A Gateway API condition is "true" when .status == "True".
# Returns 0 when such a condition exists, non-zero otherwise.
#
#   $1 = json (of the whole object), $2 = condition type
_gatewayapi_condition_is_true() {
    printf '%s' "$1" | jq -e --arg t "$2" '
        [ .status.conditions[]? | select(.type == $t and .status == "True") ]
        | length > 0' >/dev/null 2>&1
}

# GatewayClass: Accepted=True
_gatewayclass_accepted() {
    local ns="$1" name="$2"
    local json
    json="$(kubectl -n "$ns" get gatewayclass "$name" -o json 2>/dev/null)" || return 1
    _gatewayapi_condition_is_true "$json" "Accepted" || {
        echo "GatewayClass/${name} conditions: $(jq -c '[.status.conditions[]? | {type, status, reason, message}]' <<<"$json" 2>/dev/null)"
        return 1
    }
    echo "Accepted=True"
}

# Gateway: Programmed=True AND every listener Programmed=True
_gateway_programmed() {
    local ns="$1" name="$2"
    local json
    json="$(kubectl -n "$ns" get gateway "$name" -o json 2>/dev/null)" || return 1
    _gatewayapi_condition_is_true "$json" "Programmed" || {
        echo "Gateway/${name} conditions: $(jq -c '[.status.conditions[]? | {type, status, reason, message}]' <<<"$json" 2>/dev/null)"
        return 1
    }
    # Listener status is reported per listener; a listener that never
    # reports Programmed=True means Envoy never got the config.
    local bad
    bad="$(jq -r '
        [ .status.listeners[]?
           | select(([ .conditions[]? | select(.type == "Programmed" and .status == "True") ] | length) == 0)
           | .name ] | join(",")' <<<"$json" 2>/dev/null)"
    if [ -n "$bad" ]; then
        echo "Gateway/${name} listeners not programmed: ${bad}"
        return 1
    fi
    local addr
    addr="$(jq -r '[.status.addresses[]?.value] | join(",")' <<<"$json" 2>/dev/null)"
    echo "Programmed=True addresses=${addr:-<none>}"
}

# HTTPRoute: every parent reports Accepted=True and ResolvedRefs=True
_httproute_accepted() {
    local ns="$1" name="$2"
    local json
    json="$(kubectl -n "$ns" get httproute "$name" -o json 2>/dev/null)" || return 1
    _xroute_conditions_ok "$json" "HTTPRoute/${name}"
}

# TCPRoute: same status shape as an HTTPRoute.
_tcproute_accepted() {
    local ns="$1" name="$2"
    local json
    json="$(kubectl -n "$ns" get tcproute "$name" -o json 2>/dev/null)" || return 1
    _xroute_conditions_ok "$json" "TCPRoute/${name}"
}

# GRPCRoute / TLSRoute: same status shape again.
#
# $1 is the *resource* name as kubectl knows it (grpcroute, tlsroute),
# not the kind in camel case — `kubectl get grpc` does not exist.
_xroute_accepted() {
    local kind="$1" ns="$2" name="$3"
    local json
    json="$(kubectl -n "$ns" get "$kind" "$name" -o json 2>/dev/null)" || {
        echo "cannot read ${kind}/${name}"
        return 1
    }
    _xroute_conditions_ok "$json" "${kind}/${name}"
}

# Shared condition check for the xRoute kinds.
_xroute_conditions_ok() {
    local json="$1" label="$2"
    local bad
    bad="$(jq -r '
        [ .status.parents[]?
           | select(([ .conditions[]? | select(.type == "Accepted" and .status == "True") ] | length) == 0
                   or ([ .conditions[]? | select(.type == "ResolvedRefs" and .status == "True") ] | length) == 0)
           | .controllerName ] | join(",")' <<<"$json" 2>/dev/null)"
    if [ -n "$bad" ]; then
        echo "${label} not accepted by: ${bad} — $(jq -c '[.status.parents[]?.conditions[]? | {type, status, reason, message}]' <<<"$json" 2>/dev/null)"
        return 1
    fi
    echo "Accepted=True ResolvedRefs=True"
}

# EnvoyPatchPolicy: the policy status has a different shape than the
# Gateway API resources — the conditions live under
# status.ancestors[].conditions[], one entry per ancestor (here: the
# Gateway the patch is attached to).
#
# Programmed=True with reason "Programmed" means the patch was applied
# to the xDS resource it named. A reason of "ResourceNotFound" means
# Envoy Gateway could not find that resource — usually a wrong name,
# which is the failure mode this case has to be able to tell apart
# from "the patch did nothing".
_envoypatchpolicy_programmed() {
    local ns="$1" name="$2"
    local json
    json="$(kubectl -n "$ns" get envoypatchpolicy "$name" -o json 2>/dev/null)" || return 1
    local bad
    bad="$(jq -r '
        [ .status.ancestors[]?.conditions[]?
           | select(.type == "Programmed" and .status != "True")
           | "\(.reason): \(.message)" ] | join(" | ")' <<<"$json" 2>/dev/null)"
    if [ -n "$bad" ]; then
        echo "EnvoyPatchPolicy/${name}: ${bad}"
        return 1
    fi
    local ok
    ok="$(jq -r '
        [ .status.ancestors[]?.conditions[]?
           | select(.type == "Programmed" and .status == "True") ] | length' <<<"$json" 2>/dev/null)"
    if [ "${ok:-0}" -eq 0 ]; then
        echo "EnvoyPatchPolicy/${name}: no Programmed condition yet"
        return 1
    fi
    echo "Programmed=True"
}

# Envoy proxy fleet: the Deployment created by Envoy Gateway must have at
# least one ready replica.
#
# The Deployment lives in the namespace where Envoy Gateway puts its
# proxy infrastructure — see envoy_proxy_namespace().
_envoy_proxy_ready() {
    local gw="$1"
    local ns deploy
    ns="$(envoy_proxy_namespace "$gw")" || {
        echo "no Envoy proxy Deployment found for gateway ${gw}"
        return 1
    }
    deploy="$(kubectl -n "$ns" get deploy -l gateway.envoyproxy.io/owning-gateway-name="$gw" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "$deploy" ] || { echo "no Envoy proxy Deployment for gateway ${gw}"; return 1; }
    local ready
    ready="$(kubectl -n "$ns" get deploy "$deploy" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)"
    [ "${ready:-0}" -ge 1 ] || { echo "Deployment/${ns}/${deploy} readyReplicas=${ready:-0}"; return 1; }
    echo "Deployment/${ns}/${deploy} readyReplicas=${ready}"
}

# The proxy fleet of a *merged* GatewayClass: one Deployment for all
# the Gateways of the class, so it is found by the class and not by a
# Gateway.
_envoy_class_proxy_ready() {
    local cls="$1"
    local ref deploy ns ready
    ref="$(envoy_class_deployment_ref "${cls}")" || {
        echo "no Envoy proxy Deployment for the merged GatewayClass ${cls}"
        return 1
    }
    # The reference carries the namespace and the name. kubectl wants
    # them apart: a name that still has the namespace in it is not
    # found at all — the read comes back empty and the wait would
    # never end, even though the fleet is ready.
    ns="${ref%%/*}"
    deploy="${ref##*/}"
    ready="$(kubectl -n "$ns" get deploy "$deploy" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)"
    [ "${ready:-0}" -ge 1 ] || { echo "Deployment/${ns}/${deploy} readyReplicas=${ready:-0}"; return 1; }
    echo "Deployment/${ns}/${deploy} readyReplicas=${ready}"
}

# LoadBalancer address assigned to a Service (k3s ServiceLB fills this in
# once the svclb DaemonSet is scheduled on the node).
_loadbalancer_address() {
    local ns="$1" svc="$2"
    local ip
    ip="$(kubectl -n "$ns" get svc "$svc" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)"
    [ -n "$ip" ] || { echo "Service/${svc} has no loadBalancer address yet"; return 1; }
    echo "$ip"
}

# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

wait_for_gatewayclass_accepted() {
    local ns="$1" name="$2" timeout="${3:-180}"
    wait_until "$timeout" "GatewayClass/${name} accepted" _gatewayclass_accepted "$ns" "$name"
}

wait_for_gateway_programmed() {
    local ns="$1" name="$2" timeout="${3:-300}"
    wait_until "$timeout" "Gateway/${name} programmed" _gateway_programmed "$ns" "$name"
}

wait_for_httproute_accepted() {
    local ns="$1" name="$2" timeout="${3:-180}"
    wait_until "$timeout" "HTTPRoute/${name} accepted" _httproute_accepted "$ns" "$name"
}

wait_for_tcproute_accepted() {
    local ns="$1" name="$2" timeout="${3:-180}"
    wait_until "$timeout" "TCPRoute/${name} accepted" _tcproute_accepted "$ns" "$name"
}

# GRPCRoute / TLSRoute.
wait_for_xroute_accepted() {
    local kind="$1" ns="$2" name="$3" timeout="${4:-180}"
    wait_until "$timeout" "${kind}/${name} accepted" _xroute_accepted "$kind" "$ns" "$name"
}

wait_for_envoy_proxy_ready() {
    local gw="$1" timeout="${2:-300}"
    wait_until "$timeout" "Envoy proxy fleet for gateway/${gw} ready" _envoy_proxy_ready "$gw"
}

wait_for_envoy_proxy_class_ready() {
    local cls="$1" timeout="${2:-300}"
    wait_until "$timeout" "Envoy proxy fleet for the merged class/${cls} ready" \
        _envoy_class_proxy_ready "$cls"
}

wait_for_envoypatchpolicy_programmed() {
    local ns="$1" name="$2" timeout="${3:-120}"
    wait_until "$timeout" "EnvoyPatchPolicy/${name} programmed" _envoypatchpolicy_programmed "$ns" "$name"
}

wait_for_loadbalancer_address() {
    local ns="$1" svc="$2" timeout="${3:-180}"
    wait_until "$timeout" "Service/${svc} load balancer address" _loadbalancer_address "$ns" "$svc"
}

# The rate limit service of Envoy Gateway — the counterpart of the
# local rate limit filter: the proxies ask *it*, and it keeps the
# counters of the global rate limit in Redis.
#
# The service is deployed with the control plane, but it is not ready
# before the Redis it talks to exists — and the Redis of the POC is
# applied with the manifests, after the control plane.
_ratelimit_service_ready() {
    local deployment="$1"
    kubectl -n "$EG_NAMESPACE" get deployment "${deployment}" \
        -o jsonpath='{.status.availableReplicas}' 2>/dev/null | grep -q '[1-9]'
}

wait_for_ratelimit_service() {
    local timeout="${1:-300}" deployment
    deployment="$(kubectl -n "$EG_NAMESPACE" get deployments \
        -o jsonpath='{.items[*].metadata.name}' 2>/dev/null |
        tr ' ' '\n' | grep -i ratelimit | head -1)"
    if [ -z "${deployment}" ]; then
        echo "::error::no rate limit deployment in ${EG_NAMESPACE} — the global rate limit cannot work"
        return 1
    fi
    wait_until "$timeout" "the rate limit service (deployment/${deployment}) ready" \
        _ratelimit_service_ready "${deployment}"
}

# Namespace in which Envoy Gateway created the proxy infrastructure of a
# Gateway.
#
# This is NOT the Gateway's namespace by default: Envoy Gateway puts the
# proxy Deployment and Service into its own controller namespace
# (envoy-gateway-system) unless the "GatewayNamespace" deploy mode is
# enabled. Both are probed so the POC keeps working either way.
envoy_proxy_namespace() {
    local gw="$1"
    local ns
    for ns in "$POC_NAMESPACE" "$EG_NAMESPACE"; do
        if [ -n "$(kubectl -n "$ns" get svc \
            -l "gateway.envoyproxy.io/owning-gateway-name=$gw" \
            -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)" ]; then
            echo "$ns"
            return 0
        fi
    done
    return 1
}

# "<namespace>/<name>" of the Service Envoy Gateway creates for a
# Gateway. The name carries a hash suffix, so it is discovered by label
# rather than hard-coded.
envoy_service_ref() {
    local gw="$1"
    local ns name
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    name="$(kubectl -n "$ns" get svc \
        -l "gateway.envoyproxy.io/owning-gateway-name=$gw" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "$name" ] || return 1
    echo "${ns}/${name}"
}

# "<namespace>/<name>" of the Envoy proxy Pod serving a Gateway.
envoy_pod_ref() {
    local gw="$1"
    local ns pod
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    pod="$(kubectl -n "$ns" get pods \
        -l "gateway.envoyproxy.io/owning-gateway-name=$gw" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "$pod" ] || return 1
    echo "${ns}/${pod}"
}

# Name of the Service Envoy Gateway creates for a Gateway.
envoy_service_name() {
    local gw="$1"
    local ref
    ref="$(envoy_service_ref "$gw")" || return 1
    echo "${ref#*/}"
}

# ---------------------------------------------------------------------------
# Merged GatewayClasses
#
# With `EnvoyProxy.spec.mergeGateways` all the Gateways of a
# GatewayClass share one proxy fleet. The resources of that fleet carry
# the *class* and not a single Gateway, so they are found by the class
# label — and, if that label is missing, by the name they get:
# envoy-<class>-<hash>.
# ---------------------------------------------------------------------------

# "<namespace>/<name>" of the Service of a merged GatewayClass.
envoy_class_service_ref() {
    local cls="$1" ns name
    for ns in "$POC_NAMESPACE" "$EG_NAMESPACE"; do
        name="$(kubectl -n "$ns" get svc \
            -l "gateway.envoyproxy.io/owning-gatewayclass=${cls}" \
            -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
        [ -n "${name}" ] && { echo "${ns}/${name}"; return 0; }
        name="$(kubectl -n "$ns" get svc -o name 2>/dev/null |
            grep -E "/envoy-${cls}-[0-9a-zA-Z]{6,}$" | head -1 | cut -d/ -f2)"
        [ -n "${name}" ] && { echo "${ns}/${name}"; return 0; }
    done
    return 1
}

# Namespace of the proxy fleet of a merged GatewayClass.
envoy_class_proxy_namespace() {
    local ref
    ref="$(envoy_class_service_ref "$1")" || return 1
    echo "${ref%%/*}"
}

# "<namespace>/<name>" of the Deployment of a merged GatewayClass.
envoy_class_deployment_ref() {
    local cls="$1" ns name
    ns="$(envoy_class_proxy_namespace "${cls}")" || return 1
    name="$(kubectl -n "$ns" get deploy \
        -l "gateway.envoyproxy.io/owning-gatewayclass=${cls}" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "${name}" ] || name="$(kubectl -n "$ns" get deploy -o name 2>/dev/null |
        grep -E "/envoy-${cls}-[0-9a-zA-Z]{6,}$" | head -1 | cut -d/ -f2)"
    [ -n "${name}" ] || return 1
    echo "${ns}/${name}"
}

# How many Envoy Deployments belong to a merged GatewayClass. One, if
# the Gateways really share a fleet.
envoy_class_deployment_count() {
    local cls="$1" ns count
    ns="$(envoy_class_proxy_namespace "${cls}")" || { echo 0; return 1; }
    count="$(kubectl -n "$ns" get deploy \
        -l "gateway.envoyproxy.io/owning-gatewayclass=${cls}" \
        -o name 2>/dev/null | grep -c .)"
    if [ "${count}" -eq 0 ]; then
        count="$(kubectl -n "$ns" get deploy -o name 2>/dev/null |
            grep -cE "/envoy-${cls}-[0-9a-zA-Z]{6,}$")"
    fi
    echo "${count}"
}

# Address clients outside the cluster should use.
#
# Priority:
#   1. the LoadBalancer address reported by k3s ServiceLB
#   2. the node's InternalIP (ServiceLB binds the host port on every
#      node, so the node IP always works even if the LB status is slow)
gateway_address() {
    local gw="$1"
    local ref ns svc ip node_ip
    ref="$(envoy_service_ref "$gw")" || return 1
    ns="${ref%%/*}"
    svc="${ref#*/}"
    ip="$(kubectl -n "$ns" get svc "$svc" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)"
    [ -n "$ip" ] && { echo "$ip"; return 0; }
    node_ip="$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null)"
    [ -n "$node_ip" ] && { echo "$node_ip"; return 0; }
    return 1
}
