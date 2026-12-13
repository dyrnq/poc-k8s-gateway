#!/usr/bin/env bash
#
# tests/e2e/common/ci-cleanup.sh
#
# Cleanup helpers for the Envoy Gateway POC job. Everything is
# idempotent so the step can run with `if: always()` — a failed POC
# still has to release the cluster resources.
#
# Usage:
#   . tests/e2e/common/ci-cleanup.sh
#   cleanup_envoy_gateway_poc [namespace] [eg-namespace]

# Guard against double-include.
if [[ -n "${__CI_CLEANUP_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__CI_CLEANUP_LOADED=1

# Delete the POC namespace (backends, routes, gateway, envoy fleet).
cleanup_poc_namespace() {
    local ns="${1:-eg-poc}"
    if kubectl get namespace "$ns" >/dev/null 2>&1; then
        echo "=== deleting namespace ${ns} ==="
        kubectl delete namespace "$ns" --wait=false --timeout=120s || true
        # Give the namespace controller a moment, then force it.
        kubectl delete namespace "$ns" --wait=false --timeout=60s >/dev/null 2>&1 || true
    else
        echo "namespace ${ns} not present — nothing to delete"
    fi
}

# Uninstall the Envoy Gateway control plane (Helm release `eg`).
cleanup_envoy_gateway() {
    local eg_ns="${1:-envoy-gateway-system}"
    if command -v helm >/dev/null 2>&1 && helm status eg -n "$eg_ns" >/dev/null 2>&1; then
        echo "=== uninstalling envoy-gateway helm release ==="
        helm uninstall eg -n "$eg_ns" --timeout 5m || true
    else
        echo "helm release eg not found in ${eg_ns} — nothing to uninstall"
    fi
}

# Full cleanup: POC namespace first (so the proxy fleet disappears
# before the controller that manages it).
cleanup_envoy_gateway_poc() {
    local ns="${1:-eg-poc}"
    local eg_ns="${2:-envoy-gateway-system}"
    local shared_ns="${3:-eg-poc-shared}"
    cleanup_poc_namespace "$ns"
    # The cross-namespace case has backends in a namespace of its own.
    cleanup_poc_namespace "$shared_ns"
    cleanup_envoy_gateway "$eg_ns"
    echo "=== cleanup done ==="
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    cleanup_envoy_gateway_poc "${1:-eg-poc}" "${2:-envoy-gateway-system}" "${3:-eg-poc-shared}"
fi
