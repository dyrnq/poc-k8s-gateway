#!/usr/bin/env bash
#
# scripts/run-poc.sh
#
# Run the Envoy Gateway POC on the current machine.
#
# The script drives exactly the same code path as the GitHub Actions
# workflow (.github/workflows/envoy-gateway-poc.yml) — the k3s step is
# the only difference: locally you usually already have a cluster, so
# it is optional.
#
# Usage:
#   scripts/run-poc.sh [options]
#
# Options:
#   --install-k3s        install a throwaway k3s cluster first (needs root)
#   --kubeconfig PATH    kubeconfig to use (default: $KUBECONFIG or ~/.kube/config)
#   --eg-version VER     Envoy Gateway version (default: v1.10.1)
#   --keep               do not uninstall Envoy Gateway / delete the namespace
#   -h, --help           this help
#
# Examples:
#   # against an existing cluster
#   scripts/run-poc.sh
#
#   # throwaway cluster on this machine
#   sudo -E scripts/run-poc.sh --install-k3s

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

INSTALL_K3S=0
KEEP=0
KUBECONFIG_PATH="${KUBECONFIG:-${HOME}/.kube/config}"
EG_VERSION="${EG_VERSION:-v1.10.1}"
EG_NAMESPACE="${EG_NAMESPACE:-envoy-gateway-system}"
POC_NAMESPACE="${POC_NAMESPACE:-eg-poc}"

usage() {
    sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --install-k3s)   INSTALL_K3S=1; shift ;;
        --keep)          KEEP=1; shift ;;
        --kubeconfig)    KUBECONFIG_PATH="$2"; shift 2 ;;
        --eg-version)    EG_VERSION="$2"; shift 2 ;;
        -h|--help)       usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage; exit 2 ;;
    esac
done

export KUBECONFIG="${KUBECONFIG_PATH}"
export EG_VERSION EG_NAMESPACE POC_NAMESPACE

# shellcheck source=../tests/e2e/common/install-k3s.sh
. "${REPO_ROOT}/tests/e2e/common/install-k3s.sh"
# shellcheck source=../tests/e2e/common/install-helm.sh
. "${REPO_ROOT}/tests/e2e/common/install-helm.sh"
# shellcheck source=../tests/e2e/common/install-envoy-gateway.sh
. "${REPO_ROOT}/tests/e2e/common/install-envoy-gateway.sh"
# shellcheck source=../tests/e2e/common/ci-cleanup.sh
. "${REPO_ROOT}/tests/e2e/common/ci-cleanup.sh"

for bin in kubectl openssl; do
    if ! command -v "$bin" >/dev/null 2>&1; then
        echo "::error::${bin} is required but not installed"
        exit 1
    fi
done

if [ "$INSTALL_K3S" = "1" ]; then
    echo "=== installing k3s ==="
    install_k3s 3 /tmp/kubeconfig || exit 1
    export KUBECONFIG=/tmp/kubeconfig
fi

if ! kubectl cluster-info >/dev/null 2>&1; then
    echo "::error::no reachable cluster (kubeconfig: ${KUBECONFIG})"
    echo "        install one with --install-k3s or point --kubeconfig at a running cluster"
    exit 1
fi

echo "=== cluster ==="
kubectl cluster-info
kubectl get nodes -o wide

echo "=== helm ==="
install_helm || exit 1

echo "=== envoy gateway ${EG_VERSION} ==="
install_envoy_gateway "${EG_VERSION}" "${EG_NAMESPACE}" || exit 1

cleanup_all() {
    if [ "$KEEP" = "1" ]; then
        echo "=== --keep given: leaving the POC namespace and the Helm release in place ==="
        return 0
    fi
    cleanup_envoy_gateway_poc "${POC_NAMESPACE}" "${EG_NAMESPACE}"
}
trap cleanup_all EXIT

echo "=== poc ==="
bash "${REPO_ROOT}/tests/e2e/gateway/poc.sh" all
exit $?
