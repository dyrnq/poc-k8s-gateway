#!/usr/bin/env bash
#
# tests/e2e/common/install-k3s.sh
#
# Shared k3s installer for the Envoy Gateway POC workflow.
#
# Adapted from mntrs' tests/e2e/common/install-k3s.sh. The differences:
#   - mntrs also needs FUSE (/dev/fuse) for its CSI nodeplugin; the
#     gateway POC only needs a plain Kubernetes cluster, so no kernel
#     module / device node handling here.
#   - The k3s version is taken as an explicit argument (3rd positional)
#     so the GitHub Action and the local runner stay in sync.
#
# Writes the kubeconfig to BOTH <kubeconfig> and ~/.kube/config so
# callers can use either (the workflow uses --kubeconfig, the local
# runner uses the default context).
#
# Usage:
#   bash tests/e2e/common/install-k3s.sh [retries] [kubeconfig-path] [k3s-version]
#   # defaults: 3 retries, /tmp/kubeconfig, v1.36.5+k3s1

# Guard against double-include.
if [[ -n "${__INSTALL_K3S_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
__INSTALL_K3S_LOADED=1

# The k3s version is pinned on purpose.
#
# `get.k3s.io` installs the floating `stable` channel by default, which
# makes a CI result depend on *when* the workflow ran rather than on the
# commit under test. The stable channel moves every few weeks and a
# surprise bump (new kubelet, new containerd, new CNI) can break the
# pod-level network paths this POC depends on (ServiceLB host ports,
# pod-to-service traffic inside the cluster).
#
# v1.36.5+k3s1 is the same pin mntrs uses for its k3s-backed jobs, so
# both projects stay on a cluster version that is known to work in
# this environment.
#
# Override with the 3rd argument (or K3S_VERSION) when bumping
# deliberately.
K3S_VERSION="${K3S_VERSION:-v1.36.5+k3s1}"

install_k3s() {
    local retries="${1:-3}"
    local kubeconfig="${2:-/tmp/kubeconfig}"
    local version="${3:-$K3S_VERSION}"
    local i

    if command -v k3s >/dev/null 2>&1 && k3s --version 2>/dev/null | grep -q "${version#v}"; then
        echo "k3s ${version} already installed — skipping installer"
    else
        # Traefik is k3s' built-in ingress controller and the POC does
        # not need it — Envoy Gateway is the ingress under test. It has
        # to go for a second reason: k3s installs Traefik's "traefik-crd"
        # chart, and the only CRD in the Traefik chart is the Gateway API
        # *standard* channel (crds/gateway-standard-install.yaml). k3s
        # applies that chart in the background as soon as the cluster is
        # up, and Helm skips CRDs that already exist — so whichever
        # install lands first owns the httproutes CRD. The Envoy Gateway
        # chart ships the *experimental* channel, and the POC uses an
        # experimental-only field (HTTPRoute.spec.rules[]
        # .sessionPersistence), so losing that race makes the API server
        # reject the T57 manifest with "strict decoding error: unknown
        # field".
        #
        # get.k3s.io reads INSTALL_K3S_EXEC from the environment and puts
        # it into the systemd unit.
        #
        # The Pod limit is raised on purpose: k3s lets a node hold 110
        # Pods, and this POC needs more than that. Every case that has
        # a Gateway of its own brings an Envoy Deployment and a Service
        # with it (a LoadBalancer Service takes an svclb Pod as well),
        # and there are around forty backend Deployments on top of
        # that. The limit was reached in the CI run of 2026-12-19: the
        # Pod of the admission control case stayed Pending with "Too
        # many pods", the Gateway never got programmed ("NoResources —
        # Envoy replicas unavailable"), and the setup step timed out
        # after 300 seconds without a single assertion.
        #
        # The number is not a resource question: the Pods of this POC
        # are tiny (the Envoy ones ask for 20m of CPU and 128Mi), it
        # is the *count* that ran out.
        #
        # The flag of the kubelet is "max-pods" (the kubelet's own
        # reference: "Number of Pods that can run on this Kubelet",
        # the default is 110). It used to be written "maximum-pods" in
        # this script, and k3s never came up: the kubelet rejects a
        # flag it does not know, and the kubelet runs inside the k3s
        # server process — so the API server never started either
        # (the CI run of 2026-12-19 failed with "connection refused"
        # on 127.0.0.1:6443 eight seconds after systemd started k3s).
        export INSTALL_K3S_EXEC="server --disable=traefik --kubelet-arg=max-pods=500"
        # get.k3s.io reads INSTALL_K3S_VERSION from the environment and
        # installs exactly that version rather than whatever `stable`
        # currently points at.
        export INSTALL_K3S_VERSION="${version}"
        for i in $(seq 1 "$retries"); do
            echo "k3s install attempt $i (version ${version})..."
            if curl -sfL --retry 3 --retry-delay 5 https://get.k3s.io | sh -; then
                break
            fi
            if [ "$i" -eq "$retries" ]; then
                echo "::error::k3s install failed after $retries attempts"
                return 1
            fi
            echo "::warning::k3s install attempt $i failed, retrying in 10s"
            sleep 10
        done
    fi

    sudo mkdir -p /root/.kube "$(dirname "$kubeconfig")"
    sudo cp /etc/rancher/k3s/k3s.yaml "$kubeconfig"
    sudo chown "$(id -u)":"$(id -g)" "$kubeconfig"
    # Mirror to ~/.kube/config only if different from primary path
    # (a caller may pass '~/.kube/config' as $kubeconfig — that would
    # cp to itself). mkdir -p WITHOUT sudo keeps ~/.kube user-owned so
    # the user-mode `cp` works.
    if [ "$kubeconfig" != "$HOME/.kube/config" ]; then
        mkdir -p ~/.kube
        cp "$kubeconfig" ~/.kube/config
    fi

    # The API server needs a moment after systemd says k3s started:
    # "kubectl wait" gives up at once when the connection is refused,
    # and a cluster that is still coming up is not a broken cluster.
    for i in $(seq 1 60); do
        if kubectl --kubeconfig "$kubeconfig" get --raw /readyz >/dev/null 2>&1; then
            break
        fi
        sleep 2
    done

    # The node has to be Ready before any manifest is applied — a NotReady
    # node means the CNI is still converging and every subsequent
    # "connection refused" would be a false negative for the POC.
    kubectl --kubeconfig "$kubeconfig" wait --for=condition=Ready node --all --timeout=180s
}

# Direct invocation dispatch (when not sourced).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    install_k3s "${1:-3}" "${2:-/tmp/kubeconfig}" "${3:-$K3S_VERSION}"
fi
