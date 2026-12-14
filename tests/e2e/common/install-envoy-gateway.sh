#!/usr/bin/env bash
#
# tests/e2e/common/install-envoy-gateway.sh
#
# Installs Envoy Gateway (the control plane) into a k3s cluster and
# waits until it is ready to reconcile Gateway API objects.
#
# Install method: the official Helm chart, pulled from the OCI registry
#
#   oci://docker.io/envoyproxy/gateway-helm
#
# The chart ships two kinds of CRDs under its `crds/` directory:
#   * Gateway API CRDs (experimental channel — a superset of standard)
#   * Envoy Gateway CRDs (EnvoyProxy, BackendTrafficPolicy, ...)
#
# Helm only installs `crds/` content on *install* (never on upgrade),
# which is fine here: the cluster is created fresh by the k3s step.
#
# Usage:
#   . tests/e2e/common/install-envoy-gateway.sh
#   install_envoy_gateway [version] [namespace]
#
#   # defaults: version=$EG_VERSION (v1.10.1), namespace=envoy-gateway-system
#
# Environment:
#   EG_INSTALL_METHOD    helm (default) | yaml
#                       yaml applies the release manifest instead of the
#                       Helm chart — same content, no OCI registry.

# Guard against double-include.
if [[ -n "${__INSTALL_ENVOY_GATEWAY_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__INSTALL_ENVOY_GATEWAY_LOADED=1

EG_VERSION="${EG_VERSION:-v1.10.1}"
EG_NAMESPACE="${EG_NAMESPACE:-envoy-gateway-system}"
EG_CHART="oci://docker.io/envoyproxy/gateway-helm"

# ---------------------------------------------------------------------------
# Gateway API schema
# ---------------------------------------------------------------------------
#
# The API server rejects a manifest that carries a field its schema does
# not know ("strict decoding error: unknown field ..."), and the POC uses
# a field that only exists in the *experimental* Gateway API channel:
# HTTPRoute.spec.rules[].sessionPersistence.
#
# Helm installs the Gateway API CRDs from the chart's crds/ directory,
# which Helm only touches on install — so what the API server ends up
# serving is not guaranteed to be the channel the POC needs. A cluster
# that serves the standard channel answers every other manifest fine and
# rejects only the one with the experimental field, which is a very
# confusing way to fail. So check the served schema before the POC
# applies anything.

# Channel (standard / experimental) the Gateway API CRDs in the chart
# carry. Printed as a diagnostic: it says what the chart intends to
# install, the check below says what the cluster actually serves.
_gatewayapi_chart_channel() {
    local namespace="$1"
    helm show crds eg --namespace "$namespace" 2>/dev/null \
        | grep -E 'gateway\.networking\.k8s\.io/(channel|bundle-version)' \
        | sed 's/^ *//' | sort -u
}

# 0 when the served HTTPRoute v1 schema knows sessionPersistence.
_gatewayapi_schema_has_session_persistence() {
    local t
    t="$(kubectl get crd httproutes.gateway.networking.k8s.io \
        -o jsonpath='{.spec.versions[?(@.name=="v1")].schema.openAPIV3Schema.properties.spec.properties.rules.items.properties.sessionPersistence.type}' \
        2>/dev/null)"
    [ -n "$t" ]
}

# Re-apply the Gateway API CRDs that ship with the chart.
#
# The chart installs a "safe-upgrades" ValidatingAdmissionPolicy that
# refuses experimental CRDs on top of standard ones — exactly the repair
# wanted here, so the policy goes first. It is a guard rail for real
# upgrades; this cluster is thrown away after the run.
_repair_gatewayapi_crds() {
    local namespace="$1"
    echo "=== re-applying the Gateway API CRDs from the chart ==="
    kubectl delete validatingadmissionpolicy safe-upgrades.gateway.networking.k8s.io \
        --ignore-not-found
    kubectl delete validatingadmissionpolicybinding safe-upgrades.gateway.networking.k8s.io \
        --ignore-not-found
    helm show crds eg --namespace "$namespace" \
        | kubectl apply --server-side --force-conflicts -f -
    kubectl wait --timeout=2m --for=condition=Established \
        crd/httproutes.gateway.networking.k8s.io
}

# Make sure the cluster serves a Gateway API schema the POC can use:
# wait for it, and repair the CRDs if it never shows up.
ensure_gatewayapi_schema() {
    local namespace="$1"
    local wait_s="${EG_SCHEMA_WAIT:-60}"
    local waited=0

    echo "=== Gateway API CRDs in the chart ==="
    _gatewayapi_chart_channel "$namespace" || true

    while [ "$waited" -lt "$wait_s" ]; do
        if _gatewayapi_schema_has_session_persistence; then
            echo "=== served HTTPRoute schema knows sessionPersistence ==="
            return 0
        fi
        sleep 3
        waited=$(( waited + 3 ))
    done

    echo "::warning::the served HTTPRoute schema does not know sessionPersistence"
    kubectl get crd httproutes.gateway.networking.k8s.io -o json \
        | jq -r '.metadata.annotations // {} | to_entries[] | "\(.key)=\(.value)"' 2>/dev/null || true
    _repair_gatewayapi_crds "$namespace" || return 1

    if _gatewayapi_schema_has_session_persistence; then
        echo "=== served HTTPRoute schema knows sessionPersistence (after repair) ==="
        return 0
    fi
    echo "::error::the served HTTPRoute schema still does not know sessionPersistence"
    return 1
}

install_envoy_gateway() {
    local version="${1:-$EG_VERSION}"
    local namespace="${2:-$EG_NAMESPACE}"
    local retries="${EG_INSTALL_RETRIES:-3}"
    local method="${EG_INSTALL_METHOD:-helm}"
    local i

    if [ "$method" = "helm" ]; then
        if ! command -v helm >/dev/null 2>&1; then
            echo "::error::helm not found — run 'install_helm' first"
            return 1
        fi

        for i in $(seq 1 "$retries"); do
            echo "=== installing envoy-gateway ${version} via helm (attempt $i/${retries}) ==="
            if helm upgrade --install eg "$EG_CHART" \
                --version "$version" \
                --namespace "$namespace" \
                --create-namespace \
                --wait --timeout 10m \
                --set deployment.replicas=1 \
                --set config.envoyGateway.extensionApis.enableBackend=true \
                --set config.envoyGateway.extensionApis.enableLua=true \
                --set config.envoyGateway.extensionApis.enableExtensionBackends=true; then
                break
            fi
            if [ "$i" -eq "$retries" ]; then
                echo "::error::envoy-gateway helm install failed after $retries attempts"
                helm --namespace "$namespace" get all eg 2>&1 || true
                return 1
            fi
            echo "::warning::envoy-gateway helm install attempt $i failed, retrying in 15s"
            sleep 15
        done
    else
        # Fallback path: the release manifest contains the same content
        # as the chart (control plane + Gateway API CRDs + Envoy Gateway
        # CRDs). Useful when the OCI registry is unreachable, e.g. behind
        # a mirror that does not proxy docker.io.
        echo "=== installing envoy-gateway ${version} from the release manifest ==="
        kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
        curl -fsSL --retry 3 --retry-delay 5 \
            "https://github.com/envoyproxy/gateway/releases/download/${version}/install.yaml" \
            | kubectl apply --server-side --force-conflicts -f - >/dev/null
    fi

    # The controller deployment must be Available before any Gateway API
    # object is applied, otherwise the Gateway stays un-programmed and
    # every request assertion fails for the wrong reason.
    kubectl --namespace "$namespace" wait --timeout=5m \
        deployment/envoy-gateway --for=condition=Available

    # CRDs are installed by Helm as a separate pass; wait until the API
    # server reports them Established, otherwise the first `kubectl apply`
    # of a Gateway/HTTPRoute fails with "no matches for kind".
    echo "=== waiting for Gateway API + Envoy Gateway CRDs to be established ==="
    kubectl wait --timeout=2m --for=condition=Established \
        crd/gatewayclasses.gateway.networking.k8s.io \
        crd/gateways.gateway.networking.k8s.io \
        crd/httproutes.gateway.networking.k8s.io \
        crd/referencegrants.gateway.networking.k8s.io \
        crd/envoyproxies.gateway.envoyproxy.io \
        crd/backendtrafficpolicies.gateway.envoyproxy.io \
        crd/envoyextensionpolicies.gateway.envoyproxy.io

    # Established is not the same as "usable": the CRD can be
    # Established and still serve a schema that does not know the
    # fields the POC applies.
    ensure_gatewayapi_schema "$namespace" || return 1

    kubectl --namespace "$namespace" get pods -o wide
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    install_envoy_gateway "${1:-$EG_VERSION}" "${2:-$EG_NAMESPACE}"
fi
