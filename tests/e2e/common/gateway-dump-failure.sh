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
    _dump "events.txt" kubectl -n "$ns" get events --sort-by=.lastTimestamp

    # Envoy proxy logs — the actual reason a request failed (upstream
    # connection refused, TLS handshake error, no healthy upstream).
    #
    # The proxy fleet lives in the namespace where Envoy Gateway put its
    # infrastructure (the controller namespace by default), which is not
    # necessarily the namespace of the Gateway — look in both.
    local envoy_ns="" envoy_pods="" pod ns
    for ns in "$ns" "$eg_ns"; do
        envoy_pods="$(kubectl -n "$ns" get pods \
            -l gateway.envoyproxy.io/owning-gateway-name="$gw" \
            -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)"
        if [ -n "$envoy_pods" ]; then
            envoy_ns="$ns"
            break
        fi
    done
    # Envoy's access log is written through a buffered file sink, so the
    # last requests can still be sitting in the buffer when the dump
    # runs. Give it a moment and then take everything the pod has.
    sleep 5
    for pod in $envoy_pods; do
        _dump "envoy-${pod}.log" kubectl -n "$envoy_ns" logs "$pod" -c envoy --tail=-1
    done

    # The SDS case has a proxy fleet of its own, with the SDS server
    # running next to Envoy. Its log says whether the server came up
    # and whether it rotated the certificate; Envoy's log says whether
    # it could fetch the certificate at all.
    local sds_gw="${POC_SDS_GATEWAY:-eg-poc-sds}" sds_ns="" sds_pods=""
    for ns in "$ns" "$eg_ns"; do
        sds_pods="$(kubectl -n "$ns" get pods \
            -l gateway.envoyproxy.io/owning-gateway-name="$sds_gw" \
            -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || true)"
        if [ -n "$sds_pods" ]; then
            sds_ns="$ns"
            break
        fi
    done
    for pod in $sds_pods; do
        _dump "envoy-${pod}.log" kubectl -n "$sds_ns" logs "$pod" -c envoy --tail=-1
        _dump "sds-server-${pod}.log" kubectl -n "$sds_ns" logs "$pod" -c sds-server --tail=-1
    done

    # Envoy's own view of the configuration it was given (routes,
    # clusters, listeners). Fetched through the admin endpoint via a
    # port-forward so no in-container tooling is required.
    local envoy_pod
    envoy_pod="$(echo "$envoy_pods" | awk '{print $1}')"
    if [ -n "$envoy_pod" ]; then
        echo
        echo "=== envoy-config-dump.json ==="
        kubectl -n "$envoy_ns" port-forward "pod/${envoy_pod}" 19000:19000 >/dev/null 2>&1 &
        local pf_pid=$!
        sleep 3
        # include_eds adds the resolved endpoints of every cluster —
        # without them a post-mortem cannot tell which pod a route
        # actually pointed at.
        curl -fsS --max-time 20 "http://127.0.0.1:19000/config_dump?include_eds" \
            > "${out_dir}/envoy-config-dump.json" 2>&1 || true
        head -c 20000 "${out_dir}/envoy-config-dump.json" 2>/dev/null
        kill "$pf_pid" >/dev/null 2>&1 || true
        wait "$pf_pid" >/dev/null 2>&1 || true
    fi

    echo
    echo "=== dump written to ${out_dir} ==="
    ls -la "$out_dir"
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    gateway_dump_failure "$@"
fi
