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
                --set deployment.replicas=1; then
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

    # Apply the Envoy Gateway CRD bundle from the release.
    #
    # The published chart ships most of the Envoy Gateway CRDs, but the
    # v1.10.1 chart is missing the HTTPRouteFilter one — applying an
    # HTTPRouteFilter then fails with "no matches for kind". The
    # release asset is the authoritative CRD set for that release and
    # applying it is idempotent, so it fills the gap and repairs any
    # other one.
    echo "=== applying the Envoy Gateway CRD bundle ==="
    curl -fsSL --retry 3 --retry-delay 5 \
        "https://github.com/envoyproxy/gateway/releases/download/${version}/envoy-gateway-crds.yaml" |
        kubectl apply --server-side --force-conflicts -f - >/dev/null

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
        crd/backendtrafficpolicies.gateway.envoyproxy.io

    kubectl --namespace "$namespace" get pods -o wide
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    install_envoy_gateway "${1:-$EG_VERSION}" "${2:-$EG_NAMESPACE}"
fi
