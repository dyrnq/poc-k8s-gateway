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
#   EG_RATELIMIT_REDIS_URL
#                       where the rate limit service finds the counters
#                       of the global rate limit (T78). The Redis of the
#                       POC lives in the POC namespace.

# Guard against double-include.
if [[ -n "${__INSTALL_ENVOY_GATEWAY_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__INSTALL_ENVOY_GATEWAY_LOADED=1

EG_VERSION="${EG_VERSION:-v1.10.1}"
EG_NAMESPACE="${EG_NAMESPACE:-envoy-gateway-system}"
EG_CHART="oci://docker.io/envoyproxy/gateway-helm"

# Where the rate limit service finds the counters of the *global* rate
# limit (T78). The Redis of the POC lives in the POC namespace; the
# service runs in the Envoy Gateway namespace and reaches it by name.
EG_RATELIMIT_REDIS_URL="${EG_RATELIMIT_REDIS_URL:-redis.eg-poc.svc.cluster.local:6379}"

# ---------------------------------------------------------------------------
# Gateway API schema
# ---------------------------------------------------------------------------
#
# The API server rejects a manifest that carries a field its schema does
# not know ("strict decoding error: unknown field ..."), and the POC uses
# a field that only exists in the *experimental* Gateway API channel:
# HTTPRoute.spec.rules[].sessionPersistence.
#
# A cluster that serves the standard channel answers every other manifest
# fine and rejects only the one with the experimental field — a very
# confusing way to fail. So check the served schema before the POC
# applies anything, and say what went wrong if it is not the channel the
# POC needs.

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

# Make sure the cluster serves a Gateway API schema the POC can use.
#
# The usual suspect is k3s' bundled Traefik: its chart carries the Gateway
# API *standard* channel CRDs, and Helm skips CRDs that already exist —
# so if that install lands first, the Envoy Gateway chart finds the
# httproutes CRD already there and leaves the standard schema in place.
# The k3s install disables Traefik for exactly that reason; this check
# is what turns that race into a readable error instead of a rejected
# manifest 65 tests later.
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

    echo "::error::the served HTTPRoute schema does not know sessionPersistence"
    echo "::error::the cluster serves the Gateway API standard channel — something installed the standard CRDs before the Envoy Gateway chart did"
    kubectl get crd httproutes.gateway.networking.k8s.io -o json \
        | jq -r '.metadata.annotations // {} | to_entries[] | "\(.key)=\(.value)"' 2>/dev/null || true
    return 1
}

# ---------------------------------------------------------------------------
# Rate limit backend
# ---------------------------------------------------------------------------
#
# The *global* rate limit (T78) is not a filter inside Envoy: the
# proxies ask a rate limit service, which keeps the counters in Redis.
# Envoy Gateway deploys that service itself, but the store behind it
# has to be provided — without it the service cannot answer and the
# rate limit does not work.
#
# The helm install passes this as a value
# (`--set config.envoyGateway.rateLimit.backend....`); the release
# manifest carries the config in a ConfigMap, which has to be patched
# and the control plane restarted.

# Point the rate limit service at Redis.
#
# Only used by the release-manifest install path — the helm install
# passes the flags as values.
#
# Usage: configure_ratelimit_backend <namespace> <redis-url>
configure_ratelimit_backend() {
    local namespace="$1" url="$2" current block
    current="$(kubectl -n "$namespace" get configmap envoy-gateway-config \
        -o jsonpath='{.data.envoy-gateway\.yaml}' 2>/dev/null)" || {
        echo "::error::cannot read configmap/envoy-gateway-config in ${namespace}"
        return 1
    }
    [ -n "$current" ] || {
        echo "::error::configmap/envoy-gateway-config in ${namespace} carries no config"
        return 1
    }

    block="rateLimit:
  backend:
    type: Redis
    redis:
      url: ${url}"

    if grep -q '^rateLimit:' <<<"${current}"; then
        # Replace the existing section (top-level key up to the next one).
        current="$(awk -v block="${block}" '
            /^rateLimit:/ { print block; skip = 1; next }
            skip && /^[a-zA-Z]/ { skip = 0 }
            skip { next }
            { print }' <<<"${current}")"
    else
        current="${current}"$'\n'"${block}"
    fi

    kubectl -n "$namespace" patch configmap envoy-gateway-config --type=merge \
        -p "$(jq -n --arg v "${current}" '{"data":{"envoy-gateway.yaml":$v}}')" >/dev/null

    kubectl -n "$namespace" rollout restart deployment/envoy-gateway
    kubectl -n "$namespace" rollout status deployment/envoy-gateway --timeout=5m
}

# ---------------------------------------------------------------------------
# Extension APIs
# ---------------------------------------------------------------------------
#
# A few of Envoy Gateway's extension APIs are off by default and have to
# be switched on in the control plane configuration:
#
#   * enableBackend           — the Backend CRD
#   * enableLua               — Lua filters in an EnvoyExtensionPolicy
#   * enableExtensionBackends — the backends those Lua filters call
#   * enableEnvoyPatchPolicy  — the EnvoyPatchPolicy (T66)
#   * enableSDSSecretRef      — certificates from an external SDS server (T67)
#
# The helm install passes them as values
# (`--set config.envoyGateway.extensionApis....`); the release manifest
# carries the config in a ConfigMap, which has to be patched and the
# control plane restarted.

# Switch extension APIs on in the EnvoyGateway config the control plane
# reads.
#
# Only used by the release-manifest install path — the helm install
# passes the flags as values. The config lives in a ConfigMap and the
# control plane reads it at startup, hence the restart.
#
# Usage: enable_extension_apis <namespace> <flag>...
enable_extension_apis() {
    local namespace="$1"; shift
    local current flag block=""
    current="$(kubectl -n "$namespace" get configmap envoy-gateway-config \
        -o jsonpath='{.data.envoy-gateway\.yaml}' 2>/dev/null)" || {
        echo "::error::cannot read configmap/envoy-gateway-config in ${namespace}"
        return 1
    }
    [ -n "$current" ] || {
        echo "::error::configmap/envoy-gateway-config in ${namespace} carries no config"
        return 1
    }

    for flag in "$@"; do
        if ! grep -q "${flag}" <<<"${current}"; then
            block+="  ${flag}: true"$'\n'
        fi
    done

    if [ -n "$block" ]; then
        if grep -q '^extensionApis:' <<<"${current}"; then
            # A section with other keys (or the default `extensionApis: {}`
            # — the spelling of "no extension API is enabled"): add ours
            # next to them.
            current="$(awk -v block="${block}" '
                /^extensionApis: *\{\}$/ {
                    print "extensionApis:"
                    printf "%s", block
                    next
                }
                /^extensionApis:/ {
                    print
                    printf "%s", block
                    next
                }
                { print }' <<<"${current}")"
        else
            current="${current}"$'\n'"extensionApis:"$'\n'"${block}"
        fi

        kubectl -n "$namespace" patch configmap envoy-gateway-config --type=merge \
            -p "$(jq -n --arg v "${current}" '{"data":{"envoy-gateway.yaml":$v}}')" >/dev/null
    fi

    kubectl -n "$namespace" rollout restart deployment/envoy-gateway
    kubectl -n "$namespace" rollout status deployment/envoy-gateway --timeout=5m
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
                --set config.envoyGateway.extensionApis.enableExtensionBackends=true \
                --set config.envoyGateway.extensionApis.enableEnvoyPatchPolicy=true \
                --set config.envoyGateway.extensionApis.enableSDSSecretRef=true \
                --set config.envoyGateway.rateLimit.backend.type=Redis \
                --set config.envoyGateway.rateLimit.backend.redis.url="${EG_RATELIMIT_REDIS_URL}"; then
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
        # The manifest ships the default EnvoyGateway config, and the
        # extension APIs are off in it (see enable_extension_apis).
        enable_extension_apis "$namespace" \
            enableEnvoyPatchPolicy \
            enableSDSSecretRef || return 1
        # The global rate limit needs a store for its counters (T78).
        configure_ratelimit_backend "$namespace" "$EG_RATELIMIT_REDIS_URL" || return 1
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
