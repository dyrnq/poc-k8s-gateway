#!/usr/bin/env bash
#
# tests/e2e/common/install-helm.sh
#
# Installs a pinned Helm release into ~/.local/bin (no sudo required),
# so the Envoy Gateway POC works both on a GitHub runner and on a
# developer machine that has no Helm installed.
#
# GitHub's ubuntu-latest image ships Helm, but the version drifts with
# the image refresh; installing the pinned release keeps the OCI pull
# and the `--wait` behaviour identical everywhere.
#
# Usage:
#   . tests/e2e/common/install-helm.sh
#   install_helm [version]
#
#   # defaults: v3.22.1

# Guard against double-include.
if [[ -n "${__INSTALL_HELM_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__INSTALL_HELM_LOADED=1

HELM_VERSION="${HELM_VERSION:-v3.22.1}"

install_helm() {
    local version="${1:-$HELM_VERSION}"
    local arch
    local dest="${HOME}/.local/bin"

    case "$(uname -m)" in
        x86_64)  arch="amd64" ;;
        aarch64) arch="arm64" ;;
        *)
            echo "::error::unsupported architecture for helm: $(uname -m)"
            return 1
            ;;
    esac

    # Already present with the pinned version? Nothing to do.
    if command -v helm >/dev/null 2>&1 &&
       helm version --short 2>/dev/null | grep -q "${version#v}"; then
        echo "helm ${version} already installed"
        return 0
    fi

    mkdir -p "$dest"
    local tarball="helm-${version}-linux-${arch}.tar.gz"
    local tmp
    tmp="$(mktemp -d)"
    echo "installing helm ${version} (${arch}) into ${dest}"
    curl -fsSL --retry 3 --retry-delay 5 \
        "https://get.helm.sh/${tarball}" -o "${tmp}/${tarball}"
    tar -xzf "${tmp}/${tarball}" -C "${tmp}"
    install -m 0755 "${tmp}/linux-${arch}/helm" "${dest}/helm"
    rm -rf "$tmp"

    export PATH="${dest}:${PATH}"
    helm version --short
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    install_helm "${1:-$HELM_VERSION}"
fi
