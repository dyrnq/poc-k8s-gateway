#!/usr/bin/env bash
#
# tests/e2e/gateway/poc.sh
#
# End-to-end validation of an Envoy Gateway deployment on Kubernetes.
#
# The script has two phases:
#
#   setup    — create the TLS secret, apply the manifests, wait until
#              Envoy Gateway has programmed the Gateway and the proxy
#              fleet is serving traffic.
#   validate — run the assertion matrix against the running gateway.
#
# Running it without arguments does setup + validate.
#
# Every assertion is recorded; the script keeps going after a failure
# so a single run reports *all* broken behaviours instead of only the
# first one. The exit code is 0 only when every case passed.
#
# Environment:
#   POC_NAMESPACE     namespace with the POC objects   (default: eg-poc)
#   POC_GATEWAY       Gateway name                     (default: eg-poc)
#   POC_GATEWAYCLASS  GatewayClass name                (default: eg-poc)
#   POC_CLIENT        in-cluster curl pod name         (default: poc-client)
#   EG_NAMESPACE      Envoy Gateway namespace          (default: envoy-gateway-system)
#   KUBECONFIG        kubeconfig path (optional)

set -uo pipefail

POC_NAMESPACE="${POC_NAMESPACE:-eg-poc}"
POC_GATEWAY="${POC_GATEWAY:-eg-poc}"
POC_GATEWAYCLASS="${POC_GATEWAYCLASS:-eg-poc}"
POC_ROUTE="${POC_ROUTE:-eg-poc}"
POC_ROUTE_HOST="${POC_ROUTE_HOST:-eg-poc-host}"
# The second namespace: the cross-namespace reference case. Its
# backends live there, the routes that point at them live in
# POC_NAMESPACE.
POC_SHARED_NAMESPACE="${POC_SHARED_NAMESPACE:-eg-poc-shared}"
POC_ROUTE_SHARED="${POC_ROUTE_SHARED:-eg-poc-shared-ref}"
POC_ROUTE_SHARED_DENIED="${POC_ROUTE_SHARED_DENIED:-eg-poc-shared-denied}"
POC_ROUTE_TCP="${POC_ROUTE_TCP:-eg-poc-tcp}"
POC_ROUTE_GRPC="${POC_ROUTE_GRPC:-eg-poc-grpc}"
POC_ROUTE_TLS="${POC_ROUTE_TLS:-eg-poc-tls}"
POC_CLIENT="${POC_CLIENT:-poc-client}"
POC_TCP_CLIENT="${POC_TCP_CLIENT:-poc-tcp-client}"
POC_TCP_PORT="${POC_TCP_PORT:-8443}"
POC_GRPC_PORT="${POC_GRPC_PORT:-8081}"
POC_TLS_PORT="${POC_TLS_PORT:-8444}"
# The listener that asks the client for a certificate.
POC_CLIENT_CERT_PORT="${POC_CLIENT_CERT_PORT:-8445}"
# The listener of the EnvoyPatchPolicy case and the policy that patches
# it. The listener has a route configuration of its own, so the xDS
# patch cannot leak into the traffic of the other cases.
POC_PATCH_PORT="${POC_PATCH_PORT:-8082}"
POC_PATCH_POLICY="${POC_PATCH_POLICY:-eg-poc-patch-policy}"
# The SDS case: the certificate comes from an external SDS server
# instead of from Kubernetes. It needs a Gateway of its own, because
# the SDS server has to run in the same pod as the Envoy that asks it
# for certificates.
POC_SDS_GATEWAY="${POC_SDS_GATEWAY:-eg-poc-sds}"
POC_SDS_ROUTE="${POC_SDS_ROUTE:-eg-poc-sds-route}"
POC_SDS_PORT="${POC_SDS_PORT:-8446}"
POC_SDS_SERVERNAME="${POC_SDS_SERVERNAME:-sds.example.com}"
# The local ports the certificate handshakes go through. More than one:
# a port-forward that was just killed can need a moment before its
# local port accepts a new listener.
POC_SDS_PORT_LOCAL="${POC_SDS_PORT_LOCAL:-18446}"
POC_SDS_PORT_LOCAL2="${POC_SDS_PORT_LOCAL2:-18447}"
POC_SDS_PORT_LOCAL3="${POC_SDS_PORT_LOCAL3:-18448}"
# The PROXY protocol case: a listener that speaks the PROXY protocol
# needs a Gateway of its own, because a plain HTTP request on such a
# listener is not an HTTP request any more. Two Gateways, one that
# requires the PROXY header and one that does not.
POC_PROXY_GATEWAY="${POC_PROXY_GATEWAY:-eg-poc-proxydown}"
POC_PROXY_OPT_GATEWAY="${POC_PROXY_OPT_GATEWAY:-eg-poc-proxydown-opt}"
POC_PROXY_PORT="${POC_PROXY_PORT:-8080}"
POC_PROXY_OPT_PORT="${POC_PROXY_OPT_PORT:-8083}"
POC_PROXY_ROUTE="${POC_PROXY_ROUTE:-eg-poc-proxydown}"
POC_PROXY_OPT_ROUTE="${POC_PROXY_OPT_ROUTE:-eg-poc-proxydown-opt}"
# The header case: the header settings belong to a listener, so they
# need a Gateway of their own too.
POC_HEADERS_GATEWAY="${POC_HEADERS_GATEWAY:-eg-poc-headers}"
POC_HEADERS_PORT="${POC_HEADERS_PORT:-8084}"
POC_HEADERS_ROUTE="${POC_HEADERS_ROUTE:-eg-poc-hdrs}"
POC_HEADERS_HOST_ROUTE="${POC_HEADERS_HOST_ROUTE:-eg-poc-hdrs-host}"
# The passive health check case: the outlier detection counts the
# failures per Envoy instance, so it needs a proxy fleet of its own
# with a single replica.
POC_PASSIVE_GATEWAY="${POC_PASSIVE_GATEWAY:-eg-poc-passive}"
POC_PASSIVE_PORT="${POC_PASSIVE_PORT:-8085}"
POC_BREAKER_GATEWAY="${POC_BREAKER_GATEWAY:-eg-poc-breaker}"
POC_BREAKER_PORT="${POC_BREAKER_PORT:-8086}"
# The global rate limit case: the counters are shared between all
# replicas, so it needs a proxy fleet with more than one replica.
POC_GLOBAL_GATEWAY="${POC_GLOBAL_GATEWAY:-eg-poc-global}"
POC_GLOBAL_PORT="${POC_GLOBAL_PORT:-8087}"
# The filter order case: the order of the filters is a property of the
# proxy, so it needs a Gateway of its own.
POC_FILTERORDER_GATEWAY="${POC_FILTERORDER_GATEWAY:-eg-poc-filterorder}"
POC_FILTERORDER_PORT="${POC_FILTERORDER_PORT:-8088}"
# The Lua validation case: the validation level is a property of the
# proxy as well, and the case compares two of them — so two Gateways.
POC_LUA_STRICT_GATEWAY="${POC_LUA_STRICT_GATEWAY:-eg-poc-lua-strict}"
POC_LUA_STRICT_PORT="${POC_LUA_STRICT_PORT:-8089}"
POC_LUA_INSECURE_GATEWAY="${POC_LUA_INSECURE_GATEWAY:-eg-poc-lua-insecure}"
POC_LUA_INSECURE_PORT="${POC_LUA_INSECURE_PORT:-8090}"
# The client-side timeouts: a property of the listener, so a Gateway
# of its own.
POC_CTIMEOUT_GATEWAY="${POC_CTIMEOUT_GATEWAY:-eg-poc-ctimeout}"
POC_CTIMEOUT_PORT="${POC_CTIMEOUT_PORT:-8091}"
# The connection limit: the same reason.
POC_CONNLIMIT_GATEWAY="${POC_CONNLIMIT_GATEWAY:-eg-poc-connlimit}"
POC_CONNLIMIT_PORT="${POC_CONNLIMIT_PORT:-8092}"
# The path normalization (adjacent slashes): the same reason.
POC_MERGESLASHES_GATEWAY="${POC_MERGESLASHES_GATEWAY:-eg-poc-mergeslashes}"
POC_MERGESLASHES_PORT="${POC_MERGESLASHES_PORT:-8093}"
# The :scheme of the request. One Gateway with two listeners and two
# policies (one per listener): the settings differ, everything else
# is the same.
POC_SCHEME_GATEWAY="${POC_SCHEME_GATEWAY:-eg-poc-scheme}"
POC_SCHEME_MATCH_PORT="${POC_SCHEME_MATCH_PORT:-8094}"
POC_SCHEME_PRESERVE_PORT="${POC_SCHEME_PRESERVE_PORT:-8095}"
# The x-forwarded-client-cert header. One Gateway with a plain and a
# mutual-TLS listener: the same policy, but only the second one has a
# client certificate to put into the header.
POC_XFCC_GATEWAY="${POC_XFCC_GATEWAY:-eg-poc-xfcc}"
POC_XFCC_PORT="${POC_XFCC_PORT:-8096}"
POC_XFCC_HTTPS_PORT="${POC_XFCC_HTTPS_PORT:-8097}"
# The routing type (Service or Endpoint): a property of the cluster,
# so it needs a Gateway of its own.
POC_ROUTING_GATEWAY="${POC_ROUTING_GATEWAY:-eg-poc-routing}"
POC_ROUTING_PORT="${POC_ROUTING_PORT:-8098}"
# The protocol towards the backend: also a property of the cluster.
POC_CLIENTPROTO_GATEWAY="${POC_CLIENTPROTO_GATEWAY:-eg-poc-clientproto}"
POC_CLIENTPROTO_PORT="${POC_CLIENTPROTO_PORT:-8099}"
# The preconnect policy: the counters have to be read while a request
# is in flight, so this Gateway runs Envoy with a single worker thread.
POC_PRECONNECT_GATEWAY="${POC_PRECONNECT_GATEWAY:-eg-poc-preconnect}"
POC_PRECONNECT_PORT="${POC_PRECONNECT_PORT:-8100}"
# The admission control: the filter counts the successes and the
# failures per worker thread, one thread again.
POC_ADMISSION_GATEWAY="${POC_ADMISSION_GATEWAY:-eg-poc-admission}"
POC_ADMISSION_PORT="${POC_ADMISSION_PORT:-8101}"
# The graceful shutdown: a Gateway of its own, so that its proxy Pod
# can be deleted while a request is in flight.
POC_SHUTDOWN_GATEWAY="${POC_SHUTDOWN_GATEWAY:-eg-poc-shutdown}"
POC_SHUTDOWN_PORT="${POC_SHUTDOWN_PORT:-8102}"
# The route of that Gateway: the name of its cluster is what tells the
# case that a request is in flight.
POC_SHUTDOWN_ROUTE="${POC_SHUTDOWN_ROUTE:-eg-poc-shutdown}"
# The merged Gateways: two Gateways of one class share one proxy
# fleet. The pair at the end breaks the rule on purpose — both of its
# listeners use the same port.
POC_MERGED_CLASS="${POC_MERGED_CLASS:-eg-poc-merged}"
POC_MERGED_GATEWAY_A="${POC_MERGED_GATEWAY_A:-eg-poc-merge-a}"
POC_MERGED_GATEWAY_B="${POC_MERGED_GATEWAY_B:-eg-poc-merge-b}"
POC_MERGED_DUP_GATEWAY_A="${POC_MERGED_DUP_GATEWAY_A:-eg-poc-merge-dup-a}"
POC_MERGED_DUP_GATEWAY_B="${POC_MERGED_DUP_GATEWAY_B:-eg-poc-merge-dup-b}"
POC_MERGED_PORT_A="${POC_MERGED_PORT_A:-8103}"
POC_MERGED_PORT_B="${POC_MERGED_PORT_B:-8104}"
POC_MERGED_DUP_PORT="${POC_MERGED_DUP_PORT:-8105}"
# The merged backends: two classes with the same two routes to the
# same backend — one with the setting, one without.
POC_MB_CLASS="${POC_MB_CLASS:-eg-poc-mb}"
POC_MB_GATEWAY="${POC_MB_GATEWAY:-eg-poc-mb}"
POC_MB_PORT="${POC_MB_PORT:-8106}"
POC_MB_PLAIN_CLASS="${POC_MB_PLAIN_CLASS:-eg-poc-mb-plain}"
POC_MB_PLAIN_GATEWAY="${POC_MB_PLAIN_GATEWAY:-eg-poc-mb-plain}"
POC_MB_PLAIN_PORT="${POC_MB_PLAIN_PORT:-8107}"
# The SNI the backend case asks for: a fixed name that is NOT the
# endpoint's hostname, so that the two can be told apart.
POC_SNI_NAME="${POC_SNI_NAME:-poc-sni.example.com}"
# The policy attachment case: the ClientTrafficPolicy configures a
# listener, so it needs a Gateway of its own — one that carries the
# label the policy selects by.
POC_SELECTOR_GATEWAY="${POC_SELECTOR_GATEWAY:-eg-poc-selector}"
POC_SELECTOR_PORT="${POC_SELECTOR_PORT:-8108}"
# The policy merge case: a policy that hangs on a Gateway reaches
# every route of that Gateway, so it needs a Gateway of its own —
# otherwise it would change the answers of all the other cases.
POC_MERGE_GATEWAY="${POC_MERGE_GATEWAY:-eg-poc-merge}"
POC_MERGE_PORT="${POC_MERGE_PORT:-8109}"
# The UDP route: a listener of its own, because a proxy that speaks
# UDP needs a fleet of its own — and the client of the case is a pod
# inside the cluster, so the fleet does not need a LoadBalancer.
POC_UDP_GATEWAY="${POC_UDP_GATEWAY:-eg-poc-udp}"
POC_UDP_PORT="${POC_UDP_PORT:-8110}"
POC_UDP_ROUTE="${POC_UDP_ROUTE:-eg-poc-udp}"
# The security policy on a UDP route: a Gateway of its own with two UDP
# listeners (8111 — a policy that works, 8112 — a policy the control
# plane rejects), and a client Pod of its own.
POC_UDP_POLICY_GATEWAY="${POC_UDP_POLICY_GATEWAY:-eg-poc-udp-policy}"
POC_UDP_POLICY_PORT="${POC_UDP_POLICY_PORT:-8111}"
POC_UDP_POLICY_L4_PORT="${POC_UDP_POLICY_L4_PORT:-8112}"
POC_UDP_POLICY_ROUTE="${POC_UDP_POLICY_ROUTE:-eg-poc-udp-policy}"
POC_UDP_POLICY_ROUTE_L4="${POC_UDP_POLICY_ROUTE_L4:-eg-poc-udp-policy-l4}"
POC_UDP_POLICY_AUTHZ="${POC_UDP_POLICY_AUTHZ:-eg-poc-udp-policy-authz}"
POC_UDP_POLICY_AUTHZ_L4="${POC_UDP_POLICY_AUTHZ_L4:-eg-poc-udp-policy-authz-l4}"
POC_UDP_POLICY_CLIENT="${POC_UDP_POLICY_CLIENT:-poc-udp-policy-client}"
# The weight case: one route on the main gateway, four rules, four
# corners of the weight.
POC_WEIGHT_ROUTE="${POC_WEIGHT_ROUTE:-eg-poc-weight}"
# The rule order case: a gateway of its own, because
# preserveRouteOrder is a data plane setting — the main gateway's
# EnvoyProxy must not carry it, or there is nothing to compare.
POC_ORDER_GATEWAY="${POC_ORDER_GATEWAY:-eg-poc-order}"
POC_ORDER_PORT="${POC_ORDER_PORT:-8111}"
POC_ORDER_ROUTE="${POC_ORDER_ROUTE:-eg-poc-order}"
POC_ORDER_ROUTE_DEFAULT="${POC_ORDER_ROUTE_DEFAULT:-eg-poc-order-default}"
# The compression case: the compressor of Envoy is one filter per
# listener (T119), and Envoy has one filter per algorithm — so the
# lists with a different order need listeners of their own. The
# threshold below the floor of Envoy gets a Gateway of its own: a
# configuration that Envoy refuses must not take the other listeners
# with it.
POC_COMPRESS_GATEWAY="${POC_COMPRESS_GATEWAY:-eg-poc-compress}"
POC_COMPRESS_PORT="${POC_COMPRESS_PORT:-8113}"
POC_COMPRESS_GZIP_PORT="${POC_COMPRESS_GZIP_PORT:-8114}"
POC_COMPRESS_MIN_GATEWAY="${POC_COMPRESS_MIN_GATEWAY:-eg-poc-compress-min}"
POC_COMPRESS_MIN_PORT="${POC_COMPRESS_MIN_PORT:-8115}"
# The header mutations: the policy is attached to a listener, so the
# case needs a Gateway of its own.
POC_MUTATIONS_GATEWAY="${POC_MUTATIONS_GATEWAY:-eg-poc-hdr-mutations}"
POC_MUTATIONS_PORT="${POC_MUTATIONS_PORT:-8120}"
POC_MUTATIONS_ROUTE="${POC_MUTATIONS_ROUTE:-eg-poc-hdr-mutations}"
# The HTTP/3 advertisement: the `alt-svc` header the Gateway sends to
# its clients, and the one of a backend that must not reach them.
#
# Three listeners on one Gateway — the advertisement is a property of
# the listener:
#
#   http3      the policy says nothing else → the listener port
#   http3port  the policy names a port     → that port
#   plain      no policy at all            → no advertisement
POC_HTTP3_GATEWAY="${POC_HTTP3_GATEWAY:-eg-poc-http3}"
POC_HTTP3_PORT="${POC_HTTP3_PORT:-8453}"
POC_HTTP3_ADVERTISED_LISTENER_PORT="${POC_HTTP3_ADVERTISED_LISTENER_PORT:-8454}"
POC_HTTP3_ADVERTISED_PORT="${POC_HTTP3_ADVERTISED_PORT:-443}"
POC_HTTP3_PLAIN_PORT="${POC_HTTP3_PLAIN_PORT:-8455}"
POC_HTTP3_ROUTE="${POC_HTTP3_ROUTE:-eg-poc-http3}"
POC_HTTP3_ALT_ROUTE="${POC_HTTP3_ALT_ROUTE:-eg-poc-http3-alt}"
# The names of the Envoy clusters of the two routes. Envoy Gateway
# names a cluster after the route it belongs to:
# "httproute/<namespace>/<route>/rule/<n>".
POC_HTTP3_CLUSTER="${POC_HTTP3_CLUSTER:-httproute/${POC_NAMESPACE}/${POC_HTTP3_ROUTE}/rule/0}"
POC_HTTP3_CLUSTER_ALT="${POC_HTTP3_CLUSTER_ALT:-httproute/${POC_NAMESPACE}/${POC_HTTP3_ALT_ROUTE}/rule/0}"
# The port the backend that advertises HTTP/3 names in its own `alt-svc`
# header. It is the targetPort of the Service — the port the gateway
# dials — because an advertisement of another port is not recorded at
# all.
POC_HTTP3_BACKEND_PORT="${POC_HTTP3_BACKEND_PORT:-8443}"
# The routes of the case where HTTP/3 stays off. Every one of them
# carries a BackendTrafficPolicy that asks for HTTP/3 and gets a
# warning instead — the route and the policy have the same name.
POC_HTTP3_OFF_NOTLS="${POC_HTTP3_OFF_NOTLS:-eg-poc-http3-off-notls}"
POC_HTTP3_OFF_SKIP="${POC_HTTP3_OFF_SKIP:-eg-poc-http3-off-skip}"
POC_HTTP3_OFF_H2C="${POC_HTTP3_OFF_H2C:-eg-poc-http3-off-h2c}"
POC_HTTP3_OFF_H2C_SERVICE="${POC_HTTP3_OFF_H2C_SERVICE:-eg-poc-http3-off-h2c-service}"
# The routes of the case where the CORS of the standard API meets the
# CORS of a SecurityPolicy. The route with both of them and the
# policy on it have different names; the control route and the policy
# on it have the same one.
POC_CORS_STANDARD_ROUTE="${POC_CORS_STANDARD_ROUTE:-eg-poc-cors-standard}"
POC_CORS_BOTH_ROUTE="${POC_CORS_BOTH_ROUTE:-eg-poc-cors-both}"
POC_CORS_BOTH_POLICY="${POC_CORS_BOTH_POLICY:-eg-poc-cors-both-policy}"
POC_CORS_POLICY_ROUTE="${POC_CORS_POLICY_ROUTE:-eg-poc-cors-policy}"
POC_CORS_POLICY="${POC_CORS_POLICY:-eg-poc-cors-policy}"
# The origins of the two configurations. Every field of them is
# different, so a header of the answer says which one the gateway
# used.
POC_CORS_STD_ORIGIN="${POC_CORS_STD_ORIGIN:-https://std.example.com}"
POC_CORS_POLICY_ORIGIN="${POC_CORS_POLICY_ORIGIN:-https://policy.example.com}"
# The names of the Envoy clusters of the timeout routes. Envoy Gateway
# names a cluster after the route it belongs to:
# "httproute/<namespace>/<route>/rule/<n>".
#
# Only the two routes of the backend timeout are needed by name: the
# counters of the other ones are not asserted.
POC_CLUSTER_TIMEOUT_BACKEND="httproute/${POC_NAMESPACE}/eg-poc-timeout-backend/rule/0"
POC_CLUSTER_TIMEOUT_RETRY="httproute/${POC_NAMESPACE}/eg-poc-timeout-backend/rule/1"
# The active health check: two routes on the main gateway, one with an
# HTTP probe and one with a TCP probe. The case reads the counters of
# both clusters — the names are nearly the same, so they are spelled
# out here.
POC_CLUSTER_HC_HTTP="httproute/${POC_NAMESPACE}/eg-poc-active-health-check/rule/0"
POC_CLUSTER_HC_TCP="httproute/${POC_NAMESPACE}/eg-poc-active-health-check-tcp/rule/0"
# The filter of the stats endpoint, for the two clusters at once. The
# filter of the admin endpoint is a regular expression that has to
# match the whole name of the stat, so it has to stop at the point the
# two names have in common: the name of the TCP cluster carries a
# "-tcp" between the route and the rule.
POC_CLUSTER_HC_FILTER="cluster.httproute/${POC_NAMESPACE}/eg-poc-active-health-check"
# The paths of the two routes. They are siblings on purpose: a prefix
# of one of them would be caught by the other route.
POC_HC_HTTP_PATH="${POC_HC_HTTP_PATH:-/health/http}"
POC_HC_TCP_PATH="${POC_HC_TCP_PATH:-/health/tcp}"
# The port of the admin endpoint of a proxy pod, when the port-forward
# to it is kept open (the health check case samples the counters every
# few hundred milliseconds).
POC_ADMIN_PORT="${POC_ADMIN_PORT:-19900}"
# How often the access-log helper looks for the entry of a request
# before it gives up. The log of the proxy is buffered, so the entry
# may take a moment to show up.
POC_ACCESS_LOG_TRIES="${POC_ACCESS_LOG_TRIES:-10}"
POC_TLS_HOSTNAME="${POC_TLS_HOSTNAME:-tls.example.com}"
POC_GRPC_IMAGE="${POC_GRPC_IMAGE:-fullstorydev/grpcurl:latest}"
POC_GRPC_PROBE="${POC_GRPC_PROBE:-grpc-probe}"
POC_BASIC_AUTH_USER="${POC_BASIC_AUTH_USER:-poc-user}"
POC_BASIC_AUTH_PASSWORD="${POC_BASIC_AUTH_PASSWORD:-poc-pass}"
POC_BASIC_AUTH_SECRET="${POC_BASIC_AUTH_SECRET:-eg-poc-htpasswd}"
# Where the mTLS certificates are kept on the runner. The files are
# copied into the client pod so the test can talk to the backend
# directly — that separates "the backend rejects the handshake" from
# "the gateway does not present the client certificate".
POC_MTLS_CERT_DIR="${POC_MTLS_CERT_DIR:-/tmp/eg-poc-mtls-certs}"
# The API key client of the apiKeyAuth case. The Secret holds one
# entry per client: the key is the client id, the value is the API
# key.
POC_API_KEY_CLIENT="${POC_API_KEY_CLIENT:-poc-client}"
# Where the JWT material of the jwt case is kept on the runner: the
# signing keys, the JWKS and the tokens. The keys are credentials, so
# they are generated at test time and never committed.
POC_JWT_DIR="${POC_JWT_DIR:-/tmp/eg-poc-jwt}"
POC_JWT_KEY_ID="${POC_JWT_KEY_ID:-poc-jwt-key}"
POC_JWT_ISSUER="${POC_JWT_ISSUER:-https://poc.issuer.local}"
POC_JWT_AUDIENCE="${POC_JWT_AUDIENCE:-poc-audience}"
POC_JWT_SUBJECT="${POC_JWT_SUBJECT:-poc-subject}"
EG_NAMESPACE="${EG_NAMESPACE:-envoy-gateway-system}"

# Filled in by the setup phase: the API key and the two JWT tokens of
# the authentication cases.
POC_API_KEY=""
POC_JWT_TOKEN=""
POC_JWT_BAD_TOKEN=""

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFESTS_DIR="${SCRIPT_DIR}/manifests"

# shellcheck source=../common/wait-for-gateway.sh
. "${SCRIPT_DIR}/../common/wait-for-gateway.sh"

# ---------------------------------------------------------------------------
# Test framework
# ---------------------------------------------------------------------------

PASS_COUNT=0
FAIL_COUNT=0
RESULTS=()

record() {
    local status="$1" name="$2" detail="${3:-}"
    if [ "$status" = "PASS" ]; then
        PASS_COUNT=$((PASS_COUNT + 1))
        RESULTS+=("PASS  ${name}${detail:+ — ${detail}}")
        echo "  ✅ ${name}${detail:+ — ${detail}}"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        RESULTS+=("FAIL  ${name}${detail:+ — ${detail}}")
        echo "  ❌ ${name}${detail:+ — ${detail}}"
    fi
}

# run_case <name> <function> [args...]
run_case() {
    local name="$1"; shift
    echo
    echo "--- ${name} ---"
    local output
    output="$("$@" 2>&1)"
    local rc=$?
    echo "${output}" | sed 's/^/    /'
    if [ $rc -eq 0 ]; then
        record PASS "$name"
    else
        record FAIL "$name" "$(echo "${output}" | tail -1)"
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Request helpers
# ---------------------------------------------------------------------------

REQ_CODE=""
REQ_BODY=""
REQ_ERROR=""

# Marker used to split the response body from the status code.
#
# `curl -w` appends the status code to the body; the marker keeps the
# two apart even when the body is empty or contains newlines.
#
# The marker must NOT contain a "%": curl's -w treats "%%" as an
# escaped percent sign and writes a single "%", which would silently
# change the marker and break the split.
CODE_MARKER="__EGPOC_CODE__"

# In-cluster request through the gateway Service (kube-proxy path).
#
# Usage: gw_request <url> [curl args...]
gw_request() {
    local url="$1"; shift
    local err out
    err="$(mktemp)"
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -w $'\n'"${CODE_MARKER}"'%{http_code}' "$@" "$url" 2>"${err}")"
    REQ_ERROR="$(cat "${err}")"
    rm -f "${err}"
    _split_response "$out"
}

# Request from the runner itself, through the k3s ServiceLB host port.
#
# Usage: ext_request <url> [curl args...]
ext_request() {
    local url="$1"; shift
    local err out
    err="$(mktemp)"
    out="$(curl -sS --max-time 15 -w $'\n'"${CODE_MARKER}"'%{http_code}' "$@" "$url" 2>"${err}")"
    REQ_ERROR="$(cat "${err}")"
    rm -f "${err}"
    _split_response "$out"
}

# Split a raw curl response into REQ_CODE / REQ_BODY.
_split_response() {
    local raw="$1"
    REQ_CODE="$(printf '%s' "${raw}" | sed -n "s/.*${CODE_MARKER}\([0-9]\{3\}\)\$/\1/p")"
    REQ_BODY="$(printf '%s' "${raw}" | sed "s/${CODE_MARKER}[0-9]\{3\}\$//")"
    [ -n "$REQ_CODE" ] || REQ_CODE="000"
}

# Response headers only (used for the Location header of a redirect).
#
# Usage: gw_response_headers <url> [curl args...]
gw_response_headers() {
    local url="$1"; shift
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -D - -o /dev/null "$@" "$url" 2>/dev/null
}

# The response headers *and* the status code.
#
# `gw_response_headers` throws the status code away. A case that reads
# a header needs both: the header of an error page would not prove
# anything, and the code is what says whether the request got that far.
#
# The status code is behind the marker, the headers in front of it.
#
# Usage: gw_headers_and_code <url> [curl args...]
gw_headers_and_code() {
    local url="$1"; shift
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 20 -D - -o /dev/null \
        -w $'\n'"${CODE_MARKER}"'%{http_code}' "$@" "$url" 2>/dev/null
}

# The ports the `alt-svc` headers of a response name.
#
# The header looks like `alt-svc: h3=":8453"; ma=86400` — the port is
# the one in the quotes. A response without such a header has no port
# at all, and a response with two of them has two (one per line).
#
# The digits are taken from behind the `h3="` and not from the whole
# token: the `3` of the protocol name is not a port.
#
# Usage: alt_svc_ports <response headers>
alt_svc_ports() {
    printf '%s\n' "$1" | grep -i '^alt-svc:' |
        grep -oE 'h3="?:?[0-9]+"' | sed -E 's/^h3="?:?//; s/"$//' || true
}

# The status code and the `alt-svc` ports of one response.
#
# The two belong together: the header of an error page proves nothing,
# and a request that never got an answer has no header at all.
#
# ALT_SVC_PORTS holds one port per line. A response can carry more
# than one — a Gateway that advertises HTTP/3 and a backend that
# advertises it too would be two — and the case has to see both.
#
# Usage: alt_svc_of <url> [curl args...]
alt_svc_of() {
    local url="$1"; shift
    local raw headers
    raw="$(gw_headers_and_code "${url}" "$@")"
    headers="${raw%${CODE_MARKER}*}"
    ALT_SVC_CODE="${raw##*${CODE_MARKER}}"
    ALT_SVC_PORTS="$(alt_svc_ports "${headers}")"
}

# Does the list of ports name one port?
#
# Usage: alt_svc_has_port <ports> <port>
alt_svc_has_port() {
    printf '%s\n' "$1" | grep -qx -- "$2"
}

# The value of one header of a response.
#
# The headers of a response are the lines of a block of text, one per
# line, and the name of the header is followed by a colon and the
# value. The value is what is left after the colon — with the spaces
# around it and the carriage return at the end of the line taken off.
#
# A response without the header has no value at all: the helper
# answers with an empty string.
#
# Usage: header_value <response headers> <header name>
header_value() {
    printf '%s\n' "$1" | grep -i "^$2:" | tail -1 |
        sed -E 's/^[^:]*:[[:space:]]*//; s/\r$//'
}

# The name of the alt-svc cache of a cluster.
#
# A cluster that speaks HTTP/3 to its backends gets an `auto_config`
# with an alt-svc cache in it — the place where the advertisement of
# the backend is recorded. A cluster that does not has no cache at all,
# and the helper answers with an empty string.
#
# The name of the cache is the name of the Service the backend runs
# behind, plus a hash of it — the name says nothing about the ports.
#
# Usage: cluster_alt_svc_cache <config-dump> <cluster name>
cluster_alt_svc_cache() {
    printf '%s' "$1" | jq -r --arg c "$2" '
        [ .configs[]?
          | select(.["@type"]? | test("ClustersConfigDump"))
          | .dynamic_active_clusters[]?
          | select(.cluster.name? == $c)
          | .cluster.typed_extension_protocol_options
          | .["envoy.extensions.upstreams.http.v3.HttpProtocolOptions"].auto_config
          | .alternate_protocols_cache_options.name ] | .[0] // ""' 2>/dev/null
}

# One field of the echo backend's answer.
#
# The backend answers "key=value key=value ..." on a single line, so a
# field is read by splitting the line on spaces. A value may contain
# "=", so everything after the *first* "=" is the value.
#
# A field that the backend did not get is empty — that is the answer
# as well, and the caller decides whether it is the expected one.
#
# Usage: echo_hdr_field <body> <name>
echo_hdr_field() {
    local body="$1" name="$2" value
    value="$(printf '%s\n' "${body}" | tr ' ' '\n' | grep -E "^${name}=" | head -1 | cut -d= -f2-)" || true
    printf '%s' "${value}"
}

# A raw HTTP request, written by hand.
#
# curl always sends a request in one go. To make the gateway wait for
# the *rest* of a request — for the headers that do not arrive or for
# a body that stops halfway — the request has to be written in
# pieces, and the only way to do that is a socket. socat writes it and
# prints whatever the gateway answers.
#
# The "\r\n" in the request are written by printf (%b), so the request
# can be given on one line.
#
# Usage: tcp_request <host> <port> <raw-request> [hold-seconds] [idle-timeout]
#
#   hold-seconds: how long the connection is kept open after the
#                 request was written. 0 closes it right away, which
#                 is what a request without "Connection: close" wants
#                 when the answer is expected immediately.
#   idle-timeout: how long socat waits for data before it gives up on
#                 the connection (its -T). It has to be longer than
#                 the time the connection is supposed to stay open —
#                 otherwise socat closes it while the test still
#                 counts it as open.
tcp_request() {
    local host="$1" port="$2" request="$3" hold="${4:-0}" idle="${5:-20}"
    # The caller may hand in "host:port" (that is how the gateway URL
    # is built); the address below needs the host on its own.
    host="${host%%:*}"
    if [ "${hold}" -gt 0 ]; then
        kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
            sh -c "{ printf '%b' '${request}'; sleep ${hold}; } | socat -T${idle} - TCP:${host}:${port}" 2>&1
    else
        kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
            sh -c "printf '%b' '${request}' | socat -T${idle} - TCP:${host}:${port}" 2>&1
    fi
}

# The value of a counter from the output of the Envoy admin endpoint.
#
# Usage: stat_value <stats-output> <stat-name>
stat_value() {
    local out="$1" name="$2" value
    value="$(printf '%s\n' "${out}" | grep -E "\.${name}:" | head -1 |
        awk -F': ' '{print $NF}')"
    printf '%s' "${value:-0}"
}

# The value of a counter of the HTTP listener on a port.
#
# Envoy keeps the counters of a connection manager under the name of
# its listener — the protocol and the port — and the admin and the
# readiness listeners keep counters of their own. A lookup that does
# not name the listener reads the wrong one: the admin listener comes
# first, so `stat_value` finds its counter and not the one of the
# Gateway.
#
# Usage: stat_value_of_listener <stats-output> <port> <counter>
stat_value_of_listener() {
    local out="$1" port="$2" name="$3" value
    value="$(printf '%s\n' "${out}" | grep -E "^http\.http-${port}\.${name}:" | head -1 |
        awk -F': ' '{print $NF}')"
    printf '%s' "${value:-0}"
}

# The sum of a counter, over every pod of the fleet.
#
# The replicas share the configuration but not the counters, and a
# request may well have landed on the other replica — so the counters
# of all of them have to be added up. The name is the whole stat name
# (the cluster and the counter), because two routes may well carry the
# same counter.
#
# Usage: stat_sum <stats-output> <stat-name>
stat_sum() {
    local out="$1" name="$2" total=0 value
    while IFS= read -r line; do
        value="${line##*: }"
        case "${value}" in
            ''|*[!0-9]*) continue ;;
        esac
        total=$((total + value))
    done < <(printf '%s\n' "${out}" | grep -F "${name}:")
    printf '%s' "${total}"
}

# An Envoy route of the config dump, as JSON.
#
# Envoy Gateway names its routes "httproute/<namespace>/<route>/rule/<n>/match/<m>/*",
# so a fragment of that name is enough to pick one route out of the
# dump. The route object carries the match of the route, the action
# (the cluster, the timeouts) and the direct response — a route with
# a direct response has no action at all.
#
# Usage: envoy_route <config-dump> <name-fragment>
envoy_route() {
    local dump="$1" name="$2"
    printf '%s' "${dump}" | jq -c --arg n "${name}" '
        [ .. | objects
          | select(.name? | type == "string" and contains($n))
          | select(.match? != null) ] | .[0] // empty' 2>/dev/null
}

# Count the answers of a request loop: one line per request, the body
# and the status code of the request ("backend-v1|200").
#
# The result is in three variables:
#
#   RESP_V1       the requests that the first backend answered
#   RESP_V2       the requests that the second backend answered
#   RESP_BAD      the requests that answered with anything else — a
#                 status code that is not 200, or a body of neither
#                 backend
#   RESP_BAD_LINE the first of them, for the message of the case
#
# The status code is part of the line on purpose: a request that never
# reached a backend (a 500 with an empty body, for instance) would
# otherwise be counted as nothing at all.
count_responses() {
    local out="$1" line code body
    RESP_V1=0
    RESP_V2=0
    RESP_BAD=0
    RESP_BAD_LINE=""
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        code="${line##*|}"
        body="${line%%|*}"
        if [ "$code" != "200" ]; then
            RESP_BAD=$((RESP_BAD + 1))
            [ -z "${RESP_BAD_LINE}" ] && RESP_BAD_LINE="${line}"
            continue
        fi
        case "$body" in
            *backend-v1*) RESP_V1=$((RESP_V1 + 1)) ;;
            *backend-v2*) RESP_V2=$((RESP_V2 + 1)) ;;
            *)
                RESP_BAD=$((RESP_BAD + 1))
                [ -z "${RESP_BAD_LINE}" ] && RESP_BAD_LINE="${line}"
                ;;
        esac
    done <<< "$out"
}

# An admin endpoint of a proxy pod, kept open.
#
# The cases that watch a counter need a sample every few hundred
# milliseconds: a port-forward per sample costs seconds, and the
# windows the health check case is after are seconds wide (the probe
# interval of the policy).
#
# Usage:
#   admin_open [gateway]   → sets ADMIN_PORT
#   admin_get <path>       → the answer of the endpoint
#   admin_close             → closes the port-forward
admin_open() {
    local gw="${1:-$POC_GATEWAY}" ns pod port j
    local i=0
    ns="$(envoy_proxy_namespace "${gw}")" || return 1
    admin_close
    for pod in $(live_fleet_pods "${ns}" \
        "gateway.envoyproxy.io/owning-gateway-name=${gw}"); do
        i=$((i + 1))
        port=$((POC_ADMIN_PORT + i))
        kubectl -n "${ns}" port-forward "pod/${pod}" "${port}:19000" \
            >/dev/null 2>&1 &
        ADMIN_PF_PID=$!
        for j in $(seq 1 20); do
            # The probe runs in a subshell: bash reports a refused
            # connection itself, and that message would show up in the
            # log every time — the port-forward is simply not up yet.
            if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
                break
            fi
            sleep 1
        done
        ADMIN_PORT="${port}"
        if admin_get "/stats" >/dev/null 2>&1; then
            return 0
        fi
        admin_close
    done
    return 1
}

# The answer of the admin endpoint that admin_open connected to.
admin_get() {
    [ -n "${ADMIN_PORT:-}" ] || return 1
    curl -sS --max-time 10 "http://127.0.0.1:${ADMIN_PORT}${1}" 2>/dev/null
}

# Close the port-forward of admin_open.
admin_close() {
    if [ -n "${ADMIN_PF_PID:-}" ]; then
        kill "${ADMIN_PF_PID}" >/dev/null 2>&1 || true
        wait "${ADMIN_PF_PID}" >/dev/null 2>&1 || true
        ADMIN_PF_PID=""
    fi
    ADMIN_PORT=""
}

# The counters of the two health checked clusters.
#
# The stats of the admin endpoint carry the counters of every cluster of
# the proxy, and the names of the two clusters of this case are nearly
# the same: "eg-poc-active-health-check" is a prefix of
# "eg-poc-active-health-check-tcp". The names are matched in full, so
# the numbers of one cluster never land in the numbers of the other.
#
# Usage: hc_counters <stats-text>
# Sets:
#   HC_HTTP_ATTEMPT         the probes the HTTP checker made
#   HC_HTTP_SUCCESS         the probes that answered with an accepted status
#   HC_HTTP_FAILURE         the probes that failed
#   HC_HTTP_NETWORK_FAILURE the probes that failed without an answer
#   HC_HTTP_HEALTHY         the hosts of the cluster that are in the pool
#   HC_HTTP_TOTAL           the hosts of the cluster
#   HC_HTTP_EXCLUDED        the hosts the outlier detection excluded
#   HC_HTTP_UPSTREAM_RQ     the requests the cluster answered
#   HC_TCP_ATTEMPT, HC_TCP_SUCCESS, HC_TCP_FAILURE, HC_TCP_HEALTHY
#   HC_TCP_UPSTREAM_RQ
hc_counters() {
    local stats="$1"
    HC_HTTP_ATTEMPT="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.health_check.attempt")"
    HC_HTTP_SUCCESS="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.health_check.success")"
    HC_HTTP_FAILURE="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.health_check.failure")"
    HC_HTTP_NETWORK_FAILURE="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.health_check.network_failure")"
    HC_HTTP_HEALTHY="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.membership_healthy")"
    HC_HTTP_TOTAL="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.membership_total")"
    HC_HTTP_EXCLUDED="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.membership_excluded")"
    HC_HTTP_UPSTREAM_RQ="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_HTTP}.upstream_rq_total")"
    HC_TCP_ATTEMPT="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_TCP}.health_check.attempt")"
    HC_TCP_SUCCESS="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_TCP}.health_check.success")"
    HC_TCP_FAILURE="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_TCP}.health_check.failure")"
    HC_TCP_HEALTHY="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_TCP}.membership_healthy")"
    HC_TCP_UPSTREAM_RQ="$(stat_sum "${stats}" "cluster.${POC_CLUSTER_HC_TCP}.upstream_rq_total")"
}

# One sample of the counters of the health checked clusters.
hc_sample() {
    hc_counters "$(admin_get "/stats?filter=${POC_CLUSTER_HC_FILTER}")"
}

# The answer of the backend of the active health check case.
#
# The backend is a socat whose answer is put together by a shell
# command, and that command reads the request: a request to
# "/control/break" leaves a marker file behind, and every answer after
# it is a 302. The host is not replaced and its address does not
# change — only its answer does. That matters: a host that is
# replaced by another one gets a fresh set of counters, and the
# thresholds cannot be watched any more.
#
# The answer of the control request says what the backend does now:
# a 302 when it is broken, a 200 when it is healthy. The slow one
# answers late, but late is not what this check is about.
#
# Usage: health_backend <url> broken|slow|healthy
health_backend() {
    local url="$1" what="$2" path
    case "${what}" in
        broken) path="${POC_HC_HTTP_PATH}/control/break" ;;
        slow) path="${POC_HC_HTTP_PATH}/control/slow" ;;
        healthy) path="${POC_HC_HTTP_PATH}/control/heal" ;;
        *)
            echo "unknown answer: ${what}"
            return 1
            ;;
    esac
    gw_request "${url}${path}" >/dev/null || {
        echo "the control request to ${path} did not come back"
        return 1
    }
    case "${what}" in
        broken) [ "${REQ_CODE}" = "302" ] ;;
        *) [ "${REQ_CODE}" = "200" ] ;;
    esac || {
        echo "the backend answered with ${REQ_CODE} after the ${what} request"
        return 1
    }
    return 0
}

# A request to the gateway, with the time it took.
#
# The time is curl's own: the wall clock around `kubectl exec` would
# also count the time it takes to talk to the pod.
#
# Usage: gw_request_timed <url> [curl args...]
# Sets REQ_CODE and REQ_MILLIS.
gw_request_timed() {
    local url="$1"; shift
    local out
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 30 -o /dev/null -w '%{http_code} %{time_total}' "$@" "$url" 2>/dev/null)"
    REQ_CODE="${out%% *}"
    REQ_MILLIS="$(awk -v t="${out##* }" 'BEGIN { printf "%d", t * 1000 }' 2>/dev/null)"
    [ -n "${REQ_MILLIS}" ] || REQ_MILLIS=0
}

# A raw request that is written by hand, with the time the answer took.
#
# The request can stop halfway: the headers say there are 100 bytes of
# body, but only ten of them are ever sent. The connection is kept
# open for a while, so the gateway sees a request whose headers are
# complete and whose body is not.
#
# The answer of the gateway arrives while the client is still holding
# the connection open, and the seconds it took are reported back.
#
# Usage: tcp_request_timed <host> <port> <raw-request> [hold-seconds] [idle-timeout]
# Sets REQ_CODE, REQ_SECS and REQ_BODY.
tcp_request_timed() {
    local host="$1" port="$2" request="$3" hold="${4:-0}" idle="${5:-20}"
    local tmp start end
    tmp="$(mktemp)"
    start="$(date +%s)"
    tcp_request "${host}" "${port}" "${request}" "${hold}" "${idle}" >"${tmp}" 2>&1 &
    local pid=$!
    # The answer shows up in the output as soon as the gateway sends
    # it — socat hands the bytes over as they arrive.
    local i
    for i in $(seq 1 25); do
        if grep -q "HTTP/1.1 " "${tmp}" 2>/dev/null; then
            break
        fi
        sleep 1
    done
    end="$(date +%s)"
    kill "${pid}" >/dev/null 2>&1 || true
    wait "${pid}" >/dev/null 2>&1 || true
    REQ_CODE="$(grep -o "HTTP/1.1 [0-9]\{3\}" "${tmp}" | head -1 |
        awk '{print $2}')"
    REQ_SECS="$((end - start))"
    REQ_BODY="$(cat "${tmp}")"
    rm -f "${tmp}"
}


# The pods of a fleet that are not going away.
#
# A pod that is being deleted keeps its admin endpoint for as long as
# it drains, and it does not serve the requests any more — asking it
# tells how the fleet looked before, not how it looks now.
#
# Usage: live_fleet_pods <namespace> <label-selector>
live_fleet_pods() {
    local ns="$1" selector="$2"
    kubectl -n "$ns" get pods -l "${selector}" -o json 2>/dev/null |
        jq -r '.items[]? | select(.metadata.deletionTimestamp == null) | .metadata.name' \
        2>/dev/null
}

# Read a path from the admin endpoint of the first proxy pod that
# answers.
#
# The replicas of a fleet share one configuration, so one of them is
# enough to look at a config dump.
#
# Usage: envoy_admin_fetch <path> [gateway]
envoy_admin_fetch() {
    local path="$1" gw="${2:-$POC_GATEWAY}"
    local ns
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    envoy_admin_fetch_fleet "${ns}" \
        "gateway.envoyproxy.io/owning-gateway-name=${gw}" "${path}"
}

# Read a path from the admin endpoint of the first pod of a fleet that
# answers. The fleet is found by a label selector, so this works for
# the fleet of a merged GatewayClass as well — its pods carry the
# class and not a single Gateway.
#
# Usage: envoy_admin_fetch_fleet <namespace> <label-selector> [path]
envoy_admin_fetch_fleet() {
    local ns="$1" selector="$2" path="${3:-/config_dump}"
    local pod out i port pf j
    i=0
    for pod in $(live_fleet_pods "${ns}" "${selector}"); do
        i=$((i + 1))
        port=$((19200 + i))
        kubectl -n "$ns" port-forward "pod/${pod}" "${port}:19000" >/dev/null 2>&1 &
        pf=$!
        for j in $(seq 1 20); do
            if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
                break
            fi
            sleep 1
        done
        out="$(curl -sS --max-time 10 "http://127.0.0.1:${port}${path}" 2>/dev/null)"
        kill "$pf" >/dev/null 2>&1 || true
        wait "$pf" >/dev/null 2>&1 || true
        if [ -n "${out}" ]; then
            printf '%s' "${out}"
            return 0
        fi
    done
    return 1
}

# The HTTP filter chains of a Gateway, in the order Envoy runs them.
#
# One line per chain, the names of the filters separated by spaces.
#
# The config dump names the filters in more than one place: the
# bootstrap lists every filter the build knows about, and the route
# configuration names them again in its per-filter settings — and a
# JSON map is printed with its keys sorted, so there the order is
# alphabetical, not the order of the chain. Only the http_filters
# array of the connection manager is the chain itself.
#
# Usage: envoy_http_filter_chains <gateway>
envoy_http_filter_chains() {
    local gw="$1" dump
    dump="$(envoy_admin_fetch "/config_dump" "${gw}")" || return 1
    printf '%s' "${dump}" | jq -r '
        [.. | objects |
         select(."@type"? == "type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager") |
         [.http_filters[]?.name] | join(" ")] | .[]' 2>/dev/null
}

# The longest filter chain of a Gateway — the data plane one, the
# bootstrap and the admin listeners have chains of their own.
#
# Usage: envoy_longest_filter_chain <gateway>
envoy_longest_filter_chain() {
    envoy_http_filter_chains "$1" |
        awk 'length($0) > length(best) { best = $0 } END { print best }'
}

# Where a filter sits in a chain: the position (1 = first) of the
# first filter whose name starts with the given one. Empty when the
# chain does not have that filter at all.
#
# Usage: filter_position <chain> <filter name>
filter_position() {
    local chain="$1" name="$2"
    awk -v name="${name}" \
        '{ for (i = 1; i <= NF; i++) if (index($i, name) == 1) { print i; exit } }' \
        <<<"${chain}"
}

# A field of the Accepted condition of an EnvoyExtensionPolicy: the
# status, the reason or the message.
#
# The conditions of a policy live under its ancestors — one entry per
# Gateway the policy hangs on.
#
# Usage: envoy_extension_policy_accepted <policy> [status|reason|message]
envoy_extension_policy_accepted() {
    local name="$1" field="${2:-status}"
    kubectl -n "$POC_NAMESPACE" get envoyextensionpolicy "${name}" \
        -o jsonpath="{.status.ancestors[0].conditions[?(@.type==\"Accepted\")].${field}}" \
        2>/dev/null
}

# A field of a condition of a BackendTrafficPolicy: the status, the
# reason or the message.
#
# The conditions of a policy live under its ancestors — one entry per
# Gateway the policy hangs on. The condition that is asked for is the
# one of the first ancestor.
#
# Usage: backend_traffic_policy_condition <policy> <type> [status|reason|message]
backend_traffic_policy_condition() {
    local name="$1" type="$2" field="${3:-status}"
    kubectl -n "$POC_NAMESPACE" get backendtrafficpolicy "${name}" \
        -o jsonpath="{.status.ancestors[0].conditions[?(@.type==\"${type}\")].${field}}" \
        2>/dev/null
}

# A field of the Accepted condition of a BackendTrafficPolicy: the
# status, the reason or the message.
#
# A policy that was not accepted is worth knowing about: it never
# reaches the data plane, and the case would then compare two routes
# that behave the same for a reason that has nothing to do with the
# setting under test.
#
# Usage: backend_traffic_policy_accepted <policy> [status|reason|message]
backend_traffic_policy_accepted() {
    local name="$1" field="${2:-status}"
    backend_traffic_policy_condition "${name}" Accepted "${field}"
}

# Is there a condition of an HTTPRoute that is true?
#
# The conditions of a route live under its parents — one entry per
# Gateway the route hangs on. The type is matched as a substring, so
# "BackendPriority" finds "BackendPriorityIneffective" as well.
#
# Usage: httproute_condition_true <route> <condition type>
httproute_condition_true() {
    local name="$1" type="$2"
    kubectl -n "$POC_NAMESPACE" get httproute "${name}" -o json 2>/dev/null |
        jq -e --arg t "${type}" \
        '[.status.parents[]?.conditions[]?
          | select((.type | test($t)) and .status == "True")] | length > 0' \
        >/dev/null 2>&1
}

# The upstream address of a request, taken from the access log of a
# Gateway.
#
# The access log is written to the proxy's stdout as JSON. The field
# `upstream_host` is the address Envoy connected to for that request
# — the Pod IP with the Endpoint routing, the ClusterIP with the
# Service routing.
#
# The log is buffered, so the entry may take a moment to show up: the
# helper waits for it.
#
# Usage: envoy_access_log_upstream_host <gateway> <path>
envoy_access_log_upstream_host() {
    local gw="$1" path="$2" ns pod i value
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    for i in $(seq 1 "${POC_ACCESS_LOG_TRIES}"); do
        for pod in $(kubectl -n "$ns" get pods \
            -l "gateway.envoyproxy.io/owning-gateway-name=${gw}" \
            -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); do
            # `fromjson?` skips the lines that are not JSON — the
            # proxy writes warnings to the same stream.
            value="$(kubectl -n "$ns" logs "$pod" -c envoy --tail=200 2>/dev/null |
                jq -Rr --arg p "${path}" \
                'fromjson? | select((.["x-envoy-origin-path"] // "") == $p) | .upstream_host // empty' \
                2>/dev/null | tail -1)"
            if [ -n "${value}" ]; then
                printf '%s' "${value}"
                return 0
            fi
        done
        sleep 1
    done
    return 1
}

# A counter of the cluster that belongs to a route, taken from a
# stats output.
#
# The name of a cluster follows the route it belongs to
# ("httproute/<namespace>/<route>/rule/<index>"), but the index is
# not something the test should depend on — the cluster is found by
# the name of the route instead. The name of the route has to appear
# in the path of the cluster: "eg-poc-preconnect" does not match the
# cluster of "eg-poc-preconnect-plain" that way.
#
# Usage: route_cluster_stat <stats-output> <route-name> <counter>
route_cluster_stat() {
    local out="$1" route="$2" name="$3" value
    value="$(printf '%s\n' "${out}" |
        grep -E "^cluster\..*/${route}/.*\.${name}:" | head -1 |
        awk -F': ' '{print $NF}')"
    printf '%s' "${value:-0}"
}

# The requests of a route that are on their way to the backend, over
# every pod of the fleet.
#
# Envoy counts the requests that are active in a cluster — the ones
# that were sent to the backend and are not answered yet. A request is
# in flight when any pod of the fleet counts it: the fleet serves the
# request from one pod, but only that pod has it in its counter.
#
# Usage: in_flight_requests <stats-output> <route-name>
in_flight_requests() {
    local out="$1" route="$2"
    printf '%s\n' "${out}" |
        grep -E "^cluster\..*/${route}/.*\.upstream_rq_active:" |
        awk -F': ' '{ sum += $NF } END { print sum + 0 }'
}

# A counter of the admission control filter, taken from a stats
# output.
#
# Envoy Gateway gives the filter a stat prefix of its own: the name of
# the cluster the policy belongs to. The counters therefore look like
# "cluster.httproute/<namespace>/<route>/rule/<index>.admission_control.*"
# — not like the "http.<listener>." prefix the other filters use.
#
# Usage: admission_control_stat <stats-output> <route-name> <counter>
admission_control_stat() {
    local out="$1" route="$2" name="$3" value
    value="$(printf '%s\n' "${out}" |
        grep -E "^cluster\..*/${route}/.*\.admission_control\.${name}:" |
        head -1 | awk -F': ' '{print $NF}')"
    printf '%s' "${value:-0}"
}

# Read a path from the admin endpoint of *every* proxy pod.
#
# The proxy fleet has more than one replica and a request is served by
# an arbitrary one of them, so a counter only tells the truth when all
# of them are looked at.
#
# Usage: envoy_admin_all_pods <path> <pattern> [gateway]
envoy_admin_all_pods() {
    local path="$1" pattern="$2" gw="${3:-$POC_GATEWAY}"
    local ns pod out i port pf j
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    i=0
    for pod in $(live_fleet_pods "${ns}" \
        "gateway.envoyproxy.io/owning-gateway-name=${gw}"); do
        i=$((i + 1))
        port=$((19200 + i))
        kubectl -n "$ns" port-forward "pod/${pod}" "${port}:19000" >/dev/null 2>&1 &
        pf=$!
        for j in $(seq 1 20); do
            # The probe runs in a subshell: bash reports a refused
            # connection itself, and that message would show up in the
            # log every time — the port-forward is simply not up yet.
            if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
                break
            fi
            sleep 1
        done
        out="$(curl -sS --max-time 10 "http://127.0.0.1:${port}${path}" 2>/dev/null)"
        kill "$pf" >/dev/null 2>&1 || true
        wait "$pf" >/dev/null 2>&1 || true
        printf '%s\n' "${out}" | grep -E "${pattern}" || true
    done
}

# The port-forwards to the Envoy replicas, started by
# replica_forward_start.
REPLICA_PIDS=()

# Start a port-forward to one Envoy replica of a Gateway and print the
# local port it listens on.
#
# The Service spreads the requests over the replicas, so a case that
# wants to talk to *one* replica at a time cannot use it: the global
# rate limit shares its budget between the replicas, and the second
# replica has to be asked *after* the first one spent it.
#
# Usage: replica_forward_start <gateway> <pod> <listener-port>
replica_forward_start() {
    local gw="$1" pod="$2" listener_port="$3" ns svc port lport i
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    svc="$(envoy_service_ref "$gw")" || return 1

    # The container port of a listener is the listener port plus 10000
    # (80 → 10080). The Service of the Gateway maps the listener port
    # to it.
    port="$(kubectl -n "$ns" get svc "${svc#*/}" \
        -o jsonpath="{.spec.ports[?(@.port==${listener_port})].targetPort}" 2>/dev/null)"
    case "${port}" in
        ''|*[!0-9]*) port=$((listener_port + 10000)) ;;
    esac

    lport="$(( 19300 + (RANDOM % 400) ))"
    kubectl -n "$ns" port-forward "pod/${pod}" "${lport}:${port}" >/dev/null 2>&1 &
    REPLICA_PIDS+=("$!")
    for i in $(seq 1 20); do
        # The probe runs in a subshell: bash reports a refused
        # connection itself, and that message would show up in the log
        # every time — the port-forward is simply not up yet.
        if (exec 3<>"/dev/tcp/127.0.0.1/${lport}") 2>/dev/null; then
            echo "${lport}"
            return 0
        fi
        sleep 1
    done
    echo "the port-forward to ${pod} did not come up" >&2
    return 1
}

# Stop the port-forwards started by replica_forward_start.
replica_forward_stop() {
    local pid
    if [ "${#REPLICA_PIDS[@]}" -gt 0 ]; then
        for pid in "${REPLICA_PIDS[@]}"; do
            kill "$pid" >/dev/null 2>&1 || true
            wait "$pid" >/dev/null 2>&1 || true
        done
    fi
    REPLICA_PIDS=()
}

# A request to one Envoy replica, through the port-forward of
# replica_forward_start.
#
# The response headers come first, the status code is the last line.
#
# Usage: replica_request <local-port> <path> [header]
replica_request() {
    local lport="$1" path="$2" hdr="${3:-}" out
    if [ -n "${hdr}" ]; then
        out="$(curl -sS --max-time 10 -D - -o /dev/null -w '\n%{http_code}' \
            -H "${hdr}" "http://127.0.0.1:${lport}${path}" 2>/dev/null)"
    else
        out="$(curl -sS --max-time 10 -D - -o /dev/null -w '\n%{http_code}' \
            "http://127.0.0.1:${lport}${path}" 2>/dev/null)"
    fi
    printf '%s\n' "${out}"
}

# Fetch a path from the Envoy admin endpoint.
#
# The admin port (19000) is only reachable from inside the pod's network
# namespace, so the request goes through a port-forward — that way no
# tooling has to exist inside the Envoy image.
#
# Usage: envoy_admin_get <path> [local-port]
envoy_admin_get() {
    local path="$1"
    local port="${2:-19000}"
    local ref pod pod_ns pf_pid err rc out i
    ref="$(envoy_pod_ref "$POC_GATEWAY")" || {
        echo "no Envoy pod found"
        return 1
    }
    pod="${ref#*/}"
    pod_ns="${ref%%/*}"

    err="$(mktemp)"
    kubectl -n "$pod_ns" port-forward "pod/${pod}" "${port}:19000" >/dev/null 2>&1 &
    pf_pid=$!

    # Wait for the forward to accept connections instead of guessing
    # with a fixed sleep, and use a distinct local port per call so
    # two forwards in a row cannot collide on the same socket.
    for i in $(seq 1 30); do
        # The probe runs in a subshell: bash reports a refused
        # connection itself, and that message would show up in the log
        # every time — the port-forward is simply not up yet.
        if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
            break
        fi
        sleep 1
    done

    out="$(curl -sS --max-time 20 "http://127.0.0.1:${port}${path}" 2>"${err}")"
    rc=$?
    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true

    if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
        echo "envoy admin request ${path} failed (curl rc=${rc}): $(cat "${err}")"
        rm -f "${err}"
        return 1
    fi
    rm -f "${err}"
    printf '%s' "$out"
}

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------

# Self-signed certificate for the HTTPS listener.
#
# Generated at test time on purpose: a certificate committed to the
# repository would be a private key in git and would eventually expire.
#
# Two Secrets are created from the same key pair: one for the gateway's
# TLS-terminating listener, one for the TLSRoute backend (which has to
# terminate TLS itself — Envoy only passes the encrypted stream
# through). Separate Secrets so the two sides can be rotated
# independently.
#
# The same certificate also serves the extProc example: its health
# check dials itself under the name "grpc-ext-proc.envoygateway" and
# verifies the certificate against it, so that name has to be a SAN.
setup_tls_secret() {
    local tmp
    tmp="$(mktemp -d)"
    if ! command -v openssl >/dev/null 2>&1; then
        echo "::error::openssl not found — cannot generate the TLS secret"
        rm -rf "$tmp"
        return 1
    fi
    openssl req -x509 -nodes -newkey rsa:2048 \
        -keyout "${tmp}/tls.key" -out "${tmp}/tls.crt" \
        -days 2 -subj "/CN=eg-poc.local" \
        -addext "subjectAltName=DNS:eg-poc.local,DNS:localhost,DNS:v2.example.com,DNS:${POC_TLS_HOSTNAME},DNS:echo-tls.${POC_NAMESPACE}.svc.cluster.local,DNS:grpc-ext-proc.envoygateway,DNS:term.poc.local,DNS:sni-a.poc.local,DNS:sni-b.poc.local,DNS:pass.poc.local" \
        >/dev/null 2>&1 || {
        echo "::error::openssl failed to generate the self-signed certificate"
        rm -rf "$tmp"
        return 1
    }
    local secret
    for secret in eg-poc-tls eg-poc-backend-tls; do
        kubectl -n "$POC_NAMESPACE" create secret tls "$secret" \
            --cert="${tmp}/tls.crt" --key="${tmp}/tls.key" \
            --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
            echo "::error::failed to create the ${secret} secret"
            rm -rf "$tmp"
            return 1
        }
    done

    # The CA bundles a BackendTLSPolicy references: one holds the
    # backend's own certificate (the CA that actually signed it), the
    # other an unrelated certificate (one that cannot have signed
    # anything the backend serves).
    #
    # Gateway API convention: the CA certificate lives under the key
    # "ca.crt" — not the "tls.crt" a TLS Secret uses.
    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-backend-ca \
        --from-file="ca.crt=${tmp}/tls.crt" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the eg-poc-backend-ca secret"
        rm -rf "$tmp"
        return 1
    }

    openssl req -x509 -nodes -newkey rsa:2048 \
        -keyout "${tmp}/bogus.key" -out "${tmp}/bogus.crt" \
        -days 2 -subj "/CN=not-the-backend" >/dev/null 2>&1 || {
        echo "::error::openssl failed to generate the unrelated certificate"
        rm -rf "$tmp"
        return 1
    }
    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-bogus-ca \
        --from-file="ca.crt=${tmp}/bogus.crt" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the eg-poc-bogus-ca secret"
        rm -rf "$tmp"
        return 1
    }

    rm -rf "$tmp"
    echo "secrets eg-poc-tls, eg-poc-backend-tls, eg-poc-backend-ca, eg-poc-bogus-ca created"
}

apply_manifests() {
    # A manifest that carries a field the served schema does not know is
    # rejected outright ("strict decoding error: unknown field"). The
    # Gateway API CRDs are installed right before this runs, so the
    # schema can still be catching up — retry instead of failing the
    # whole POC on the first attempt.
    local attempt out rc
    for attempt in 1 2 3; do
        out="$(kubectl apply -f "${MANIFESTS_DIR}/" 2>&1)"; rc=$?
        printf '%s\n' "${out}"
        if [ "${rc}" -eq 0 ]; then
            return 0
        fi
        if [ "${attempt}" -lt 3 ] && grep -q "unknown field" <<<"${out}"; then
            echo "::warning::the API server does not know a field in the manifests yet — retrying in 15s"
            sleep 15
            continue
        fi
        return "${rc}"
    done
}

# htpasswd credentials for the SecurityPolicy BasicAuth case.
#
# Envoy Gateway expects the Secret's ".htpasswd" key in htpasswd format:
# "user:{SHA}<base64(sha1(password))>". The hash is generated here so
# that no credential material lives in the repository.
# A CA plus a server and a client certificate for the mTLS case.
#
# The CA signs both leaves. The server certificate carries the
# backend's Service DNS name as a SAN, because that is the name Envoy
# connects to and verifies the server certificate against.
setup_mtls_certs() {
    local tmp san
    # The files are kept (not deleted) so the test can copy them into
    # the client pod for a direct handshake against the backend.
    tmp="${POC_MTLS_CERT_DIR}"
    rm -rf "${tmp}"
    mkdir -p "${tmp}" || return 1
    san="echo-mtls.${POC_NAMESPACE}.svc.cluster.local"

    if ! openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${tmp}/ca.key" -out "${tmp}/ca.crt" \
        -days 2 -subj "/CN=poc-mtls-ca" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the CA"
        rm -rf "$tmp"
        return 1
    fi

    if ! openssl req -newkey rsa:2048 -nodes \
        -keyout "${tmp}/server.key" -out "${tmp}/server.csr" \
        -subj "/CN=${san}" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the server key"
        rm -rf "$tmp"
        return 1
    fi
    printf 'subjectAltName=DNS:%s\n' "$san" > "${tmp}/server.ext"
    if ! openssl x509 -req -in "${tmp}/server.csr" \
        -CA "${tmp}/ca.crt" -CAkey "${tmp}/ca.key" -CAcreateserial \
        -out "${tmp}/server.crt" -days 2 -extfile "${tmp}/server.ext" >/dev/null 2>&1; then
        echo "::error::openssl failed to sign the server certificate"
        rm -rf "$tmp"
        return 1
    fi

    if ! openssl req -newkey rsa:2048 -nodes \
        -keyout "${tmp}/client.key" -out "${tmp}/client.csr" \
        -subj "/CN=poc-client" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the client key"
        rm -rf "$tmp"
        return 1
    fi
    if ! openssl x509 -req -in "${tmp}/client.csr" \
        -CA "${tmp}/ca.crt" -CAkey "${tmp}/ca.key" -CAcreateserial \
        -out "${tmp}/client.crt" -days 2 >/dev/null 2>&1; then
        echo "::error::openssl failed to sign the client certificate"
        rm -rf "$tmp"
        return 1
    fi

    local rc=0
    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-mtls-ca \
        --from-file="ca.crt=${tmp}/ca.crt" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || rc=1
    kubectl -n "$POC_NAMESPACE" create secret tls eg-poc-mtls-server \
        --cert="${tmp}/server.crt" --key="${tmp}/server.key" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || rc=1
    kubectl -n "$POC_NAMESPACE" create secret tls eg-poc-mtls-client \
        --cert="${tmp}/client.crt" --key="${tmp}/client.key" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || rc=1

    if [ "$rc" -ne 0 ]; then
        echo "::error::failed to create the mTLS secrets"
        return 1
    fi
    echo "secrets eg-poc-mtls-ca, eg-poc-mtls-server, eg-poc-mtls-client created"
}

# A CA and a server certificate for the SNI case.
#
# The server certificate carries **two** names: the endpoint's hostname
# (the Service DNS name) and the fixed SNI the Backend asks for. The
# gateway verifies the backend's certificate against the name it used
# for the handshake, so a certificate with only one of the two would
# fail the other route.
#
# Generated at test time — a certificate committed to the repository
# would be a private key in git.
setup_sni_certs() {
    local tmp endpoint rc=0
    tmp="$(mktemp -d)"
    endpoint="echo-sni.${POC_NAMESPACE}.svc.cluster.local"

    if ! openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${tmp}/ca.key" -out "${tmp}/ca.crt" \
        -days 2 -subj "/CN=poc-sni-ca" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the CA"
        rm -rf "$tmp"
        return 1
    fi

    if ! openssl req -newkey rsa:2048 -nodes \
        -keyout "${tmp}/server.key" -out "${tmp}/server.csr" \
        -subj "/CN=${endpoint}" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the server key"
        rm -rf "$tmp"
        return 1
    fi
    printf 'subjectAltName=DNS:%s,DNS:%s\n' "$endpoint" "$POC_SNI_NAME" > "${tmp}/server.ext"
    if ! openssl x509 -req -in "${tmp}/server.csr" \
        -CA "${tmp}/ca.crt" -CAkey "${tmp}/ca.key" -CAcreateserial \
        -out "${tmp}/server.crt" -days 2 -extfile "${tmp}/server.ext" >/dev/null 2>&1; then
        echo "::error::openssl failed to sign the server certificate"
        rm -rf "$tmp"
        return 1
    fi

    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-sni-ca \
        --from-file="ca.crt=${tmp}/ca.crt" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || rc=1
    kubectl -n "$POC_NAMESPACE" create secret tls eg-poc-sni-server \
        --cert="${tmp}/server.crt" --key="${tmp}/server.key" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || rc=1

    rm -rf "$tmp"
    if [ "$rc" -ne 0 ]; then
        echo "::error::failed to create the SNI secrets"
        return 1
    fi
    echo "secrets eg-poc-sni-ca, eg-poc-sni-server created"
}

# Copy the mTLS certificates into the client pod.
#
# The pod image (curlimages/curl) has no kubectl, so the files are
# piped in through "kubectl exec -i ... cat > file" instead of
# "kubectl cp" (which needs tar inside the container).
mtls_copy_certs_to_client() {
    local f size copied i
    for f in ca.crt client.crt client.key; do
        if [ ! -f "${POC_MTLS_CERT_DIR}/${f}" ]; then
            echo "missing ${POC_MTLS_CERT_DIR}/${f}"
            return 1
        fi
        size="$(wc -c < "${POC_MTLS_CERT_DIR}/${f}")"
        # The exec's stdin stream can come up short (a transport
        # hiccup), which leaves a truncated file behind — and the
        # failure only shows up much later as "could not load PEM
        # client certificate". So check what actually landed.
        copied=""
        for i in 1 2 3; do
            kubectl -n "$POC_NAMESPACE" exec -i "$POC_CLIENT" -- \
                sh -c "cat > /tmp/${f}" < "${POC_MTLS_CERT_DIR}/${f}" 2>/dev/null || true
            copied="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
                sh -c "wc -c < /tmp/${f}" 2>/dev/null | tr -d ' ')"
            [ "${copied}" = "${size}" ] && break
            echo "the copy of ${f} came up short (${copied:-0} of ${size} bytes), retrying"
        done
        if [ "${copied}" != "${size}" ]; then
            echo "could not copy ${f} into ${POC_CLIENT}"
            return 1
        fi
    done
    return 0
}

setup_basic_auth_secret() {
    local hash
    hash="$(printf '%s' "$POC_BASIC_AUTH_PASSWORD" |
        openssl dgst -sha1 -binary | base64 | tr -d '\n')" || {
        echo "::error::could not hash the test password"
        return 1
    }
    kubectl -n "$POC_NAMESPACE" create secret generic "$POC_BASIC_AUTH_SECRET" \
        --from-literal=".htpasswd=${POC_BASIC_AUTH_USER}:{SHA}${hash}" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the ${POC_BASIC_AUTH_SECRET} secret"
        return 1
    }
    echo "secret ${POC_BASIC_AUTH_SECRET} created"
}


# The credential the gateway injects into the request (the
# credentialInjection case). The value is generated here — the point
# of the case is the injection, not the secret.
setup_injected_credential() {
    local value
    value="$(openssl rand -hex 8)"
    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-injected-credential \
        --from-literal="credential=${value}" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the injected credential secret"
        return 1
    }
    echo "secret eg-poc-injected-credential created"
}

# The API key of the apiKeyAuth case.
#
# Envoy Gateway expects an Opaque Secret whose keys are the client
# ids and whose values are the API keys — one entry per client. The
# key is generated here so that no credential material lives in the
# repository.
setup_api_key_secret() {
    local value
    value="$(openssl rand -hex 16)"
    kubectl -n "$POC_NAMESPACE" create secret generic eg-poc-apikey \
        --from-literal="${POC_API_KEY_CLIENT}=${value}" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the API key secret"
        return 1
    }
    POC_API_KEY="${value}"
    echo "secret eg-poc-apikey created"
}

# base64url, without the padding.
#
# "base64 -w0" keeps the output on one line: a wrapped signature would
# be a broken JWT.
b64url() {
    base64 -w0 | tr '+/' '-_' | tr -d '='
}

# Sign a JWT with an RSA key.
#
# The header carries the key id, so the gateway picks the matching key
# out of the JWKS.
sign_jwt() {
    local key="$1" header payload now sig
    now="$(date +%s)"
    header="$(printf '{"alg":"RS256","typ":"JWT","kid":"%s"}' "${POC_JWT_KEY_ID}" | b64url)"
    payload="$(printf '{"iss":"%s","sub":"%s","aud":"%s","iat":%s,"exp":%s}' \
        "${POC_JWT_ISSUER}" "${POC_JWT_SUBJECT}" "${POC_JWT_AUDIENCE}" \
        "${now}" "$((now + 3600))" | b64url)"
    sig="$(printf '%s' "${header}.${payload}" |
        openssl dgst -sha256 -sign "${key}" -binary | b64url)"
    printf '%s.%s.%s' "${header}" "${payload}" "${sig}"
}

# The JWT material of the jwt case: a key pair, the JWKS that goes
# with it (a ConfigMap the SecurityPolicy points at) and a token
# signed with the key.
#
# The second key signs the "wrong signature" token. It carries the
# same key id, so the gateway finds the key in the JWKS and it is the
# signature check itself that fails.
setup_jwt_material() {
    local dir="${POC_JWT_DIR}" modulus n jwks
    rm -rf "${dir}"
    mkdir -p "${dir}" || return 1

    if ! command -v python3 >/dev/null 2>&1; then
        echo "::error::python3 is needed to build the JWKS"
        return 1
    fi

    if ! openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
        -out "${dir}/key.pem" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the JWT signing key"
        return 1
    fi
    if ! openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
        -out "${dir}/other.pem" >/dev/null 2>&1; then
        echo "::error::openssl failed to create the second JWT key"
        return 1
    fi

    # The JWKS carries the modulus of the public key: openssl prints
    # it as hex, the JWKS wants it base64url encoded.
    modulus="$(openssl rsa -in "${dir}/key.pem" -noout -modulus 2>/dev/null)" || {
        echo "::error::could not read the modulus of the JWT key"
        return 1
    }
    modulus="${modulus#Modulus=}"
    n="$(printf '%s' "${modulus}" | python3 -c '
import base64, binascii, sys
sys.stdout.write(base64.urlsafe_b64encode(binascii.unhexlify(sys.stdin.read())).decode().rstrip("="))
')" || {
        echo "::error::could not encode the modulus for the JWKS"
        return 1
    }

    jwks="$(printf '{"keys":[{"alg":"RS256","e":"AQAB","key_ops":["verify"],"kty":"RSA","n":"%s","use":"sig","kid":"%s"}]}' \
        "${n}" "${POC_JWT_KEY_ID}")"

    kubectl -n "$POC_NAMESPACE" create configmap eg-poc-jwks \
        --from-literal="jwks=${jwks}" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null || {
        echo "::error::failed to create the JWKS configmap"
        return 1
    }

    POC_JWT_TOKEN="$(sign_jwt "${dir}/key.pem")"
    POC_JWT_BAD_TOKEN="$(sign_jwt "${dir}/other.pem")"
    echo "configmap eg-poc-jwks and the JWT tokens created"
}

# Wait until every workload of the POC is ready.
wait_for_workloads() {
    local rc=0
    kubectl -n "$POC_NAMESPACE" wait --for=condition=Available \
        deployment/echo-v1 deployment/echo-v2 deployment/echo-hdr deployment/echo-tcp \
        deployment/echo-grpc-v1 deployment/echo-grpc-v2 deployment/echo-tls \
        deployment/echo-slow deployment/echo-slow-keepalive \
        deployment/echo-flaky deployment/echo-hash \
        deployment/echo-failover-primary deployment/echo-failover-fallback \
        deployment/echo-delay \
        deployment/auth-service deployment/echo-mtls \
        deployment/lookup-service deployment/grpc-ext-proc \
        deployment/echo-proxy deployment/echo-5xx deployment/echo-h2c \
        deployment/echo-routing \
        deployment/echo-conflict deployment/echo-conflict-once \
        deployment/redis \
        deployment/echo-priority-primary deployment/echo-priority-secondary \
        deployment/echo-drain deployment/echo-dedup \
        deployment/echo-sni deployment/echo-selector \
        deployment/auth-service-failopen \
        deployment/echo-udp \
        deployment/echo-w1 deployment/echo-w2 \
        deployment/echo-order-plain deployment/echo-order-canary \
        deployment/grpc-health \
        deployment/echo-upstream deployment/echo-h2c-upstream deployment/echo-seq \
        deployment/echo-udp-policy \
        deployment/lb-fast-a deployment/lb-fast-b deployment/lb-fast-c \
        deployment/lb-slow deployment/lb-rand-b \
        deployment/lb-orca-idle deployment/lb-orca-hot \
        deployment/echo-tls-term deployment/echo-sni-a \
        deployment/echo-sni-b deployment/echo-tls-pass \
        deployment/echo-connect-proxy deployment/echo-connect-term \
        deployment/echo-connect-plain \
        deployment/echo-grpc-slow \
        deployment/grpc-health-log \
        --timeout=180s || rc=1
    kubectl -n "$POC_NAMESPACE" wait --for=condition=Ready \
        pod/"$POC_CLIENT" pod/"$POC_TCP_CLIENT" --timeout=180s || rc=1
    # The backends of the cross-namespace case live in their own
    # namespace.
    kubectl -n "$POC_SHARED_NAMESPACE" wait --for=condition=Available \
        deployment/shared-backend deployment/shared-denied --timeout=180s || rc=1
    if [ "$rc" -ne 0 ]; then
        # Say *why* a workload never came up. A bare "timed out" sends
        # the reader hunting, and a container that crash-loops still
        # reports phase=Running — so look at the container readiness.
        echo "=== pods that are not ready ==="
        kubectl -n "$POC_NAMESPACE" get pods -o wide
        local pod
        for pod in $(kubectl -n "$POC_NAMESPACE" get pods -o json 2>/dev/null |
            jq -r '.items[] | select(any(.status.containerStatuses[]?; .ready != true)) | .metadata.name'); do
            echo "=== ${pod} ==="
            kubectl -n "$POC_NAMESPACE" describe pod "$pod" 2>&1 | tail -15
            kubectl -n "$POC_NAMESPACE" logs "$pod" --tail=20 2>&1 | tail -20
        done
    fi
    return $rc
}

# The address the in-cluster client uses to reach the gateway.
#
# The Service lives in the namespace where Envoy Gateway put the proxy
# infrastructure (the controller namespace by default), not necessarily
# in the Gateway's namespace — so the namespace comes from the lookup
# instead of being assumed.
gateway_service_url() {
    local ref
    ref="$(envoy_service_ref "$POC_GATEWAY")" || return 1
    echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local"
}

gateway_service_url_tls() {
    local ref
    ref="$(envoy_service_ref "$POC_GATEWAY")" || return 1
    echo "https://${ref#*/}.${ref%%/*}.svc.cluster.local"
}

# The gateway's Service URL on one of its HTTPS ports. The Service
# exposes every listener the Gateway has.
gateway_service_url_https_port() {
    local port="$1" ref
    ref="$(envoy_service_ref "$POC_GATEWAY")" || return 1
    echo "https://${ref#*/}.${ref%%/*}.svc.cluster.local:${port}"
}

# The gateway's Service URL on one of its plain HTTP ports.
gateway_service_url_port() {
    local port="$1" ref
    ref="$(envoy_service_ref "$POC_GATEWAY")" || return 1
    echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local:${port}"
}

# The URL of the SDS gateway's listener. Its proxy fleet has a
# ClusterIP Service of its own, so the address is not the one of the
# main gateway.
sds_gateway_service_url() {
    local ref
    ref="$(envoy_service_ref "$POC_SDS_GATEWAY")" || return 1
    echo "https://${ref#*/}.${ref%%/*}.svc.cluster.local:${POC_SDS_PORT}"
}

# The URL of any Gateway's Service. The cases that need a listener of
# their own (the PROXY protocol ones, the header one) ask for it by
# name; the port is optional because a Service exposes every listener
# of its Gateway.
gateway_service_url_for() {
    local gw="$1" port="${2:-}" ref
    ref="$(envoy_service_ref "$gw")" || return 1
    if [ -n "${port}" ]; then
        echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local:${port}"
    else
        echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local"
    fi
}

# The URL of the Service of a *merged* GatewayClass.
#
# A merged class has one fleet for all of its Gateways, so the Service
# is found by the class and not by a Gateway.
#
# Usage: gatewayclass_service_url_for <class> [port]
gatewayclass_service_url_for() {
    local cls="$1" port="${2:-}" ref
    ref="$(envoy_class_service_ref "${cls}")" || return 1
    if [ -n "${port}" ]; then
        echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local:${port}"
    else
        echo "http://${ref#*/}.${ref%%/*}.svc.cluster.local"
    fi
}

# The host of a URL: what the client puts in its Host header.
#
# The port is not part of it — a URL without a port sends no port in
# the Host header, and Envoy takes the host of the authority
# ("<host>:<port>") for the SNI it derives from that header.
#
# Usage: url_host <url>
url_host() {
    local url="$1" host
    host="${url#*://}"
    host="${host%%/*}"
    host="${host%%:*}"
    printf '%s' "${host}"
}

# The state of a listener: "accepted", "rejected", "pending" or
# "unknown".
#
# The condition sits on the listener in the Gateway's status. A
# listener that collides with another one is not reported as
# "Accepted=False": Envoy Gateway reports it as "Conflicted=True"
# with the reason "HostnameConflict", marks the listener as not
# programmed ("Invalid") and the Gateway as a whole as
# "ListenersNotValid". All of that means the same thing — the
# listener was not accepted.
#
# A Gateway without any status at all is "unknown": nothing was read,
# which is not the same as "not accepted yet". A listener that has a
# status but no verdict yet is "pending".
#
# Usage: gateway_listener_state <gateway> <listener>
gateway_listener_state() {
    local gw="$1" listener="$2" state
    state="$(kubectl -n "$POC_NAMESPACE" get gateway "${gw}" -o json 2>/dev/null |
        jq -r --arg l "${listener}" '
            (.status // {}) as $st
            | ($st.listeners // [] | map(select(.name == $l)) | first) as $lis
            | (($st.conditions // [])
               | map(select(.type == "Accepted")) | first) as $gacc
            | if $lis == null and $gacc == null then "unknown"
              else
                (($lis.conditions // [])
                 | map(select(.type == "Accepted")) | first) as $acc
                | (($lis.conditions // [])
                   | map(select(.type == "Conflicted")) | first) as $conf
                | (($lis.conditions // [])
                   | map(select(.type == "Programmed")) | first) as $prog
                | if ($gacc != null and $gacc.status == "False") then "rejected"
                  elif ($acc != null and $acc.status == "False") then "rejected"
                  elif ($conf != null and $conf.status == "True") then "rejected"
                  elif ($prog != null and $prog.status == "False"
                        and $prog.reason == "Invalid") then "rejected"
                  elif ($acc != null and $acc.status == "True"
                        and ($prog == null or $prog.status != "False")) then "accepted"
                  else "pending" end
              end' 2>/dev/null)"
    printf '%s' "${state:-unknown}"
}

# The number of clusters that send their traffic to an address.
#
# The clusters of a route are EDS clusters: their endpoints live in the
# endpoint section of the config dump, not in the cluster itself. The
# address of a backend's Pod therefore identifies the clusters that
# point at that backend — and the name of the cluster says nothing
# about the backend it belongs to.
#
# Usage: cluster_count_for_address <config-dump> <address>
cluster_count_for_address() {
    local dump="$1" address="$2"
    printf '%s' "${dump}" | jq -r --arg a "${address}" '
        [ .configs[]
          | select(."@type" | test("EndpointsConfigDump"))
          | .dynamic_endpoint_configs[]?.endpoint_config
          | select([ .endpoints[]?.lb_endpoints[]? | .endpoint.address.socket_address.address ]
                   | index($a) != null)
          | .cluster_name ] | length' 2>/dev/null
}

# The endpoints of the clusters that send their traffic to an address,
# with the hostname of every one of them.
#
# The hostname of an endpoint is what the automatic SNI follows
# (`auto_host_sni`): it is the hostname of the DNS name of a DNS
# cluster, and the hostname of the endpoint of an EDS cluster — which
# is empty for an endpoint that is only an IP address.
#
# Every line is "<cluster> <address>:<port> hostname=<hostname>".
#
# Usage: cluster_endpoints_for_address <config-dump> <address>
cluster_endpoints_for_address() {
    local dump="$1" address="$2"
    printf '%s' "${dump}" | jq -r --arg a "${address}" '
        [ .configs[]
          | select(."@type" | test("EndpointsConfigDump"))
          | .dynamic_endpoint_configs[]?.endpoint_config
          | select([ .endpoints[]?.lb_endpoints[]? | .endpoint.address.socket_address.address ]
                   | index($a) != null)
          | .cluster_name as $c
          | .endpoints[]?.lb_endpoints[]?
          | select(.endpoint.address.socket_address.address == $a)
          | "\($c) \(.endpoint.address.socket_address.address):\(.endpoint.address.socket_address.port_value) hostname=\(.endpoint.hostname // "")" ]
        | .[]' 2>/dev/null
}

# The status of a condition of a SecurityPolicy.
#
# The conditions of a policy live under its ancestors — one entry per
# Gateway (or route) the policy hangs on. The condition that is asked
# for is the one of the first ancestor.
#
# Usage: security_policy_condition <policy> <type> [status|reason|message]
security_policy_condition() {
    local name="$1" type="$2" field="${3:-status}"
    kubectl -n "$POC_NAMESPACE" get securitypolicy "${name}" \
        -o jsonpath="{.status.ancestors[0].conditions[?(@.type==\"${type}\")].${field}}" \
        2>/dev/null
}

# Wait until a SecurityPolicy carries a condition of the given type.
#
# The status of a policy is written in the same pass as the status of
# the routes, but in a write of its own — so the condition of a policy
# can be a moment behind the route that carries it. The wait takes
# that race out of the cases that read the status.
#
# Usage: wait_for_policy_condition <policy> <type> <status> [timeout]
wait_for_policy_condition() {
    local name="$1" type="$2" want="$3" timeout="${4:-60}"
    wait_until "$timeout" "SecurityPolicy/${name} ${type}=${want}" \
        _policy_condition_is "$name" "$type" "$want"
}

# The condition of a policy has the wanted status.
#
# Usage: _policy_condition_is <policy> <type> <status>
_policy_condition_is() {
    local name="$1" type="$2" want="$3" got
    got="$(security_policy_condition "$name" "$type" status)"
    [ "${got}" = "${want}" ]
}

# Do the shutdown settings of the EnvoyProxy reach the proxy?
#
# Envoy Gateway writes them into the Deployment of the proxy — where
# exactly depends on its version, so the whole object is searched for
# the name of the setting and its value. The name is written in
# different ways ("drain-timeout", "drainTimeout", "DRAIN_TIMEOUT"),
# so only the name and the value have to be there — close to each
# other. A duration is written in seconds ("20s") or in milliseconds
# ("20000ms").
#
# Usage: shutdown_settings_present <deployment-json> <drain-timeout> <min-drain-duration> <health-check-failure-delay>
shutdown_settings_present() {
    local manifest="$1" drain="$2" minimum="$3" delay="$4"
    if ! grep -Eqio "drain[-_]?timeout[^0-9]{0,16}($(_duration_pattern "${drain}"))" \
        <<<"${manifest}"; then
        echo "the Deployment does not carry the drain timeout of ${drain}"
        return 1
    fi
    if ! grep -Eqio "min[-_]?drain[-_]?duration[^0-9]{0,16}($(_duration_pattern "${minimum}"))" \
        <<<"${manifest}"; then
        echo "the Deployment does not carry the minimum drain duration of ${minimum}"
        return 1
    fi
    if ! grep -Eqio "health[-_]?check[-_]?failure[-_]?delay[^0-9]{0,16}($(_duration_pattern "${delay}"))" \
        <<<"${manifest}"; then
        echo "the Deployment does not carry the health check failure delay of ${delay}"
        return 1
    fi
    return 0
}

# The ways a duration can be written: "20s" is "20s" or "20" or
# "20000ms" or "20000". A duration that is not written in seconds comes
# back unchanged.
_duration_pattern() {
    local d="$1" n unit
    n="${d%%[!0-9]*}"
    unit="${d#"${n}"}"
    case "${unit}" in
        s|"") printf '%ss?|%sms?' "$n" "$(( n * 1000 ))" ;;
        *)    printf '%s' "${d}" ;;
    esac
}

# The names of the route configurations in a config dump.
#
# Envoy Gateway names a route configuration after the Gateway and the
# listener it belongs to: "<namespace>/<gateway>/<listener>". The name
# is what tells the route configuration of one Gateway apart from the
# one of another — the content of a route configuration says nothing
# about where it came from.
#
# Usage: route_config_names <config-dump>
route_config_names() {
    local dump="$1"
    printf '%s' "${dump}" | jq -r '
        [ .. | objects | select(.route_config? != null) | .route_config.name? ]
        | .[] | select(. != null)' 2>/dev/null
}

# Is a route configuration in the data plane?
#
# A proxy without a route configuration keeps its listeners and answers
# with "route_not_found" instead of the route — so the name of the
# route configuration is what tells the two apart.
#
# Usage: route_config_present <config-dump> <route-config-name>
route_config_present() {
    local dump="$1" name="$2"
    [ -n "${dump}" ] || return 1
    route_config_names "${dump}" | grep -qx -- "${name}"
}

# Wait until a route configuration is in the data plane of a Gateway.
#
# Usage: wait_for_route_config <gateway> <route-config-name> [timeout]
wait_for_route_config() {
    local gw="$1" name="$2" timeout="${3:-120}"
    local deadline dump
    deadline=$(( $(date +%s) + timeout ))
    while [ "$(date +%s)" -lt "${deadline}" ]; do
        dump="$(envoy_admin_fetch "/config_dump" "${gw}")" || dump=""
        if route_config_present "${dump}" "${name}"; then
            return 0
        fi
        sleep 3
    done
    return 1
}

setup() {
    echo "=========================================="
    echo " Envoy Gateway POC — setup"
    echo "=========================================="
    echo "namespace : ${POC_NAMESPACE}"
    echo "gateway   : ${POC_GATEWAY}"
    echo

    # The namespace comes first: the TLS secret and every other object
    # of the POC live in it.
    echo "=== creating namespace ==="
    kubectl apply -f "${MANIFESTS_DIR}/00-namespace.yaml" || return 1
    kubectl get namespace "${POC_NAMESPACE}" >/dev/null 2>&1 || {
        echo "::error::namespace ${POC_NAMESPACE} does not exist"
        return 1
    }

    echo "=== generating TLS material ==="
    setup_tls_secret || return 1

    echo "=== generating credentials ==="
    setup_basic_auth_secret || return 1
    setup_injected_credential || return 1
    setup_mtls_certs || return 1
    setup_sni_certs || return 1
    # The API key and the JWT material: both are credentials, both are
    # needed before the manifests go in — the policies reference the
    # Secret and the ConfigMap they end up in.
    setup_api_key_secret || return 1
    setup_jwt_material || return 1

    echo "=== applying manifests ==="
    apply_manifests || return 1

    echo "=== waiting for workloads ==="
    wait_for_workloads || return 1

    echo "=== waiting for Envoy Gateway to program the Gateway ==="
    wait_for_gatewayclass_accepted "${POC_NAMESPACE}" "${POC_GATEWAYCLASS}" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE_HOST}" 180 || return 1
    wait_for_tcproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE_TCP}" 180 || return 1
    wait_for_xroute_accepted grpcroute "${POC_NAMESPACE}" "${POC_ROUTE_GRPC}" 60 || return 1
    wait_for_xroute_accepted tlsroute "${POC_NAMESPACE}" "${POC_ROUTE_TLS}" 60 || return 1

    # The SDS case has a Gateway of its own. Its listener only becomes
    # active once Envoy has fetched the certificate from the SDS server
    # next to it, so the wait is part of the setup.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_SDS_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_SDS_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_SDS_ROUTE}" 180 || return 1

    # The PROXY protocol and header cases have Gateways of their own:
    # a listener that speaks the PROXY protocol cannot serve the
    # ordinary HTTP requests of the other cases, and the header
    # settings belong to a listener, not to a route.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_PROXY_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_PROXY_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_PROXY_ROUTE}" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_PROXY_OPT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_PROXY_OPT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_PROXY_OPT_ROUTE}" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_HEADERS_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_HEADERS_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HEADERS_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HEADERS_HOST_ROUTE}" 180 || return 1

    # The passive health check case has a Gateway of its own: the
    # outlier detection counts the failures per Envoy instance, so it
    # needs a proxy fleet with a single replica.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_PASSIVE_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_PASSIVE_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_PASSIVE_GATEWAY}" 180 || return 1

    # The circuit breaker case has a Gateway of its own too: it runs
    # Envoy with a single worker thread, so that the thresholds of the
    # connection pool mean the same thing on every machine.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_BREAKER_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_BREAKER_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-breaker-threshold" 180 || return 1

    # The global rate limit case: two replicas, one shared budget.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_GLOBAL_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_GLOBAL_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-global-ratelimit" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-global-ratelimit-per-user" 180 || return 1

    # The rate limit service of Envoy Gateway started with the control
    # plane, before the Redis of this POC existed — it is ready now.
    wait_for_ratelimit_service 300 || return 1

    # The filter order case has a Gateway of its own: the order of the
    # filters is a property of the proxy, not of a route.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_FILTERORDER_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_FILTERORDER_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-filter-order" 180 || return 1

    # The Lua validation case has two Gateways of its own: the
    # validation level is a property of the proxy, and the case
    # compares two of them.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_LUA_STRICT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_LUA_STRICT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-lua-strict" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_LUA_INSECURE_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_LUA_INSECURE_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-lua-insecure" 180 || return 1

    # The ClientTrafficPolicy cases have Gateways of their own: the
    # timeouts, the connection limit and the path normalization are
    # properties of a listener, and a Gateway takes exactly one policy
    # of each kind.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_CTIMEOUT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_CTIMEOUT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-ctimeout" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_CONNLIMIT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_CONNLIMIT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-connlimit" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MERGESLASHES_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_MERGESLASHES_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-mergeslashes" 180 || return 1

    # The scheme case: one Gateway with two listeners and two
    # policies. The XFCC case: one Gateway with a plain and a
    # mutual-TLS listener.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_SCHEME_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_SCHEME_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-scheme" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_XFCC_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_XFCC_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-xfcc" 180 || return 1

    # The BackendTrafficPolicy cases of this batch have Gateways of
    # their own: the routing type, the protocol towards the backend,
    # the preconnect policy and the admission control are all
    # properties of the cluster or of the listener.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_ROUTING_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_ROUTING_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-routing-endpoint" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-routing-service" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_CLIENTPROTO_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_CLIENTPROTO_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-clientproto-h2c" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-clientproto-client" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_PRECONNECT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_PRECONNECT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-preconnect" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-preconnect-plain" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_ADMISSION_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_ADMISSION_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-admission" 180 || return 1

    # The HTTPRouteFilter and EnvoyExtensionPolicy cases hang on the
    # main gateway: they only add routes and policies to it, so there
    # is no Gateway to wait for — but their routes have to be accepted
    # before the cases run.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-rewrite-host" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-rewrite-host-regex" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-priority" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-priority-control" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-lua-ctx" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-extproc-shadow" 180 || return 1

    # The graceful shutdown: a Gateway of its own, so that its proxy
    # Pod can be deleted while a request is in flight.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_SHUTDOWN_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_SHUTDOWN_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-shutdown" 180 || return 1

    # The merged Gateways: two Gateways of one class share one proxy
    # fleet. The class brings its own EnvoyProxy — that is where the
    # setting belongs.
    wait_for_gatewayclass_accepted "${POC_NAMESPACE}" "${POC_MERGED_CLASS}" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MERGED_GATEWAY_A}" 300 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MERGED_GATEWAY_B}" 300 || return 1
    wait_for_envoy_proxy_class_ready "${POC_MERGED_CLASS}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-a" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-b" 180 || return 1

    # The merged backends: two classes with the same two routes to the
    # same backend — one with the setting, one without.
    wait_for_gatewayclass_accepted "${POC_NAMESPACE}" "${POC_MB_CLASS}" 180 || return 1
    wait_for_gatewayclass_accepted "${POC_NAMESPACE}" "${POC_MB_PLAIN_CLASS}" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MB_GATEWAY}" 300 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MB_PLAIN_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_MB_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_MB_PLAIN_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-mb-a" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-mb-b" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-mb-plain-a" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-mb-plain-b" 180 || return 1

    # The SNI, the CORS and the extAuth cases hang on the main gateway:
    # they only add routes and policies to it.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-sni" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-sni-auto" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-cors-more" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-extauth-failclosed" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-extauth-failopen" 180 || return 1

    # The policy attachment case: a Gateway of its own, because the
    # ClientTrafficPolicy configures a listener — and the policies
    # select it (and its route) by label.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_SELECTOR_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_SELECTOR_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-selector-selected" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-selector-other" 180 || return 1

    # The Backend and the policy merge cases: the routes of the
    # Backend cases hang on the main gateway, the merge case has a
    # Gateway of its own (its policy reaches every route of it).
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-k8ssvc" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-fqdn-endpoint" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-appproto-h2c" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-appproto-ws" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-appproto-service" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MERGE_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_MERGE_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-parent" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-strategic" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-json" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-merge-plain" 180 || return 1

    # The routes of the standard API that the POC was missing: the
    # timeouts, the query parameters and the cookie-matched filter.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-timeout-request" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-timeout-backend" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-timeout-priority" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-query-param" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-cookie-filter" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-canary" 180 || return 1

    # The active health check: two routes on the main gateway, one with
    # an HTTP probe and one with a TCP probe. The backend they share
    # answers 302 or slowly, depending on the request it gets last.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-active-health-check" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-active-health-check-tcp" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-active-health-check-grpc" 180 || return 1

    # The two knobs of the probe: its protocol and its connection. Five
    # routes on the main gateway, one backend.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-hc-proto-auto" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-hc-proto-http1" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-hc-proto-noreuse" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-hc-proto-auto-ws" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-hc-proto-http2-ws" 180 || return 1

    # The security policy on a UDP route: a Gateway of its own with two
    # UDP listeners, two routes and a client Pod.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_UDP_POLICY_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_UDP_POLICY_GATEWAY}" 300 || return 1
    wait_for_xroute_accepted udproute "${POC_NAMESPACE}" "${POC_UDP_POLICY_ROUTE}" 180 || return 1
    wait_for_xroute_accepted udproute "${POC_NAMESPACE}" "${POC_UDP_POLICY_ROUTE_L4}" 180 || return 1

    # The client IP allowlist: four routes on the main gateway.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-client-cidr" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-client-cidr-shadow" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-client-cidr-default" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-client-cidr-implicit" 180 || return 1

    # The upstream connection parameters: nine routes on the main
    # gateway, one backend, one policy each.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-http1" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-http1-plain" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-http1-opts" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-http2" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-http2-force" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-dns" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-dns-plain" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-compress" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-upstream-compress-big" 180 || return 1

    # The header mutations: a Gateway of its own, because the policy is
    # attached to the listener.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_MUTATIONS_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_MUTATIONS_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_MUTATIONS_ROUTE}" 180 || return 1

    # The UDP route has a Gateway of its own — a proxy that speaks UDP
    # needs a fleet of its own.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_UDP_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_UDP_GATEWAY}" 300 || return 1
    wait_for_xroute_accepted udproute "${POC_NAMESPACE}" "${POC_UDP_ROUTE}" 180 || return 1

    # The weight case: one route on the main gateway.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_WEIGHT_ROUTE}" 180 || return 1

    # The rule order case: a Gateway of its own, plus the two routes
    # that hang on it.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_ORDER_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_ORDER_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ORDER_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ORDER_ROUTE_DEFAULT}" 180 || return 1

    # The compression case: two Gateways — the one with the listeners
    # that carry the different lists of algorithms, and the one with
    # the threshold below the floor of Envoy.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_COMPRESS_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_COMPRESS_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-all" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-gzip-first" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_COMPRESS_MIN_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_COMPRESS_MIN_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-min" 180 || return 1

    # The load balancer algorithms: five routes on the main gateway, one
    # policy each, three Services.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "lb-rr" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "lb-lr" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "lb-random" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "lb-hash" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "lb-orca" 180 || return 1

    local ref
    ref="$(envoy_service_ref "${POC_GATEWAY}" || true)"
    if [ -n "$ref" ]; then
        echo "=== waiting for the LoadBalancer address of service/${ref} ==="
        # Not fatal: the address is only needed by the "external access"
        # case. If k3s never fills it in, that case fails with a clear
        # message while the other 19 still report their result.
        wait_for_loadbalancer_address "${ref%%/*}" "${ref#*/}" 180 ||
            echo "::warning::service/${ref} has no LoadBalancer address yet — the external access case will report the failure"
    fi

    echo
    echo "setup complete"
}

# ---------------------------------------------------------------------------
# Validation cases
# ---------------------------------------------------------------------------

case_cluster_node_ready() {
    kubectl get nodes -o wide
    kubectl wait --for=condition=Ready node --all --timeout=60s >/dev/null
}

case_controller_ready() {
    kubectl -n "$EG_NAMESPACE" get deployment envoy-gateway
    kubectl -n "$EG_NAMESPACE" wait --for=condition=Available \
        deployment/envoy-gateway --timeout=60s >/dev/null
}

case_gatewayclass_accepted() {
    kubectl -n "$POC_NAMESPACE" get gatewayclass "$POC_GATEWAYCLASS" \
        -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}){"\n"}{end}'
    wait_for_gatewayclass_accepted "${POC_NAMESPACE}" "${POC_GATEWAYCLASS}" 30
}

case_gateway_programmed() {
    kubectl -n "$POC_NAMESPACE" get gateway "$POC_GATEWAY" -o yaml | sed -n '/^status:/,$p'
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_GATEWAY}" 30
}

case_envoy_proxy_ready() {
    local ns
    ns="$(envoy_proxy_namespace "$POC_GATEWAY")" || {
        echo "no Envoy proxy infrastructure found"
        return 1
    }
    kubectl -n "$ns" get pods \
        -l gateway.envoyproxy.io/owning-gateway-name="$POC_GATEWAY" -o wide
    wait_for_envoy_proxy_ready "${POC_GATEWAY}" 60
}

case_httproute_accepted() {
    kubectl -n "$POC_NAMESPACE" get httproute "$POC_ROUTE" "$POC_ROUTE_HOST"
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE}" 30 &&
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE_HOST}" 30
}

# Path-prefix routing: /v1 → echo-v1, /v2 → echo-v2.
case_path_prefix_routing() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/v1" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /v1, got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "expected body 'backend-v1' for /v1, got: $(printf '%s' "$REQ_BODY" | head -2)"
        return 1
    fi

    gw_request "${url}/v2" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /v2, got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "backend-v2" <<<"$REQ_BODY"; then
        echo "expected body 'backend-v2' for /v2, got: $(printf '%s' "$REQ_BODY" | head -2)"
        return 1
    fi
    echo "path prefix routing OK"
}

# Header matching: /hdr with `x-route: v2` → echo-v2, without → echo-v1.
case_header_match_routing() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/hdr/x" -H "x-route: v2" || true
    if [ "$REQ_CODE" != "200" ] || ! grep -q "backend-v2" <<<"$REQ_BODY"; then
        echo "expected backend-v2 for /hdr with x-route:v2, got ${REQ_CODE} $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    gw_request "${url}/hdr/x" -H "x-route: v1" || true
    if [ "$REQ_CODE" != "200" ] || ! grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "expected backend-v1 for /hdr with x-route:v1, got ${REQ_CODE} $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "header match routing OK"
}

# Weighted traffic split: 100 requests to /split must reach both
# backends, each with roughly half of the traffic.
case_weighted_traffic_split() {
    local url count=100 v1=0 v2=0 other=0 body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # One exec with a loop inside the pod — 100 `kubectl exec` calls
    # would add minutes to the run.
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        i=0
        while [ \$i -lt ${count} ]; do
            curl -sS --max-time 10 '${url}/split' || echo 'REQUEST_FAILED'
            echo
            i=\$((i + 1))
        done" 2>/dev/null)"

    local line
    while IFS= read -r line; do
        case "$line" in
            *backend-v1*) v1=$((v1 + 1)) ;;
            *backend-v2*) v2=$((v2 + 1)) ;;
            "")            ;;
            *)            other=$((other + 1)); echo "unexpected body: $line" ;;
        esac
    done <<< "$body"

    echo "backend-v1: ${v1}, backend-v2: ${v2}, other: ${other} (of ${count})"
    if [ "$other" -ne 0 ]; then
        echo "some requests did not return a backend body"
        return 1
    fi
    if [ "$v1" -eq 0 ] || [ "$v2" -eq 0 ]; then
        echo "both backends must receive traffic"
        return 1
    fi
    # 50/50 split with a tolerance of ±20 percentage points.
    if [ "$v1" -lt 30 ] || [ "$v1" -gt 70 ] || [ "$v2" -lt 30 ] || [ "$v2" -gt 70 ]; then
        echo "traffic split is too skewed: v1=${v1} v2=${v2}"
        return 1
    fi
    echo "weighted traffic split OK"
}

# Hostname matching: /host/x with Host: v2.example.com → echo-v2;
# the same path with another Host must not match any rule → 404.
case_hostname_routing() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/host/x" -H "Host: v2.example.com" || true
    if [ "$REQ_CODE" != "200" ] || ! grep -q "backend-v2" <<<"$REQ_BODY"; then
        echo "expected backend-v2 for Host: v2.example.com, got ${REQ_CODE} $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    gw_request "${url}/host/x" -H "Host: other.example.com" || true
    if [ "$REQ_CODE" != "404" ]; then
        echo "expected 404 for an unmatched hostname, got ${REQ_CODE}"
        return 1
    fi
    echo "hostname routing OK"
}

# URLRewrite filter: /rewrite must reach the backend as /v1.
case_url_rewrite_filter() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/rewrite" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /rewrite, got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "path=/v1" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/v1, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "URLRewrite filter OK"
}

# Request headers must survive the hop through Envoy.
#
# The /rewrite rule is served by echo-hdr, which reflects the request
# back — that is where the header can be observed.
case_header_propagation_to_backend() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/rewrite" -H "x-probe: poc-probe-42" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "probe=poc-probe-42" <<<"$REQ_BODY"; then
        echo "expected the backend to see probe=poc-probe-42"
        return 1
    fi
    echo "header propagation OK"
}

# RequestRedirect filter: /old must answer 301 with a Location header.
case_request_redirect_filter() {
    local url headers
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/old" || true
    if [ "$REQ_CODE" != "301" ]; then
        echo "expected 301 for /old, got ${REQ_CODE}"
        return 1
    fi

    headers="$(gw_response_headers "${url}/old")"
    echo "${headers}" | head -5 | sed 's/^/    /'
    if ! grep -qi "^location:.*/v1" <<<"${headers}"; then
        echo "expected a Location header pointing at /v1"
        return 1
    fi
    echo "RequestRedirect filter OK"
}

# A request that matches no rule must be answered with 404.
case_unmatched_path_404() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/no-such-path" || true
    if [ "$REQ_CODE" != "404" ]; then
        echo "expected 404 for an unmatched path, got ${REQ_CODE}"
        return 1
    fi
    echo "404 on unmatched path OK"
}

# TLS termination on the HTTPS listener.
case_https_listener() {
    local url
    url="$(gateway_service_url_tls)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/v1" -k || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 over HTTPS, got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "expected body 'backend-v1' over HTTPS, got: $(printf '%s' "$REQ_BODY" | head -2)"
        return 1
    fi
    echo "HTTPS listener OK"
}

# Access from outside the cluster, through the k3s ServiceLB host port.
case_external_loadbalancer_access() {
    local addr svc
    addr="$(gateway_address "${POC_GATEWAY}")" || {
        echo "no load balancer address available"
        return 1
    }
    svc="$(envoy_service_ref "${POC_GATEWAY}")"
    echo "service=${svc} address=${addr}"

    # The svclb DaemonSet needs a moment to bind the host port after the
    # Service exists — retry instead of failing on the first attempt.
    local i code=""
    for i in $(seq 1 20); do
        code="$(curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "http://${addr}/v1" 2>/dev/null)"
        [ "$code" = "200" ] && break
        sleep 3
    done
    if [ "$code" != "200" ]; then
        echo "expected 200 from http://${addr}/v1, got '${code}' after ${i} attempt(s)"
        return 1
    fi

    # The HTTPS listener must be reachable through the same host port.
    code="$(curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' "https://${addr}/v1" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "expected 200 from https://${addr}/v1, got '${code}'"
        return 1
    fi
    echo "external LoadBalancer access OK"
}

# The Envoy access log must contain the request that was just made.
case_access_log_emitted() {
    local url marker pod_ns ref logs
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    marker="poc-accesslog-$$"

    gw_request "${url}/v1/${marker}" || true
    [ "$REQ_CODE" = "200" ] || { echo "probe request failed with ${REQ_CODE}"; return 1; }

    pod_ns="$(envoy_proxy_namespace "$POC_GATEWAY")" || {
        echo "no envoy pod found"
        return 1
    }

    # The access log is written to stdout, so it shows up in the
    # container log of the Envoy proxy. The pod has two containers
    # (envoy + shutdown-manager) — ask for the envoy one explicitly
    # instead of relying on it being first.
    #
    # Every proxy replica has to be checked: with two replicas the
    # request may well have been served by the second one.
    local i pod
    for i in $(seq 1 10); do
        for pod in $(envoy_pod_names); do
            logs="$(kubectl -n "$pod_ns" logs "$pod" -c envoy --tail=200 2>/dev/null)"
            if grep -q "$marker" <<<"$logs"; then
                echo "access log entry (from ${pod}):"
                grep "$marker" <<<"$logs" | tail -1 | sed 's/^/    /'
                return 0
            fi
        done
        sleep 2
    done
    echo "no access log entry found for ${marker}"
    return 1
}

# Envoy's Prometheus endpoint must expose the request counters.
case_prometheus_metrics() {
    local out
    out="$(envoy_admin_get "/stats/prometheus" 19000)" || return 1

    if grep -q "envoy_cluster_upstream_rq_total" <<<"$out"; then
        grep -m3 "envoy_cluster_upstream_rq_total" <<<"$out" | sed 's/^/    /'
        return 0
    fi
    if grep -q "envoy_http_downstream_rq_total" <<<"$out"; then
        grep -m3 "envoy_http_downstream_rq_total" <<<"$out" | sed 's/^/    /'
        return 0
    fi
    echo "no Envoy request counters found on /stats/prometheus"
    return 1
}

# ---------------------------------------------------------------------------
# Envoy Gateway extension API cases
# ---------------------------------------------------------------------------

# HTTP Basic Authentication, enforced by an Envoy Gateway SecurityPolicy.
#
# Three checks: no credentials and wrong credentials are rejected, valid
# credentials are let through — and the authenticated user reaches the
# backend in the forwarded header.
case_basic_auth() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/auth" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 without credentials, got ${REQ_CODE}"
        return 1
    fi

    gw_request "${url}/auth" -u "${POC_BASIC_AUTH_USER}:wrong-password" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 with a wrong password, got ${REQ_CODE}"
        return 1
    fi

    gw_request "${url}/auth" -u "${POC_BASIC_AUTH_USER}:${POC_BASIC_AUTH_PASSWORD}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 with valid credentials, got ${REQ_CODE}"
        return 1
    fi
    # The username must reach the backend, not just pass the check.
    if ! grep -q "probe=${POC_BASIC_AUTH_USER}" <<<"$REQ_BODY"; then
        echo "the authenticated user was not forwarded to the backend: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "basic auth enforced, ${POC_BASIC_AUTH_USER} forwarded to the backend"
}

# API key authentication, enforced by an Envoy Gateway SecurityPolicy.
#
# The credentials live in an Opaque Secret: one entry per client, the
# key is the client id and the value is the API key.
#
# Three checks: no key and a wrong key are rejected, the right key is
# let through — and the client id reaches the backend while the key
# itself does not.
#
# The client id travels in "x-api-client" (the echo backend reflects
# it as "client="). The header is not "x-probe": as soon as a JWT
# policy exists, the jwt_authn filter is installed on the whole
# listener and it writes the claim into its own header on every
# request — a shared header name would be overwritten.
case_api_key_auth() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/apikey" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 without an API key, got ${REQ_CODE}"
        return 1
    fi

    gw_request "${url}/apikey" -H "x-api-key: wrong-key" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 with a wrong API key, got ${REQ_CODE}"
        return 1
    fi

    gw_request "${url}/apikey" -H "x-api-key: ${POC_API_KEY}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 with a valid API key, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    # The client id must reach the backend, not just pass the check.
    if ! grep -q "client=${POC_API_KEY_CLIENT}" <<<"$REQ_BODY"; then
        echo "the client id was not forwarded to the backend: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    # The key must not: the backend reflects the header it received,
    # so a key that travelled on would show up in the answer.
    if grep -q "${POC_API_KEY}" <<<"$REQ_BODY"; then
        echo "the API key reached the backend: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "API key enforced, ${POC_API_KEY_CLIENT} forwarded to the backend without the key"
}

# JWT authentication, enforced by an Envoy Gateway SecurityPolicy.
#
# The signature is verified against a JWKS in a ConfigMap (localJWKS):
# no JWKS server, nothing to fetch over the network.
#
# Three checks: no token and a token signed by another key are
# rejected, the right token is let through — and its claim reaches the
# backend as a header.
#
# The claim travels in "x-jwt-sub" (the echo backend reflects it as
# "jwt="). The header is not "x-probe": the jwt_authn filter runs on
# the whole listener, so it writes this header on every request that
# goes through it — empty when the request carries no valid token —
# and a header shared with another policy would lose its value.
case_jwt_auth() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/jwt" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 without a token, got ${REQ_CODE}"
        return 1
    fi

    # The token carries the key id of the key in the JWKS, but it was
    # signed with another one: the signature does not match.
    gw_request "${url}/jwt" -H "Authorization: Bearer ${POC_JWT_BAD_TOKEN}" || true
    if [ "$REQ_CODE" != "401" ]; then
        echo "expected 401 with a token signed by another key, got ${REQ_CODE}"
        return 1
    fi

    gw_request "${url}/jwt" -H "Authorization: Bearer ${POC_JWT_TOKEN}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 with a valid token, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    # The claim must reach the backend, not just pass the check.
    if ! grep -q "jwt=${POC_JWT_SUBJECT}" <<<"$REQ_BODY"; then
        echo "the claim was not forwarded to the backend: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "JWT enforced, the sub claim reached the backend"
}

# Authorization, enforced by an Envoy Gateway SecurityPolicy.
#
# Authentication answers "who is this?", authorization answers "is this
# request allowed at all?". The rules are evaluated in order and the
# **first match wins** — the rest are skipped. `defaultAction` decides
# what happens to a request that matches no rule (Deny, if it is not
# set).
#
# The policy allows every read, allows writes for one team (matched by
# a request header) and denies the rest. The last rule is shadowed on
# purpose: a request that carries both headers matches the allow rule
# first and goes through — that is what "first match wins" means.
case_authorization() {
    local url

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # A read matches the first rule.
    gw_request "${url}/authz" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a GET, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # A write from the team the second rule names is allowed.
    gw_request "${url}/authz" -X POST -d '{}' -H "x-poc-team: team-a" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a POST from team-a, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # A write from another team matches no rule → denied.
    gw_request "${url}/authz" -X POST -d '{}' -H "x-poc-team: team-b" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 for a POST from team-b, got ${REQ_CODE}"
        return 1
    fi

    # A write without any identity matches no rule either.
    gw_request "${url}/authz" -X POST -d '{}' || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 for a POST without a team header, got ${REQ_CODE}"
        return 1
    fi

    # The deny rule comes last, so the allow rule above wins for a
    # request that carries both headers.
    gw_request "${url}/authz" -X POST -d '{}' \
        -H "x-poc-team: team-a" -H "x-poc-legacy: true" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a POST carrying both headers, got ${REQ_CODE}"
        return 1
    fi

    # The same request without the team header hits the deny rule.
    gw_request "${url}/authz" -X POST -d '{}' -H "x-poc-legacy: true" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 for a POST from a legacy client, got ${REQ_CODE}"
        return 1
    fi

    echo "reads are allowed, writes only for team-a, the rest is denied"
}

# CSRF protection, enforced by an Envoy Gateway SecurityPolicy.
#
# The CSRF filter looks at the Origin header of **mutating** requests
# (POST/PUT/DELETE/PATCH) and refuses the ones that come from another
# site. The browser sends Origin on its own, so a cross-site form post
# is exactly what this stops. GET and HEAD are never blocked — a
# cross-site read is not what this filter is for.
#
# The origin the client used to reach the gateway is always allowed;
# `additionalOrigins` adds more.
case_csrf() {
    local url origin allowed="http://allowed.example.com" denied="http://evil.example.com"

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    # The origin of the request itself: the host the client used.
    origin="http://${url#http://}"

    # A write from another site is refused.
    gw_request "${url}/csrf" -X POST -d '{}' -H "Origin: ${denied}" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 for a POST from ${denied}, got ${REQ_CODE}"
        return 1
    fi

    # A write without any Origin is refused as well (curl sends no
    # Referer either, so there is nothing to fall back to).
    gw_request "${url}/csrf" -X POST -d '{}' || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 for a POST without an Origin header, got ${REQ_CODE}"
        return 1
    fi

    # A write from a site on the allow list goes through.
    gw_request "${url}/csrf" -X POST -d '{}' -H "Origin: ${allowed}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a POST from ${allowed}, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The site's own origin is allowed too.
    gw_request "${url}/csrf" -X POST -d '{}' -H "Origin: ${origin}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a POST from ${origin}, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # A read is never blocked, whatever the Origin says.
    gw_request "${url}/csrf" -H "Origin: ${denied}" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a GET from ${denied}, got ${REQ_CODE}"
        return 1
    fi

    echo "only mutating requests from a foreign origin are refused"
}

# Send a request to a listener that speaks the PROXY protocol.
#
# A layer-4 load balancer in front of Envoy writes a PROXY header
# before the HTTP request; Envoy reads the client address from it and
# puts that address into X-Forwarded-For. socat is the tool for it:
# the payload is a PROXY header followed by an ordinary HTTP request.
#
# The header goes out on its own, before the request: that is the order
# a load balancer uses — it writes the header as soon as the connection
# is up, the request follows later — and it keeps the header from
# arriving glued to the request.
#
# Usage: proxy_protocol_request <host> <port> <client-ip> <path> [mode]
#
#   mode: split (default) — the header in its own write, the request
#                           in a second one
#         single           — header and request in one write
proxy_protocol_request() {
    local host="$1" port="$2" client_ip="$3" path="$4" mode="${5:-split}"
    local header="" request=""
    # The caller may hand in "host:port" (that is how the gateway URL
    # is built); the address below needs the host on its own.
    host="${host%%:*}"
    # PROXY TCP4 <client-ip> <proxy-ip> <client-port> <proxy-port>
    header="PROXY TCP4 ${client_ip} 10.96.0.1 12345 ${port}\r\n"
    request="GET ${path} HTTP/1.1\r\nHost: ${host}:${port}\r\nConnection: close\r\n\r\n"
    if [ "${mode}" = "single" ]; then
        kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
            sh -c "printf '${header}${request}' | socat -T5 - TCP:${host}:${port}" 2>&1
    else
        kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
            sh -c "{ printf '${header}'; sleep 1; printf '${request}'; } | socat -T5 - TCP:${host}:${port}" 2>&1
    fi
}

# The last lines of a proxy's own log — the reason a request did not
# get through (a proxy protocol error, a TLS handshake error, ...).
#
# Usage: envoy_log_tail <gateway> [lines]
envoy_log_tail() {
    local gw="$1" lines="${2:-30}" ns pod
    ns="$(envoy_proxy_namespace "$gw")" || return 1
    pod="$(kubectl -n "$ns" get pods \
        -l "gateway.envoyproxy.io/owning-gateway-name=${gw}" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "$pod" ] || return 1
    kubectl -n "$ns" logs "$pod" -c envoy --tail="${lines}" 2>&1
}

# What the gateway says about a request that did not get through: the
# counters of the listener and the proxy's own log.
#
# Usage: proxy_protocol_diagnostics [gateway]
proxy_protocol_diagnostics() {
    local gw="${1:-$POC_PROXY_GATEWAY}"
    echo "--- proxy protocol counters ---"
    envoy_admin_all_pods "/stats?filter=proxy_proto" "proxy_proto" "${gw}" || true
    echo "--- downstream connections ---"
    envoy_admin_all_pods "/stats?filter=downstream_cx" \
        "downstream_cx_(total|destroy|close|no_filter)" "${gw}" || true
    echo "--- proxy log ---"
    envoy_log_tail "${gw}" 40 || true
}

# The downstream PROXY protocol: the gateway *reads* a PROXY header and
# takes the client address from it.
#
# T53 covers the other direction (the gateway writes a PROXY header
# towards the backend). Here the load balancer in front of Envoy writes
# one, so the address the backend sees is the one in that header — not
# the address of the pod the request came from.
case_proxy_protocol_downstream() {
    local url opt_url out mode

    url="$(gateway_service_url_for "${POC_PROXY_GATEWAY}" "${POC_PROXY_PORT}")" || { echo "gateway service not found"; return 1; }
    opt_url="$(gateway_service_url_for "${POC_PROXY_OPT_GATEWAY}" "${POC_PROXY_OPT_PORT}")" || { echo "gateway service not found"; return 1; }

    # A request with a PROXY header is served, and the address in that
    # header is the one the backend sees.
    #
    # The address in the header comes from the documentation range
    # (192.0.2.0/24): it cannot be the address of the pod the request
    # came from, so a backend that reports it proves that the address
    # came out of the header.
    #
    # Three ways of sending the header are tried, in order of
    # preference: the header on its own, the header glued to the
    # request, and curl (the documented client, which writes the header
    # itself — it can only write its own address, so the address
    # cannot be checked in that case).
    local served="" checked=""
    for mode in split single curl; do
        case "${mode}" in
            split|single)
                out="$(proxy_protocol_request "${url#http://}" "${POC_PROXY_PORT}" 192.0.2.10 /proxydown "${mode}")"
                ;;
            curl)
                gw_request "${url}/proxydown" --haproxy-protocol || true
                out="code=${REQ_CODE} error=${REQ_ERROR} body=${REQ_BODY}"
                ;;
        esac
        echo "${mode}: $(printf '%s' "${out}" | tr '\r\n' '  ' | cut -c1-300)"
        # The first way that works is the one the rest of the case uses.
        [ -n "${served}" ] && continue
        if [ "${mode}" = "curl" ]; then
            if [ "${REQ_CODE}" = "200" ]; then
                served="${mode}"
            fi
        elif grep -q "HTTP/1.1 200" <<<"${out}"; then
            served="${mode}"
            checked="${out}"
        fi
    done
    if [ -z "${served}" ]; then
        echo "expected 200 for a request with a PROXY header"
        proxy_protocol_diagnostics
        return 1
    fi
    echo "the PROXY header was accepted when it was sent as '${served}'"
    if [ -n "${checked}" ] && ! grep -q "xff=192.0.2.10" <<<"${checked}"; then
        echo "the client address from the PROXY header did not reach the backend"
        echo "backend saw: ${checked}"
        return 1
    fi

    # The same listener refuses a request without a PROXY header: the
    # connection is closed before it becomes an HTTP request, so the
    # client sees an empty reply instead of a response.
    gw_request "${url}/proxydown" || true
    echo "without a PROXY header: code=${REQ_CODE} error=${REQ_ERROR}"
    if [ "${REQ_CODE}" = "200" ]; then
        echo "expected the listener to refuse a request without a PROXY header"
        return 1
    fi

    # The listener that takes the PROXY header as optional serves both
    # kinds of connection.
    gw_request "${opt_url}/proxydown-opt" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a request without a PROXY header on the optional listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    if [ "${served}" = "curl" ]; then
        gw_request "${opt_url}/proxydown-opt" --haproxy-protocol || true
        if [ "${REQ_CODE}" != "200" ]; then
            echo "expected 200 for a request with a PROXY header on the optional listener, got ${REQ_CODE} ${REQ_ERROR}"
            return 1
        fi
    else
        out="$(proxy_protocol_request "${opt_url#http://}" "${POC_PROXY_OPT_PORT}" 192.0.2.11 /proxydown-opt "${served}")"
        if ! grep -q "HTTP/1.1 200" <<<"${out}"; then
            echo "expected 200 for a request with a PROXY header on the optional listener"
            return 1
        fi
        if ! grep -q "xff=192.0.2.11" <<<"${out}"; then
            echo "the client address from the PROXY header did not reach the backend"
            return 1
        fi
    fi

    echo "the PROXY header decides the client address, and it is required on one listener"
}

# The request header settings of a ClientTrafficPolicy.
#
# Every setting is compared against the listener that does *not* have
# it: the main Gateway keeps the defaults (underscores rejected, the
# client's X-Request-ID replaced, no x-envoy-* headers, 60 KiB of
# request headers), so each assertion says what the default is and
# what the policy changes.
case_client_traffic_policy_headers() {
    local url main_url headers big

    url="$(gateway_service_url_for "${POC_HEADERS_GATEWAY}" "${POC_HEADERS_PORT}")" || { echo "gateway service not found"; return 1; }
    main_url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # A header whose name contains an underscore: refused by default
    # (400), passed on when the listener is told to allow it.
    gw_request "${url}/hdrs" -H "x_poc_under: hello" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a request with an underscored header, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "under=hello" <<<"${REQ_BODY}"; then
        echo "the underscored header did not reach the backend: ${REQ_BODY}"
        return 1
    fi

    gw_request "${main_url}/rewrite" -H "x_poc_under: hello" || true
    if [ "${REQ_CODE}" != "400" ]; then
        echo "expected 400 for an underscored header on the default listener, got ${REQ_CODE}"
        return 1
    fi

    # X-Request-ID: the listener that is told to generate one replaces
    # the id the client chose with a UUID of its own.
    gw_request "${url}/hdrs" -H "X-Request-ID: poc-req-42" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a request with an X-Request-ID, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if grep -q "reqid=poc-req-42" <<<"${REQ_BODY}"; then
        echo "the X-Request-ID of the client was not replaced: ${REQ_BODY}"
        return 1
    fi
    if ! grep -qE "reqid=[0-9a-f]{8}-[0-9a-f]{4}-" <<<"${REQ_BODY}"; then
        echo "the gateway did not generate an X-Request-ID of its own: ${REQ_BODY}"
        return 1
    fi

    # The other way around: without the setting the id of the client
    # reaches the backend unchanged.
    gw_request "${main_url}/rewrite" -H "X-Request-ID: poc-req-42" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a request with an X-Request-ID, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "reqid=poc-req-42" <<<"${REQ_BODY}"; then
        echo "the default listener did not keep the X-Request-ID of the client: ${REQ_BODY}"
        return 1
    fi

    # Envoy's own x-envoy-* headers are suppressed by default.
    headers="$(gw_response_headers "${url}/hdrs")"
    echo "response headers of the headers gateway:"
    printf '%s\n' "${headers}" | sed 's/^/  /'
    if ! grep -qiE "^x-envoy-upstream-service-time:[[:space:]]*[0-9]" <<<"${headers}"; then
        echo "expected an x-envoy-upstream-service-time response header"
        return 1
    fi
    headers="$(gw_response_headers "${main_url}/rewrite")"
    if grep -qiE "^x-envoy-upstream-service-time:[[:space:]]*[0-9]" <<<"${headers}"; then
        echo "the default listener added x-envoy-upstream-service-time, expected it to be suppressed"
        return 1
    fi

    # "example.com." is "example.com" — the route only answers to that
    # host name, so a 404 would mean the dot was not stripped.
    gw_request "${url}/hostdot" -H "Host: example.com." || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a host with a trailing dot, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The other way around: a host name that does not match the route
    # gets a 404. This is what makes the answer above meaningful —
    # without it, the request could have been answered by the catch-all
    # route of this Gateway.
    gw_request "${url}/hostdot" -H "Host: example.org." || true
    if [ "${REQ_CODE}" != "404" ]; then
        echo "expected 404 for a host name that does not match, got ${REQ_CODE}"
        return 1
    fi

    # Too much request header: 431 (not 400, not 413).
    big="$(printf '%4096s' '' | tr ' ' 'x')"
    gw_request "${url}/hdrs" -H "x-poc-big: ${big}" || true
    if [ "${REQ_CODE}" != "431" ]; then
        echo "expected 431 for 4 KiB of request headers, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    gw_request "${main_url}/rewrite" -H "x-poc-big: ${big}" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for 4 KiB of request headers on the default listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    echo "underscores, request ids, envoy headers, host dots and header limits all behave"
}

# The client-side timeouts of a ClientTrafficPolicy.
#
# Two timers, both about the *client*:
#
#   requestHeadersReceivedTimeout  the headers have to arrive within
#                                  this time. The timer starts with
#                                  the first byte of the headers and is
#                                  disarmed with the last one.
#   requestReceivedTimeout         the whole request — headers *and*
#                                  body — has to arrive within this
#                                  time.
#
# The client is a raw socket: curl sends a request in one go, so the
# only way to make the gateway wait for the rest of a request is to
# write it by hand and stop in the middle.
#
# Which timer fired is told by Envoy's own counters:
# downstream_rq_header_timeout and downstream_rq_timeout. They live
# under the name of the listener — http.<protocol>-<port> — and the
# admin and the readiness listeners keep counters of the same kind,
# so the lookup has to name the listener.
case_client_traffic_policy_timeout() {
    local url host port out before after
    local hdr_before rq_before hdr_after rq_after

    url="$(gateway_service_url_for "${POC_CTIMEOUT_GATEWAY}" "${POC_CTIMEOUT_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    host="${url#http://}"
    host="${host%%:*}"
    port="${url##*:}"

    # An ordinary request is not affected by the timeouts.
    gw_request "${url}/ctimeout" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for an ordinary request, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    before="$(envoy_admin_all_pods "/stats?filter=downstream_rq_(header_)?timeout" \
        "downstream_rq_(header_)?timeout" "${POC_CTIMEOUT_GATEWAY}")"
    hdr_before="$(stat_value_of_listener "${before}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_header_timeout)"
    rq_before="$(stat_value_of_listener "${before}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_timeout)"

    # The headers timer: the client writes the request line and one
    # header, and then stops. The gateway gives up after two seconds
    # and answers 408.
    #
    # The connection is held open for four seconds: a client that
    # closes its side first would look like a broken request, and the
    # gateway would answer 400 instead of running into its timer.
    out="$(tcp_request "${host}" "${port}" \
        'GET /ctimeout HTTP/1.1\r\nHost: poc\r\n' 4)"
    echo "the gateway answered a request whose headers never arrived:"
    printf '%s\n' "${out}" | head -3 | sed 's/^/  /'
    if ! grep -q "408" <<<"${out}"; then
        echo "expected a 408 for a request whose headers never arrived"
        return 1
    fi
    after="$(envoy_admin_all_pods "/stats?filter=downstream_rq_(header_)?timeout" \
        "downstream_rq_(header_)?timeout" "${POC_CTIMEOUT_GATEWAY}")"
    hdr_after="$(stat_value_of_listener "${after}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_header_timeout)"
    rq_after="$(stat_value_of_listener "${after}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_timeout)"
    if [ "${hdr_after}" -le "${hdr_before}" ]; then
        echo "the headers timer did not fire:"
        printf '%s\n' "${after}" | sed 's/^/  /'
        return 1
    fi
    # The request timer allows ten seconds — the answer above came
    # after two, so it cannot be that one.
    if [ "${rq_after}" -ne "${rq_before}" ]; then
        echo "the request timer fired although the headers were missing:"
        printf '%s\n' "${after}" | sed 's/^/  /'
        return 1
    fi

    before="$(envoy_admin_all_pods "/stats?filter=downstream_rq_(header_)?timeout" \
        "downstream_rq_(header_)?timeout" "${POC_CTIMEOUT_GATEWAY}")"
    hdr_before="$(stat_value_of_listener "${before}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_header_timeout)"
    rq_before="$(stat_value_of_listener "${before}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_timeout)"

    # The request timer: the headers are complete, the body is not.
    # The headers timer is disarmed as soon as the headers are done,
    # so this request can only run into the request timer — ten
    # seconds later.
    #
    # The backend is slow on purpose (?delay=30s), so that the answer
    # can only be the one of the gateway: a backend that answers right
    # away would win the race against the timer and the case would
    # prove nothing.
    tcp_request_timed "${host}" "${port}" \
        'POST /ctimeout?delay=30s HTTP/1.1\r\nHost: poc\r\nContent-Length: 100\r\n\r\n0123456789' 12
    echo "the gateway answered a request whose body never arrived (${REQ_SECS}s):"
    printf '%s\n' "${REQ_BODY}" | head -3 | sed 's/^/  /'
    if [ "${REQ_CODE}" != "408" ]; then
        echo "expected a 408 for a request whose body never arrived, got ${REQ_CODE}"
        return 1
    fi
    # The answer comes when the request timer runs out (ten seconds) —
    # not when the headers timer would (two) and not when the backend
    # answers (thirty).
    if [ "${REQ_SECS}" -lt 8 ] || [ "${REQ_SECS}" -gt 15 ]; then
        echo "expected the answer after the ten seconds of the request timer, got ${REQ_SECS}s"
        return 1
    fi
    after="$(envoy_admin_all_pods "/stats?filter=downstream_rq_(header_)?timeout" \
        "downstream_rq_(header_)?timeout" "${POC_CTIMEOUT_GATEWAY}")"
    hdr_after="$(stat_value_of_listener "${after}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_header_timeout)"
    rq_after="$(stat_value_of_listener "${after}" "${POC_CTIMEOUT_PORT}" \
        downstream_rq_timeout)"
    if [ "${rq_after}" -le "${rq_before}" ]; then
        echo "the request timer did not fire:"
        printf '%s\n' "${after}" | sed 's/^/  /'
        return 1
    fi
    # The headers of this request arrived in time, so the headers
    # timer must not have moved.
    if [ "${hdr_after}" -ne "${hdr_before}" ]; then
        echo "the headers timer fired although the headers arrived:"
        printf '%s\n' "${after}" | sed 's/^/  /'
        return 1
    fi

    echo "the headers timer and the request timer both did their job"
}

# The connection limit of a ClientTrafficPolicy.
#
# `connectionLimit.value` is the number of concurrent connections the
# listener accepts. Once the limit is reached, the next connection is
# closed — right away, because no closeDelay is set.
#
# The connections are raw sockets: an ordinary request would be
# answered and the connection closed again before the second one is
# even open.
#
# The order of the steps matters: the counters are read *before* the
# two connections are held open, so that reading them cannot eat into
# the time the held connections are open.
case_client_traffic_policy_connection_limit() {
    local url host port out before after tmp1 tmp2 p1 p2 i

    url="$(gateway_service_url_for "${POC_CONNLIMIT_GATEWAY}" "${POC_CONNLIMIT_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    host="${url#http://}"
    host="${host%%:*}"
    port="${url##*:}"

    # One connection is served as usual.
    gw_request "${url}/connlimit" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for an ordinary request, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The counters before the two connections are held open.
    before="$(envoy_admin_all_pods "/stats?filter=connection_limit" \
        "connection_limit" "${POC_CONNLIMIT_GATEWAY}")"
    echo "the connection limit counters before the two connections are held open:"
    printf '%s\n' "${before}" | sed 's/^/  /'

    tmp1="$(mktemp)"
    tmp2="$(mktemp)"

    # Two connections are held open — that is the limit. They are
    # started in the background so that they are open at the same
    # time, and they are kept alive (no "Connection: close") so that
    # they count as open connections.
    #
    # The response of a held connection is streamed into the file
    # while the connection is still open, so the file can be read
    # before the connections are closed. The idle timeout of socat is
    # longer than the hold: a connection that socat gives up on would
    # not count against the limit any more.
    tcp_request "${host}" "${port}" \
        'GET /connlimit HTTP/1.1\r\nHost: poc\r\n\r\n' 60 120 >"${tmp1}" 2>&1 &
    p1=$!
    tcp_request "${host}" "${port}" \
        'GET /connlimit HTTP/1.1\r\nHost: poc\r\n\r\n' 60 120 >"${tmp2}" 2>&1 &
    p2=$!

    # Both of them are answered while they stay open.
    for i in $(seq 1 15); do
        if grep -q "HTTP/1.1 200" "${tmp1}" && grep -q "HTTP/1.1 200" "${tmp2}"; then
            break
        fi
        sleep 1
    done

    # Both of them count against the limit.
    after="$(envoy_admin_all_pods "/stats?filter=connection_limit" \
        "connection_limit" "${POC_CONNLIMIT_GATEWAY}")"
    echo "the connection limit counters with the two connections open:"
    printf '%s\n' "${after}" | sed 's/^/  /'
    if [ "$(stat_value "${after}" active_connections)" -lt 2 ]; then
        echo "the two connections are not counted against the limit"
        kill "$p1" "$p2" >/dev/null 2>&1 || true
        rm -f "${tmp1}" "${tmp2}"
        return 1
    fi

    # The third one is over the limit: it is closed before it becomes
    # a request, so the client gets no answer at all.
    out="$(tcp_request "${host}" "${port}" \
        'GET /connlimit HTTP/1.1\r\nHost: poc\r\n\r\n' 2)"
    echo "the connection over the limit got:"
    printf '%s\n' "${out}" | head -3 | sed 's/^/  /'
    if grep -q "HTTP/1.1 200" <<<"${out}"; then
        echo "the connection over the limit was served anyway"
        kill "$p1" "$p2" >/dev/null 2>&1 || true
        rm -f "${tmp1}" "${tmp2}"
        return 1
    fi

    # Envoy's own counter says that the connection was refused
    # because of the limit.
    after="$(envoy_admin_all_pods "/stats?filter=connection_limit" \
        "connection_limit" "${POC_CONNLIMIT_GATEWAY}")"
    echo "the connection limit counters after the third connection:"
    printf '%s\n' "${after}" | sed 's/^/  /'
    if [ "$(stat_value "${after}" limited_connections)" -le \
         "$(stat_value "${before}" limited_connections)" ]; then
        echo "the connection limit did not refuse the third connection"
        kill "$p1" "$p2" >/dev/null 2>&1 || true
        rm -f "${tmp1}" "${tmp2}"
        return 1
    fi

    # The two connections that were within the limit were served.
    if ! grep -q "HTTP/1.1 200" "${tmp1}" || ! grep -q "HTTP/1.1 200" "${tmp2}"; then
        echo "the connections within the limit were not served:"
        printf '%s\n' "${tmp1}" | head -3 | sed 's/^/  /'
        printf '%s\n' "${tmp2}" | head -3 | sed 's/^/  /'
        kill "$p1" "$p2" >/dev/null 2>&1 || true
        rm -f "${tmp1}" "${tmp2}"
        return 1
    fi

    # The connections are not needed any more — they would sit there
    # for a minute otherwise.
    kill "$p1" "$p2" >/dev/null 2>&1 || true
    wait "$p1" "$p2" >/dev/null 2>&1 || true
    rm -f "${tmp1}" "${tmp2}"

    echo "the connection over the limit was closed, the two within it were served"
}

# The path normalization of a ClientTrafficPolicy: adjacent slashes.
#
# By default Envoy merges adjacent slashes: "/headers//x" becomes
# "/headers/x" before the route is looked up and before the backend
# sees the request. With `disableMergeSlashes: true` the path is left
# alone.
#
# The route of this Gateway is the same one the main Gateway has
# ("/headers" → the echo backend, which reflects the path it
# received), so the two requests differ in nothing but the policy.
case_client_traffic_policy_merge_slashes() {
    local url main_url

    url="$(gateway_service_url_for "${POC_MERGESLASHES_GATEWAY}" "${POC_MERGESLASHES_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    main_url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The path is left alone: the backend sees the two slashes.
    gw_request "${url}/headers//x" --path-as-is || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a path with adjacent slashes, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "path=/headers//x" <<<"${REQ_BODY}"; then
        echo "the backend did not see the unmerged path: ${REQ_BODY}"
        return 1
    fi

    # The same request on the listener that keeps the default: the
    # slashes are merged.
    gw_request "${main_url}/headers//x" --path-as-is || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a path with adjacent slashes on the default listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "path=/headers/x" <<<"${REQ_BODY}"; then
        echo "the backend did not see the merged path: ${REQ_BODY}"
        return 1
    fi

    echo "the adjacent slashes are merged by default and kept when the policy says so"
}

# The :scheme of a request — `ClientTrafficPolicy.spec.scheme`.
#
# Preserve (the default) passes the scheme of the client on to the
# backend; MatchBackend replaces it with the transport protocol of the
# upstream connection — "https" when the backend is reached over TLS.
#
# The upstream here speaks HTTP/1.1, which has no pseudo-headers, so
# the scheme is not visible at the backend. The access log of the
# proxy is where it shows up: the scheme of the request that was
# forwarded.
#
# Both listeners of this Gateway point at the same TLS backend, so the
# only thing that differs between the two requests is the policy.
case_client_traffic_policy_scheme() {
    local match_url preserve_url marker logs match_line preserve_line i

    match_url="$(gateway_service_url_for "${POC_SCHEME_GATEWAY}" "${POC_SCHEME_MATCH_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    preserve_url="$(gateway_service_url_for "${POC_SCHEME_GATEWAY}" "${POC_SCHEME_PRESERVE_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    marker="poc-scheme-$$"
    gw_request "${match_url}/scheme/match-${marker}" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 on the MatchBackend listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    gw_request "${preserve_url}/scheme/preserve-${marker}" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 on the Preserve listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The access log of the proxy: the scheme of the request that went
    # upstream.
    match_line=""
    preserve_line=""
    for i in $(seq 1 15); do
        logs="$(envoy_log_tail "${POC_SCHEME_GATEWAY}" 200)"
        match_line="$(grep -F "match-${marker}" <<<"${logs}" | head -1)"
        preserve_line="$(grep -F "preserve-${marker}" <<<"${logs}" | head -1)"
        if [ -n "${match_line}" ] && [ -n "${preserve_line}" ]; then
            break
        fi
        sleep 2
    done
    echo "the access log of the MatchBackend request:"
    printf '%s\n' "${match_line}" | sed 's/^/  /'
    echo "the access log of the Preserve request:"
    printf '%s\n' "${preserve_line}" | sed 's/^/  /'

    if [ -z "${match_line}" ] || [ -z "${preserve_line}" ]; then
        echo "no access log entry for the two requests"
        return 1
    fi
    if ! grep -q '"scheme":"https"' <<<"${match_line}"; then
        echo "the scheme of the MatchBackend request is not the one of the backend"
        return 1
    fi
    if ! grep -q '"scheme":"http"' <<<"${preserve_line}"; then
        echo "the scheme of the Preserve request is not the one of the client"
        return 1
    fi

    echo "the scheme follows the backend with MatchBackend and the client with Preserve"
}

# The x-forwarded-client-cert header — `ClientTrafficPolicy.spec.headers`.
#
# The listener terminates TLS and asks the client for a certificate.
# The policy puts the details of that certificate into the
# x-forwarded-client-cert header (SanitizeSet replaces whatever the
# client sent).
#
# The Gateway has a second, plain listener with the same policy: there
# is no client certificate there, so the header stays empty.
case_client_traffic_policy_xfcc() {
    local url https_url body code err

    url="$(gateway_service_url_for "${POC_XFCC_GATEWAY}" "${POC_XFCC_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    https_url="$(gateway_service_url_for "${POC_XFCC_GATEWAY}" "${POC_XFCC_HTTPS_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    https_url="https://${https_url#http://}"

    if ! mtls_copy_certs_to_client; then
        return 1
    fi

    # With a client certificate: the header carries the details of it.
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 --cert /tmp/client.crt --key /tmp/client.key \
        "${https_url}/xfcc" 2>/dev/null)"
    if ! grep -q "backend=echo-hdr" <<<"${body}"; then
        echo "the request with a client certificate did not reach the backend: ${body}"
        return 1
    fi
    if ! grep -q "Subject" <<<"${body}"; then
        echo "the backend did not see the subject of the client certificate: ${body}"
        return 1
    fi
    if ! grep -q "CN=poc-client" <<<"${body}"; then
        echo "the subject of the client certificate did not reach the backend: ${body}"
        return 1
    fi
    # certDetailsToAdd asks for the issuer as well — the CA that
    # signed the client certificate.
    if ! grep -q "CN=poc-mtls-ca" <<<"${body}"; then
        echo "the issuer of the client certificate did not reach the backend: ${body}"
        return 1
    fi

    # Without a client certificate the handshake is refused: there is
    # no HTTP response at all.
    err="$(mktemp)"
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' \
        "${https_url}/xfcc" 2>"${err}")"
    local err_text
    err_text="$(cat "${err}")"
    rm -f "${err}"
    if [ "${code}" != "000" ]; then
        echo "the gateway answered ${code} without a client certificate"
        return 1
    fi
    if ! grep -qiE "ssl|tls|certificat|alert|reset|empty reply|closed|broken pipe|send failure|recv failure" <<<"${err_text}"; then
        echo "the request failed, but not with a TLS error: ${err_text}"
        return 1
    fi

    # The plain listener of the same Gateway: the same policy, but
    # there is no client certificate — so no header.
    gw_request "${url}/xfcc" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 on the plain listener, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if grep -qE "xfcc=.+Subject" <<<"${REQ_BODY}"; then
        echo "the plain listener put a client certificate into the header: ${REQ_BODY}"
        return 1
    fi

    echo "the client certificate reached the backend as a header, and only where there was one"
}

# Which address does the gateway send the request to: the Pod behind
# the Service, or the ClusterIP of the Service itself?
#
# `routingType: Service` makes Envoy talk to the ClusterIP and leaves
# the choice of the Pod to kube-proxy; `Endpoint` (the default) makes
# Envoy talk to the Pod directly and balance the requests over the
# Pods itself.
#
# The address is in the access log: `upstream_host` is the address
# Envoy connected to for that request.
case_backend_traffic_policy_routing_type() {
    local url svc_ip pod_ip endpoint_host service_host status

    url="$(gateway_service_url_for "${POC_ROUTING_GATEWAY}" "${POC_ROUTING_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    # The policy has to be accepted: a policy that was not accepted
    # never reaches the data plane, and the two routes would then
    # behave the same for a reason that has nothing to do with the
    # routing type.
    status="$(backend_traffic_policy_accepted eg-poc-routing-service status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted eg-poc-routing-service reason) — $(backend_traffic_policy_accepted eg-poc-routing-service message)"
        return 1
    fi

    svc_ip="$(kubectl -n "$POC_NAMESPACE" get svc echo-routing \
        -o jsonpath='{.spec.clusterIP}' 2>/dev/null)"
    pod_ip="$(kubectl -n "$POC_NAMESPACE" get endpointslice \
        -l kubernetes.io/service-name=echo-routing \
        -o jsonpath='{.items[0].endpoints[0].addresses[0]}' 2>/dev/null)"
    if [ -z "${svc_ip}" ] || [ -z "${pod_ip}" ]; then
        echo "cannot read the addresses: ClusterIP='${svc_ip}' PodIP='${pod_ip}'"
        return 1
    fi
    echo "Service ClusterIP: ${svc_ip}   Pod IP: ${pod_ip}"

    gw_request "${url}/routing-endpoint" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    gw_request "${url}/routing-service" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    endpoint_host="$(envoy_access_log_upstream_host "${POC_ROUTING_GATEWAY}" "/routing-endpoint")" || {
        echo "no access log entry found for /routing-endpoint"
        return 1
    }
    service_host="$(envoy_access_log_upstream_host "${POC_ROUTING_GATEWAY}" "/routing-service")" || {
        echo "no access log entry found for /routing-service"
        return 1
    }
    echo "Endpoint routing used: ${endpoint_host}"
    echo "Service routing used:  ${service_host}"

    case "${endpoint_host}" in
        "${pod_ip}:"*) ;;
        *)
            echo "the Endpoint route did not go to the Pod (${pod_ip}): ${endpoint_host}"
            return 1
            ;;
    esac
    case "${service_host}" in
        "${svc_ip}:"*) ;;
        *)
            echo "the Service route did not go to the ClusterIP (${svc_ip}): ${service_host}"
            return 1
            ;;
    esac

    echo "Endpoint routing talks to the Pod, Service routing to the ClusterIP"
}

# Which HTTP version does the gateway use towards the backend?
#
# By default the upstream connection uses the protocol the backendRef
# asks for: the Service port says `kubernetes.io/h2c`, so Envoy speaks
# HTTP/2 cleartext. With `useClientProtocol: true` the upstream
# follows the protocol of the *client* instead — and the client of
# this case is a plain curl, which speaks HTTP/1.1.
#
# The backend tells which protocol it saw: the echo image reports the
# protocol in its answer, and its h2c port answers a request that is
# not h2c with "400 Expected h2c request".
case_backend_traffic_policy_use_client_protocol() {
    local url status

    url="$(gateway_service_url_for "${POC_CLIENTPROTO_GATEWAY}" "${POC_CLIENTPROTO_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    status="$(backend_traffic_policy_accepted eg-poc-clientproto status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted eg-poc-clientproto reason) — $(backend_traffic_policy_accepted eg-poc-clientproto message)"
        return 1
    fi

    # Without the policy: the backend speaks h2c and says so.
    gw_request "${url}/clientproto-h2c" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the backend did not see an HTTP/2 request: ${REQ_BODY}"
        return 1
    fi

    # With the policy: the upstream follows the client, which speaks
    # HTTP/1.1 — and the h2c port of the backend answers such a
    # request with 400.
    gw_request "${url}/clientproto-client" || true
    if [ "${REQ_CODE}" != "400" ]; then
        echo "expected 400 from the h2c backend (the upstream spoke HTTP/1.1), got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "Expected h2c request" <<<"${REQ_BODY}"; then
        echo "unexpected answer from the backend: ${REQ_BODY}"
        return 1
    fi

    echo "the upstream spoke h2c by default and HTTP/1.1 with useClientProtocol"
}

# Connections that are opened before they are needed.
#
# `connection.preconnect.perEndpointPercent` says how many connections
# Envoy keeps ready per endpoint, as a percentage of what the traffic
# in flight needs: 300 means three connections per stream in flight —
# one for the stream itself, two waiting for the next one. The
# Envoy documentation puts it the same way: a ratio of 2 means that
# for an incoming HTTP/1.1 stream two connections are established,
# one for the stream and one for a presumed follow-up stream.
#
# The ratio is calculated from the streams *in flight*, so the
# counters have to be read while a request is running — the backend
# of this case takes eight seconds per request.
case_backend_traffic_policy_preconnect() {
    local url pid i status stats
    local preconnect_total plain_total preconnect_active plain_active

    url="$(gateway_service_url_for "${POC_PRECONNECT_GATEWAY}" "${POC_PRECONNECT_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    status="$(backend_traffic_policy_accepted eg-poc-preconnect status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted eg-poc-preconnect reason) — $(backend_traffic_policy_accepted eg-poc-preconnect message)"
        return 1
    fi

    # Both requests run at the same time and stay in flight for eight
    # seconds: one to the route with the policy, one to the control
    # group without it.
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        curl -sS --max-time 30 -o /dev/null '${url}/preconnect-with-policy?delay=8s' &
        curl -sS --max-time 30 -o /dev/null '${url}/preconnect-plain?delay=8s' &
        wait
    " >/dev/null 2>&1 &
    pid=$!

    # Read the counters while the requests are in flight.
    preconnect_total=0
    plain_total=0
    preconnect_active=0
    plain_active=0
    stats=""
    for i in $(seq 1 12); do
        sleep 1
        stats="$(envoy_admin_all_pods "/stats?filter=eg-poc-preconnect" \
            "cluster\..*\.upstream_cx_" "${POC_PRECONNECT_GATEWAY}")"
        preconnect_total="$(route_cluster_stat "${stats}" "eg-poc-preconnect" "upstream_cx_total")"
        plain_total="$(route_cluster_stat "${stats}" "eg-poc-preconnect-plain" "upstream_cx_total")"
        preconnect_active="$(route_cluster_stat "${stats}" "eg-poc-preconnect" "upstream_cx_active")"
        plain_active="$(route_cluster_stat "${stats}" "eg-poc-preconnect-plain" "upstream_cx_active")"
        # The preconnected connections are there as soon as the request
        # is on its way — no need to wait for the whole burst.
        [ "${preconnect_total}" -ge 2 ] && break
    done
    wait "${pid}" 2>/dev/null || true

    echo "connections to the backend: with the policy ${preconnect_total} (${preconnect_active} open), without it ${plain_total} (${plain_active} open)"

    if [ "${preconnect_total}" -lt 2 ]; then
        echo "the preconnect policy did not open a second connection to the backend"
        printf '%s\n' "${stats}" | sed 's/^/    /'
        return 1
    fi
    if [ "${plain_total}" != "1" ]; then
        echo "the route without the policy should have exactly one connection, got ${plain_total}"
        printf '%s\n' "${stats}" | sed 's/^/    /'
        return 1
    fi

    echo "the policy opened the connections before they were needed"
}

# The gateway sheds load itself when the backend starts failing.
#
# The admission control filter watches the success rate of the
# requests it forwarded in the last `samplingWindow` seconds. When
# that rate drops below `minSuccessRate`, it answers the next
# requests itself — with 503 — with a probability that grows the
# worse the backend behaves.
#
# The backend of this case always answers 503 and marks its answer
# with the body "backend-5xx". That mark tells the two kinds of 503
# apart: the one the backend wrote and the one the gateway wrote.
case_backend_traffic_policy_admission_control() {
    local url out status stats total_503 backend_503 rejected rq_rejected

    url="$(gateway_service_url_for "${POC_ADMISSION_GATEWAY}" "${POC_ADMISSION_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    status="$(backend_traffic_policy_accepted eg-poc-admission status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted eg-poc-admission reason) — $(backend_traffic_policy_accepted eg-poc-admission message)"
        return 1
    fi

    # Twenty requests to a backend that always fails. The first ones
    # reach the backend; the more failures the filter sees, the more
    # likely it is to answer the next request itself.
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        i=0
        while [ \$i -lt 20 ]; do
            curl -sS --max-time 5 -w ' %{http_code}\n' '${url}/admission'
            i=\$((i + 1))
        done
    " 2>&1)" || {
        echo "the client pod could not run the requests"
        return 1
    }

    total_503="$(printf '%s\n' "${out}" | grep -c ' 503$' || true)"
    backend_503="$(printf '%s\n' "${out}" | grep -c 'backend-5xx 503$' || true)"
    rejected=$((total_503 - backend_503))
    echo "requests: ${total_503} answered with 503 — ${backend_503} of them by the backend, ${rejected} by the gateway"

    if [ "${rejected}" -lt 1 ]; then
        echo "the gateway did not reject a single request — the filter never started shedding"
        return 1
    fi

    # The filter's own counter is the proof.
    stats="$(envoy_admin_all_pods "/stats?filter=admission_control" \
        "admission_control\." "${POC_ADMISSION_GATEWAY}")"
    rq_rejected="$(admission_control_stat "${stats}" "eg-poc-admission" "rq_rejected")"
    if [ "${rq_rejected}" -lt 1 ]; then
        echo "the admission control filter did not count a single rejection"
        printf '%s\n' "${stats}" | sed 's/^/    /'
        return 1
    fi

    echo "the gateway shed ${rejected} of the 20 requests itself (rq_rejected=${rq_rejected})"
}

# CORS, enforced by an Envoy Gateway SecurityPolicy.
#
# The interesting assertion is the third one: for a disallowed origin
# the request is still answered normally (CORS is enforced by the
# browser, not by the server rejecting the request) — what must NOT
# happen is the Access-Control-Allow-Origin header showing up.
case_cors() {
    local url allowed="https://poc.example.com" denied="https://not-allowed.example.com"
    local headers
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # 1. preflight request from an allowed origin
    headers="$(gw_response_headers "${url}/cors" -X OPTIONS \
        -H "Origin: ${allowed}" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200 for the preflight, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if ! grep -qi "^access-control-allow-origin: ${allowed}" <<<"$headers"; then
        echo "the preflight response carries no Access-Control-Allow-Origin"
        return 1
    fi

    # 2. an actual request from an allowed origin
    headers="$(gw_response_headers "${url}/cors" -H "Origin: ${allowed}")"
    if ! grep -qi "^access-control-allow-origin: ${allowed}" <<<"$headers"; then
        echo "the response carries no Access-Control-Allow-Origin"
        return 1
    fi

    # 3. an actual request from a disallowed origin: still 200, but no
    #    Access-Control-Allow-Origin
    headers="$(gw_response_headers "${url}/cors" -H "Origin: ${denied}")"
    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200 for a disallowed origin, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "a disallowed origin still got an Access-Control-Allow-Origin header"
        return 1
    fi
    echo "CORS enforced: allowed origin gets the header, disallowed one does not"
}


# A fixed response produced by Envoy itself (HTTPRouteFilter
# directResponse): the request must not reach the backend.
case_direct_response() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/direct" || true
    body="$REQ_BODY"
    echo "response: $(printf '%s' "$body" | head -2 | tr '\n' '|')"

    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200, got ${REQ_CODE}"
        return 1
    fi
    # The body comes from the filter, not from echo-v1 — that is what
    # proves the request was answered by Envoy instead of proxied.
    if ! grep -q "served by envoy" <<<"$body"; then
        echo "the response came from the backend, not from the direct response filter"
        return 1
    fi
    if grep -q "backend-v1" <<<"$body"; then
        echo "the backend answered — the direct response filter did not short-circuit"
        return 1
    fi
    echo "direct response served by Envoy, the backend was not involved"
}


# Response header modification (standard Gateway API filter).
#
# Envoy must add one header and strip another on the way out. The
# stripped one is added by the backend, so its absence proves Envoy
# removed it — a backend that never sent it would look identical.
case_response_header_modifier() {
    local url headers body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    headers="$(gw_response_headers "${url}/headers")"
    body="$(gw_request "${url}/headers" >/dev/null 2>&1; printf '%s' "$REQ_BODY")"

    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if ! grep -qi '^x-poc: envoy-gateway' <<<"$headers"; then
        echo "the response has no x-poc header"
        return 1
    fi
    if grep -qi '^x-backend-secret:' <<<"$headers"; then
        echo "the backend header was not removed"
        return 1
    fi
    # The request still reached the backend — the filter only touches
    # the response headers.
    if ! grep -q "backend=echo-hdr" <<<"$body"; then
        echo "the request did not reach the backend: $(printf '%s' "$body" | head -1)"
        return 1
    fi
    echo "response header set and stripped by Envoy"
}


# Request timeout, enforced by a BackendTrafficPolicy.
#
# The backend answers after 5 seconds, the policy caps the request at
# 1 second — so Envoy has to give up first. Both the status code and
# the elapsed time are asserted: a 504 on its own could also come from
# the backend, and a fast 504 could come from anything else.
case_request_timeout() {
    local url code start elapsed
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    start="$(date +%s%N)"
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" --         curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "${url}/slow" 2>/dev/null)"
    elapsed=$(( ($(date +%s%N) - start) / 1000000 ))
    echo "status=${code} elapsed=${elapsed}ms"

    if [ "$code" != "504" ]; then
        echo "expected 504, got ${code}"
        return 1
    fi
    # The backend needs 5s; the timeout is 1s. The bound is generous
    # because it also covers the kubectl exec overhead.
    if [ "${elapsed:-0}" -gt 4000 ]; then
        echo "the request took ${elapsed}ms — the timeout did not kick in"
        return 1
    fi
    echo "the request timed out after ${elapsed}ms (the backend needs 5s)"
}


# Retry, enforced by a BackendTrafficPolicy.
#
# The backend answers the first request with a 503 and every later one
# with a 200. With the retry policy the client must see the 200 — the
# first attempt is known to fail, so a 200 can only come from a retry.
case_retry() {
    local url code body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" --         curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "${url}/flaky" 2>/dev/null)"
    body="$(gw_request "${url}/flaky" >/dev/null 2>&1; printf '%s' "$REQ_BODY")"

    if [ "$code" != "200" ]; then
        echo "expected 200 after the retry, got ${code}"
        return 1
    fi
    if ! grep -q "ok" <<<"$body"; then
        echo "unexpected body: $(printf '%s' "$body" | head -1)"
        return 1
    fi
    echo "the first attempt failed with 503, the retry succeeded"
}


# Consistent hashing (session stickiness), enforced by a
# BackendTrafficPolicy.
#
# The backend has two replicas and reports which one answered. Every
# request carrying the same x-poc-hash value must land on the same
# replica — that is the guarantee the policy makes.
#
# The reverse is deliberately NOT asserted: two different hash values
# may well hash to the same replica, and with two replicas that is
# likely. "Same key → same replica" is what the policy promises.
case_consistent_hash() {
    local url marker body pod first="" i
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    marker="poc-hash-$$"

    for i in $(seq 1 10); do
        body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" --             curl -sS --max-time 10 -H "x-poc-hash: ${marker}" "${url}/hash" 2>/dev/null)"
        pod="$(printf '%s' "$body" | jq -r '.pod // .Context.pod // empty' 2>/dev/null)"
        if [ -z "$pod" ]; then
            echo "no pod name in the response: $(printf '%s' "$body" | head -c 200)"
            return 1
        fi
        if [ -z "$first" ]; then
            first="$pod"
        elif [ "$pod" != "$first" ]; then
            echo "the same hash value landed on two replicas (${first} vs ${pod})"
            return 1
        fi
    done
    echo "all 10 requests with the same hash value went to ${first}"
}

# Backend TLS validation, enforced by a BackendTLSPolicy.
#
# Two routes point at the same TLS backend; only the CA differs. The
# route with the right CA has to work, the one with an unrelated CA
# has to fail — that is the whole point of the policy.
case_backend_tls_validation() {
    local url ok_code bad_code
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    ok_code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "${url}/tls-ok" 2>/dev/null)"
    if [ "$ok_code" != "200" ]; then
        echo "expected 200 with the correct CA, got ${ok_code}"
        return 1
    fi

    bad_code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "${url}/tls-bad" 2>/dev/null)"
    if [ "$bad_code" = "200" ]; then
        echo "the handshake succeeded with an unrelated CA — the policy did not enforce validation"
        return 1
    fi
    echo "the correct CA was accepted (200), the unrelated one was rejected (${bad_code})"
}


# Envoy Gateway's Backend CRD with `tls.insecureSkipVerify` — the
# counterpart of nginx's `proxy_ssl_verify off`: TLS to the backend,
# but no certificate validation.
#
# Two backends over the same TLS backend:
#   /tls-skip    insecureSkipVerify → the request succeeds
#   /tls-verify  an unrelated CA     → the handshake is rejected
#
# Both are needed: "the request worked" would also be true if Envoy
# were not speaking TLS to the backend at all.
case_insecure_skip_verify() {
    local url skip_code verify_code
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    skip_code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' "${url}/tls-skip" 2>/dev/null)"
    if [ "$skip_code" != "200" ]; then
        echo "expected 200 with insecureSkipVerify, got ${skip_code}"
        return 1
    fi

    verify_code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' "${url}/tls-verify" 2>/dev/null)"
    if [ "$verify_code" = "200" ]; then
        echo "the request succeeded with an unrelated CA — the certificate was not verified"
        return 1
    fi
    echo "insecureSkipVerify accepted the self-signed backend (200), the wrong CA was rejected (${verify_code})"
}


# Failover: the active health check marks the primary backend as
# unhealthy and the traffic moves to the fallback backend.
#
# Both backends report their pod name in the response, so the assertion
# can tell which one actually served the request.
case_failover() {
    local url primary_pod fallback_pod body i
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    primary_pod="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-failover-primary \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    fallback_pod="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-failover-fallback \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    if [ -z "$primary_pod" ] || [ -z "$fallback_pod" ]; then
        echo "the failover backends are not running"
        return 1
    fi

    # The health check needs a moment to mark the primary unhealthy.
    for i in $(seq 1 30); do
        body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 10 "${url}/failover" 2>/dev/null)"
        if grep -q "$fallback_pod" <<<"$body"; then
            echo "the request was served by the fallback backend ${fallback_pod}"
            if grep -q "$primary_pod" <<<"$body"; then
                echo "the response mentions the primary backend too"
                return 1
            fi
            return 0
        fi
        sleep 2
    done
    echo "the traffic never moved to the fallback backend (last response: $(printf '%s' "$body" | head -c 200))"
    return 1
}


# Consistent hashing by cookie.
#
# The same cookie must always reach the same replica. The reverse is
# deliberately not asserted: with two replicas two different cookies
# can hash to the same one, and asserting that would be flaky.
case_consistent_hash_cookie() {
    local url body pod first="" i distinct
    # The cookie *name* has to match the one the policy hashes on —
    # Envoy generates a random cookie when the expected one is missing,
    # and then every request hashes to a different replica.
    local cookie_name="poc_session" cookie_value="poc-session-value-1"
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    for i in $(seq 1 10); do
        body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 10 -H "Cookie: ${cookie_name}=${cookie_value}" "${url}/cookie-hash" 2>/dev/null)"
        pod="$(printf '%s' "$body" | jq -r '.pod // empty' 2>/dev/null)"
        if [ -z "$pod" ]; then
            echo "no pod name in the response: $(printf '%s' "$body" | head -c 200)"
            return 1
        fi
        if [ -z "$first" ]; then
            first="$pod"
        elif [ "$pod" != "$first" ]; then
            echo "the same cookie reached two replicas (${first} vs ${pod})"
            return 1
        fi
    done

    # A different cookie should (usually) land elsewhere — reported, not
    # asserted, because a hash collision is legitimate.
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 10 -H "Cookie: poc_session=another-value" "${url}/cookie-hash" 2>/dev/null)"
    distinct="$(printf '%s' "$body" | jq -r '.pod // empty' 2>/dev/null)"
    echo "cookie ${cookie_name}=${cookie_value} always reached ${first}; another value reached ${distinct}"

    if [ "$distinct" = "$first" ]; then
        echo "note: the other cookie hashed to the same replica (a legitimate collision)"
    fi
}


# responseOverride: the gateway replaces an upstream error response with
# its own.
#
# Two checks, and both matter:
#   /status/503  → the upstream's 503 is replaced
#   /status/200  → a normal 200 is left alone
#
# Without the second one, a gateway that replaced *every* response would
# pass the first check too.
case_response_override() {
    local url code body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/status/503" 2>/dev/null)"
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 10 "${url}/status/503" 2>/dev/null)"

    if [ "$code" != "418" ]; then
        echo "expected the overridden status 418, got ${code}"
        return 1
    fi
    if ! grep -q "the backend is unavailable" <<<"$body"; then
        echo "the overridden body is missing: $(printf '%s' "$body" | head -c 200)"
        return 1
    fi

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/status/200" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "a normal response was overridden too (got ${code})"
        return 1
    fi
    echo "the upstream 503 was replaced with 418, normal responses are untouched"
}


# External authorization: an external service decides whether the
# request may pass.
#
# The auth service answers 200 unless the request carries
# "x-poc-credential: deny", in which case it answers 403.
case_ext_auth() {
    local url code body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # No credential header → the auth service allows it.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "${url}/extauth" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "expected 200 when the auth service allows the request, got ${code}"
        return 1
    fi

    # The credential header tells the auth service to deny.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' \
        -H "x-poc-credential: deny" "${url}/extauth" 2>/dev/null)"
    if [ "$code" != "403" ]; then
        echo "expected 403 when the auth service denies the request, got ${code}"
        return 1
    fi

    # And the allowed request really reached the business backend.
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 "${url}/extauth" 2>/dev/null)"
    if ! grep -q "backend-v1" <<<"$body"; then
        echo "the allowed request did not reach the backend: $(printf '%s' "$body" | head -c 200)"
        return 1
    fi
    echo "the auth service allowed one request and denied the other"
}


# DynamicResolver: the Host header decides which upstream answers.
#
# The two backends are ordinary Services; the Host header carries the
# upstream's DNS name and port, and Envoy resolves it per request.
case_dynamic_resolver() {
    local url body primary_pod fallback_pod
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    primary_pod="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-failover-primary \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    fallback_pod="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-failover-fallback \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    if [ -z "$primary_pod" ] || [ -z "$fallback_pod" ]; then
        echo "the dynamic resolver backends are not running"
        return 1
    fi

    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 \
        -H "Host: echo-failover-primary.eg-poc.svc.cluster.local:8080" \
        "${url}/dynamic" 2>/dev/null)"
    if ! grep -q "$primary_pod" <<<"$body"; then
        echo "the Host header did not select the primary backend: $(printf '%s' "$body" | head -c 200)"
        return 1
    fi

    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 \
        -H "Host: echo-failover-fallback.eg-poc.svc.cluster.local:8080" \
        "${url}/dynamic" 2>/dev/null)"
    if ! grep -q "$fallback_pod" <<<"$body"; then
        echo "the Host header did not select the fallback backend: $(printf '%s' "$body" | head -c 200)"
        return 1
    fi
    echo "the Host header picked the upstream each time"
}

# The DynamicResolver route must not be usable to reach the loopback
# interface: a Host header pointing at 127.0.0.1 would make the gateway
# proxy the request to itself (SSRF).
#
# Envoy Gateway installs an RBAC filter for exactly this:
# "envoy.filters.http.rbac.dfp_loopback_deny". It sits in the listener's
# filter chain with an empty policy (so every other route is
# unaffected) and the /dynamic route carries the actual matcher — the
# `:authority` header, matched against the loopback addresses.
case_dynamic_resolver_loopback_deny() {
    local url host

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    for host in "localhost" "127.0.0.1" "127.0.0.1:8080" "foo.localhost" "[::1]"; do
        gw_request "${url}/dynamic" -H "Host: ${host}" || true
        if [ "$REQ_CODE" != "403" ]; then
            echo "expected 403 for Host: ${host}, got ${REQ_CODE}"
            return 1
        fi
    done

    # The same route still works with a legitimate Host header.
    gw_request "${url}/dynamic" \
        -H "Host: echo-failover-primary.eg-poc.svc.cluster.local:8080" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a legitimate Host header, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The guard belongs to the DynamicResolver route: an ordinary route
    # does not care what the Host header says.
    gw_request "${url}/v1" -H "Host: localhost" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for Host: localhost on /v1, got ${REQ_CODE}"
        return 1
    fi

    echo "the loopback Host headers were denied, the rest still works"
}


# mTLS from the gateway to the backend.
#
# The backend requires a client certificate; the gateway presents one
# when the Backend says so. The contrast case uses the same backend
# without a client certificate — the handshake has to be rejected.
#
# The Backend sets `autoSNIFromEndpointHostname` — without it the
# handshake fails for a reason that has nothing to do with the client
# certificate: Envoy Gateway validates the backend certificate against
# the *downstream* Host header, so the certificate would have to carry
# the gateway's own name.
case_mtls_backend() {
    local url code body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' "${url}/mtls" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "expected 200 over mTLS, got ${code}"
        mtls_diagnose "${url}"
        return 1
    fi
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 "${url}/mtls" 2>/dev/null)"
    if ! grep -q "mTLS ok" <<<"$body"; then
        echo "unexpected body: $(printf '%s' "$body" | head -c 200)"
        return 1
    fi

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 -o /dev/null -w '%{http_code}' "${url}/mtls-nocert" 2>/dev/null)"
    if [ "$code" = "200" ]; then
        echo "the backend accepted a connection without a client certificate"
        return 1
    fi
    echo "the gateway presented the client certificate, and the backend rejected the one without it"
}

# Everything that is needed to tell apart the ways the mTLS handshake
# can die:
#
#   1. the backend does not accept the client certificate  (nginx log)
#   2. the gateway does not present one                  (envoy stats)
#   3. the gateway rejects the backend's certificate      (envoy stats)
#
# The SSL counters name the reason: `ssl.fail_verify_san` means the
# backend certificate did not match the name Envoy expected, while
# `ssl.fail_verify_error` means the CA did not sign it.
#
# The direct probe from the client pod closes the loop: it talks to
# the backend with the very same certificate, without the gateway in
# between.
mtls_diagnose() {
    local url="$1"

    echo "--- response body ---"
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 10 "${url}/mtls" 2>&1 | head -5

    echo "--- envoy ssl stats (mtls cluster) ---"
    envoy_admin_get "/stats?filter=eg-poc-mtls/rule" 2>/dev/null |
        grep -E "fail_verify|ssl.handshake|ssl.connection_error|not_ready|update_by_sds" | head -12

    echo "--- backend (nginx) log (last 20 lines) ---"
    kubectl -n "$POC_NAMESPACE" logs deployment/echo-mtls --tail=20 2>&1 | tail -20

    echo "--- direct handshake against the backend (client certificate) ---"
    if mtls_copy_certs_to_client; then
        kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS -v --max-time 10 \
            --cert /tmp/client.crt --key /tmp/client.key --cacert /tmp/ca.crt \
            "https://echo-mtls.${POC_NAMESPACE}.svc.cluster.local:8443/" 2>&1 |
            grep -iE "SSL connection|subject:|issuer:|verify|error|refused|alert|HTTP/" | head -10
    fi
}

# Rewriting the Host header on the way to the backend
# (HTTPRouteFilter.spec.urlRewrite.hostname).
#
# The gateway sends a different Host to the backend than the client
# used — nginx's `proxy_set_header Host ...`. The backend reflects
# both the Host it saw and the X-Forwarded-Host it saw, so the rewrite
# and the `appendXForwardedHost` switch are visible.
case_httproutefilter_rewrite_hostname() {
    local url body host xfh
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The Host becomes the value of the x-poc-host request header.
    gw_request "${url}/rewrite-host-header" \
        -H "Host: original.example.com" \
        -H "x-poc-host: rewritten.example.com" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /rewrite-host-header, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    host="$(echo_hdr_field "${body}" "host")"
    if [ "${host}" != "rewritten.example.com" ]; then
        echo "the backend saw the Host '${host}', expected 'rewritten.example.com'"
        return 1
    fi
    # The original Host is not lost: it is in the X-Forwarded-Host.
    xfh="$(echo_hdr_field "${body}" "xfh")"
    if [ "${xfh}" != "original.example.com" ]; then
        echo "the X-Forwarded-Host is '${xfh}', expected 'original.example.com'"
        return 1
    fi

    # The same rewrite, but the original Host is not forwarded at all.
    gw_request "${url}/rewrite-host-no-xfh" \
        -H "Host: original.example.com" \
        -H "x-poc-host: rewritten.example.com" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /rewrite-host-no-xfh, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    host="$(echo_hdr_field "${body}" "host")"
    if [ "${host}" != "rewritten.example.com" ]; then
        echo "the backend saw the Host '${host}', expected 'rewritten.example.com'"
        return 1
    fi
    xfh="$(echo_hdr_field "${body}" "xfh")"
    if [ -n "${xfh}" ]; then
        echo "the X-Forwarded-Host is '${xfh}', expected it to be absent"
        return 1
    fi

    # The Host is computed from the path: /tenant/acme/... becomes
    # acme.example.internal.
    gw_request "${url}/tenant/acme/api" -H "Host: original.example.com" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /tenant/acme/api, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    host="$(echo_hdr_field "${body}" "host")"
    if [ "${host}" != "acme.example.internal" ]; then
        echo "the backend saw the Host '${host}', expected 'acme.example.internal'"
        return 1
    fi
    echo "the Host was rewritten (by header and by path), the original Host went into the X-Forwarded-Host"
}

# Priority-based failover between the backendRefs of one rule
# (HTTPRouteFilter.spec.backendPriority).
#
# 0 is the highest priority: as long as that backend is healthy it
# gets all the traffic; when the health check marks it unhealthy the
# traffic moves to the backend with the next priority number.
#
# Two routes, the same two backends, the same priorities: the control
# route has no health check (both are healthy → the priority 0 backend
# serves), the other one has one (the priority 0 backend fails it →
# the priority 1 backend serves).
case_httproutefilter_backend_priority() {
    local url body primary_pod i served status
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The health check is what makes the priority matter — a policy
    # that was not accepted would leave both backends healthy and the
    # traffic would never move.
    status="$(backend_traffic_policy_accepted eg-poc-priority-health status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted eg-poc-priority-health reason) — $(backend_traffic_policy_accepted eg-poc-priority-health message)"
        return 1
    fi

    # The priority has no effect if the backends of the rule ended up
    # in separate clusters — Envoy only fails over between the
    # priorities of one cluster. The route says so in a condition.
    if httproute_condition_true eg-poc-priority BackendPriority; then
        echo "the route says the backend priority has no effect — the backends are in separate clusters"
        return 1
    fi

    primary_pod="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-priority-primary \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    if [ -z "${primary_pod}" ]; then
        echo "the priority backends are not running"
        return 1
    fi

    # Control: both backends are healthy, so the one with the lower
    # priority number serves every request. The cluster of a new route
    # needs a moment, so the first request is repeated.
    for i in $(seq 1 15); do
        gw_request "${url}/priority-control" || true
        if [ "$REQ_CODE" = "200" ] && grep -q "${primary_pod}" <<<"$REQ_BODY"; then
            break
        fi
        sleep 2
    done
    for i in $(seq 1 8); do
        gw_request "${url}/priority-control" || true
        if [ "$REQ_CODE" != "200" ]; then
            echo "expected 200 for /priority-control, got ${REQ_CODE} ${REQ_ERROR}"
            return 1
        fi
        body="$REQ_BODY"
        if ! grep -q "${primary_pod}" <<<"${body}"; then
            echo "the request was not served by the priority 0 backend ${primary_pod}: $(printf '%s' "${body}" | head -c 200)"
            return 1
        fi
        if grep -q "backend-priority-secondary" <<<"${body}"; then
            echo "the request went to the priority 1 backend although the priority 0 backend was healthy: $(printf '%s' "${body}" | head -c 200)"
            return 1
        fi
    done

    # The health check marks the priority 0 backend unhealthy — the
    # traffic has to move to the priority 1 backend.
    served="no"
    body=""
    for i in $(seq 1 30); do
        gw_request "${url}/priority-failover" || true
        body="$REQ_BODY"
        if grep -q "backend-priority-secondary" <<<"${body}"; then
            served="yes"
            break
        fi
        sleep 2
    done
    if [ "${served}" != "yes" ]; then
        echo "the traffic never moved to the priority 1 backend (last response: $(printf '%s' "${body}" | head -c 200))"
        return 1
    fi
    if grep -q "${primary_pod}" <<<"${body}"; then
        echo "the response mentions the unhealthy priority 0 backend too: $(printf '%s' "${body}" | head -c 200)"
        return 1
    fi
    echo "the priority 0 backend served while it was healthy, the priority 1 backend took over when it was not"
}

# The Lua filter reads its parameters from the filter context
# (EnvoyExtensionPolicy.spec.lua[].filterContext).
#
# The control plane puts a JSON object into the filter context of the
# Lua filter; the script reads it with
# `request_handle:filterContext():get("greeting")` and writes the
# value into a header — on the request (the backend reflects it) and
# on the response.
case_envoyextensionpolicy_lua_filter_context() {
    local url body headers value status
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    status="$(envoy_extension_policy_accepted eg-poc-lua-ctx status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(envoy_extension_policy_accepted eg-poc-lua-ctx reason) — $(envoy_extension_policy_accepted eg-poc-lua-ctx message)"
        return 1
    fi

    gw_request "${url}/lua-ctx" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /lua-ctx, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    value="$(echo_hdr_field "${body}" "luactx")"
    if [ "${value}" != "hello-from-the-control-plane" ]; then
        echo "the backend saw '${value}', expected the value from the filter context 'hello-from-the-control-plane'"
        return 1
    fi

    # The same value on the way out — the filter context is the same
    # object in both directions.
    headers="$(gw_response_headers "${url}/lua-ctx")"
    if ! grep -qi "^x-poc-lua-ctx: hello-from-the-control-plane" <<<"${headers}"; then
        echo "the response carries no value of the filter context: $(printf '%s' "${headers}" | head -5)"
        return 1
    fi
    echo "the Lua script took its parameter from the filter context"
}

# The external processor in shadow mode
# (EnvoyExtensionPolicy.spec.extProc[].shadowMode).
#
# The processor runs and sees the traffic, but its answer is ignored:
# the header it sets on the request never reaches the backend and the
# one it sets on the response never reaches the client.
#
# The route without the shadow mode uses the same processor and the
# same policy — only the flag differs. That is what tells "the
# processor had no effect" and "the processor never ran" apart: the
# processor's own log has an entry for the shadow route as well.
case_envoyextensionpolicy_extproc_shadow() {
    local url body headers logs processed i status
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    status="$(envoy_extension_policy_accepted eg-poc-extproc-shadow status)"
    if [ "${status}" != "True" ]; then
        echo "the policy was not accepted: $(envoy_extension_policy_accepted eg-poc-extproc-shadow reason) — $(envoy_extension_policy_accepted eg-poc-extproc-shadow message)"
        return 1
    fi

    # Without the shadow mode the processor's answer counts. The
    # processor may still be recovering from the outage the fail-open
    # case caused, so the request is repeated for a while.
    processed="no"
    for i in $(seq 1 15); do
        gw_request "${url}/extproc" || true
        if [ "$REQ_CODE" = "200" ] && grep -q "extproc=true" <<<"$REQ_BODY"; then
            processed="yes"
            break
        fi
        sleep 2
    done
    if [ "${processed}" != "yes" ]; then
        echo "the external processor did not touch the request on the normal route: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    # In shadow mode the request is answered normally ...
    gw_request "${url}/extproc-shadow" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /extproc-shadow, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend=echo-hdr" <<<"${body}"; then
        echo "the request did not reach the backend: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    # ... but the processor's answer is ignored.
    if grep -q "extproc=true" <<<"${body}"; then
        echo "the processor's answer took effect although the route is in shadow mode: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    headers="$(gw_response_headers "${url}/extproc-shadow")"
    if grep -qi "^x-response-ext-processed" <<<"${headers}"; then
        echo "the processor's response header reached the client although the route is in shadow mode: $(printf '%s' "${headers}" | head -5)"
        return 1
    fi

    # The processor really ran: it logs every response it processes,
    # and the log line carries the name of the route.
    logs="$(kubectl -n "$POC_NAMESPACE" logs deployment/grpc-ext-proc --tail=200 2>/dev/null)"
    if ! grep -q "eg-poc-extproc-shadow" <<<"${logs}"; then
        echo "the processor did not log the request of the shadow route — the filter did not run"
        printf '%s\n' "${logs}" | tail -3 | sed 's/^/    /'
        return 1
    fi
    echo "the processor saw the request in shadow mode, but its answer did not take effect"
}

# ---------------------------------------------------------------------------
# EnvoyProxy: the infrastructure of the data plane
# ---------------------------------------------------------------------------

# Graceful shutdown (EnvoyProxy.spec.shutdown).
#
# The three settings are handed to the shutdown manager that runs next
# to Envoy in the proxy Pod:
#
#   drainTimeout             how long the drain may take at most
#   minDrainDuration        how long it takes at least — the endpoints
#                           have to be deprogrammed first
#   healthCheckFailureDelay how long the readiness probe keeps
#                           answering before it fails: the traffic is
#                           taken away first, the connections are
#                           drained afterwards
#
# The Pod of this Gateway is deleted twice:
#
#   * while a request is in flight — the drain empties the connection
#     instead of cutting it off, so the request still gets its answer.
#     That is what tells "the connection was drained" from "the
#     connection was killed".
#   * while a request is in flight that outlives the drain timeout —
#     that one is cut off, and the cut comes at the timeout and not
#     before it. This is what proves that the configured timeout is
#     the one that is in use and not the default of a minute.
#
# Envoy Gateway deploys a new Pod for the Gateway in between.
#
# The route configuration has to be in the data plane before any of
# that: a proxy that lost it keeps its listeners and answers with
# "route_not_found" — the request would never reach the backend, and
# the case would measure a broken proxy instead of a drain.
case_envoyproxy_shutdown() {
    local ns deploy manifest url pod tmp err rc code i start elapsed
    local err_text ready old_pod new_pod route_config dump stats active
    ns="$(envoy_proxy_namespace "${POC_SHUTDOWN_GATEWAY}")" || {
        echo "no Envoy proxy for ${POC_SHUTDOWN_GATEWAY}"
        return 1
    }
    deploy="$(kubectl -n "$ns" get deploy \
        -l "gateway.envoyproxy.io/owning-gateway-name=${POC_SHUTDOWN_GATEWAY}" \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
    [ -n "${deploy}" ] || { echo "no Envoy Deployment for ${POC_SHUTDOWN_GATEWAY}"; return 1; }

    # The settings have to reach the proxy. Envoy Gateway hands them to
    # the shutdown manager that runs next to Envoy — where exactly
    # depends on its version, so the Deployment of the proxy is
    # searched for the name of the setting and its value. A setting
    # that ends up in a ConfigMap hangs in the volumes of the
    # Deployment: those are searched too.
    manifest="$(kubectl -n "$ns" get deploy "${deploy}" -o json 2>/dev/null)"
    local cm
    for cm in $(jq -r '[ .spec.template.spec.volumes[]?
                        | select(.configMap != null) | .configMap.name ] | .[]' \
                 <<<"${manifest}" 2>/dev/null); do
        manifest="${manifest}"$'\n'"$(kubectl -n "$ns" get configmap "${cm}" -o json 2>/dev/null)"
    done
    if ! shutdown_settings_present "${manifest}" "20s" "5s" "2s"; then
        echo "the shutdown settings of ${POC_SHUTDOWN_GATEWAY} did not reach the proxy"
        return 1
    fi

    url="$(gateway_service_url_for "${POC_SHUTDOWN_GATEWAY}" "${POC_SHUTDOWN_PORT}")" || {
        echo "no Service for ${POC_SHUTDOWN_GATEWAY}"
        return 1
    }

    # The route configuration has to be in the data plane. A proxy
    # without it keeps its listeners and answers "route_not_found":
    # the request would never reach the backend, and the case would
    # measure a broken proxy instead of a drain.
    route_config="${POC_NAMESPACE}/${POC_SHUTDOWN_GATEWAY}/http"
    dump="$(envoy_admin_fetch "/config_dump" "${POC_SHUTDOWN_GATEWAY}")" || dump=""
    if [ -z "${dump}" ]; then
        echo "the config dump of the fleet of ${POC_SHUTDOWN_GATEWAY} could not be read"
        return 1
    fi
    if ! route_config_present "${dump}" "${route_config}"; then
        echo "the fleet of ${POC_SHUTDOWN_GATEWAY} has no route configuration (${route_config}) — the case would measure a broken proxy"
        return 1
    fi

    # The pod that serves the requests: a pod that is on its way out
    # keeps its name in the list, but it does not serve any more.
    pod="$(live_fleet_pods "${ns}" \
        "gateway.envoyproxy.io/owning-gateway-name=${POC_SHUTDOWN_GATEWAY}" | head -1)"
    [ -n "${pod}" ] || {
        echo "no Envoy Pod for ${POC_SHUTDOWN_GATEWAY}"
        return 1
    }

    # The request that is in flight when the Pod goes away. The
    # backend holds it for twelve seconds — and the proxy says that it
    # is in flight: the cluster of the route counts the request that is
    # still on its way to the backend.
    #
    # The path is "/shutdown/drain" and not "/shutdown-drain": the route
    # matches the prefix "/shutdown", and a prefix in Envoy Gateway is
    # a *path separated* prefix — it matches "/shutdown" and
    # "/shutdown/...", but not "/shutdown-drain". A path that matches no
    # route is answered with "route_not_found" — the same answer a
    # broken proxy gives, and the request never reaches the backend.
    tmp="$(mktemp)"
    err="$(mktemp)"
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 40 -o /dev/null -w '%{http_code}' \
        "${url}/shutdown/drain?delay=12s" >"${tmp}" 2>"${err}" &
    local pid=$!
    for i in $(seq 1 10); do
        stats="$(envoy_admin_all_pods "/stats?filter=upstream_rq_active" \
            "upstream_rq_active" "${POC_SHUTDOWN_GATEWAY}")"
        active="$(in_flight_requests "${stats}" "${POC_SHUTDOWN_ROUTE}")"
        [ "${active:-0}" -ge 1 ] && break
        sleep 1
    done
    if [ "${active:-0}" -lt 1 ]; then
        echo "the request never reached the backend — the cluster of the route has no active request"
        kill "${pid}" >/dev/null 2>&1 || true
        wait "${pid}" >/dev/null 2>&1 || true
        rm -f "${tmp}" "${err}"
        return 1
    fi
    kubectl -n "$ns" delete pod "${pod}" --wait=false >/dev/null 2>&1
    wait "${pid}"
    rc=$?
    code="$(cat "${tmp}")"
    err_text="$(cat "${err}")"
    rm -f "${tmp}" "${err}"
    if [ "${rc}" -ne 0 ] || [ "${code}" != "200" ]; then
        echo "the request in flight did not survive the deletion of the proxy Pod: curl rc=${rc}, code=${code}, ${err_text}"
        return 1
    fi

    # The proxy comes back — Envoy Gateway deploys a new Pod for the
    # Gateway.
    old_pod="${pod}"
    new_pod=""
    ready=""
    for i in $(seq 1 60); do
        new_pod="$(live_fleet_pods "${ns}" \
            "gateway.envoyproxy.io/owning-gateway-name=${POC_SHUTDOWN_GATEWAY}" |
            grep -v "^${old_pod}$" | head -1)"
        if [ -n "${new_pod}" ]; then
            ready="$(kubectl -n "$ns" get pod "${new_pod}" \
                -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)"
            [ "${ready}" = "True" ] && break
        fi
        sleep 2
    done
    [ "${ready}" = "True" ] || {
        echo "the proxy Pod of ${POC_SHUTDOWN_GATEWAY} did not come back ready"
        return 1
    }

    # The new Pod has the route configuration as well — it subscribed
    # from scratch, so it got everything.
    if ! wait_for_route_config "${POC_SHUTDOWN_GATEWAY}" "${route_config}" 60; then
        echo "the new proxy Pod of ${POC_SHUTDOWN_GATEWAY} has no route configuration (${route_config})"
        return 1
    fi

    # The drain has a limit. This request is held by the backend for a
    # minute, so it is still in flight when the drain timeout of twenty
    # seconds is over — and then it is cut off. The client gives up
    # after forty-five seconds: the drain has to be the one that cuts
    # the connection, so the cut has to come before that.
    tmp="$(mktemp)"
    err="$(mktemp)"
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 45 -o /dev/null -w '%{http_code}' \
        "${url}/shutdown/timeout?delay=60s" >"${tmp}" 2>"${err}" &
    pid=$!
    for i in $(seq 1 10); do
        stats="$(envoy_admin_all_pods "/stats?filter=upstream_rq_active" \
            "upstream_rq_active" "${POC_SHUTDOWN_GATEWAY}")"
        active="$(in_flight_requests "${stats}" "${POC_SHUTDOWN_ROUTE}")"
        [ "${active:-0}" -ge 1 ] && break
        sleep 1
    done
    if [ "${active:-0}" -lt 1 ]; then
        echo "the request never reached the backend — the cluster of the route has no active request"
        kill "${pid}" >/dev/null 2>&1 || true
        wait "${pid}" >/dev/null 2>&1 || true
        rm -f "${tmp}" "${err}"
        return 1
    fi
    start="$(date +%s)"
    kubectl -n "$ns" delete pod "${new_pod}" --wait=false >/dev/null 2>&1
    wait "${pid}"
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    code="$(cat "${tmp}")"
    err_text="$(cat "${err}")"
    rm -f "${tmp}" "${err}"
    if [ "${rc}" -eq 0 ] && [ "${code}" = "200" ]; then
        echo "the request outlived the drain timeout and still got its answer"
        return 1
    fi
    if [ "${elapsed}" -ge 40 ]; then
        echo "the connection was not cut by the drain timeout: the client gave up after ${elapsed}s"
        return 1
    fi
    if [ "${elapsed}" -lt 10 ]; then
        echo "the connection was cut after ${elapsed}s — the drain timeout of 20s did not apply"
        return 1
    fi
    echo "the proxy drained the connection instead of cutting it off, and cut it at the drain timeout"
}

# Two Gateways on one proxy fleet (EnvoyProxy.spec.mergeGateways).
#
# The setting belongs to the EnvoyProxy of the GatewayClass: every
# Gateway of the class shares one fleet — one Deployment, one Service,
# and the Service exposes the listeners of all of them.
#
# The last two Gateways of the class use the same port: the tuple
# (port, protocol, hostname) has to be unique, so one of the two
# listeners has to be rejected. Which one is decided by the timestamp
# of its creation, so the case asks that the tuple is not accepted
# twice — and that the rejection is reported.
case_envoyproxy_merge_gateways() {
    local ns count svc url_a url_b accepted rejected state state_a state_b i
    ns="$(envoy_class_proxy_namespace "${POC_MERGED_CLASS}")" || {
        echo "no Envoy proxy for the merged class ${POC_MERGED_CLASS}"
        return 1
    }

    # Four Gateways, one fleet.
    count="$(envoy_class_deployment_count "${POC_MERGED_CLASS}")"
    if [ "${count}" != "1" ]; then
        echo "the merged class has ${count} Envoy Deployments, expected one"
        kubectl -n "$ns" get deploy -o wide 2>/dev/null | sed 's/^/    /'
        return 1
    fi

    # The Service of the fleet exposes the ports of both Gateways.
    svc="$(envoy_class_service_ref "${POC_MERGED_CLASS}")" || {
        echo "no Service for the merged class ${POC_MERGED_CLASS}"
        return 1
    }
    for i in "${POC_MERGED_PORT_A}" "${POC_MERGED_PORT_B}"; do
        if ! kubectl -n "${ns}" get svc "${svc#*/}" -o json 2>/dev/null |
            jq -e --argjson p "${i}" '[.spec.ports[]? | select(.port == $p)] | length > 0' \
            >/dev/null 2>&1; then
            echo "the Service of the merged fleet has no port ${i}"
            kubectl -n "${ns}" get svc "${svc#*/}" -o json 2>/dev/null |
                jq -c '.spec.ports' | sed 's/^/    /'
            return 1
        fi
    done

    # Both routes answer — through that one fleet.
    url_a="$(gatewayclass_service_url_for "${POC_MERGED_CLASS}" "${POC_MERGED_PORT_A}")"
    url_b="$(gatewayclass_service_url_for "${POC_MERGED_CLASS}" "${POC_MERGED_PORT_B}")"
    gw_request "${url_a}/merge-a" || true
    if [ "$REQ_CODE" != "200" ] || ! grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "the route of the first Gateway did not answer: ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    gw_request "${url_b}/merge-b" || true
    if [ "$REQ_CODE" != "200" ] || ! grep -q "backend-v2" <<<"$REQ_BODY"; then
        echo "the route of the second Gateway did not answer: ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The status of the listeners settles a moment after the Gateways
    # are created.
    for i in $(seq 1 15); do
        state_a="$(gateway_listener_state "${POC_MERGED_DUP_GATEWAY_A}" http)"
        state_b="$(gateway_listener_state "${POC_MERGED_DUP_GATEWAY_B}" http)"
        if { [ "${state_a}" = "accepted" ] || [ "${state_a}" = "rejected" ]; } &&
           { [ "${state_b}" = "accepted" ] || [ "${state_b}" = "rejected" ]; }; then
            break
        fi
        sleep 2
    done

    accepted=0
    rejected=0
    for state in "${state_a}" "${state_b}"; do
        case "${state}" in
            accepted) accepted=$((accepted + 1)) ;;
            rejected) rejected=$((rejected + 1)) ;;
        esac
    done
    if [ "${accepted}" -ne 1 ] || [ "${rejected}" -ne 1 ]; then
        echo "the duplicated listener tuple was not rejected: ${accepted} accepted, ${rejected} rejected"
        echo "    ${POC_MERGED_DUP_GATEWAY_A}: ${state_a}"
        echo "    ${POC_MERGED_DUP_GATEWAY_B}: ${state_b}"
        return 1
    fi
    echo "two Gateways on one fleet, the duplicated listener rejected"
}

# One cluster for two routes (EnvoyProxy.spec.mergeBackends).
#
# Envoy Gateway builds one Envoy cluster per route rule; with the
# setting the routes that use the same backend share one cluster. The
# case counts the clusters of the config dump that point at the
# backend — the address of the backend's Pod is what identifies them,
# because the name of a cluster says nothing about its backend.
#
# The endpoints of a cluster live in the endpoint section of the dump,
# and that section is only there when the dump is asked for them
# ("include_eds") — without them every cluster looks empty, and the
# backend would have no cluster at all.
#
# The control group is the same two routes on a Gateway of a class
# without the setting: there the backend has two clusters.
case_envoyproxy_merge_backends() {
    local address dump merged plain
    address="$(kubectl -n "$POC_NAMESPACE" get pods -l app=echo-dedup \
        -o jsonpath='{.items[0].status.podIP}' 2>/dev/null)"
    [ -n "${address}" ] || { echo "the backend echo-dedup has no Pod"; return 1; }

    dump="$(envoy_admin_fetch "/config_dump?include_eds" "${POC_MB_GATEWAY}")" || {
        echo "no config dump for ${POC_MB_GATEWAY}"
        return 1
    }
    merged="$(cluster_count_for_address "${dump}" "${address}")"
    dump="$(envoy_admin_fetch "/config_dump?include_eds" "${POC_MB_PLAIN_GATEWAY}")" || {
        echo "no config dump for ${POC_MB_PLAIN_GATEWAY}"
        return 1
    }
    plain="$(cluster_count_for_address "${dump}" "${address}")"

    if [ "${merged}" != "1" ]; then
        echo "the fleet with mergeBackends has ${merged} clusters for the backend, expected one"
        return 1
    fi
    if [ "${plain}" != "2" ]; then
        echo "the fleet without mergeBackends has ${plain} clusters for the backend, expected two"
        return 1
    fi
    echo "one cluster for two routes, two without the setting"
}

# ---------------------------------------------------------------------------
# Backend TLS settings, CORS, extAuth and policy attachment
# ---------------------------------------------------------------------------

# The SNI the gateway uses when it connects to a backend.
#
# Two routes over the same backend, differing in nothing but the SNI
# setting of their Backend: one names the SNI explicitly, the other
# follows the endpoint's hostname. The backend reports the name it was
# given, so the two can be told apart — and the point of the case is
# that the fixed name is *not* the endpoint's hostname.
case_backend_tls_sni() {
    local url fixed_sni auto_sni endpoint
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    endpoint="echo-sni.${POC_NAMESPACE}.svc.cluster.local"

    # The fixed SNI.
    gw_request "${url}/sni" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the backend with the fixed SNI, got ${REQ_CODE}"
        return 1
    fi
    fixed_sni="$(echo_hdr_field "$REQ_BODY" sni)"
    if [ "$fixed_sni" != "$POC_SNI_NAME" ]; then
        echo "the backend saw the SNI '${fixed_sni}', expected '${POC_SNI_NAME}'"
        return 1
    fi

    # The SNI that follows the endpoint's hostname.
    gw_request "${url}/sni-auto" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the backend with the endpoint's hostname as the SNI, got ${REQ_CODE}"
        return 1
    fi
    auto_sni="$(echo_hdr_field "$REQ_BODY" sni)"
    if [ "$auto_sni" != "$endpoint" ]; then
        echo "the backend saw the SNI '${auto_sni}', expected the endpoint's hostname '${endpoint}'"
        return 1
    fi
    if [ "$fixed_sni" = "$auto_sni" ]; then
        echo "both routes saw the same SNI — the setting makes no difference"
        return 1
    fi
    echo "the fixed SNI was '${fixed_sni}', the endpoint's hostname was '${auto_sni}'"
}

# The three CORS fields the first CORS case did not use:
# allowCredentials, exposeHeaders and allowOriginRegexes.
case_cors_more() {
    local url headers allowed regex_origin
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    allowed="https://app.example.com"
    regex_origin="https://preview-123.example.com"

    # 1. the preflight of an origin from the list: it carries the
    #    allowed origin, the credentials and the allowed methods
    headers="$(gw_response_headers "${url}/cors-more" -X OPTIONS \
        -H "Origin: ${allowed}" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200 for the preflight, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if ! grep -qi "^access-control-allow-origin: ${allowed}" <<<"$headers"; then
        echo "the preflight response carries no Access-Control-Allow-Origin"
        return 1
    fi
    if ! grep -qi '^access-control-allow-credentials: true' <<<"$headers"; then
        echo "the preflight response carries no Access-Control-Allow-Credentials: true"
        return 1
    fi
    if ! grep -qi '^access-control-allow-methods:.*GET' <<<"$headers"; then
        echo "the preflight response carries no Access-Control-Allow-Methods"
        return 1
    fi

    # 2. the actual request: the exposed headers are here
    headers="$(gw_response_headers "${url}/cors-more" -H "Origin: ${allowed}")"
    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200 for the actual request, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if ! grep -qi '^access-control-allow-origin: ' <<<"$headers"; then
        echo "the response carries no Access-Control-Allow-Origin"
        return 1
    fi
    if ! grep -qi '^access-control-allow-credentials: true' <<<"$headers"; then
        echo "the response carries no Access-Control-Allow-Credentials: true"
        return 1
    fi
    if ! grep -qi '^access-control-expose-headers:.*x-poc-exposed-header' <<<"$headers"; then
        echo "the response carries no Access-Control-Expose-Headers"
        return 1
    fi

    # 3. an origin that matches the regular expression is allowed
    headers="$(gw_response_headers "${url}/cors-more" -X OPTIONS \
        -H "Origin: ${regex_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi "^access-control-allow-origin: ${regex_origin}" <<<"$headers"; then
        echo "the origin that matches the regular expression is not allowed"
        return 1
    fi

    # 4. the same origin with a port: the regular expression has to
    #    match the whole origin, the port included
    headers="$(gw_response_headers "${url}/cors-more" -X OPTIONS \
        -H "Origin: ${regex_origin}:8443" \
        -H "Access-Control-Request-Method: GET")"
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "the origin with a port got an Access-Control-Allow-Origin header"
        return 1
    fi
    echo "the credentials, the exposed headers and the origin regular expression all took effect"
}

# The CORS settings of a route, as they are in the configuration of the
# gateway: the `CorsPolicy` that the CORS filter of Envoy reads.
#
# The settings of a route hang on the route itself, under the name of
# the filter: `typed_per_filter_config["envoy.filters.http.cors"]`. A
# route without a CORS configuration has none of them — the helper
# answers with an empty object.
#
# The name of a route in the configuration is
# "httproute/<namespace>/<route>/rule/<n>/match/<n>/*", so the route is
# looked for by the part of that name that is its own.
#
# Usage: route_cors_policy <config-dump> <route-name>
route_cors_policy() {
    printf '%s' "$1" | jq -c --arg r "$2" '
        [ .configs[]? | select(.["@type"]? | test("RoutesConfigDump"))
          | .dynamic_route_configs[]?.route_config.virtual_hosts[]?.routes[]?
          | select((.name // "") | test("/" + $r + "/"))
          | .typed_per_filter_config["envoy.filters.http.cors"] // empty ]
        | .[0] // {}' 2>/dev/null || echo "{}"
}

# The CORS filter of the standard API, next to the CORS of a
# SecurityPolicy.
#
# There are two ways to say "these origins may talk to this route":
#
#   * the filter of the Gateway API — `HTTPRoute.spec.rules[].filters[]`
#     with `type: CORS`. That is the **standard** API: the filter is in
#     the standard channel of the Gateway API CRDs since v1.5.0 (before
#     that it was an experimental one).
#   * the CORS of an Envoy Gateway **SecurityPolicy** — the extension.
#
# When both of them are on the same route, one of them has to win.
# The manual does not say which, so the case measures it: the two
# configurations differ in **every** field they set, so every header
# of the answer says which one the gateway used.
#
# Three routes:
#
#   eg-poc-cors-standard  the standard filter alone
#   eg-poc-cors-both      the standard filter AND a SecurityPolicy
#   eg-poc-cors-policy    a SecurityPolicy alone — the control: the
#                         policy works, so the route with both of them
#                         is not the route where the policy is broken
case_cors_standard() {
    local url headers dump std_origin policy_origin refusal cors value

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    std_origin="${POC_CORS_STD_ORIGIN}"
    policy_origin="${POC_CORS_POLICY_ORIGIN}"

    # 1. the standard filter on its own: the preflight of an origin
    #    from the list carries the origin, the methods, the request
    #    headers, the exposed headers and the max age
    headers="$(gw_response_headers "${url}/cors-standard" -X OPTIONS \
        -H "Origin: ${std_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi '^HTTP/.* 200' <<<"$headers"; then
        echo "expected 200 for the preflight, got: $(head -1 <<<"$headers")"
        return 1
    fi
    if [ "$(header_value "${headers}" access-control-allow-origin)" != "${std_origin}" ]; then
        echo "the preflight carries no Access-Control-Allow-Origin: ${std_origin}"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-methods)"
    if ! grep -qF "GET" <<<"${value}" || ! grep -qF "POST" <<<"${value}"; then
        echo "the preflight does not allow the methods GET and POST, it allows '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-headers)"
    if ! grep -qF "x-std-header" <<<"${value}"; then
        echo "the preflight does not allow the request header x-std-header, it allows '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-max-age)"
    if [ "${value}" != "111" ]; then
        echo "the preflight carries no Access-Control-Max-Age: 111, it carries '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-expose-headers)"
    if ! grep -qF "x-std-exposed" <<<"${value}"; then
        echo "the preflight does not expose x-std-exposed, it exposes '${value}'"
        return 1
    fi

    # 2. an origin that is not on the list gets no
    #    Access-Control-Allow-Origin — that is the header the browser
    #    looks at
    headers="$(gw_response_headers "${url}/cors-standard" -X OPTIONS \
        -H "Origin: ${policy_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "the preflight of an origin that is not on the list carries an Access-Control-Allow-Origin"
        return 1
    fi

    # 3. the route with the filter AND the policy: the answer is the
    #    filter's, field by field
    headers="$(gw_response_headers "${url}/cors-both" -X OPTIONS \
        -H "Origin: ${std_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if [ "$(header_value "${headers}" access-control-allow-origin)" != "${std_origin}" ]; then
        echo "the preflight of the route with both carries no Access-Control-Allow-Origin: ${std_origin}"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-methods)"
    if ! grep -qF "GET" <<<"${value}" || grep -qF "PUT" <<<"${value}"; then
        echo "the methods of the route with both are '${value}' — the method of the policy (PUT) is in there"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-headers)"
    if ! grep -qF "x-std-header" <<<"${value}" || grep -qF "x-policy-header" <<<"${value}"; then
        echo "the request headers of the route with both are '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-max-age)"
    if [ "${value}" != "111" ]; then
        echo "the max age of the route with both is '${value}', not the one of the filter (111)"
        return 1
    fi
    value="$(header_value "${headers}" access-control-expose-headers)"
    if ! grep -qF "x-std-exposed" <<<"${value}" || grep -qF "x-policy-exposed" <<<"${value}"; then
        echo "the exposed headers of the route with both are '${value}'"
        return 1
    fi

    # 4. the origin of the policy is not allowed on that route: the
    #    policy was not merged into the filter, it was dropped
    headers="$(gw_response_headers "${url}/cors-both" -X OPTIONS \
        -H "Origin: ${policy_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "the origin of the policy is allowed on the route with both — the two of them were merged"
        return 1
    fi
    value="$(header_value "${headers}" access-control-max-age)"
    if [ "${value}" = "222" ]; then
        echo "the preflight of the route with both carries the max age of the policy (222)"
        return 1
    fi

    # 5. the control: the policy on a route without the filter works
    headers="$(gw_response_headers "${url}/cors-policy" -X OPTIONS \
        -H "Origin: ${policy_origin}" \
        -H "Access-Control-Request-Method: GET")"
    if [ "$(header_value "${headers}" access-control-allow-origin)" != "${policy_origin}" ]; then
        echo "the control carries no Access-Control-Allow-Origin: ${policy_origin}"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-methods)"
    if ! grep -qF "PUT" <<<"${value}"; then
        echo "the control does not allow the method PUT, it allows '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-allow-headers)"
    if ! grep -qF "x-policy-header" <<<"${value}"; then
        echo "the control does not allow the request header x-policy-header, it allows '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-max-age)"
    if [ "${value}" != "222" ]; then
        echo "the control carries no Access-Control-Max-Age: 222, it carries '${value}'"
        return 1
    fi
    value="$(header_value "${headers}" access-control-expose-headers)"
    if ! grep -qF "x-policy-exposed" <<<"${value}"; then
        echo "the control does not expose x-policy-exposed, it exposes '${value}'"
        return 1
    fi

    # 6. the data plane: the route with both of them carries the
    #    filter's CORS policy, and not one setting of the policy's
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "no config dump for the gateway ${POC_GATEWAY}"
        return 1
    }
    cors="$(route_cors_policy "${dump}" "${POC_CORS_BOTH_ROUTE}")"
    if [ -z "${cors}" ] || [ "${cors}" = "{}" ]; then
        echo "the route with both carries no CORS policy in the configuration"
        return 1
    fi
    if ! grep -qF "${std_origin}" <<<"${cors}"; then
        echo "the CORS policy of the route with both does not name the origin of the filter"
        return 1
    fi
    for value in '"GET"' 'x-std-header' 'x-std-exposed' '"111"'; do
        if ! grep -qF "${value}" <<<"${cors}"; then
            echo "the CORS policy of the route with both does not carry ${value}"
            return 1
        fi
    done
    for value in 'PUT' 'x-policy-header' 'x-policy-exposed' '"222"'; do
        if grep -qF "${value}" <<<"${cors}"; then
            echo "the CORS policy of the route with both carries ${value} — the policy was merged in"
            return 1
        fi
    done

    # 7. and the control carries the policy's CORS policy — the policy
    #    does reach the data plane when it is on its own
    cors="$(route_cors_policy "${dump}" "${POC_CORS_POLICY_ROUTE}")"
    if ! grep -qF "${policy_origin}" <<<"${cors}"; then
        echo "the CORS policy of the control does not name the origin of the policy"
        return 1
    fi
    if ! grep -qF '"222"' <<<"${cors}"; then
        echo "the CORS policy of the control does not carry the max age of the policy"
        return 1
    fi

    # 8. the policy on the route with both is accepted, and says
    #    nothing about having been ignored
    if ! wait_for_policy_condition "${POC_CORS_BOTH_POLICY}" Accepted True 60; then
        echo "the SecurityPolicy on the route with both is not accepted"
        return 1
    fi
    if [ -n "$(security_policy_condition "${POC_CORS_BOTH_POLICY}" Warning status)" ]; then
        echo "the SecurityPolicy on the route with both carries a warning: $(security_policy_condition "${POC_CORS_BOTH_POLICY}" Warning message)"
        return 1
    fi

    # 9. the two schemas are not the same: the max age of the standard
    #    filter is a number of seconds, not a duration
    refusal="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: eg-poc-cors-probe-maxage
  namespace: ${POC_NAMESPACE}
spec:
  parentRefs:
    - name: ${POC_GATEWAY}
      namespace: ${POC_NAMESPACE}
      sectionName: http
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /cors-probe-maxage
      backendRefs:
        - name: echo-v1
          port: 8080
      filters:
        - type: CORS
          cors:
            allowOrigins:
              - ${std_origin}
            maxAge: 111s
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a max age of '111s' in the standard filter"
        return 1
    fi
    echo "the API server refused the max age of a duration: ${refusal}"
    if ! grep -q "must be of type integer" <<<"${refusal}"; then
        echo "the API server refused the max age for another reason: ${refusal}"
        return 1
    fi

    # 10. and the regular expression of the origins is not in the
    #     standard filter at all — it is a field of the SecurityPolicy
    refusal="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: eg-poc-cors-probe-regex
  namespace: ${POC_NAMESPACE}
spec:
  parentRefs:
    - name: ${POC_GATEWAY}
      namespace: ${POC_NAMESPACE}
      sectionName: http
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /cors-probe-regex
      backendRefs:
        - name: echo-v1
          port: 8080
      filters:
        - type: CORS
          cors:
            allowOrigins:
              - ${std_origin}
            allowOriginRegexes:
              - 'https://preview-[0-9]+\.example\.com'
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a regular expression of origins in the standard filter"
        return 1
    fi
    echo "the API server refused the regular expression of origins: ${refusal}"
    if ! grep -q "allowOriginRegexes" <<<"${refusal}"; then
        echo "the API server refused the regular expression for another reason: ${refusal}"
        return 1
    fi

    echo "the filter of the standard API won over the CORS of the SecurityPolicy"
}

# What happens to a request when the external authorization service
# cannot be reached.
#
# `failOpen` decides whether such a request is blocked (the default)
# or let through. The two routes differ in nothing but that setting.
case_ext_auth_fail_open() {
    local url endpoints closed_code open_code
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The service is up and denies the request (the credential header
    # tells it to). `failOpen` says what happens when the service
    # cannot be reached — not when it says no — so both routes answer
    # 403 here.
    gw_request "${url}/extauth-failclosed" -H "x-poc-credential: deny" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 when the auth service denies the request, got ${REQ_CODE}"
        return 1
    fi
    gw_request "${url}/extauth-failopen" -H "x-poc-credential: deny" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 when the auth service denies the request, got ${REQ_CODE}"
        return 1
    fi

    # Without the credential header the request is allowed and reaches
    # the backend — the routes work.
    gw_request "${url}/extauth-failclosed" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 when the auth service allows the request, got ${REQ_CODE}"
        return 1
    fi

    # Now take the auth service away.
    if ! kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen \
        --replicas=0 >/dev/null; then
        echo "failed to scale the auth service down"
        return 1
    fi

    # The service is really gone when its Service has no endpoints any
    # more. Until then Envoy can still reach it, and an answer from a
    # service that is still there proves nothing.
    endpoints=""
    for i in $(seq 1 30); do
        endpoints="$(kubectl -n "$POC_NAMESPACE" get endpoints auth-service-failopen \
            -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)"
        [ -z "${endpoints}" ] && break
        sleep 2
    done
    if [ -n "${endpoints}" ]; then
        echo "the auth service still has endpoints (${endpoints})"
        kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen --replicas=1 >/dev/null
        return 1
    fi

    # The fail-closed route: the request is blocked with the status of
    # the policy (`statusOnError`). Envoy needs a moment to notice that
    # the service is gone, so the route is asked until it is blocked.
    closed_code="000"
    for i in $(seq 1 15); do
        gw_request "${url}/extauth-failclosed" -H "x-poc-credential: deny" || true
        closed_code="$REQ_CODE"
        case "${closed_code}" in
            5*) break ;;
        esac
        sleep 2
    done
    # The blocked request carries a server-side error (the status of
    # the policy, `statusOnError`), not the 403 the auth service itself
    # answers with when it denies a request.
    case "${closed_code}" in
        5*) ;;
        *)
            echo "expected a 5xx on the fail-closed route without the auth service, got ${closed_code}"
            kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen --replicas=1 >/dev/null
            return 1
            ;;
    esac

    # The fail-open route: the request that could not be authorized
    # goes through to the backend.
    open_code="000"
    for i in $(seq 1 15); do
        gw_request "${url}/extauth-failopen" -H "x-poc-credential: deny" || true
        open_code="$REQ_CODE"
        [ "${open_code}" = "200" ] && break
        sleep 2
    done
    if [ "${open_code}" != "200" ]; then
        echo "expected 200 on the fail-open route without the auth service, got ${open_code}"
        kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen --replicas=1 >/dev/null
        return 1
    fi

    # The request really reached the backend.
    if ! grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "the request did not reach the backend: $(printf '%s' "$REQ_BODY" | head -c 200)"
        kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen --replicas=1 >/dev/null
        return 1
    fi

    # Put the service back.
    kubectl -n "$POC_NAMESPACE" scale deployment/auth-service-failopen --replicas=1 >/dev/null
    echo "the fail-closed route answered ${closed_code}, the fail-open route let the request through"
}

# Policies attached by label instead of by name.
#
# All four policy kinds that have `targetSelectors` are tried. The
# policies select the route with the label "poc-selector: selected";
# the route with the label "poc-selector: other" is the control —
# same backend, same paths, no policy.
case_policy_target_selectors() {
    local selected_url other_url headers
    selected_url="$(gateway_service_url_for "$POC_SELECTOR_GATEWAY" "$POC_SELECTOR_PORT")" || {
        echo "the service of ${POC_SELECTOR_GATEWAY} not found"
        return 1
    }
    other_url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # 1. SecurityPolicy: the CORS headers of the selected route.
    headers="$(gw_response_headers "${selected_url}/t102/selected" -X OPTIONS \
        -H "Origin: https://selected.example.com" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi '^access-control-allow-origin: https://selected.example.com' <<<"$headers"; then
        echo "the selected route got no CORS headers: $(head -1 <<<"$headers")"
        return 1
    fi
    headers="$(gw_response_headers "${other_url}/t102/other" -X OPTIONS \
        -H "Origin: https://selected.example.com" \
        -H "Access-Control-Request-Method: GET")"
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "the route with the other label got CORS headers"
        return 1
    fi

    # 2. BackendTrafficPolicy: the 503 of the selected route is
    #    replaced, the 503 of the other one is not.
    gw_request "${selected_url}/t102/selected/fail" || true
    if [ "$REQ_CODE" != "418" ]; then
        echo "expected 418 on the selected route, got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "try again later" <<<"$REQ_BODY"; then
        echo "the selected route did not get the body of the override: $(printf '%s' "$REQ_BODY" | head -c 200)"
        return 1
    fi
    gw_request "${other_url}/t102/other/fail" || true
    if [ "$REQ_CODE" != "503" ]; then
        echo "expected 503 on the route with the other label, got ${REQ_CODE}"
        return 1
    fi

    # 3. EnvoyExtensionPolicy: the Lua filter of the selected route.
    headers="$(gw_response_headers "${selected_url}/t102/selected")"
    if ! grep -qi '^x-poc-selector: applied' <<<"$headers"; then
        echo "the selected route got no header from the Lua filter"
        return 1
    fi
    headers="$(gw_response_headers "${other_url}/t102/other")"
    if grep -qi '^x-poc-selector:' <<<"$headers"; then
        echo "the route with the other label got the header of the Lua filter"
        return 1
    fi

    # 4. ClientTrafficPolicy: the response header of the listener of
    #    the selected Gateway.
    headers="$(gw_response_headers "${selected_url}/t102/selected")"
    if ! grep -qi '^x-poc-client-policy: applied' <<<"$headers"; then
        echo "the selected route got no header from the ClientTrafficPolicy"
        return 1
    fi
    headers="$(gw_response_headers "${other_url}/t102/other")"
    if grep -qi '^x-poc-client-policy:' <<<"$headers"; then
        echo "the route with the other label got the header of the ClientTrafficPolicy"
        return 1
    fi
    echo "the four policies took effect on the labelled route and on the other one they did not"
}

# The endpoints of a Backend that points at a Service, and the SNI
# that follows the endpoint's hostname.
#
# A Backend of the type "KubernetesService" takes its endpoints from
# the EndpointSlices of the Service: they are the **Pod IPs**, and they
# carry **no hostname** — the hostname of the EndpointSlice (the name
# of the Pod) is not passed on. The SNI that follows the endpoint's
# hostname therefore has no name to follow.
#
# The API server knows that and refuses the combination outright
# ("KubernetesService type cannot use autoSNIFromEndpointHostname") —
# the case asks it about that.
#
# What is left is Envoy's own automatic SNI: with a TLS backend that
# has no SNI of its own, Envoy Gateway sets `auto_sni` on the cluster,
# and Envoy then uses the **Host header of the request** — the name
# the client used to reach the gateway — as the SNI. So the name in
# the handshake is neither the Service's DNS name nor the Pod's name,
# but the name of the gateway.
#
# The counterpart is the FQDN endpoint: its hostname is the Service's
# DNS name, and that is what the SNI becomes.
#
# The two routes differ in nothing but the kind of the endpoint, and
# the backend reports the SNI it was given.
case_backend_kubernetes_service() {
    local url sni endpoint pod_ip dump endpoints line host refusal
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    endpoint="echo-sni.${POC_NAMESPACE}.svc.cluster.local"
    # The Host of the request: what Envoy's automatic SNI uses.
    host="$(url_host "${url}")"

    # 1. the route over the Service: the request works, and the name in
    #    the handshake is the Host of the request
    gw_request "${url}/k8ssvc" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the backend behind the Service, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    sni="$(echo_hdr_field "$REQ_BODY" sni)"
    if [ "$sni" = "$endpoint" ]; then
        echo "the backend saw the SNI '${sni}' — the Service's DNS name is not the endpoint's hostname"
        return 1
    fi
    if [ "$sni" != "$host" ]; then
        echo "the backend saw the SNI '${sni}', expected the Host of the request '${host}'"
        return 1
    fi

    # 2. the route over the FQDN: the SNI is the Service's DNS name
    gw_request "${url}/fqdn-endpoint" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the backend behind the FQDN, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    sni="$(echo_hdr_field "$REQ_BODY" sni)"
    if [ "$sni" != "$endpoint" ]; then
        echo "the backend saw the SNI '${sni}', expected the endpoint's hostname '${endpoint}'"
        return 1
    fi

    # 3. the config dump says the same thing: the endpoint of the
    #    Service is the Pod IP, and it has no hostname
    pod_ip="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-sni \
        -o jsonpath='{.items[0].status.podIP}' 2>/dev/null)"
    if [ -z "$pod_ip" ]; then
        echo "the Pod of the backend was not found"
        return 1
    fi
    dump="$(envoy_admin_fetch "/config_dump?include_eds" "${POC_GATEWAY}")" || {
        echo "no config dump for ${POC_GATEWAY}"
        return 1
    }
    endpoints="$(cluster_endpoints_for_address "${dump}" "${pod_ip}")"
    if [ -z "${endpoints}" ]; then
        echo "the Pod ${pod_ip} is not an endpoint of any cluster"
        return 1
    fi
    while read -r line; do
        [ -n "$line" ] || continue
        # The cluster of the FQDN route is a DNS cluster: its endpoints
        # are resolved by Envoy, so they are not in the dump at all.
        case "$line" in
            *eg-poc-k8ssvc*) ;;
            *)
                echo "the endpoint ${pod_ip} belongs to an unexpected cluster: ${line}"
                return 1
                ;;
        esac
        # The hostname of the endpoint is empty — that is what leaves
        # the automatic SNI without a name to follow.
        if [ -n "${line##*hostname=}" ]; then
            echo "the endpoint ${pod_ip} has a hostname: ${line}"
            return 1
        fi
    done <<<"${endpoints}"

    # 4. and the API server refuses the combination that would have
    #    asked for it: a Backend of the type KubernetesService cannot
    #    use autoSNIFromEndpointHostname
    refusal="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: Backend
metadata:
  name: eg-poc-k8ssvc-autosni
  namespace: ${POC_NAMESPACE}
spec:
  type: KubernetesService
  kubernetesService:
    name: echo-sni
    port: 8443
  tls:
    autoSNIFromEndpointHostname: true
    insecureSkipVerify: true
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a Backend that asks for the automatic SNI"
        return 1
    fi
    if ! grep -q "KubernetesService type cannot use autoSNIFromEndpointHostname" <<<"${refusal}"; then
        echo "the API server refused the Backend for another reason: ${refusal}"
        return 1
    fi
    echo "the endpoint of the Service is the Pod IP without a hostname, the SNI was the Host of the request"
}

# The protocol the gateway speaks to the backend.
#
# `Backend.spec.appProtocols` declares the protocol of the backend —
# and it wins over the appProtocol of the Service port. The backend
# (the conformance echo image) reports the protocol it saw, and its
# h2c port turns away a request that is not h2c.
case_backend_app_protocols() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # 1. the Backend says h2c, the Service port says ws → the Backend
    #    wins → the upstream connection is HTTP/2
    gw_request "${url}/appproto-h2c" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the backend did not see an HTTP/2 request: ${REQ_BODY}"
        return 1
    fi

    # 2. the Backend says nothing, the Service port says ws → the
    #    Service wins → the upstream connection is HTTP/1.1 — and the
    #    h2c port of the backend turns such a request away
    gw_request "${url}/appproto-ws" || true
    if [ "$REQ_CODE" != "400" ]; then
        echo "expected 400 from the h2c backend (the upstream spoke HTTP/1.1), got ${REQ_CODE}"
        return 1
    fi
    if ! grep -q "Expected h2c request" <<<"${REQ_BODY}"; then
        echo "unexpected answer from the backend: ${REQ_BODY}"
        return 1
    fi

    # 3. the Backend says nothing, the Service port says h2c → the
    #    Service wins → the upstream connection is HTTP/2
    gw_request "${url}/appproto-service" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the backend did not see an HTTP/2 request: ${REQ_BODY}"
        return 1
    fi
    echo "the Backend's appProtocols won over the appProtocol of the Service port"
}

# Merging a route's SecurityPolicy into the one of its Gateway.
#
# The policy of the Gateway has an origin, the policies of the routes
# have the methods. A merged route has both of them; a route whose
# policy has no mergeType has only its own — the policy of the Gateway
# is simply not applied to it.
#
# The merge is done field by field: what the route's policy does not
# mention is taken from the parent's policy, and what it does mention
# wins. A *list* is not merged but replaced — the CRD has no merge
# strategy for the lists of the policy — so the methods of the route's
# policy replace the methods of the parent's policy.
case_securitypolicy_merge_type() {
    local url headers merge origin replace_out gateway_out parent_message
    url="$(gateway_service_url_for "${POC_MERGE_GATEWAY}" "${POC_MERGE_PORT}")" || {
        echo "the service of ${POC_MERGE_GATEWAY} not found"
        return 1
    }
    origin="https://parent.example.com"

    # 1. the route without a policy of its own: the policy of the
    #    Gateway alone — its origin and its methods
    headers="$(gw_response_headers "${url}/t105/parent" -X OPTIONS \
        -H "Origin: ${origin}" \
        -H "Access-Control-Request-Method: GET")"
    if ! grep -qi "^access-control-allow-origin: ${origin}" <<<"$headers"; then
        echo "the route of the Gateway's policy got no CORS headers: $(head -1 <<<"$headers")"
        return 1
    fi
    if grep -qi '^access-control-allow-methods:.*POST' <<<"$headers"; then
        echo "the route of the Gateway's policy allows POST — the methods of a route's policy leaked into it"
        return 1
    fi

    # 2. the routes whose policy is merged into the one of the Gateway:
    #    the origin of the parent **and** the methods of the child
    for merge in strategic json; do
        headers="$(gw_response_headers "${url}/t105/${merge}" -X OPTIONS \
            -H "Origin: ${origin}" \
            -H "Access-Control-Request-Method: POST")"
        if ! grep -qi "^access-control-allow-origin: ${origin}" <<<"$headers"; then
            echo "the ${merge} route got no origin of the parent's policy: $(head -1 <<<"$headers")"
            return 1
        fi
        if ! grep -qi '^access-control-allow-methods:.*POST' <<<"$headers"; then
            echo "the ${merge} route got no methods of its own policy"
            return 1
        fi
    done

    # 3. the route whose policy has no mergeType: it *replaces* the
    #    policy of the Gateway, so the origin of the parent is gone —
    #    and no origin matches the request any more, so the CORS
    #    filter answers the preflight without an allowed origin (it
    #    still answers it: the methods are the ones of the route's own
    #    policy)
    headers="$(gw_response_headers "${url}/t105/plain" -X OPTIONS \
        -H "Origin: ${origin}" \
        -H "Access-Control-Request-Method: POST")"
    if grep -qi '^access-control-allow-origin:' <<<"$headers"; then
        echo "the route without a mergeType got the origin of the Gateway's policy"
        return 1
    fi
    if ! grep -qi '^access-control-allow-methods:.*POST' <<<"$headers"; then
        echo "the route without a mergeType got no methods of its own policy"
        return 1
    fi

    # 4. the statuses say the same: the policies that were merged say
    #    so, the one that was not does not
    for merge in strategic json; do
        if ! wait_for_policy_condition "eg-poc-merge-${merge}" Merged True 60; then
            echo "the ${merge} policy was not reported as merged"
            return 1
        fi
        if ! grep -q "eg-poc-merge-parent" \
            <<<"$(security_policy_condition "eg-poc-merge-${merge}" Merged message)"; then
            echo "the ${merge} policy does not name the policy it was merged into"
            return 1
        fi
    done
    if ! wait_for_policy_condition eg-poc-merge-parent Merged True 60; then
        echo "the Gateway's policy was not reported as merged into"
        return 1
    fi
    parent_message="$(security_policy_condition eg-poc-merge-parent Merged message)"
    for merge in strategic json; do
        if ! grep -q "eg-poc-merge-${merge}" <<<"${parent_message}"; then
            echo "the Gateway's policy does not name the ${merge} route: ${parent_message}"
            return 1
        fi
    done
    if [ -n "$(security_policy_condition eg-poc-merge-plain Merged status)" ]; then
        echo "the policy without a mergeType was reported as merged"
        return 1
    fi

    # 5. `Replace` is not a valid merge type: the API server says so
    replace_out="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: SecurityPolicy
metadata:
  name: eg-poc-merge-replace
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: eg-poc-merge-plain
  mergeType: Replace
  cors:
    allowMethods:
      - GET
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a SecurityPolicy with mergeType: Replace"
        return 1
    fi
    if ! grep -q "Replace is not a valid MergeType" <<<"${replace_out}"; then
        echo "the API server refused the policy for another reason: ${replace_out}"
        return 1
    fi

    # 6. and `mergeType` may only be written on a policy that targets a
    #    route — the one that targets the Gateway is the *parent*, and
    #    it is merged *into*
    gateway_out="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: SecurityPolicy
metadata:
  name: eg-poc-merge-gateway-merge
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: eg-poc-merge
  mergeType: StrategicMerge
  cors:
    allowMethods:
      - GET
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a mergeType on a policy that targets a Gateway"
        return 1
    fi
    if ! grep -q "mergeType can only be used with xRoute targets" <<<"${gateway_out}"; then
        echo "the API server refused the policy for another reason: ${gateway_out}"
        return 1
    fi
    echo "the two policies were merged field by field, the one without a mergeType replaced the other"
}

# ---------------------------------------------------------------------------
# L4 (TCP) cases
# ---------------------------------------------------------------------------

# The address of the TCP listener of the gateway.
tcp_gateway_address() {
    local ref
    ref="$(envoy_service_ref "$POC_GATEWAY")" || return 1
    echo "${ref#*/}.${ref%%/*}.svc.cluster.local:${POC_TCP_PORT}"
}

# Client certificate validation at the gateway.
#
# The `mtls-client` listener terminates TLS and asks the client for a
# certificate — Gateway API's `spec.tls.frontend.perPort[].tls.validation`,
# nginx's `ssl_verify_client on` on the server side (T42 covers the
# other direction, gateway to backend).
#
# Two assertions, and they only mean something together: with the
# certificate the request gets through, without it the handshake is
# rejected — no HTTP response at all, not an error page.
case_client_certificate_validation() {
    local url code body err err_text
    err="$(mktemp)"

    if ! mtls_copy_certs_to_client; then
        rm -f "${err}"
        return 1
    fi

    url="$(gateway_service_url_https_port "${POC_CLIENT_CERT_PORT}")/clientcert" || {
        echo "gateway service not found"
        rm -f "${err}"
        return 1
    }

    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 \
        --cert /tmp/client.crt --key /tmp/client.key \
        -o /dev/null -w '%{http_code}' "${url}" 2>"${err}")"
    if [ "$code" != "200" ]; then
        echo "expected 200 with a client certificate, got ${code}: $(cat "${err}")"
        rm -f "${err}"
        return 1
    fi
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 \
        --cert /tmp/client.crt --key /tmp/client.key "${url}" 2>/dev/null)"
    if ! grep -q "backend-v1" <<<"$body"; then
        echo "unexpected body: $(printf '%s' "$body" | head -c 200)"
        rm -f "${err}"
        return 1
    fi

    # Without the certificate: no HTTP response at all (000), because
    # the handshake never got that far.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 \
        -o /dev/null -w '%{http_code}' "${url}" 2>"${err}")"
    err_text="$(cat "${err}")"
    rm -f "${err}"
    if [ "$code" != "000" ]; then
        echo "the gateway answered ${code} without a client certificate"
        return 1
    fi
    if ! grep -qiE "ssl|tls|certificat|alert|reset|empty reply|closed|broken pipe|send failure|recv failure" <<<"${err_text}"; then
        echo "the request failed, but not with a TLS error: ${err_text}"
        return 1
    fi
    echo "the client certificate was accepted, and the request without one was rejected at the handshake"
}

# ---------------------------------------------------------------------------
# The TLS parameters of the frontend (ClientTrafficPolicy.spec.tls)
# ---------------------------------------------------------------------------

# The gateway with the five TLS listeners, and the port of each of them.
POC_TLS_POLICY_GATEWAY="${POC_TLS_POLICY_GATEWAY:-eg-poc-tls}"
POC_TLS_POLICY_ROUTE="${POC_TLS_POLICY_ROUTE:-eg-poc-tls}"
POC_TLS_POLICY_DEFAULT_PORT="${POC_TLS_POLICY_DEFAULT_PORT:-8446}"
POC_TLS_POLICY_13_PORT="${POC_TLS_POLICY_13_PORT:-8447}"
POC_TLS_POLICY_12_PORT="${POC_TLS_POLICY_12_PORT:-8448}"
POC_TLS_POLICY_12ONLY_PORT="${POC_TLS_POLICY_12ONLY_PORT:-8449}"
POC_TLS_POLICY_NOTLS_PORT="${POC_TLS_POLICY_NOTLS_PORT:-8450}"

# The cipher suite the policy of the `tls12` listener allows — and one
# it does not. Both are in Envoy's **default** list, so the policy has
# to narrow the list, not replace it with something exotic: a client
# that offers only the second one is refused.
POC_TLS_POLICY_CIPHER="${POC_TLS_POLICY_CIPHER:-ECDHE-RSA-AES128-GCM-SHA256}"
POC_TLS_POLICY_OTHER_CIPHER="${POC_TLS_POLICY_OTHER_CIPHER:-ECDHE-RSA-CHACHA20-POLY1305}"

# What the last handshake came back with: the status code (000 when
# the handshake never got that far) and the verbose output of curl.
TLS_CODE=""
TLS_VERBOSE=""

# The words curl uses when the **handshake** failed: the connection was
# made, the server refused the TLS version or the cipher, and the
# request never reached the backend. A refused version comes back as
# an "alert protocol version" (the manual shows the same), a cipher
# that is not on the list as a handshake failure.
POC_TLS_HANDSHAKE_ERROR="alert|protocol version|no protocols|handshake failure|ssl connect error|recv failure|connection reset|connection closed|no shared cipher|wrong version"

# The TLS parameters of a listener, as Envoy has them: the range of the
# TLS versions and the cipher suites. An empty cipher list means
# "Envoy's own default list" — the configuration does not carry one.
#
# A listener that has **no** TLS parameters at all is not a broken
# read: Envoy Gateway only writes them when a ClientTrafficPolicy
# touches the listener. `found` says whether the listener was there
# at all — a listener that is not in the dump and a listener without
# TLS parameters look the same otherwise.
#
# The cipher list lives in the TLS **parameters** of the common TLS
# context (`tls_params.cipher_suites`); Envoy renamed it from
# `tls_params.tls_cipher_suites`, so both are read here.
#
# Usage: tls_listener_params <config-dump> <listener name>
tls_listener_params() {
    printf '%s' "$1" | jq -r --arg l "$2" '
        [ .configs[]?
          | select(.["@type"]? | test("ListenersConfigDump"))
          | .dynamic_listeners[]?
          | select(.name? | endswith("/" + $l))
          | .active_state.listener.filter_chains[]?
          | .transport_socket.typed_config.common_tls_context
          | select(. != null)
          | {min: (.tls_params.tls_minimum_protocol_version // ""),
             max: (.tls_params.tls_maximum_protocol_version // ""),
             ciphers: (.tls_params.cipher_suites
                       // .tls_params.tls_cipher_suites
                       // [])} ]
        | if length == 0 then {found: false, min: "", max: "", ciphers: []}
          else .[0] + {found: true} end' 2>/dev/null \
        || echo '{"found": false, "min": "", "max": "", "ciphers": []}'
}

# A TLS handshake against a Gateway, from the client pod.
#
# The status code is 000 when the handshake never got that far — the
# server refused the TLS version, or there was no cipher in common —
# and the verbose output says what was negotiated:
#
#   * SSL connection using TLSv1.2 / ECDHE-RSA-AES128-GCM-SHA256 / ...
#
# Usage: tls_handshake <url> [curl args...]
tls_handshake() {
    local url="$1"; shift
    local err
    err="$(mktemp)"
    TLS_CODE="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k -v --max-time 15 -o /dev/null -w '%{http_code}' \
        "$@" "${url}" 2>"${err}")"
    TLS_VERBOSE="$(cat "${err}")"
    rm -f "${err}"
}

# The HTTPS URL of any Gateway's Service, on one of its ports.
#
# Usage: gateway_service_url_tls_for <gateway> <port>
gateway_service_url_tls_for() {
    local gw="$1" port="$2" ref
    ref="$(envoy_service_ref "$gw")" || return 1
    echo "https://${ref#*/}.${ref%%/*}.svc.cluster.local:${port}"
}

# The ClientTrafficPolicy of the `tls12` listener is accepted.
_client_traffic_policy_accepted() {
    local got
    got="$(kubectl -n "$POC_NAMESPACE" get clienttrafficpolicy "$1" \
        -o jsonpath='{.status.ancestors[0].conditions[?(@.type=="Accepted")].status}' 2>/dev/null)"
    [ "${got}" = "True" ]
}

# The TLS parameters of the listeners that have a policy, as Envoy has
# them. A policy can be accepted and still not be in the configuration
# — the proxy gets it a moment later — so the case waits for the
# configuration and not only for the status.
_tls_policy_in_the_configuration() {
    local dump p13 p12 ponly pnotls
    dump="$(envoy_admin_fetch "/config_dump" "${POC_TLS_POLICY_GATEWAY}")" || {
        echo "no config dump for ${POC_TLS_POLICY_GATEWAY}"
        return 1
    }
    p13="$(tls_listener_params "${dump}" "tls13")"
    p12="$(tls_listener_params "${dump}" "tls12")"
    ponly="$(tls_listener_params "${dump}" "tls12only")"
    pnotls="$(tls_listener_params "${dump}" "tlsnotls")"
    echo "tls13=${p13} tls12=${p12} tls12only=${ponly} tlsnotls=${pnotls}"
    [ "$(jq -r '.min' <<<"${p13}")" = "TLSv1_3" ] \
        && [ "$(jq -r '.max' <<<"${p13}")" = "TLSv1_3" ] \
        && [ "$(jq -r '.min' <<<"${p12}")" = "TLSv1_2" ] \
        && [ "$(jq -r '.max' <<<"${p12}")" = "TLSv1_3" ] \
        && [ "$(jq -r '.ciphers | join(",")' <<<"${p12}")" = "${POC_TLS_POLICY_CIPHER}" ] \
        && [ "$(jq -r '.min' <<<"${ponly}")" = "TLSv1_2" ] \
        && [ "$(jq -r '.max' <<<"${ponly}")" = "TLSv1_2" ] \
        && [ "$(jq -r '.min' <<<"${pnotls}")" = "TLSv1_2" ] \
        && [ "$(jq -r '.max' <<<"${pnotls}")" = "TLSv1_3" ]
}

# The TLS versions and the cipher suites of the frontend.
#
# `ClientTrafficPolicy.spec.tls` has three knobs: minVersion,
# maxVersion and ciphers. The nginx equivalents are `ssl-protocols`
# and `ssl-ciphers` on the server side.
#
# Five listeners on one Gateway, because a ClientTrafficPolicy can
# target a **listener** (the sectionName of the targetRef is the name
# of the listener):
#
#   default   no policy at all — the configuration says nothing
#   tls13     minVersion 1.3 — nothing below is allowed
#   tls12     minVersion 1.2, maxVersion 1.3, one cipher suite
#   tls12only minVersion 1.2, maxVersion 1.2 — nothing above
#   tlsnotls  a policy that says nothing about TLS
#
# The case reads the configuration **and** shakes hands: the
# configuration says what was asked for, the handshake says what the
# server made of it.
case_client_traffic_policy_tls() {
    local dump url code verbose out rc
    local params min max ciphers

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_TLS_POLICY_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_TLS_POLICY_ROUTE}" 180 || return 1
    if ! wait_until 60 "ClientTrafficPolicy/eg-poc-tls12 Accepted" \
        _client_traffic_policy_accepted "eg-poc-tls12"; then
        return 1
    fi
    # A policy can be accepted and still not be in the configuration:
    # the proxy gets it a moment later. Wait for the configuration,
    # not only for the status.
    if ! wait_until 120 "the TLS parameters of the listeners in the configuration" \
        _tls_policy_in_the_configuration; then
        return 1
    fi

    dump="$(envoy_admin_fetch "/config_dump" "${POC_TLS_POLICY_GATEWAY}")" || {
        echo "no config dump for ${POC_TLS_POLICY_GATEWAY}"
        return 1
    }

    # 1. The listener without a policy: the configuration carries **no**
    #    TLS parameters at all — not an empty range, not a default
    #    range, nothing. The versions and the ciphers are Envoy's own
    #    defaults until a policy says otherwise, and the handshakes
    #    below are what show the range that is in force.
    params="$(tls_listener_params "${dump}" "default")"
    min="$(printf '%s' "${params}" | jq -r '.min // ""')"
    max="$(printf '%s' "${params}" | jq -r '.max // ""')"
    ciphers="$(printf '%s' "${params}" | jq -r '.ciphers | join(",")')"
    echo "the listener without a policy: min '${min}', max '${max}', ciphers '${ciphers}'"
    if [ "$(printf '%s' "${params}" | jq -r '.found')" != "true" ]; then
        echo "the listener without a policy is not in the configuration"
        return 1
    fi
    if [ -n "${min}" ] || [ -n "${max}" ] || [ -n "${ciphers}" ]; then
        echo "the listener without a policy carries TLS parameters: ${params}"
        return 1
    fi

    # 2. The listener with a policy that says nothing about TLS: the
    #    range is written into the configuration anyway — TLS 1.2 to
    #    TLS 1.3, the cipher list still Envoy's own. It is the
    #    **policy** that puts the versions there, not the TLS stanza
    #    of the policy.
    params="$(tls_listener_params "${dump}" "tlsnotls")"
    min="$(printf '%s' "${params}" | jq -r '.min // ""')"
    max="$(printf '%s' "${params}" | jq -r '.max // ""')"
    ciphers="$(printf '%s' "${params}" | jq -r '.ciphers | join(",")')"
    echo "the listener with a policy without TLS settings: ${min} .. ${max}, ciphers: '${ciphers}'"
    if [ "${min}" != "TLSv1_2" ] || [ "${max}" != "TLSv1_3" ] || [ -n "${ciphers}" ]; then
        echo "the policy without TLS settings did not put the range in the configuration: ${params}"
        return 1
    fi

    # 3. minVersion: 1.3 — the floor moves up, the ceiling stays.
    params="$(tls_listener_params "${dump}" "tls13")"
    min="$(printf '%s' "${params}" | jq -r '.min // ""')"
    max="$(printf '%s' "${params}" | jq -r '.max // ""')"
    echo "the listener with minVersion 1.3: ${min} .. ${max}"
    if [ "${min}" != "TLSv1_3" ] || [ "${max}" != "TLSv1_3" ]; then
        echo "the minimum version did not move up to 1.3: ${params}"
        return 1
    fi

    # 4. maxVersion: 1.2 — the ceiling moves down, the floor stays.
    params="$(tls_listener_params "${dump}" "tls12only")"
    min="$(printf '%s' "${params}" | jq -r '.min // ""')"
    max="$(printf '%s' "${params}" | jq -r '.max // ""')"
    echo "the listener with maxVersion 1.2: ${min} .. ${max}"
    if [ "${min}" != "TLSv1_2" ] || [ "${max}" != "TLSv1_2" ]; then
        echo "the maximum version did not move down to 1.2: ${params}"
        return 1
    fi

    # 5. The cipher list of the listener that has one.
    params="$(tls_listener_params "${dump}" "tls12")"
    min="$(printf '%s' "${params}" | jq -r '.min // ""')"
    max="$(printf '%s' "${params}" | jq -r '.max // ""')"
    ciphers="$(printf '%s' "${params}" | jq -r '.ciphers | join(",")')"
    echo "the listener with a cipher list: ${min} .. ${max}, ciphers: '${ciphers}'"
    if [ "${min}" != "TLSv1_2" ] || [ "${max}" != "TLSv1_3" ] \
        || [ "${ciphers}" != "${POC_TLS_POLICY_CIPHER}" ]; then
        echo "the cipher list did not reach the listener: ${params}"
        return 1
    fi

    # 6. The handshake: the default listener takes both versions.
    url="$(gateway_service_url_tls_for "${POC_TLS_POLICY_GATEWAY}" "${POC_TLS_POLICY_DEFAULT_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2
    verbose="${TLS_VERBOSE}"
    echo "the default listener with TLS 1.2: ${TLS_CODE} — $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
    if [ "${TLS_CODE}" != "200" ]; then
        echo "the default listener refused TLS 1.2: ${TLS_CODE}"
        return 1
    fi
    if ! grep -q "TLSv1.2" <<<"${verbose}"; then
        echo "the default listener did not negotiate TLS 1.2: $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
        return 1
    fi

    tls_handshake "${url}/tls-policy"
    verbose="${TLS_VERBOSE}"
    echo "the default listener without a version: ${TLS_CODE} — $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.3" <<<"${verbose}"; then
        echo "the default listener did not negotiate TLS 1.3: ${TLS_CODE}"
        return 1
    fi

    # 7. The handshake: the listener with a policy that says nothing
    #    about TLS takes both versions as well — the range in the
    #    configuration is the one that is in force.
    url="$(gateway_service_url_tls_for "${POC_TLS_POLICY_GATEWAY}" "${POC_TLS_POLICY_NOTLS_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2
    verbose="${TLS_VERBOSE}"
    echo "the listener with a policy without TLS settings and a TLS 1.2 client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.2" <<<"${verbose}"; then
        echo "the listener with a policy without TLS settings did not take TLS 1.2: ${TLS_CODE}"
        return 1
    fi

    tls_handshake "${url}/tls-policy"
    verbose="${TLS_VERBOSE}"
    echo "the listener with a policy without TLS settings and a default client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.3" <<<"${verbose}"; then
        echo "the listener with a policy without TLS settings did not take TLS 1.3: ${TLS_CODE}"
        return 1
    fi

    # 8. The handshake: the listener with minVersion 1.3 refuses
    #    TLS 1.2 — the request never reaches the backend, so there is
    #    no answer at all, not an error page.
    url="$(gateway_service_url_tls_for "${POC_TLS_POLICY_GATEWAY}" "${POC_TLS_POLICY_13_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2
    verbose="${TLS_VERBOSE}"
    echo "the listener with minVersion 1.3 and a TLS 1.2 client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "000" ]; then
        echo "the listener with minVersion 1.3 answered ${TLS_CODE} to a TLS 1.2 client"
        return 1
    fi
    if ! grep -qiE "${POC_TLS_HANDSHAKE_ERROR}" <<<"${verbose}"; then
        echo "the handshake failed, but not with a TLS error: ${verbose}"
        return 1
    fi

    tls_handshake "${url}/tls-policy"
    verbose="${TLS_VERBOSE}"
    echo "the listener with minVersion 1.3 and a TLS 1.3 client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.3" <<<"${verbose}"; then
        echo "the listener with minVersion 1.3 did not take TLS 1.3: ${TLS_CODE}"
        return 1
    fi

    # 9. The handshake: the listener with maxVersion 1.2 refuses
    #    TLS 1.3.
    url="$(gateway_service_url_tls_for "${POC_TLS_POLICY_GATEWAY}" "${POC_TLS_POLICY_12ONLY_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    tls_handshake "${url}/tls-policy" --tlsv1.3
    verbose="${TLS_VERBOSE}"
    echo "the listener with maxVersion 1.2 and a TLS 1.3 client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "000" ]; then
        echo "the listener with maxVersion 1.2 answered ${TLS_CODE} to a TLS 1.3 client"
        return 1
    fi
    if ! grep -qiE "${POC_TLS_HANDSHAKE_ERROR}" <<<"${verbose}"; then
        echo "the handshake failed, but not with a TLS error: ${verbose}"
        return 1
    fi

    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2
    verbose="${TLS_VERBOSE}"
    echo "the listener with maxVersion 1.2 and a TLS 1.2 client: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.2" <<<"${verbose}"; then
        echo "the listener with maxVersion 1.2 did not take TLS 1.2: ${TLS_CODE}"
        return 1
    fi

    # 10. The handshake: the cipher list. The client offers only the
    #    cipher the policy allows — and it is the one that is
    #    negotiated.
    url="$(gateway_service_url_tls_for "${POC_TLS_POLICY_GATEWAY}" "${POC_TLS_POLICY_12_PORT}")" || {
        echo "gateway service not found"
        return 1
    }
    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2
    verbose="${TLS_VERBOSE}"
    echo "the listener with a cipher list and a TLS 1.2 client: ${TLS_CODE} — $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
    if [ "${TLS_CODE}" != "200" ]; then
        echo "the listener with a cipher list refused the allowed cipher: ${TLS_CODE}"
        return 1
    fi
    if ! grep -q "${POC_TLS_POLICY_CIPHER}" <<<"${verbose}"; then
        echo "the negotiated cipher is not the one of the policy: $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
        return 1
    fi

    # 11. The same client, but with the cipher that the policy does
    #    **not** allow — and that Envoy's default list does allow.
    #    No cipher in common, so the handshake fails.
    tls_handshake "${url}/tls-policy" --tlsv1.2 --tls-max 1.2 \
        --ciphers "${POC_TLS_POLICY_OTHER_CIPHER}"
    verbose="${TLS_VERBOSE}"
    echo "the listener with a cipher list and a client with another cipher: ${TLS_CODE}"
    if [ "${TLS_CODE}" != "000" ]; then
        echo "the listener with a cipher list answered ${TLS_CODE} to a client with another cipher"
        return 1
    fi
    if ! grep -qiE "${POC_TLS_HANDSHAKE_ERROR}" <<<"${verbose}"; then
        echo "the handshake failed, but not with a TLS error: ${verbose}"
        return 1
    fi

    # 12. The cipher list is about TLS 1.0-1.2 only: a TLS 1.3
    #     client still gets through, with a TLS 1.3 cipher suite.
    tls_handshake "${url}/tls-policy" --tlsv1.3
    verbose="${TLS_VERBOSE}"
    echo "the listener with a cipher list and a TLS 1.3 client: ${TLS_CODE} — $(grep -o "SSL connection using.*" <<<"${verbose}" | head -1)"
    if [ "${TLS_CODE}" != "200" ] || ! grep -q "TLSv1.3" <<<"${verbose}"; then
        echo "the cipher list did not spare the TLS 1.3 client: ${TLS_CODE}"
        return 1
    fi

    # 13. Two combinations the API server refuses: a cipher list with
    #     a minimum of TLS 1.3 (where the list has no effect at all)
    #     and a minimum above the maximum.
    out="$(kubectl apply -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: ClientTrafficPolicy
metadata:
  name: eg-poc-tls-invalid
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: ${POC_TLS_POLICY_GATEWAY}
      sectionName: tls13
  tls:
    minVersion: "1.3"
    ciphers:
      - ${POC_TLS_POLICY_CIPHER}
EOF
)"; rc=$?
    echo "the API server and a cipher list with minVersion 1.3: ${out}"
    if [ "${rc}" -eq 0 ]; then
        echo "the API server accepted a cipher list with minVersion 1.3"
        return 1
    fi
    if ! grep -q "no effect if the minimum possible TLS version is 1.3" <<<"${out}"; then
        echo "the API server refused the policy for another reason: ${out}"
        return 1
    fi

    out="$(kubectl apply -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: ClientTrafficPolicy
metadata:
  name: eg-poc-tls-invalid
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: ${POC_TLS_POLICY_GATEWAY}
      sectionName: tls13
  tls:
    minVersion: "1.3"
    maxVersion: "1.2"
EOF
)"; rc=$?
    echo "the API server and a minimum above the maximum: ${out}"
    if [ "${rc}" -eq 0 ]; then
        echo "the API server accepted a minimum above the maximum"
        return 1
    fi
    if ! grep -q "minVersion must be smaller or equal to maxVersion" <<<"${out}"; then
        echo "the API server refused the policy for another reason: ${out}"
        return 1
    fi

    echo "TLS parameters: the versions and the ciphers of the frontend are the ones the policy asks for, the cipher list does not touch TLS 1.3, and the API server refuses the combinations that cannot mean anything"
}

# ---------------------------------------------------------------------------
# The TLS termination on a TCP listener
# ---------------------------------------------------------------------------

# The gateway with the three TLS listeners, and the port of each of them.
POC_TLS_TERM_GATEWAY="${POC_TLS_TERM_GATEWAY:-eg-poc-tls-term}"
POC_TLS_TERM_TERMINATE_PORT="${POC_TLS_TERM_TERMINATE_PORT:-8450}"
POC_TLS_TERM_SNI_PORT="${POC_TLS_TERM_SNI_PORT:-8451}"
POC_TLS_TERM_PASS_PORT="${POC_TLS_TERM_PASS_PORT:-8452}"

# The routes on those listeners.
POC_TLS_TERM_ROUTE="${POC_TLS_TERM_ROUTE:-eg-poc-tls-term}"
POC_TLS_TERM_SNI_ROUTE_A="${POC_TLS_TERM_SNI_ROUTE_A:-eg-poc-tls-sni-a}"
POC_TLS_TERM_SNI_ROUTE_B="${POC_TLS_TERM_SNI_ROUTE_B:-eg-poc-tls-sni-b}"
POC_TLS_TERM_PASS_ROUTE="${POC_TLS_TERM_PASS_ROUTE:-eg-poc-tls-term-pass}"

# The names the client asks for. They end up in the SNI, and the SNI is
# what a TLS listener routes on — so they are part of the test, not part
# of the address.
POC_TLS_TERM_NAME="${POC_TLS_TERM_NAME:-term.poc.local}"
POC_TLS_TERM_SNI_A="${POC_TLS_TERM_SNI_A:-sni-a.poc.local}"
POC_TLS_TERM_SNI_B="${POC_TLS_TERM_SNI_B:-sni-b.poc.local}"
POC_TLS_TERM_PASS="${POC_TLS_TERM_PASS:-pass.poc.local}"

# The ClusterIP of a Gateway's Service.
#
# The case asks the gateway from inside the cluster, so it connects to
# the ClusterIP and not to the address in the Gateway's status: on k3s
# that address is the node IP behind the ServiceLB.
#
# Usage: gateway_cluster_ip <gateway>
gateway_cluster_ip() {
    local gw="$1" ref ip
    ref="$(envoy_service_ref "$gw")" || return 1
    ip="$(kubectl -n "${ref%%/*}" get svc "${ref#*/}" \
        -o jsonpath='{.spec.clusterIP}' 2>/dev/null)"
    [ -n "${ip}" ] || return 1
    echo "${ip}"
}

# A TLS request to a Gateway listener, with the SNI pinned.
#
# The name in the URL is the name in the SNI, and --resolve points that
# name at the ClusterIP of the gateway's Service: a listener that routes
# by SNI needs the name, and the name has to survive the address.
#
# Usage: tls_sni_request <gateway> <port> <name> <path> [curl args...]
tls_sni_request() {
    local gw="$1" port="$2" name="$3" path="$4"; shift 4
    local ip
    ip="$(gateway_cluster_ip "${gw}")" || {
        echo "the service of the gateway ${gw} has no ClusterIP"
        REQ_CODE="000"; REQ_BODY=""; REQ_ERROR="no ClusterIP"
        return 1
    }
    gw_request "https://${name}:${port}${path}" -k \
        --resolve "${name}:${port}:${ip}" "$@"
}

# The TLS certificate of a listener, as Envoy has it: the Secret the
# certificate comes from.
#
# A listener that terminates TLS has one; a passthrough listener has
# none — the gateway has nothing to offer the client, the backend
# terminates the TLS itself.
#
# Usage: tls_listener_cert <config-dump> <listener name>
tls_listener_cert() {
    printf '%s' "$1" | jq -r --arg l "$2" '
        [ .configs[]?
          | select(.["@type"]? | test("ListenersConfigDump"))
          | .dynamic_listeners[]?
          | select(.name? | endswith("/" + $l))
          | .active_state.listener.filter_chains[]?
          | .transport_socket.typed_config.common_tls_context
          | select(. != null)
          | (.tls_certificate_sds_secret_configs // [])
          | map(.name) | join(",") ]
        | .[0] // ""' 2>/dev/null || echo ""
}

# The name of the Envoy cluster of a route.
#
# Envoy Gateway names the cluster after the route it belongs to
# ("<kind>/<namespace>/<route>/rule/<index>"), but the index is not
# something the test should depend on — the cluster is found by the name
# of the route.
#
# The index is not always a number: an HTTPRoute has rules and gets
# their number ("rule/0"), while a TCPRoute or a TLSRoute has none and
# gets "rule/-1".
#
# Usage: route_cluster_name <clusters-output> <route-name>
route_cluster_name() {
    printf '%s\n' "$1" |
        grep -oE "^[a-z]+/[a-z0-9./-]*/${2}/rule/-?[0-9]+" | head -1
}

# The value of a counter of one cluster.
#
# Usage: cluster_stat <stats-output> <cluster> <counter>
cluster_stat() {
    local stats="$1" cluster="$2" name="$3" value
    value="$(printf '%s\n' "${stats}" |
        grep -F "cluster.${cluster}.${name}:" | head -1 |
        awk -F': ' '{print $NF}')"
    printf '%s' "${value:-0}"
}

# TLS termination on a TCP listener.
#
# Two ways to terminate TLS on a TCP listener, and the difference
# between them is what the backend receives:
#
#   Terminate    Envoy does the handshake, the backend gets plain bytes
#   Passthrough  the ciphertext goes through untouched, the backend has
#                to terminate TLS itself
#
# And two ways to pick the backend:
#
#   TCPRoute  one backend per listener — the route does not look at
#             the SNI, so every connection goes to the same backend
#   TLSRoute  one listener, many backends — the SNI of the client
#             decides
#
# The case reads the backend's own log for the passthrough part: that
# backend is a raw TCP echo (socat -v), so its log holds the bytes it
# received.
case_tcp_tls_termination() {
    local body path proto host pod pod_a pod_b
    local dump cert clusters cluster stats before after log

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_TLS_TERM_GATEWAY}" 300 || return 1
    wait_for_tcproute_accepted "${POC_NAMESPACE}" "${POC_TLS_TERM_ROUTE}" 180 || return 1
    wait_for_xroute_accepted tlsroute "${POC_NAMESPACE}" "${POC_TLS_TERM_SNI_ROUTE_A}" 180 || return 1
    wait_for_xroute_accepted tlsroute "${POC_NAMESPACE}" "${POC_TLS_TERM_SNI_ROUTE_B}" 180 || return 1
    wait_for_xroute_accepted tlsroute "${POC_NAMESPACE}" "${POC_TLS_TERM_PASS_ROUTE}" 180 || return 1

    # 1. The configuration: the terminating listener holds the
    #    certificate, the passthrough one has none.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_TLS_TERM_GATEWAY}")" || {
        echo "no config dump for ${POC_TLS_TERM_GATEWAY}"
        return 1
    }
    cert="$(tls_listener_cert "${dump}" "tls-terminate")"
    echo "the certificate of the Terminate listener: '${cert}'"
    if [ -z "${cert}" ]; then
        echo "the Terminate listener has no certificate"
        return 1
    fi
    cert="$(tls_listener_cert "${dump}" "tls-passthrough")"
    echo "the certificate of the Passthrough listener: '${cert}'"
    if [ -n "${cert}" ]; then
        echo "the Passthrough listener has a certificate — it would terminate the TLS itself"
        return 1
    fi

    # 2. The Terminate listener: the client speaks TLS, the backend
    #    answers in plain HTTP. It can only do that if it received a
    #    plain HTTP request — the gateway decrypted the client's TLS.
    tls_sni_request "${POC_TLS_TERM_GATEWAY}" "${POC_TLS_TERM_TERMINATE_PORT}" \
        "${POC_TLS_TERM_NAME}" "/tls-term"
    body="${REQ_BODY}"
    echo "the Terminate listener: ${REQ_CODE} — $(printf '%s' "${body}" | head -c 200)"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the Terminate listener did not answer: ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    path="$(printf '%s' "${body}" | jq -r '.path // ""' 2>/dev/null)"
    proto="$(printf '%s' "${body}" | jq -r '.proto // ""' 2>/dev/null)"
    host="$(printf '%s' "${body}" | jq -r '.host // ""' 2>/dev/null)"
    pod="$(printf '%s' "${body}" | jq -r '.pod // ""' 2>/dev/null)"
    echo "the backend got path=${path} proto=${proto} host=${host} pod=${pod}"
    if [ "${path}" != "/tls-term" ] || [ "${proto}" != "HTTP/1.1" ]; then
        echo "the backend did not get a plain HTTP request: ${body}"
        return 1
    fi
    if [[ "${pod}" != echo-tls-term-* ]]; then
        echo "the answer came from another backend: ${pod}"
        return 1
    fi

    # 3. The SNI listener: one listener, two backends, the name the
    #    client asks for decides.
    tls_sni_request "${POC_TLS_TERM_GATEWAY}" "${POC_TLS_TERM_SNI_PORT}" \
        "${POC_TLS_TERM_SNI_A}" "/sni-a"
    body="${REQ_BODY}"
    pod_a="$(printf '%s' "${body}" | jq -r '.pod // ""' 2>/dev/null)"
    echo "the SNI ${POC_TLS_TERM_SNI_A}: ${REQ_CODE} — pod=${pod_a}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the SNI ${POC_TLS_TERM_SNI_A} did not answer: ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if [[ "${pod_a}" != echo-sni-a-* ]]; then
        echo "the SNI ${POC_TLS_TERM_SNI_A} did not reach its backend: ${pod_a}"
        return 1
    fi

    tls_sni_request "${POC_TLS_TERM_GATEWAY}" "${POC_TLS_TERM_SNI_PORT}" \
        "${POC_TLS_TERM_SNI_B}" "/sni-b"
    body="${REQ_BODY}"
    pod_b="$(printf '%s' "${body}" | jq -r '.pod // ""' 2>/dev/null)"
    echo "the SNI ${POC_TLS_TERM_SNI_B}: ${REQ_CODE} — pod=${pod_b}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the SNI ${POC_TLS_TERM_SNI_B} did not answer: ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if [[ "${pod_b}" != echo-sni-b-* ]]; then
        echo "the SNI ${POC_TLS_TERM_SNI_B} did not reach its backend: ${pod_b}"
        return 1
    fi
    if [ "${pod_a}" = "${pod_b}" ]; then
        echo "both SNIs reached the same backend: ${pod_a}"
        return 1
    fi

    # 4. The Passthrough listener: the backend gets the ciphertext, so
    #    it cannot answer the client — and the client cannot read what
    #    comes back either.
    clusters="$(envoy_admin_all_pods "/clusters" \
        "tlsroute/.*${POC_TLS_TERM_PASS_ROUTE}" "${POC_TLS_TERM_GATEWAY}")"
    cluster="$(route_cluster_name "${clusters}" "${POC_TLS_TERM_PASS_ROUTE}")"
    if [ -z "${cluster}" ]; then
        echo "no cluster for the route ${POC_TLS_TERM_PASS_ROUTE}"
        return 1
    fi
    echo "the cluster of the passthrough route: ${cluster}"

    stats="$(envoy_admin_all_pods "/stats?filter=upstream_cx_total" \
        "cluster\..*upstream_cx_total" "${POC_TLS_TERM_GATEWAY}")"
    before="$(cluster_stat "${stats}" "${cluster}" "upstream_cx_total")"

    tls_sni_request "${POC_TLS_TERM_GATEWAY}" "${POC_TLS_TERM_PASS_PORT}" \
        "${POC_TLS_TERM_PASS}" "/tls-pass"
    echo "the Passthrough listener: ${REQ_CODE} — ${REQ_ERROR}"

    stats="$(envoy_admin_all_pods "/stats?filter=upstream_cx_total" \
        "cluster\..*upstream_cx_total" "${POC_TLS_TERM_GATEWAY}")"
    after="$(cluster_stat "${stats}" "${cluster}" "upstream_cx_total")"
    echo "the connections to the backend: ${before} -> ${after}"
    if [ "${after}" -le "${before}" ]; then
        echo "the connection never reached the backend — the request did not go through at all"
        return 1
    fi
    if [ "${REQ_CODE}" != "000" ]; then
        echo "the backend answered the client with ${REQ_CODE} — it should not understand the ciphertext"
        return 1
    fi

    # 5. What the backend really got. The backend is a raw TCP echo
    #    started with socat -v, so its log holds a dump of the bytes it
    #    received: the client's TLS records (the SNI is in the clear
    #    inside them) and no request at all.
    log="$(kubectl -n "${POC_NAMESPACE}" logs "deployment/echo-tls-pass" 2>&1 |
        tr -d '\n')"
    echo "the log of the passthrough backend: $(printf '%s' "${log}" | head -c 300)"
    if ! grep -q "${POC_TLS_TERM_PASS}" <<<"${log}"; then
        echo "the backend did not get the client's TLS bytes"
        return 1
    fi
    if grep -q "GET /" <<<"${log}"; then
        echo "the backend got a plain request — the gateway decrypted after all"
        return 1
    fi

    echo "TLS termination: the Terminate listener hands the backend plain bytes, the Passthrough listener hands it the ciphertext, and the SNI of the client picks the backend"
}

# ---------------------------------------------------------------------------
# The HTTP CONNECT tunnel
# ---------------------------------------------------------------------------

# The gateway with the three HTTP listeners, and the port of each of them.
POC_CONNECT_GATEWAY="${POC_CONNECT_GATEWAY:-eg-poc-connect}"
POC_CONNECT_PROXY_PORT="${POC_CONNECT_PROXY_PORT:-8460}"
POC_CONNECT_TERM_PORT="${POC_CONNECT_TERM_PORT:-8461}"
POC_CONNECT_PLAIN_PORT="${POC_CONNECT_PLAIN_PORT:-8462}"

# The routes on those listeners.
POC_CONNECT_PROXY_ROUTE="${POC_CONNECT_PROXY_ROUTE:-eg-poc-conn-proxy}"
POC_CONNECT_TERM_ROUTE="${POC_CONNECT_TERM_ROUTE:-eg-poc-conn-term}"
POC_CONNECT_PLAIN_ROUTE="${POC_CONNECT_PLAIN_ROUTE:-eg-poc-conn-plain}"

# The backends behind them. They are raw TCP services, so their log
# holds the bytes they received.
POC_CONNECT_PROXY_BACKEND="${POC_CONNECT_PROXY_BACKEND:-echo-connect-proxy}"
POC_CONNECT_TERM_BACKEND="${POC_CONNECT_TERM_BACKEND:-echo-connect-term}"
POC_CONNECT_PLAIN_BACKEND="${POC_CONNECT_PLAIN_BACKEND:-echo-connect-plain}"

# The target of the CONNECT request. Nobody resolves it — the gateway
# hands the tunnel to the backend, not to the target — so the name is
# only there to have something to ask for.
POC_CONNECT_TARGET="${POC_CONNECT_TARGET:-target.poc.local:8080}"

# The bytes the client sends through the tunnel. They come back
# unchanged when the tunnel is up.
POC_CONNECT_PAYLOAD="${POC_CONNECT_PAYLOAD:-PING-POC}"

# The client of this case: a Pod of its own.
#
# The shared client Pod sleeps for an hour and then exits, and a Pod
# that has exited cannot be exec'd into any more — so the case starts
# its own client instead of borrowing that one.
POC_CONNECT_CLIENT="${POC_CONNECT_CLIENT:-poc-connect-client}"

# The upgrade configuration of a route, as Envoy has it.
#
# A route with a CONNECT tunnel carries an upgrade config of the type
# CONNECT. The route that makes the gateway terminate the CONNECT has
# the connect_config next to it — that is what tells the two apart. A
# route without the policy keeps the default (websocket).
#
# The result is one word per upgrade config: "CONNECT",
# "CONNECT:terminate" or "websocket".
#
# Usage: route_upgrade_configs <config-dump> <route name>
route_upgrade_configs() {
    printf '%s' "$1" | jq -r --arg n "$2" '
        [ .. | objects
          | select(.name? | type == "string" and contains($n))
          | select(.route? != null)
          | .route.upgrade_configs // [] ]
        | .[0] // []
        | map(.upgrade_type + (if .connect_config? != null then ":terminate" else "" end))
        | join(",")' 2>/dev/null || echo ""
}

# The kind of match of a route: "connect" for a route that takes CONNECT
# requests, "path" for an ordinary route.
#
# Usage: route_match_kind <config-dump> <route name>
route_match_kind() {
    printf '%s' "$1" | jq -r --arg n "$2" '
        [ .. | objects
          | select(.name? | type == "string" and contains($n))
          | select(.match? != null)
          | if .match.connect_matcher? != null then "connect" else "path" end ]
        | .[0] // ""' 2>/dev/null || echo ""
}

# The status code of a raw HTTP answer.
#
# The answer to a CONNECT is not an ordinary answer: the payload of the
# tunnel follows the headers right away, so the code is read from the
# first line and nothing else is looked at.
#
# Usage: http_status_code <raw answer>
http_status_code() {
    printf '%s' "$1" | head -1 | awk '{print $2}'
}

# A CONNECT request to the gateway, and what comes back.
#
# curl is not used here: it sends a CONNECT only for https:// URLs, and
# the tunnel has to carry bytes that are not HTTP at all. The request
# is written by hand instead — the CONNECT first, then the payload,
# with a pause in between so that the tunnel is up before the payload
# is sent.
#
# The answer is raw: the headers of the CONNECT answer and the payload
# of the tunnel are mixed together in it.
#
# Usage: connect_request <host> <port> <authority> [payload] [wait-seconds]
connect_request() {
    local host="$1" port="$2" authority="$3" payload="${4:-PING-POC}" wait="${5:-3}"
    kubectl -n "${POC_NAMESPACE}" exec "${POC_CONNECT_CLIENT}" -- \
        sh -c "{ printf 'CONNECT ${authority} HTTP/1.1\r\nHost: ${authority}\r\n\r\n'; sleep 2; printf '${payload}\n'; sleep ${wait}; } | socat -T15 - TCP:${host}:${port}" 2>&1
}

# Start the client Pod of the CONNECT case and wait until it runs.
#
# The image is the socat one, with the entrypoint overridden: the pod
# has to stay alive while the case talks to the gateway through it.
start_connect_client() {
    kubectl -n "${POC_NAMESPACE}" delete pod "${POC_CONNECT_CLIENT}" \
        --ignore-not-found >/dev/null 2>&1
    kubectl -n "${POC_NAMESPACE}" run "${POC_CONNECT_CLIENT}" --restart=Never \
        --image=alpine/socat:1.7.4.3-r0 --command -- sleep 600 >/dev/null 2>&1 || {
        echo "could not start the client pod ${POC_CONNECT_CLIENT}"
        return 1
    }
    local i phase
    for i in $(seq 1 30); do
        phase="$(kubectl -n "${POC_NAMESPACE}" get pod "${POC_CONNECT_CLIENT}" \
            -o jsonpath='{.status.phase}' 2>/dev/null)"
        if [ "${phase}" = "Running" ]; then
            return 0
        fi
        case "${phase}" in
            Failed|Succeeded) break ;;
        esac
        sleep 2
    done
    echo "the client pod ${POC_CONNECT_CLIENT} is ${phase:-missing}"
    return 1
}

# The client Pod of the CONNECT case has done its job.
stop_connect_client() {
    kubectl -n "${POC_NAMESPACE}" delete pod "${POC_CONNECT_CLIENT}" \
        --ignore-not-found >/dev/null 2>&1
}

# Wait until the CONNECT upgrade of a route is in the configuration.
#
# A policy can be Accepted before the proxy has it: the case waits for
# the configuration, not only for the status.
#
# Usage: wait_for_connect_upgrade <gateway> <route> <upgrade> [timeout]
wait_for_connect_upgrade() {
    local gw="$1" route="$2" want="$3" timeout="${4:-120}"
    wait_until "${timeout}" "the upgrade config of the route ${route}" \
        _connect_upgrade_is "${gw}" "${route}" "${want}"
}

# The route has the wanted upgrade config in the configuration.
#
# Usage: _connect_upgrade_is <gateway> <route> <upgrade>
_connect_upgrade_is() {
    local dump upgrades
    dump="$(envoy_admin_fetch "/config_dump" "$1")" || return 1
    upgrades="$(route_upgrade_configs "${dump}" "$2")"
    [ "${upgrades}" = "$3" ]
}

# The log of a backend, with the line breaks gone.
#
# The backends of this case are raw TCP services started with socat -v:
# their log holds a dump of every byte they received.
#
# Usage: connect_backend_log <backend>
connect_backend_log() {
    kubectl -n "${POC_NAMESPACE}" logs "deployment/$1" 2>&1 | tr -d '\r'
}

# HTTP CONNECT tunnels: the gateway as a proxy.
#
# The client sends "CONNECT host:port" to the gateway and the gateway
# hands the tunnel over to a backend. Envoy has two ways to do that:
#
#   proxy the CONNECT     the CONNECT request — headers and all — goes
#                         upstream and the backend terminates it: the
#                         backend answers 200 and the tunnel is up
#   terminate the CONNECT  the gateway answers the client itself (200)
#                         and forwards the payload as raw TCP
#
# The case reads the backends' logs: they are raw TCP services, so
# their log holds the bytes they received. The backend of the first
# listener sees the CONNECT request, the backend of the second one sees
# only the payload — that is what tells the two modes apart.
case_http_connect_tunnel() {
    local ip dump upgrades match out code
    local proxy_log term_log plain_log

    # The client of this case is a Pod of its own.
    start_connect_client || return 1

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_CONNECT_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_CONNECT_PROXY_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_CONNECT_TERM_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_CONNECT_PLAIN_ROUTE}" 180 || return 1
    wait_for_connect_upgrade "${POC_CONNECT_GATEWAY}" "${POC_CONNECT_PROXY_ROUTE}" \
        "CONNECT" 180 || return 1
    wait_for_connect_upgrade "${POC_CONNECT_GATEWAY}" "${POC_CONNECT_TERM_ROUTE}" \
        "CONNECT:terminate" 180 || return 1
    wait_for_connect_upgrade "${POC_CONNECT_GATEWAY}" "${POC_CONNECT_PLAIN_ROUTE}" \
        "websocket" 180 || return 1

    ip="$(gateway_cluster_ip "${POC_CONNECT_GATEWAY}")" || {
        echo "the service of the gateway ${POC_CONNECT_GATEWAY} has no ClusterIP"
        return 1
    }

    dump="$(envoy_admin_fetch "/config_dump" "${POC_CONNECT_GATEWAY}")" || {
        echo "no config dump for ${POC_CONNECT_GATEWAY}"
        return 1
    }

    # 1. The configuration: the two routes that have a CONNECT tunnel
    #    match CONNECT requests, the control does not. The route that
    #    terminates the CONNECT has the connect_config next to the
    #    upgrade, the one that proxies it does not.
    upgrades="$(route_upgrade_configs "${dump}" "${POC_CONNECT_PROXY_ROUTE}")"
    echo "the upgrade config of the route ${POC_CONNECT_PROXY_ROUTE}: ${upgrades}"
    if [ "${upgrades}" != "CONNECT" ]; then
        echo "the route ${POC_CONNECT_PROXY_ROUTE} has no CONNECT upgrade"
        return 1
    fi
    match="$(route_match_kind "${dump}" "${POC_CONNECT_PROXY_ROUTE}")"
    echo "the match of the route ${POC_CONNECT_PROXY_ROUTE}: ${match}"
    if [ "${match}" != "connect" ]; then
        echo "the route ${POC_CONNECT_PROXY_ROUTE} does not match CONNECT requests"
        return 1
    fi

    upgrades="$(route_upgrade_configs "${dump}" "${POC_CONNECT_TERM_ROUTE}")"
    echo "the upgrade config of the route ${POC_CONNECT_TERM_ROUTE}: ${upgrades}"
    if [ "${upgrades}" != "CONNECT:terminate" ]; then
        echo "the route ${POC_CONNECT_TERM_ROUTE} does not terminate the CONNECT"
        return 1
    fi
    match="$(route_match_kind "${dump}" "${POC_CONNECT_TERM_ROUTE}")"
    echo "the match of the route ${POC_CONNECT_TERM_ROUTE}: ${match}"
    if [ "${match}" != "connect" ]; then
        echo "the route ${POC_CONNECT_TERM_ROUTE} does not match CONNECT requests"
        return 1
    fi

    upgrades="$(route_upgrade_configs "${dump}" "${POC_CONNECT_PLAIN_ROUTE}")"
    echo "the upgrade config of the route ${POC_CONNECT_PLAIN_ROUTE}: ${upgrades}"
    if [ "${upgrades}" != "websocket" ]; then
        echo "the route ${POC_CONNECT_PLAIN_ROUTE} has an upgrade config it should not have: ${upgrades}"
        return 1
    fi
    match="$(route_match_kind "${dump}" "${POC_CONNECT_PLAIN_ROUTE}")"
    echo "the match of the route ${POC_CONNECT_PLAIN_ROUTE}: ${match}"
    if [ "${match}" != "path" ]; then
        echo "the route ${POC_CONNECT_PLAIN_ROUTE} matches CONNECT requests"
        return 1
    fi

    # 2. The listener that proxies the CONNECT: the CONNECT request goes
    #    upstream — the backend sees it — and the backend terminates it,
    #    so the client gets the 200 of the backend and the payload of
    #    the tunnel comes back unchanged.
    out="$(connect_request "${ip}" "${POC_CONNECT_PROXY_PORT}" "${POC_CONNECT_TARGET}")"
    code="$(http_status_code "${out}")"
    echo "the answer of the proxy listener: ${code} — $(printf '%s' "${out}" | head -c 160 | tr '\r\n' '  ')"

    # The log of the backend comes first: it says what the backend
    # really got, and that is what tells "the tunnel never came up" from
    # "the tunnel is up but the payload did not come back".
    proxy_log="$(connect_backend_log "${POC_CONNECT_PROXY_BACKEND}")"
    echo "the log of the backend: $(printf '%s' "${proxy_log}" | head -c 300 | tr '\r\n' '  ')"

    if [ "${code}" != "200" ]; then
        echo "the backend did not answer the CONNECT: ${code}"
        return 1
    fi
    if ! grep -q "${POC_CONNECT_PAYLOAD}" <<<"${out}"; then
        echo "the payload did not come back through the tunnel"
        return 1
    fi
    # The log of socat holds a dump of every byte it received, one
    # entry per direction: the CONNECT request is in the entry that
    # goes from the socket to the backend (">").
    if ! grep -q "CONNECT ${POC_CONNECT_TARGET}" <<<"${proxy_log}"; then
        echo "the backend did not get the CONNECT request — the gateway did not proxy it"
        return 1
    fi

    # 3. The listener that terminates the CONNECT: the gateway answers
    #    the client itself — 200, not 101 — and hands the payload over
    #    as raw TCP. The backend never sees the CONNECT request.
    out="$(connect_request "${ip}" "${POC_CONNECT_TERM_PORT}" "${POC_CONNECT_TARGET}")"
    code="$(http_status_code "${out}")"
    echo "the answer of the terminate listener: ${code} — $(printf '%s' "${out}" | head -c 160 | tr '\r\n' '  ')"

    term_log="$(connect_backend_log "${POC_CONNECT_TERM_BACKEND}")"
    echo "the log of the backend: $(printf '%s' "${term_log}" | head -c 300 | tr '\r\n' '  ')"

    if [ "${code}" != "200" ]; then
        echo "the gateway did not answer the CONNECT request itself: ${code}"
        return 1
    fi
    if ! grep -q "${POC_CONNECT_PAYLOAD}" <<<"${out}"; then
        echo "the payload did not come back through the tunnel"
        return 1
    fi
    if grep -q "CONNECT ${POC_CONNECT_TARGET}" <<<"${term_log}"; then
        echo "the backend got the CONNECT request — the gateway did not terminate it"
        return 1
    fi
    if ! grep -q "${POC_CONNECT_PAYLOAD}" <<<"${term_log}"; then
        echo "the backend did not get the payload of the tunnel"
        return 1
    fi

    # 4. The control: the same CONNECT request on a listener without a
    #    CONNECT upgrade. Its route is still a path match, and an
    #    HTTP/1.1 CONNECT request has no path — so the route does not
    #    match at all and the answer is 404, not the 403 of the
    #    "the upgrade is not allowed" case.
    out="$(connect_request "${ip}" "${POC_CONNECT_PLAIN_PORT}" "${POC_CONNECT_TARGET}")"
    code="$(http_status_code "${out}")"
    echo "the answer of the control listener: ${code} — $(printf '%s' "${out}" | head -c 160 | tr '\r\n' '  ')"
    if [ "${code}" != "404" ]; then
        echo "the control listener did not refuse the CONNECT request: ${code}"
        return 1
    fi
    if grep -q "${POC_CONNECT_PAYLOAD}" <<<"${out}"; then
        echo "the control listener opened a tunnel — it should not have"
        return 1
    fi

    plain_log="$(connect_backend_log "${POC_CONNECT_PLAIN_BACKEND}")"
    echo "the log of the backend: $(printf '%s' "${plain_log}" | head -c 300 | tr '\r\n' '  ')"
    if grep -q "${POC_CONNECT_PAYLOAD}" <<<"${plain_log}"; then
        echo "the request reached the backend of the control listener"
        return 1
    fi

    echo "HTTP CONNECT: the CONNECT request is proxied upstream or terminated by the gateway, and without the upgrade it is refused"

    stop_connect_client
}

# ---------------------------------------------------------------------------
# The timeouts of a gRPC call
# ---------------------------------------------------------------------------

# The gateway with the four HTTP listeners, and the port of each of them.
POC_GRPC_TIMEOUT_GATEWAY="${POC_GRPC_TIMEOUT_GATEWAY:-eg-poc-grpc-timeout}"
POC_GRPC_TIMEOUT_CONTROL_PORT="${POC_GRPC_TIMEOUT_CONTROL_PORT:-8470}"
POC_GRPC_TIMEOUT_REQUEST_PORT="${POC_GRPC_TIMEOUT_REQUEST_PORT:-8471}"
POC_GRPC_TIMEOUT_STREAM_PORT="${POC_GRPC_TIMEOUT_STREAM_PORT:-8472}"
POC_GRPC_TIMEOUT_IDLE_PORT="${POC_GRPC_TIMEOUT_IDLE_PORT:-8473}"

# The routes on those listeners.
POC_GRPC_TIMEOUT_CONTROL_ROUTE="${POC_GRPC_TIMEOUT_CONTROL_ROUTE:-eg-poc-grpc-timeout-control}"
POC_GRPC_TIMEOUT_REQUEST_ROUTE="${POC_GRPC_TIMEOUT_REQUEST_ROUTE:-eg-poc-grpc-timeout-request}"
POC_GRPC_TIMEOUT_STREAM_ROUTE="${POC_GRPC_TIMEOUT_STREAM_ROUTE:-eg-poc-grpc-timeout-stream}"
POC_GRPC_TIMEOUT_IDLE_ROUTE="${POC_GRPC_TIMEOUT_IDLE_ROUTE:-eg-poc-grpc-timeout-idle}"

# The policies on the three routes that have one. A GRPCRoute can have
# at most one BackendTrafficPolicy, so the policy of a route cannot
# hang on the Gateway instead.
POC_GRPC_TIMEOUT_REQUEST_POLICY="${POC_GRPC_TIMEOUT_REQUEST_POLICY:-eg-poc-grpc-timeout-request}"
POC_GRPC_TIMEOUT_STREAM_POLICY="${POC_GRPC_TIMEOUT_STREAM_POLICY:-eg-poc-grpc-timeout-stream}"
POC_GRPC_TIMEOUT_IDLE_POLICY="${POC_GRPC_TIMEOUT_IDLE_POLICY:-eg-poc-grpc-timeout-idle}"

# The backend they all point at: the program of the repository that
# takes its time.
POC_GRPC_TIMEOUT_BACKEND="${POC_GRPC_TIMEOUT_BACKEND:-echo-grpc-slow}"

# The image of that program. The CI builds it and imports it into the
# containerd of k3s — the image is not in any registry.
POC_GRPC_TIMEOUT_IMAGE="${POC_GRPC_TIMEOUT_IMAGE:-poc-grpc-timeout:local}"

# The client of this case: a Pod of its own, one call at a time.
#
# The shared client Pod sleeps for an hour and then exits, and a Pod
# that has exited cannot be exec'd into any more — so the case starts
# its own client instead of borrowing that one. The calls of this case
# take half a minute each, so the client is not kept either.
POC_GRPC_TIMEOUT_CLIENT="${POC_GRPC_TIMEOUT_CLIENT:-poc-grpc-timeout-client}"

# The timeouts of a route, as Envoy has them.
#
# The route of a policy carries the timeouts in its action: the
# request timeout in "timeout", the maximum duration of a stream in
# "max_stream_duration" and the idle timeout in "idle_timeout". A route
# without a policy carries none of them — the defaults of Envoy (a
# request timeout of 15 seconds) apply then.
#
# The route is found by its name or by the name of its cluster — the
# two carry the name of the route ("grpcroute/<namespace>/<route>"),
# and the cluster is there whatever the route is called.
#
# The result is the fields that are there, comma separated:
# "timeout=0s,max_stream_duration=5s,idle_timeout=2s".
#
# Usage: route_timeouts <config-dump> <route name>
route_timeouts() {
    printf '%s' "$1" | jq -r --arg n "$2" '
        [ .. | objects
          | select(.match? != null and .route? != null)
          | select((.name? | type == "string" and contains($n))
                   or (.route.cluster? | type == "string" and contains($n))) ]
        | .[0].route // {}
        | [ (if .timeout? then "timeout=" + .timeout else empty end),
            (if .max_stream_duration?.max_stream_duration?
             then "max_stream_duration=" + .max_stream_duration.max_stream_duration
             else empty end),
            (if .idle_timeout? then "idle_timeout=" + .idle_timeout else empty end) ]
        | join(",")' 2>/dev/null || echo ""
}

# Whether a route has one of the timeout fields.
#
# The fields of a route are a comma separated list, so a field is
# looked up as a whole: "timeout=0s" is *not* in a list that holds
# "idle_timeout=0s" — the first one is a substring of the second one.
#
# Usage: route_has_timeout <timeouts> <field>
route_has_timeout() {
    case ",${1}," in
        *",${2},"*) return 0 ;;
        *) return 1 ;;
    esac
}

# Wait until a policy of this case is accepted.
#
# A policy can be Accepted before the proxy has it, so the case waits
# for the configuration too (wait_for_route_timeout).
#
# Usage: wait_for_backend_policy_accepted <policy> [timeout]
wait_for_backend_policy_accepted() {
    local name="$1" timeout="${2:-120}"
    wait_until "${timeout}" "the policy ${name} is accepted" \
        _backend_policy_is_accepted "${name}"
}

# The policy is accepted.
#
# Usage: _backend_policy_is_accepted <policy>
_backend_policy_is_accepted() {
    [ "$(backend_traffic_policy_accepted "$1")" = "True" ]
}

# Wait until a timeout is in the configuration of a route.
#
# Usage: wait_for_route_timeout <gateway> <route> <timeout-field> [timeout]
wait_for_route_timeout() {
    local gw="$1" route="$2" want="$3" timeout="${4:-120}"
    wait_until "${timeout}" "the timeouts of the route ${route}" \
        _route_timeout_is "${gw}" "${route}" "${want}"
}

# The route carries the wanted timeout.
#
# Usage: _route_timeout_is <gateway> <route> <timeout-field>
_route_timeout_is() {
    local dump timeouts
    dump="$(envoy_admin_fetch "/config_dump" "$1")" || return 1
    timeouts="$(route_timeouts "${dump}" "$2")"
    route_has_timeout "${timeouts}" "$3"
}

# A field of the report of the gRPC client.
#
# The report is one line:
#
#   RESULT frames=0 elapsed=15.01 grpc_status=14 http_status=200 error=...
#
# The error is the last field and may hold spaces, so it is taken as
# the rest of the line.
#
# Usage: grpc_result_field <report line> <field>
grpc_result_field() {
    local report="$1" field="$2"
    if [ "${field}" = "error" ]; then
        printf '%s' "${report}" | sed -n 's/^.* error=//p'
        return
    fi
    printf '%s' "${report}" | tr ' ' '\n' | sed -n "s/^${field}=//p" | head -1
}

# Whether a duration is between two values (in seconds).
#
# The boundaries are inside: a duration of exactly the lower bound is
# in the range, and so is one of exactly the upper bound.
#
# Usage: duration_in_range <value> <min> <max>
duration_in_range() {
    awk -v value="$1" -v low="$2" -v high="$3" \
        'BEGIN { exit !(value >= low && value <= high) }'
}

# A gRPC call through the gateway, and the report of the client.
#
# The client is a Pod of its own: the calls of this case take half a
# minute, and the shared client Pod cannot be exec'd into any more
# once it has exited.
#
# Usage: grpc_timeout_call <host> <port> <path> [timeout]
grpc_timeout_call() {
    local host="$1" port="$2" path="$3" timeout="${4:-120}"
    local i phase out
    kubectl -n "${POC_NAMESPACE}" delete pod "${POC_GRPC_TIMEOUT_CLIENT}" \
        --ignore-not-found >/dev/null 2>&1
    kubectl -n "${POC_NAMESPACE}" run "${POC_GRPC_TIMEOUT_CLIENT}" --restart=Never \
        --image="${POC_GRPC_TIMEOUT_IMAGE}" -- \
        client "${host}:${port}" "${path}" >/dev/null 2>&1 || {
        echo "could not start the client pod ${POC_GRPC_TIMEOUT_CLIENT}"
        return 1
    }
    for i in $(seq 1 $((timeout / 2))); do
        phase="$(kubectl -n "${POC_NAMESPACE}" get pod "${POC_GRPC_TIMEOUT_CLIENT}" \
            -o jsonpath='{.status.phase}' 2>/dev/null)"
        case "${phase}" in
            Succeeded|Failed) break ;;
        esac
        sleep 2
    done
    out="$(kubectl -n "${POC_NAMESPACE}" logs "${POC_GRPC_TIMEOUT_CLIENT}" 2>&1)"
    kubectl -n "${POC_NAMESPACE}" delete pod "${POC_GRPC_TIMEOUT_CLIENT}" \
        --ignore-not-found >/dev/null 2>&1
    printf '%s\n' "${out}"
}

# The timeouts of a gRPC call.
#
# Envoy's default request timeout is 15 seconds, and it covers the
# whole upstream response: a streaming RPC that runs longer is cut in
# the middle. The BackendTrafficPolicy has three timeouts for that,
# and the case measures each of them:
#
#   requestTimeout      the whole response (the default is 15s)
#   maxStreamDuration   the whole stream (the streaming calls only)
#   streamIdleTimeout   the silence between two events of the stream
#
# The backend takes its time, and the client reports what came back:
# how many frames, how long the call took, the status of the call and
# the HTTP status.
case_grpc_timeouts() {
    local ref host dump out report frames elapsed grpc_status http_status failure
    local timeouts policy

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_GRPC_TIMEOUT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_GRPC_TIMEOUT_GATEWAY}" 300 || return 1
    wait_for_xroute_accepted grpcroute "${POC_NAMESPACE}" \
        "${POC_GRPC_TIMEOUT_CONTROL_ROUTE}" 180 || return 1
    wait_for_xroute_accepted grpcroute "${POC_NAMESPACE}" \
        "${POC_GRPC_TIMEOUT_REQUEST_ROUTE}" 180 || return 1
    wait_for_xroute_accepted grpcroute "${POC_NAMESPACE}" \
        "${POC_GRPC_TIMEOUT_STREAM_ROUTE}" 180 || return 1
    wait_for_xroute_accepted grpcroute "${POC_NAMESPACE}" \
        "${POC_GRPC_TIMEOUT_IDLE_ROUTE}" 180 || return 1

    # A policy that was not accepted never reaches the data plane, and
    # the case would then compare two routes that behave the same for
    # a reason that has nothing to do with the setting under test.
    for policy in "${POC_GRPC_TIMEOUT_REQUEST_POLICY}" \
        "${POC_GRPC_TIMEOUT_STREAM_POLICY}" "${POC_GRPC_TIMEOUT_IDLE_POLICY}"; do
        wait_for_backend_policy_accepted "${policy}" 180 || {
            echo "the policy ${policy} was not accepted"
            return 1
        }
    done

    ref="$(envoy_service_ref "${POC_GRPC_TIMEOUT_GATEWAY}")" || {
        echo "the service of the gateway ${POC_GRPC_TIMEOUT_GATEWAY} was not found"
        return 1
    }
    host="${ref#*/}.${ref%%/*}.svc.cluster.local"

    # The configuration follows the policy: the case waits for the
    # timeouts to be in the route, not only for the status of the
    # policy.
    wait_for_route_timeout "${POC_GRPC_TIMEOUT_GATEWAY}" \
        "${POC_GRPC_TIMEOUT_REQUEST_ROUTE}" "timeout=0s" 180 || return 1
    wait_for_route_timeout "${POC_GRPC_TIMEOUT_GATEWAY}" \
        "${POC_GRPC_TIMEOUT_STREAM_ROUTE}" "max_stream_duration=5s" 180 || return 1
    wait_for_route_timeout "${POC_GRPC_TIMEOUT_GATEWAY}" \
        "${POC_GRPC_TIMEOUT_IDLE_ROUTE}" "idle_timeout=2s" 180 || return 1

    dump="$(envoy_admin_fetch "/config_dump" "${POC_GRPC_TIMEOUT_GATEWAY}")" || {
        echo "no config dump for ${POC_GRPC_TIMEOUT_GATEWAY}"
        return 1
    }

    # 1. The configuration: the three policies are in the routes, and
    #    the control has no timeout of its own.
    timeouts="$(route_timeouts "${dump}" "${POC_GRPC_TIMEOUT_REQUEST_ROUTE}")"
    echo "the timeouts of the route ${POC_GRPC_TIMEOUT_REQUEST_ROUTE}: ${timeouts}"
    if ! route_has_timeout "${timeouts}" "timeout=0s"; then
        echo "the route ${POC_GRPC_TIMEOUT_REQUEST_ROUTE} has no request timeout turned off"
        return 1
    fi

    timeouts="$(route_timeouts "${dump}" "${POC_GRPC_TIMEOUT_STREAM_ROUTE}")"
    echo "the timeouts of the route ${POC_GRPC_TIMEOUT_STREAM_ROUTE}: ${timeouts}"
    if ! route_has_timeout "${timeouts}" "max_stream_duration=5s"; then
        echo "the route ${POC_GRPC_TIMEOUT_STREAM_ROUTE} has no maximum stream duration"
        return 1
    fi

    timeouts="$(route_timeouts "${dump}" "${POC_GRPC_TIMEOUT_IDLE_ROUTE}")"
    echo "the timeouts of the route ${POC_GRPC_TIMEOUT_IDLE_ROUTE}: ${timeouts}"
    if ! route_has_timeout "${timeouts}" "idle_timeout=2s"; then
        echo "the route ${POC_GRPC_TIMEOUT_IDLE_ROUTE} has no idle timeout"
        return 1
    fi

    timeouts="$(route_timeouts "${dump}" "${POC_GRPC_TIMEOUT_CONTROL_ROUTE}")"
    echo "the timeouts of the control route: ${timeouts}"
    if [ -n "${timeouts}" ]; then
        echo "the control route has a timeout of its own: ${timeouts}"
        return 1
    fi

    # 2. The control: the default request timeout of Envoy is 15
    #    seconds, and it cuts a call that takes longer. The answer is
    #    the gateway's own, and it is a gRPC answer: a call that is cut
    #    before any answer comes back gets a trailers-only response —
    #    HTTP 200, the status in the trailer. Envoy maps its own 504
    #    to UNAVAILABLE (14), the table of the gRPC protocol says so.
    out="$(grpc_timeout_call "${host}" "${POC_GRPC_TIMEOUT_CONTROL_PORT}" \
        "/poc.Timeout/Sleep?seconds=20")"
    report="$(printf '%s\n' "${out}" | grep -E '^RESULT ' | head -1)"
    echo "the call of the control: ${report}"
    if [ -z "${report}" ]; then
        echo "the client of the control returned nothing"
        return 1
    fi
    elapsed="$(grpc_result_field "${report}" elapsed)"
    http_status="$(grpc_result_field "${report}" http_status)"
    grpc_status="$(grpc_result_field "${report}" grpc_status)"
    frames="$(grpc_result_field "${report}" frames)"
    if ! duration_in_range "${elapsed}" 13 18; then
        echo "the call of the control took ${elapsed}s — the default timeout of 15s did not cut it"
        return 1
    fi
    if [ "${http_status}" != "200" ]; then
        echo "the control answered ${http_status}, not the 200 of a gRPC answer"
        return 1
    fi
    if [ "${grpc_status}" != "14" ]; then
        echo "the status of the call of the control is ${grpc_status}, not 14 (UNAVAILABLE)"
        return 1
    fi
    if [ "${frames}" != "0" ]; then
        echo "the control got ${frames} frames — the answer of the backend came through"
        return 1
    fi

    # 3. The route whose request timeout is turned off: the same call
    #    goes through, and it takes as long as the backend needs.
    out="$(grpc_timeout_call "${host}" "${POC_GRPC_TIMEOUT_REQUEST_PORT}" \
        "/poc.Timeout/Sleep?seconds=20")"
    report="$(printf '%s\n' "${out}" | grep -E '^RESULT ' | head -1)"
    echo "the call with the request timeout off: ${report}"
    if [ -z "${report}" ]; then
        echo "the client of the request route returned nothing"
        return 1
    fi
    elapsed="$(grpc_result_field "${report}" elapsed)"
    http_status="$(grpc_result_field "${report}" http_status)"
    grpc_status="$(grpc_result_field "${report}" grpc_status)"
    frames="$(grpc_result_field "${report}" frames)"
    failure="$(grpc_result_field "${report}" error)"
    if ! duration_in_range "${elapsed}" 18 26; then
        echo "the call with the request timeout off took ${elapsed}s — it should have taken 20s"
        return 1
    fi
    if [ "${http_status}" != "200" ] || [ "${grpc_status}" != "0" ]; then
        echo "the call with the request timeout off failed: ${report}"
        return 1
    fi
    if [ "${frames}" != "1" ] || [ -n "${failure}" ]; then
        echo "the answer of the call with the request timeout off is wrong: ${report}"
        return 1
    fi

    # 4. The route whose stream has a maximum duration: the stream is
    #    cut after five seconds, in the middle of the answer. The
    #    frames that came before the cut are the ones of the backend.
    out="$(grpc_timeout_call "${host}" "${POC_GRPC_TIMEOUT_STREAM_PORT}" \
        "/poc.Timeout/Stream?seconds=2&count=10")"
    report="$(printf '%s\n' "${out}" | grep -E '^RESULT ' | head -1)"
    echo "the call with the maximum stream duration: ${report}"
    if [ -z "${report}" ]; then
        echo "the client of the stream route returned nothing"
        return 1
    fi
    elapsed="$(grpc_result_field "${report}" elapsed)"
    frames="$(grpc_result_field "${report}" frames)"
    failure="$(grpc_result_field "${report}" error)"
    if ! duration_in_range "${elapsed}" 4 7; then
        echo "the stream ran for ${elapsed}s — the maximum duration of 5s did not cut it"
        return 1
    fi
    if [ -z "${failure}" ]; then
        echo "the stream with the maximum duration ended without an error: ${report}"
        return 1
    fi
    if [ "${frames}" -gt 3 ] 2>/dev/null; then
        echo "the stream with the maximum duration held ${frames} frames — it should have been cut after three"
        return 1
    fi

    # 5. The route whose idle streams are reclaimed: an idle stream is
    #    cut after two seconds, and a stream that keeps moving is not.
    out="$(grpc_timeout_call "${host}" "${POC_GRPC_TIMEOUT_IDLE_PORT}" \
        "/poc.Timeout/Idle?seconds=10")"
    report="$(printf '%s\n' "${out}" | grep -E '^RESULT ' | head -1)"
    echo "the idle call: ${report}"
    if [ -z "${report}" ]; then
        echo "the client of the idle route returned nothing"
        return 1
    fi
    elapsed="$(grpc_result_field "${report}" elapsed)"
    frames="$(grpc_result_field "${report}" frames)"
    failure="$(grpc_result_field "${report}" error)"
    if ! duration_in_range "${elapsed}" 1.5 4; then
        echo "the idle stream ran for ${elapsed}s — the idle timeout of 2s did not reclaim it"
        return 1
    fi
    if [ -z "${failure}" ]; then
        echo "the idle stream ended without an error: ${report}"
        return 1
    fi
    if [ "${frames}" != "1" ]; then
        echo "the idle stream held ${frames} frames, want 1: ${report}"
        return 1
    fi

    out="$(grpc_timeout_call "${host}" "${POC_GRPC_TIMEOUT_IDLE_PORT}" \
        "/poc.Timeout/Stream?seconds=1&count=10")"
    report="$(printf '%s\n' "${out}" | grep -E '^RESULT ' | head -1)"
    echo "the busy call of the idle route: ${report}"
    if [ -z "${report}" ]; then
        echo "the client of the idle route returned nothing"
        return 1
    fi
    elapsed="$(grpc_result_field "${report}" elapsed)"
    frames="$(grpc_result_field "${report}" frames)"
    failure="$(grpc_result_field "${report}" error)"
    grpc_status="$(grpc_result_field "${report}" grpc_status)"
    if ! duration_in_range "${elapsed}" 8 12; then
        echo "the busy stream ran for ${elapsed}s — it should have run for 9s"
        return 1
    fi
    if [ "${frames}" != "10" ] || [ -n "${failure}" ] || [ "${grpc_status}" != "0" ]; then
        echo "the busy stream of the idle route did not go through: ${report}"
        return 1
    fi

    echo "gRPC timeouts: the request timeout cuts a long call, the maximum duration cuts a long stream, and the idle timeout cuts only the streams that stand still"
}

# ---------------------------------------------------------------------------
# The health check log
# ---------------------------------------------------------------------------

# The gateway with the one HTTP listener of this case, and the port of
# it.
POC_HC_LOG_GATEWAY="${POC_HC_LOG_GATEWAY:-eg-poc-hc-log}"
POC_HC_LOG_PORT="${POC_HC_LOG_PORT:-8474}"

# The two routes on that listener: the cluster of the first one takes
# the setting of the log of the gateway (a line per probe), the cluster
# of the second one has a setting of its own (a line per transition).
POC_HC_LOG_EVERY_ROUTE="${POC_HC_LOG_EVERY_ROUTE:-eg-poc-hc-log-every}"
POC_HC_LOG_TRANSITIONS_ROUTE="${POC_HC_LOG_TRANSITIONS_ROUTE:-eg-poc-hc-log-transitions}"
POC_HC_LOG_EVERY_PATH="${POC_HC_LOG_EVERY_PATH:-/hc-log/every}"
POC_HC_LOG_TRANSITIONS_PATH="${POC_HC_LOG_TRANSITIONS_PATH:-/hc-log/transitions}"

# The policies with the health checks.
POC_HC_LOG_EVERY_POLICY="${POC_HC_LOG_EVERY_POLICY:-eg-poc-hc-log-every}"
POC_HC_LOG_TRANSITIONS_POLICY="${POC_HC_LOG_TRANSITIONS_POLICY:-eg-poc-hc-log-transitions}"

# The name of the container of Envoy in the proxy Deployment.
POC_HC_LOG_CONTAINER="${POC_HC_LOG_CONTAINER:-envoy}"

# The log of the proxy of a Gateway.
#
# The events of the health check log go to the standard output of the
# Envoy container — the default sink of the log is /dev/stdout — so the
# log of the container is where the events are.
#
# Usage: envoy_proxy_log <gateway>
envoy_proxy_log() {
    local gw="$1" ref ns pod
    ref="$(envoy_pod_ref "${gw}")" || {
        echo "no Envoy pod for the gateway ${gw}"
        return 1
    }
    ns="${ref%%/*}"
    pod="${ref#*/}"
    kubectl -n "${ns}" logs "${pod}" -c "${POC_HC_LOG_CONTAINER}" 2>&1
}

# The health check events of a cluster in a log.
#
# Every event is a JSON object on a line of its own. The lines of the
# log that are not events (the start-up log of Envoy) are skipped, and
# a line that is not JSON at all does not stop the reading of the
# others: one broken line must not hide the events that follow it.
#
# The cluster is found by a part of its name — the name of the route is
# in the name of the cluster, and the name of the route is what the
# case knows.
#
# Usage: health_check_events <log> <cluster>
health_check_events() {
    local log="$1" cluster="$2" line
    while IFS= read -r line; do
        case "${line}" in
            *health_checker_type*) ;;
            *) continue ;;
        esac
        printf '%s\n' "${line}" |
            sed -n 's/^[^{]*//p' |
            jq -c --arg c "${cluster}" '
                select(type == "object")
                | select((.cluster_name // "") | contains($c))
            ' 2>/dev/null
    done <<<"${log}"
}

# The number of the health check events of one kind for one cluster.
#
# The kind is the name of the event in the line: "add_healthy_event",
# "successful_health_check_event", "health_check_failure_event",
# "eject_unhealthy_event".
#
# Usage: health_check_event_count <log> <cluster> <kind>
health_check_event_count() {
    local log="$1" cluster="$2" kind="$3"
    health_check_events "${log}" "${cluster}" |
        jq -s -r --arg k "${kind}" '[ .[] | select(has($k)) ] | length' 2>/dev/null || echo 0
}

# The number of the health check events of a cluster — of every kind.
#
# Usage: health_check_event_total <log> <cluster>
health_check_event_total() {
    local log="$1" cluster="$2"
    health_check_events "${log}" "${cluster}" |
        jq -s -r 'length' 2>/dev/null || echo 0
}

# The kinds of the health check events of a cluster, with how many
# there are of each.
#
# Usage: health_check_event_summary <log> <cluster>
health_check_event_summary() {
    local log="$1" cluster="$2"
    health_check_events "${log}" "${cluster}" |
        jq -s -r '
            . as $events
            | [ "eject_unhealthy_event", "add_healthy_event",
                "successful_health_check_event", "health_check_failure_event",
                "degraded_healthy_host", "no_longer_degraded_host" ]
            | map(. as $k | {kind: $k, n: ([$events[] | select(has($k))] | length)})
            | map(select(.n > 0))
            | map("\(.kind)=\(.n)")
            | join(" ")
        ' 2>/dev/null
}

# The types of the checker of the health check events of a cluster.
#
# Usage: health_check_event_types <log> <cluster>
health_check_event_types() {
    local log="$1" cluster="$2"
    health_check_events "${log}" "${cluster}" |
        jq -r '.health_checker_type // "?"' 2>/dev/null | sort -u | paste -sd, -
}

# The number of the health check events of a cluster that are not well
# formed.
#
# An event of the health check log carries the type of the checker, the
# host it was made against, the name of the cluster, a timestamp and
# exactly one kind of event — the kind is a oneof in the message of
# Envoy.
#
# Usage: health_check_malformed_events <log> <cluster>
health_check_malformed_events() {
    local log="$1" cluster="$2"
    health_check_events "${log}" "${cluster}" |
        jq -s -r --argjson kinds \
            '["eject_unhealthy_event","add_healthy_event","successful_health_check_event","health_check_failure_event","degraded_healthy_host","no_longer_degraded_host"]' '
            [ .[]
              | . as $event
              | ($kinds | map(. as $k | ($event | has($k))) | map(select(.)) | length) as $n
              | [$event.health_checker_type?, $event.cluster_name?, $event.host.socket_address.address?, $event.host.socket_address.port_value?, $event.timestamp?] as $fields
              | select(($n != 1) or ($fields | any(. == null)))
            ] | length
        ' 2>/dev/null || echo 0
}

# The health check of the cluster of a route.
#
# The name of the cluster of a route carries the name of the route, so
# the cluster is found by it.
#
# Usage: cluster_health_check <config-dump> <route-name>
cluster_health_check() {
    local dump="$1" route="$2"
    printf '%s' "${dump}" | jq -c --arg r "${route}" '
        [ .. | objects
          | select((.name? // "") | contains($r))
          | select(.health_checks?)
        ] | .[0].health_checks[0] // empty' 2>/dev/null
}

# The answer of the health service of the backend of this case.
#
# The backend changes the answer of its health service with a request:
# a request to "/control/break" makes it answer NOT_SERVING from then
# on, a request to "/control/heal" makes it answer SERVING again.
#
# Usage: hc_log_backend <url> broken|healthy
hc_log_backend() {
    local url="$1" what="$2" path
    case "${what}" in
        broken) path="/control/break" ;;
        healthy) path="/control/heal" ;;
        *)
            echo "unknown answer: ${what}"
            return 1
            ;;
    esac
    gw_request "${url}${POC_HC_LOG_EVERY_PATH}${path}" >/dev/null || {
        echo "the control request to ${path} did not come back"
        return 1
    }
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the backend answered with ${REQ_CODE} after the ${what} request"
        return 1
    fi
    return 0
}

# Traffic for the two clusters of this case.
#
# A cluster without traffic is probed every 60 seconds (Envoy's "no
# traffic interval"), not every two — so the case sends traffic while
# it watches the probes, or it would watch almost nothing.
#
# Usage: hc_log_traffic <url>
hc_log_traffic() {
    local url="$1"
    gw_request "${url}${POC_HC_LOG_EVERY_PATH}" >/dev/null 2>&1 || true
    gw_request "${url}${POC_HC_LOG_TRANSITIONS_PATH}" >/dev/null 2>&1 || true
    return 0
}

# The health check log: the result of every probe as a JSON line.
#
# Envoy can write the result of every health check probe into a log:
# every probe is a JSON object — a dump of the HealthCheckEvent message
# of Envoy. Envoy Gateway turns that on in two places:
#
#   EnvoyProxy.spec.telemetry.healthCheckLog     every cluster of the gateway
#   BackendTrafficPolicy...healthCheckLog         one cluster — and it wins
#
# The two knobs of the log are the sinks (where the lines go — the
# standard output of the container by default) and the matches (which
# probe results are logged at all):
#
#   Success              every successful probe
#   Failure              every failed probe
#   FailureSeriesStart   only the first failed probe of a run of failures
#   HealthyTransition    only the first successful probe of a run of successes
#
# The case compares the two clusters of one gateway: the cluster of the
# first route takes the setting of the gateway (a line per probe), the
# cluster of the second route has a setting of its own (a line per
# transition). The backend is the gRPC health server of the T116 case:
# the probes are gRPC health probes, and the case breaks the health
# service of the backend to make them fail.
case_health_check_log() {
    local ref host url log dump
    local every transitions
    local every_before every_after transitions_before transitions_after
    local total_before total_after
    local added succeeded malformed types
    local deadline

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_HC_LOG_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_HC_LOG_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HC_LOG_EVERY_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HC_LOG_TRANSITIONS_ROUTE}" 180 || return 1
    wait_for_backend_policy_accepted "${POC_HC_LOG_EVERY_POLICY}" 180 || return 1
    wait_for_backend_policy_accepted "${POC_HC_LOG_TRANSITIONS_POLICY}" 180 || return 1

    ref="$(envoy_service_ref "${POC_HC_LOG_GATEWAY}")" || {
        echo "the service of the gateway ${POC_HC_LOG_GATEWAY} was not found"
        return 1
    }
    host="${ref#*/}.${ref%%/*}.svc.cluster.local"
    url="http://${host}:${POC_HC_LOG_PORT}"

    # The backend answers SERVING again: a run that failed halfway
    # leaves it answering NOT_SERVING, and the probes of the next run
    # would fail from the very first one.
    hc_log_backend "${url}" healthy || return 1

    # The first events. The case waits until the host of the second
    # cluster is in the pool — the event of the host being added is
    # logged once, and a measurement that starts before it would count
    # it. (The first probe can fail: the backend may not be listening
    # yet when the cluster is created.)
    deadline=$((SECONDS + 180))
    every=""
    transitions=""
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_log_traffic "${url}"
        log="$(envoy_proxy_log "${POC_HC_LOG_GATEWAY}")"
        every="$(health_check_event_summary "${log}" "${POC_HC_LOG_EVERY_ROUTE}")"
        transitions="$(health_check_event_summary "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
        added="$(health_check_event_count "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}" \
            "add_healthy_event")"
        succeeded="$(health_check_event_count "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}" \
            "successful_health_check_event")"
        if [ -n "${every}" ] && { [ "${added}" -gt 0 ] || [ "${succeeded}" -gt 0 ]; }; then
            break
        fi
        sleep 2
    done
    if [ -z "${every}" ] || { [ "${added}" -eq 0 ] && [ "${succeeded}" -eq 0 ]; }; then
        echo "the clusters of the case did not log a single health check event"
        echo "  the cluster of the gateway: ${every:-<nothing>}"
        echo "  the cluster with its own setting: ${transitions:-<nothing>}"
        return 1
    fi
    echo "the events of the cluster of the gateway: ${every}"
    echo "the events of the cluster with its own setting: ${transitions}"

    # 1. The healthy phase: the cluster of the gateway logs every
    #    probe, the other one only its transitions.
    every_before="$(health_check_event_count "${log}" "${POC_HC_LOG_EVERY_ROUTE}" \
        "successful_health_check_event")"
    transitions_before="$(health_check_event_count "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}" \
        "successful_health_check_event")"
    total_before="$(health_check_event_total "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
    deadline=$((SECONDS + 180))
    every_after="${every_before}"
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_log_traffic "${url}"
        sleep 2
        log="$(envoy_proxy_log "${POC_HC_LOG_GATEWAY}")"
        every_after="$(health_check_event_count "${log}" "${POC_HC_LOG_EVERY_ROUTE}" \
            "successful_health_check_event")"
        [ "${every_after}" -ge "$((every_before + 2))" ] && break
    done
    transitions_after="$(health_check_event_count "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}" \
        "successful_health_check_event")"
    total_after="$(health_check_event_total "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
    echo "the successful probes of the cluster of the gateway: ${every_before} → ${every_after}"
    echo "the successful probes of the cluster with its own setting: ${transitions_before} → ${transitions_after}"
    echo "the events of the cluster with its own setting: ${total_before} → ${total_after}"
    if [ "$((every_after - every_before))" -lt 2 ]; then
        echo "the cluster of the gateway logged $((every_after - every_before)) successful probes — every probe should be a line"
        return 1
    fi
    if [ "${transitions_after}" -ne "${transitions_before}" ]; then
        echo "the cluster with its own setting logged $((transitions_after - transitions_before)) successful probes — only the transitions should be a line"
        return 1
    fi
    if [ "${total_after}" -ne "${total_before}" ]; then
        echo "the cluster with its own setting logged $((total_after - total_before)) events — nothing should be logged while the probes keep succeeding"
        return 1
    fi

    # 2. The broken phase: the backend answers NOT_SERVING from now on,
    #    so the probes fail.
    every_before="$(health_check_event_count "${log}" "${POC_HC_LOG_EVERY_ROUTE}" \
        "health_check_failure_event")"
    total_before="$(health_check_event_total "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
    hc_log_backend "${url}" broken || return 1
    deadline=$((SECONDS + 180))
    every_after="${every_before}"
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_log_traffic "${url}"
        sleep 2
        log="$(envoy_proxy_log "${POC_HC_LOG_GATEWAY}")"
        every_after="$(health_check_event_count "${log}" "${POC_HC_LOG_EVERY_ROUTE}" \
            "health_check_failure_event")"
        [ "${every_after}" -ge "$((every_before + 2))" ] && break
    done
    total_after="$(health_check_event_total "${log}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
    echo "the failed probes of the cluster of the gateway: ${every_before} → ${every_after}"
    echo "the events of the cluster with its own setting: ${total_before} → ${total_after}"
    if [ "$((every_after - every_before))" -lt 2 ]; then
        echo "the cluster of the gateway logged $((every_after - every_before)) failed probes — every probe should be a line"
        return 1
    fi
    if [ "$((total_after - total_before))" -ne 1 ]; then
        echo "the cluster with its own setting logged $((total_after - total_before)) events — only the first failed probe of the run should be a line"
        return 1
    fi

    # The backend answers SERVING again: the next run starts with a
    # backend that is healthy.
    hc_log_backend "${url}" healthy || return 1

    # The shape of the events: the type of the checker, the host, the
    # name of the cluster, a timestamp and exactly one kind of event.
    malformed="$(health_check_malformed_events "${log}" "${POC_HC_LOG_EVERY_ROUTE}")"
    if [ "${malformed}" != "0" ]; then
        echo "${malformed} of the events of the cluster of the gateway are not well formed"
        health_check_events "${log}" "${POC_HC_LOG_EVERY_ROUTE}" | head -3
        return 1
    fi
    types="$(health_check_event_types "${log}" "${POC_HC_LOG_EVERY_ROUTE}")"
    echo "the checker of the events: ${types}"
    if [ "${types}" != "GRPC" ]; then
        echo "the events of the cluster of the gateway were not made by the GRPC checker: ${types}"
        return 1
    fi

    # The configuration: the two clusters have different settings for
    # the log — the setting of the gateway for the first one, its own
    # for the second one.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_HC_LOG_GATEWAY}")" || {
        echo "no config dump for ${POC_HC_LOG_GATEWAY}"
        return 1
    }
    every="$(cluster_health_check "${dump}" "${POC_HC_LOG_EVERY_ROUTE}")"
    transitions="$(cluster_health_check "${dump}" "${POC_HC_LOG_TRANSITIONS_ROUTE}")"
    echo "the health check of the cluster of the gateway: ${every}"
    echo "the health check of the cluster with its own setting: ${transitions}"
    if [ -z "${every}" ] || [ -z "${transitions}" ]; then
        echo "the clusters of the case have no health check in the configuration"
        return 1
    fi
    if [ "${every}" = "${transitions}" ]; then
        echo "the two clusters have the same health check configuration — the setting of the log did not reach the cluster"
        return 1
    fi

    echo "the health check log: the setting of the gateway logs every probe, the setting of the policy only the transitions"
}

# ---------------------------------------------------------------------------
# The overload manager
# ---------------------------------------------------------------------------

# The gateway with the memory limit, the one without it, and the ports
# of their listeners.
POC_OVERLOAD_GATEWAY="${POC_OVERLOAD_GATEWAY:-eg-poc-overload}"
POC_OVERLOAD_NOLIMIT_GATEWAY="${POC_OVERLOAD_NOLIMIT_GATEWAY:-eg-poc-overload-nolimit}"

# The memory limit of the container of the first proxy, in bytes.
#
# The manifest gives the limit as 256Mi, and the heap monitor of the
# proxy watches 80% of it.
POC_OVERLOAD_MEMORY_LIMIT_BYTES="${POC_OVERLOAD_MEMORY_LIMIT_BYTES:-268435456}"

# The overload manager of a config dump.
#
# The bootstrap is the first element of the config dump (the
# BootstrapConfigDump), and the overload manager is one of its fields.
#
# Usage: overload_manager_of <config-dump>
overload_manager_of() {
    printf '%s' "$1" | jq -c '
        .configs[]?
        | select(."@type"? == "type.googleapis.com/envoy.admin.v3.BootstrapConfigDump")
        | .bootstrap.overload_manager // empty
    ' 2>/dev/null
}

# The overload manager of the bootstrap of a proxy.
#
# Usage: overload_manager <gateway>
overload_manager() {
    local gw="$1" dump
    dump="$(envoy_admin_fetch "/config_dump" "${gw}")" || return 1
    overload_manager_of "${dump}"
}

# A field of the resource monitor of the given name.
#
# The two monitors of the defaults are the connections (the field is
# max_active_downstream_connections) and the heap (the field is
# max_heap_size_bytes). The numbers of the protobuf are strings in the
# JSON, so they are read as they are.
#
# Usage: overload_monitor_value <overload-manager> <monitor> <field>
overload_monitor_value() {
    jq -r --arg name "$2" --arg field "$3" '
        (.resource_monitors // [])[]
        | select(.name == $name)
        | .typed_config[$field] // empty
    ' <<<"$1" 2>/dev/null
}

# The names of the resource monitors of the overload manager.
#
# Usage: overload_monitor_names <overload-manager>
overload_monitor_names() {
    jq -r '(.resource_monitors // [])[].name' <<<"$1" 2>/dev/null
}

# The threshold of the overload action of the given name.
#
# The action watches the heap monitor, and the threshold is a share of
# the maximum heap: 0.95 for shrink_heap and 0.98 for
# stop_accepting_requests.
#
# Usage: overload_action_threshold <overload-manager> <action>
overload_action_threshold() {
    jq -r --arg name "$2" '
        (.actions // [])[]
        | select(.name == $name)
        | (.triggers // [])[].threshold.value // empty
    ' <<<"$1" 2>/dev/null
}

# The names of the actions of the overload manager.
#
# Usage: overload_action_names <overload-manager>
overload_action_names() {
    jq -r '(.actions // [])[].name' <<<"$1" 2>/dev/null
}

# Whether the listeners whose name starts with the given prefix bypass
# the overload manager.
#
# The listeners of a proxy are in two places: the ones of the bootstrap
# (the metrics) and the ones of the xDS (the readiness probe and the
# data plane). "true" when they bypass the manager, "false" when they
# do not, and nothing when there is no listener with that name.
#
# Usage: overload_listener_bypass <config-dump> <prefix>
overload_listener_bypass() {
    local dump="$1" prefix="$2"
    jq -r --arg prefix "$prefix" '
        [ (.configs[]?
            | select(."@type"? == "type.googleapis.com/envoy.admin.v3.BootstrapConfigDump")
            | .bootstrap.static_resources.listeners[]?),
          (.configs[]?
            | select(."@type"? == "type.googleapis.com/envoy.admin.v3.ListenersConfigDump")
            | .dynamic_listeners[]?.active_state.listener) ]
        | map(select(((.name? // "") | startswith($prefix))))
        | if length == 0 then empty
          elif (.[0].bypass_overload_manager == true) then "true"
          else "false" end
    ' <<<"${dump}" 2>/dev/null
}

# The overload manager of the defaults of Envoy Gateway.
#
# Envoy Gateway writes an overload manager into the bootstrap of every
# proxy: the manager watches the resources of the process and, before
# the process falls over, it sheds load.
#
# There is no field to configure it (the manual points at the upstream
# issue #3604), so the case breaks the defaults themselves:
#
#   * the connection limit — every proxy has one: 50000 downstream
#     connections, shared by all the listeners of the proxy;
#   * the heap monitor — only when the container of Envoy has a memory
#     limit: the maximum heap is 80% of that limit;
#   * the two actions of the heap — shrink_heap at 95% of the maximum
#     heap and stop_accepting_requests at 98% (the new requests get a
#     503 and the body "envoy overloaded");
#   * the listeners that bypass the manager — the one of the readiness
#     probe and the one of the metrics.
#
# The case compares two proxies: the first one has a memory limit, the
# second one has none — the second one is the default, and it has
# neither the heap monitor nor the actions of the heap.
case_overload_manager_defaults() {
    local limited unlimited
    local connections_limited connections_unlimited
    local heap heap_expected heap_unlimited
    local shrink stop
    local monitors_unlimited actions_unlimited
    local dump
    local ready_bypass stats_bypass data_bypass

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_OVERLOAD_GATEWAY}" 300 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_OVERLOAD_NOLIMIT_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_OVERLOAD_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_OVERLOAD_NOLIMIT_GATEWAY}" 300 || return 1

    limited="$(overload_manager "${POC_OVERLOAD_GATEWAY}")" || {
        echo "no overload manager in the bootstrap of ${POC_OVERLOAD_GATEWAY}"
        return 1
    }
    unlimited="$(overload_manager "${POC_OVERLOAD_NOLIMIT_GATEWAY}")" || {
        echo "no overload manager in the bootstrap of ${POC_OVERLOAD_NOLIMIT_GATEWAY}"
        return 1
    }
    if [ -z "${limited}" ] || [ -z "${unlimited}" ]; then
        echo "the bootstrap of a proxy has no overload manager"
        echo "  with a memory limit: ${limited:-<nothing>}"
        echo "  without a memory limit: ${unlimited:-<nothing>}"
        return 1
    fi

    # 1. The limit of the connections: every proxy has one, and it is
    #    the same for the two of them.
    connections_limited="$(overload_monitor_value "${limited}" \
        "envoy.resource_monitors.global_downstream_max_connections" \
        "max_active_downstream_connections")"
    connections_unlimited="$(overload_monitor_value "${unlimited}" \
        "envoy.resource_monitors.global_downstream_max_connections" \
        "max_active_downstream_connections")"
    echo "the limit of the connections: ${connections_limited:-<none>} (with a memory limit), ${connections_unlimited:-<none>} (without)"
    if [ "${connections_limited}" != "50000" ]; then
        echo "the limit of the connections is ${connections_limited:-<none>}, not 50000"
        return 1
    fi
    if [ "${connections_unlimited}" != "50000" ]; then
        echo "the limit of the connections of the proxy without a memory limit is ${connections_unlimited:-<none>}, not 50000"
        return 1
    fi

    # 2. The monitor of the heap: only the proxy with a memory limit
    #    has one, and its maximum heap is 80% of that limit.
    heap_expected=$((POC_OVERLOAD_MEMORY_LIMIT_BYTES * 8 / 10))
    heap="$(overload_monitor_value "${limited}" \
        "envoy.resource_monitors.fixed_heap" "max_heap_size_bytes")"
    heap_unlimited="$(overload_monitor_value "${unlimited}" \
        "envoy.resource_monitors.fixed_heap" "max_heap_size_bytes")"
    echo "the maximum heap of the proxy with a memory limit: ${heap:-<none>} bytes (80% of ${POC_OVERLOAD_MEMORY_LIMIT_BYTES})"
    echo "the maximum heap of the proxy without a memory limit: ${heap_unlimited:-<none>} bytes"
    if [ "${heap}" != "${heap_expected}" ]; then
        echo "the maximum heap is ${heap:-<none>} bytes, not ${heap_expected} (80% of the memory limit)"
        return 1
    fi
    if [ -n "${heap_unlimited}" ]; then
        echo "the proxy without a memory limit has a heap monitor: ${heap_unlimited} bytes"
        return 1
    fi

    # 3. The two actions of the heap — and only the proxy with the
    #    monitor of the heap has them.
    shrink="$(overload_action_threshold "${limited}" \
        "envoy.overload_actions.shrink_heap")"
    stop="$(overload_action_threshold "${limited}" \
        "envoy.overload_actions.stop_accepting_requests")"
    monitors_unlimited="$(overload_monitor_names "${unlimited}")"
    actions_unlimited="$(overload_action_names "${unlimited}")"
    echo "the threshold of shrink_heap: ${shrink:-<none>}, the threshold of stop_accepting_requests: ${stop:-<none>}"
    echo "the monitors of the proxy without a memory limit: ${monitors_unlimited:-<none>}"
    echo "the actions of the proxy without a memory limit: ${actions_unlimited:-<none>}"
    if [ "${shrink}" != "0.95" ]; then
        echo "the threshold of shrink_heap is ${shrink:-<none>}, not 0.95"
        return 1
    fi
    if [ "${stop}" != "0.98" ]; then
        echo "the threshold of stop_accepting_requests is ${stop:-<none>}, not 0.98"
        return 1
    fi
    if [ -n "${actions_unlimited}" ]; then
        echo "the proxy without a memory limit has the actions of the heap: ${actions_unlimited}"
        return 1
    fi

    # 4. The listeners that bypass the manager: the readiness probe and
    #    the metrics. The data plane does not bypass it.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_OVERLOAD_GATEWAY}")" || {
        echo "no config dump for ${POC_OVERLOAD_GATEWAY}"
        return 1
    }
    ready_bypass="$(overload_listener_bypass "${dump}" "envoy-gateway-proxy-ready")"
    stats_bypass="$(overload_listener_bypass "${dump}" "envoy-gateway-proxy-stats")"
    data_bypass="$(overload_listener_bypass "${dump}" \
        "${POC_NAMESPACE}/${POC_OVERLOAD_GATEWAY}/")"
    echo "the readiness probe bypasses the overload manager: ${ready_bypass:-<no listener>}"
    echo "the metrics bypass the overload manager: ${stats_bypass:-<no listener>}"
    echo "the listener of the data plane bypasses the overload manager: ${data_bypass:-<no listener>}"
    if [ "${ready_bypass}" != "true" ]; then
        echo "the listener of the readiness probe does not bypass the overload manager"
        return 1
    fi
    if [ "${stats_bypass}" != "true" ]; then
        echo "the listener of the metrics does not bypass the overload manager"
        return 1
    fi
    if [ "${data_bypass}" != "false" ]; then
        echo "the listener of the data plane bypasses the overload manager — it should not"
        return 1
    fi

    echo "the overload manager: the connections are limited to 50000, the heap is watched only when the container has a memory limit"
}

# A Lua filter in the data plane.
#
# The EnvoyExtensionPolicy attaches a Lua script to the /lua route. The
# script marks the request (the echo backend reflects the marker, so it
# proves the filter ran before the request was forwarded) and the
# response (a header only the script could have added).
case_lua_extension() {
    local url headers body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/lua" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /lua, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "lua=request" <<<"${body}"; then
        echo "the backend did not see the Lua request marker: $(printf '%s' "${body}" | head -1)"
        return 1
    fi

    headers="$(gw_response_headers "${url}/lua")"
    if ! grep -qi "^x-poc-lua: response" <<<"${headers}"; then
        echo "the response carries no Lua marker: $(printf '%s' "${headers}" | head -3)"
        return 1
    fi
    echo "the Lua filter ran on both the request and the response"
}

# A Lua filter that calls out to another service.
#
# The script asks a lookup service whether the request may pass — the
# shape of nginx's `auth_request`, except the decision is made by code
# running inside the proxy. Envoy Gateway routes the callout itself:
# the policy declares the backend under an alias, the script finds the
# generated cluster through the route metadata.
#
# Two assertions that only mean something together: allowed → the
# request reaches the backend (and the backend sees what the lookup
# service answered); denied → the proxy answers 403 itself and the
# backend is never reached.
case_lua_extension_backend() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/lookup" -H "x-poc-decision: allow" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 when the lookup service allows the request, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend=echo-hdr" <<<"${body}"; then
        echo "the request did not reach the backend: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    if ! grep -q "lookup=allowed" <<<"${body}"; then
        echo "the backend did not see the answer of the lookup service: $(printf '%s' "${body}" | head -1)"
        return 1
    fi

    gw_request "${url}/lookup" -H "x-poc-decision: deny" || true
    if [ "$REQ_CODE" != "403" ]; then
        echo "expected 403 when the lookup service denies the request, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if grep -q "backend=echo-hdr" <<<"${body}"; then
        echo "the request reached the backend although it was denied: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    echo "the Lua filter consulted the lookup service and enforced its answer"
}

# External processing (extProc).
#
# The request and the response are handed to an external gRPC service,
# which may look at them and change them — the one thing in the
# extension API that nginx has no counterpart for.
#
# The processor (Envoy Gateway's own example) sets a header on the
# request and one on the response, so both directions are visible: the
# backend echoes the request header, the client sees the response one.
case_ext_proc() {
    local url headers body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/extproc" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /extproc, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "extproc=true" <<<"${body}"; then
        echo "the backend did not see the header the processor set: $(printf '%s' "${body}" | head -1)"
        return 1
    fi

    headers="$(gw_response_headers "${url}/extproc")"
    if ! grep -qi "^x-response-ext-processed: true" <<<"${headers}"; then
        echo "the response carries no processor marker: $(printf '%s' "${headers}" | head -5)"
        return 1
    fi
    if ! grep -qi "^x-response-request-path: /extproc" <<<"${headers}"; then
        echo "the processor did not see the request path: $(printf '%s' "${headers}" | head -5)"
        return 1
    fi
    echo "the external processor saw the request and the response, and its changes took effect"
}

# External processing (extProc) when the processor is not there.
#
# Two routes, one policy each, both pointing at the same processor:
# the fail-open policy lets the request through when the processor
# cannot be reached, the fail-closed one answers with an error status
# instead.
#
# The processor is scaled away in the middle of the case — that is the
# only way to make "the external processor is down" happen on purpose.
#
# The case waits for the processor to be really gone (its Service has
# no endpoints any more) and asks the fail-closed route again until it
# is blocked: Envoy notices the outage in its own time, and a stream
# that is closed cleanly is not an error — the request goes through
# until the next one opens a new stream and the connection is refused.
case_ext_proc_fail_open() {
    local url i open_code open_body closed_code closed_body endpoints
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # While the processor runs, both routes are served by it.
    gw_request "${url}/extproc-failopen" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /extproc-failopen while the processor runs, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "extproc=true" <<<"$REQ_BODY"; then
        echo "the processor did not touch the request: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    gw_request "${url}/extproc-failclosed" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /extproc-failclosed while the processor runs, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # Take the processor away.
    if ! kubectl -n "$POC_NAMESPACE" scale deployment/grpc-ext-proc --replicas=0 >/dev/null; then
        echo "could not scale the external processor down"
        return 1
    fi

    # The processor is really gone when its Service has no endpoints any
    # more: the Pod is not serving any more, whatever Envoy still has in
    # its connection pool. Without this the case would sometimes blame
    # the policy for something the processor was still answering.
    endpoints=""
    for i in $(seq 1 30); do
        endpoints="$(kubectl -n "$POC_NAMESPACE" get endpoints grpc-ext-proc \
            -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)"
        [ -z "${endpoints}" ] && break
        sleep 2
    done
    if [ -n "${endpoints}" ]; then
        echo "the processor still has endpoints (${endpoints})"
        scale_ext_proc_back || true
        return 1
    fi

    # The fail-open route is answered either way, but the marker the
    # processor sets is gone once the processor really is gone — that
    # is how the case knows the outage reached the proxy.
    open_code="000"
    open_body=""
    for i in $(seq 1 30); do
        gw_request "${url}/extproc-failopen" || true
        open_code="$REQ_CODE"
        open_body="$REQ_BODY"
        if [ "$open_code" = "200" ] && ! grep -q "extproc=true" <<<"$open_body"; then
            break
        fi
        sleep 2
    done

    # The fail-closed route must be blocked. Envoy needs a moment to
    # notice the outage: the first request can still ride the gRPC
    # stream that was open when the processor died — and a stream that
    # is closed *cleanly* is not an error, so the request goes through
    # all the same. The next request opens a new stream, the connection
    # is refused, and that *is* an error: the request is answered with
    # the status of the policy (statusOnError). So the route is asked
    # again until it is blocked.
    closed_code="000"
    closed_body=""
    for i in $(seq 1 15); do
        gw_request "${url}/extproc-failclosed" || true
        closed_code="$REQ_CODE"
        closed_body="$REQ_BODY"
        case "${closed_code}" in
            5*) break ;;
        esac
        sleep 2
    done

    # Put the processor back before looking at the results: a failed
    # assertion here must not leave the cluster without it.
    scale_ext_proc_back || true

    if [ "$open_code" != "200" ]; then
        echo "expected 200 on the fail-open route without the processor, got ${open_code}"
        return 1
    fi
    # The processor really has to be gone — otherwise the case would
    # pass on a route that was never affected by the outage.
    if grep -q "extproc=true" <<<"$open_body"; then
        echo "the processor was still running: the outage never reached the proxy"
        return 1
    fi
    # The request really reached the backend — it was not some error
    # page that happened to carry a 200.
    if ! grep -q "backend=echo-hdr" <<<"$open_body"; then
        echo "the fail-open route did not reach the backend: $(printf '%s' "$open_body" | head -1)"
        return 1
    fi

    # The fail-closed route must be blocked.
    case "$closed_code" in
        5*) ;;
        *)
            echo "expected a 5xx on the fail-closed route without the processor, got ${closed_code}"
            return 1
            ;;
    esac
    if grep -q "backend=echo-hdr" <<<"$closed_body"; then
        echo "the fail-closed route still reached the backend: $(printf '%s' "$closed_body" | head -1)"
        return 1
    fi
    echo "without the processor the fail-open route served the request (${open_code}), the fail-closed route blocked it (${closed_code})"
}

# Put the external processor back after the fail-open case took it
# away.
scale_ext_proc_back() {
    kubectl -n "$POC_NAMESPACE" scale deployment/grpc-ext-proc --replicas=1 >/dev/null || {
        echo "::error::could not scale the external processor back up"
        return 1
    }
    kubectl -n "$POC_NAMESPACE" wait --for=condition=Available \
        deployment/grpc-ext-proc --timeout=120s >/dev/null || {
        echo "::warning::the external processor did not come back up"
        return 1
    }
}

# Rate limiting — the nginx `limit_req` counterpart.
#
# The policy puts a token bucket in front of the route: the first
# requests of a window get through, the rest are rejected with 429.
#
# The burst goes over a single connection on purpose: curl reuses it,
# so every request lands on the same Envoy replica — and a *local*
# limit keeps one bucket per replica.
case_rate_limit() {
    local url codes limited code
    local -a got
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # One "-o /dev/null" per URL: curl's -o applies to the next URL
    # only, so without it the bodies would land in the output next to
    # the status codes.
    codes="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -w '%{http_code} ' \
        -H 'x-poc-tenant: poc' \
        -o /dev/null "${url}/ratelimit" -o /dev/null "${url}/ratelimit" \
        -o /dev/null "${url}/ratelimit" -o /dev/null "${url}/ratelimit" \
        -o /dev/null "${url}/ratelimit" 2>/dev/null)"
    echo "burst with the tenant header: ${codes}"
    read -r -a got <<<"${codes}"
    if [ "${#got[@]}" -ne 5 ]; then
        echo "expected 5 responses, got ${#got[@]}"
        return 1
    fi
    if [ "${got[0]}" != "200" ]; then
        echo "the first request should have passed the limiter, got ${got[0]}"
        return 1
    fi
    limited="$(printf '%s\n' "${got[@]}" | grep -c '^429$')"
    if [ "${limited}" -lt 1 ]; then
        echo "no request was rate limited"
        return 1
    fi

    # A request without the header does not match the rule at all.
    codes="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -w '%{http_code} ' \
        -o /dev/null "${url}/ratelimit" -o /dev/null "${url}/ratelimit" \
        -o /dev/null "${url}/ratelimit" 2>/dev/null)"
    echo "burst without the tenant header: ${codes}"
    read -r -a got <<<"${codes}"
    if printf '%s\n' "${got[@]}" | grep -q '^429$'; then
        echo "a request without the tenant header was rate limited"
        return 1
    fi

    # The response says how much of the budget is left.
    if ! gw_response_headers "${url}/ratelimit" -H 'x-poc-tenant: poc' |
        grep -qi "^x-ratelimit"; then
        echo "the response carries no X-RateLimit header"
        return 1
    fi

    # The bucket refills: a limit is a window, not a block.
    sleep 2
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' \
        -H 'x-poc-tenant: poc' "${url}/ratelimit" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "expected 200 after the window, got ${code}"
        return 1
    fi
    echo "the limiter let the first requests through and rejected the rest"
}

# Circuit breaking — the nginx `limit_conn` counterpart.
#
# The route points at the slow backend (5 seconds per request) and the
# policy allows a single connection to it without a queue. The
# requests that do not fit are rejected right away.
#
# Six requests go out at the same time. Every Envoy replica allows one
# connection, so some of them are served (after five seconds) and the
# rest are rejected immediately.
case_circuit_breaker() {
    local url tmp limited served
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    tmp="$(mktemp -d)"

    # Six requests at the same time. Every Envoy replica serves one of
    # them and sheds the rest; each line holds the status code and how
    # long the request took.
    local i
    for i in $(seq 1 6); do
        kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 30 -o /dev/null -w '%{http_code} %{time_total}\n' \
            "${url}/breaker" > "${tmp}/${i}" 2>&1 &
    done
    wait

    echo "concurrent requests:"
    cat "${tmp}"/* 2>/dev/null | sed 's/^/  /'
    served="$(cat "${tmp}"/* 2>/dev/null | awk '$1 == "200"' | wc -l)"
    limited="$(cat "${tmp}"/* 2>/dev/null | awk '$1 == "503" && $2 < 1' | wc -l)"
    rm -rf "${tmp}"

    if [ "${served}" -lt 1 ]; then
        echo "no request reached the backend"
        return 1
    fi
    if [ "${limited}" -lt 1 ]; then
        echo "no request was rejected right away by the circuit breaker"
        return 1
    fi
    # Rejected right away, not queued: a queued request would have
    # waited for the slow backend (five seconds) before it even
    # started.
    echo "the breaker rejected the excess requests instead of queueing them"
}

# The ejection counter of the passive health check, if a host of the
# passive Gateway is ejected.
#
# The name of the cluster is not written down on purpose: that Gateway
# has one route only, so an ejected host can only be the one of this
# case.
_passive_ejections() {
    local stats
    stats="$(envoy_admin_all_pods "/stats" \
        "eg-poc-passive.*outlier_detection\.ejections_active: [1-9]" "${POC_PASSIVE_GATEWAY}")"
    if [ -z "${stats}" ]; then
        stats="$(envoy_admin_all_pods "/stats" \
            "outlier_detection\.ejections_active: [1-9]" "${POC_PASSIVE_GATEWAY}")"
    fi
    printf '%s' "${stats}"
}

# Passive health check — Envoy's outlier detection.
#
# The backend answers 503 every time. After two such answers in a row
# the host is taken out of the pool and the gateway answers the
# requests itself: the status code stays 503, but the body is no
# longer the backend's. That difference is the only way to tell the
# two apart.
case_passive_health_check() {
    local url i refused stats

    url="$(gateway_service_url_for "${POC_PASSIVE_GATEWAY}" "${POC_PASSIVE_PORT}")" || {
        echo "gateway service not found"; return 1; }

    # The first request reaches the backend.
    gw_request "${url}/passive" >/dev/null 2>&1 || true
    if [ "${REQ_CODE}" != "503" ]; then
        echo "expected 503 from the backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "backend-5xx" <<<"${REQ_BODY}"; then
        echo "the backend did not answer the request: ${REQ_BODY}"
        return 1
    fi

    # The second request is the second failure in a row. Envoy ejects
    # the host right away or at the next sweep of the outlier
    # detection — the sleep covers the sweep either way.
    gw_request "${url}/passive" >/dev/null 2>&1 || true
    sleep 3

    # From now on the gateway answers on its own: the body of the
    # backend is not there any more.
    refused=0
    for i in $(seq 1 4); do
        gw_request "${url}/passive" >/dev/null 2>&1 || true
        if [ "${REQ_CODE}" = "503" ] && ! grep -q "backend-5xx" <<<"${REQ_BODY}"; then
            refused=$((refused + 1))
        fi
    done
    if [ "${refused}" -lt 1 ]; then
        echo "the gateway kept sending the requests to the backend — the host was never ejected"
        return 1
    fi

    # Envoy's own counters say the same thing.
    stats="$(_passive_ejections)"
    if [ -z "${stats}" ]; then
        echo "the stats of Envoy do not show an ejected host"
        return 1
    fi
    echo "ejected: ${stats}"

    # The host is put back after the base ejection time (10s).
    sleep 15
    stats="$(_passive_ejections)"
    if [ -n "${stats}" ]; then
        echo "the host is still ejected: ${stats}"
        return 1
    fi

    # And it serves again.
    gw_request "${url}/passive" >/dev/null 2>&1 || true
    if ! grep -q "backend-5xx" <<<"${REQ_BODY}"; then
        echo "the backend did not get the request again: ${REQ_BODY}"
        return 1
    fi

    echo "the host was ejected after two failures and put back after ten seconds"
}

# The other two circuit breaker thresholds: how many connections the
# proxy opens to the backend, and how many requests may wait for one.
#
# The difference to the case above is the queued request: with
# maxParallelRequests alone the excess is shed right away, here one of
# them waits for the connection to become free and is served later.
case_circuit_breaker_thresholds() {
    local url out served shed waited cx
    url="$(gateway_service_url_for "${POC_BREAKER_GATEWAY}" "${POC_BREAKER_PORT}")" || {
        echo "gateway service not found"; return 1; }

    # Eight requests at the same time against the slow backend (5s per
    # request).
    #
    # The Gateway of this case runs Envoy with a single worker thread,
    # so the connection pool is a single one and the thresholds below
    # mean the same thing on every machine:
    #
    #   1 request    dispatched right away   -> 200 after 5s
    #   1 request    waits for a connection  -> 200 after ~10s
    #   6 requests   rejected right away     -> 503 in no time
    #
    # The requests are started inside the client pod: one `kubectl exec`
    # per request would spread them over a second or two, and by then
    # the first connection is free again -- no request would ever wait
    # for it, and the case would fail for the wrong reason.
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        for _ in 1 2 3 4 5 6 7 8; do
            curl -sS --max-time 30 -o /dev/null -w '%{http_code} %{time_total}\n' '${url}/breaker-threshold' &
        done
        wait
    " 2>&1)" || {
        echo "the client pod could not run the requests"
        return 1
    }

    echo "concurrent requests:"
    printf '%s\n' "${out}" | sed 's/^/  /'
    served="$(printf '%s\n' "${out}" | awk '$1 == "200"' | wc -l)"
    shed="$(printf '%s\n' "${out}" | awk '$1 == "503" && $2 < 1' | wc -l)"
    # One request needs five seconds, so every request that took
    # longer than that waited for something: the connection.
    waited="$(printf '%s\n' "${out}" | awk '$2 >= 4' | wc -l)"

    if [ "${served}" -lt 1 ]; then
        echo "no request reached the backend"
        return 1
    fi
    if [ "${shed}" -lt 1 ]; then
        echo "no request was rejected right away by the circuit breaker"
        return 1
    fi
    # Two requests took longer than the backend needs for one request:
    # the one that was dispatched right away and the one that had to
    # wait for the connection to become free.
    if [ "${waited}" -lt 2 ]; then
        echo "no request waited for the connection to become free"
        return 1
    fi

    # `maxConnections: 1` means one connection to the backend. Envoy's
    # own counter says how many it opened.
    cx="$(envoy_admin_all_pods "/stats" \
        "eg-poc-breaker-threshold.*upstream_cx_total" "${POC_BREAKER_GATEWAY}" |
        awk '{print $2}' | head -1)"
    echo "connections to the backend: ${cx:-<none>}"
    if [ "${cx:-0}" != "1" ]; then
        echo "expected exactly one connection to the backend, got ${cx:-<none>}"
        return 1
    fi
    echo "the excess was shed right away, one request waited for the connection"
}

# The retry policy in detail: the timeout of a single attempt and the
# conditions that trigger a retry.
case_retry_per_try() {
    local url out code elapsed

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The timeout of a single attempt: the backend needs five seconds,
    # the attempt gets one.
    #
    # The time is curl's own: the wall clock around `kubectl exec`
    # would also count the time it takes to talk to the pod.
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code} %{time_total}' \
        "${url}/retry-timeout" 2>/dev/null)"
    code="${out%% *}"
    elapsed="${out##* }"
    echo "status=${code} time=${elapsed}s"

    if [ "${code}" != "504" ]; then
        echo "expected 504 for a request that runs into the per-retry timeout, got ${code}"
        return 1
    fi
    # The backend needs 5s; the attempt gets 1s. The bound is generous
    # because it also covers the time to talk to the pod.
    if [ "${elapsed%%.*}" -ge 4 ]; then
        echo "the request took ${elapsed}s — the per-retry timeout did not kick in"
        return 1
    fi

    # A 409 is a retriable status code: the retry turns it into a 200.
    gw_request "${url}/retry-conflict" >/dev/null 2>&1 || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 after the retry of a 409, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "ok" <<<"${REQ_BODY}"; then
        echo "unexpected body: $(printf '%s' "${REQ_BODY}" | head -1)"
        return 1
    fi

    # The same request, but the trigger does not match a 409: the
    # client sees the 409 of the backend.
    gw_request "${url}/retry-conflict-off" >/dev/null 2>&1 || true
    if [ "${REQ_CODE}" != "409" ]; then
        echo "expected 409 when the trigger does not match it, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "conflict" <<<"${REQ_BODY}"; then
        echo "unexpected body: $(printf '%s' "${REQ_BODY}" | head -1)"
        return 1
    fi

    echo "the per-retry timeout cut the attempt short, and the 409 was retried"
}

# The global rate limit: one budget for all replicas.
#
# The local rate limit (T47) puts a token bucket into every Envoy
# proxy — with two replicas behind one Service, the rate is twice the
# configured one. The global variant keeps the counters in Redis: the
# proxies ask the rate limit service of Envoy Gateway, and the budget
# is one budget.
#
# The case spends the whole budget on one replica and then asks the
# *other* one, whose own counter is still empty: it has to be refused
# anyway. A local rate limit would let it through.
case_global_rate_limit() {
    local ns pods pod_a pod_b port_a port_b headers code i
    local -a pod_list

    ns="$(envoy_proxy_namespace "${POC_GLOBAL_GATEWAY}")" || {
        echo "no envoy pods found"; return 1; }
    pods="$(kubectl -n "$ns" get pods \
        -l "gateway.envoyproxy.io/owning-gateway-name=${POC_GLOBAL_GATEWAY}" \
        -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)"
    read -r -a pod_list <<<"${pods}"
    if [ "${#pod_list[@]}" -lt 2 ]; then
        echo "the global rate limit needs two replicas, got ${#pod_list[@]}"
        return 1
    fi
    pod_a="${pod_list[0]}"
    pod_b="${pod_list[1]}"

    # Both port-forwards are open at the same time: the requests have
    # to follow each other closely, or the budget could refill in
    # between.
    port_a="$(replica_forward_start "${POC_GLOBAL_GATEWAY}" "${pod_a}" "${POC_GLOBAL_PORT}")" || {
        replica_forward_stop; return 1; }
    port_b="$(replica_forward_start "${POC_GLOBAL_GATEWAY}" "${pod_b}" "${POC_GLOBAL_PORT}")" || {
        replica_forward_stop; return 1; }

    # The budget is two requests: both of them go to the first replica.
    for i in 1 2; do
        headers="$(replica_request "${port_a}" "/global-ratelimit" "x-poc-tenant: poc")"
        code="${headers##*$'\n'}"
        echo "replica ${pod_a}, request ${i}: ${code}"
        if [ "${code}" != "200" ]; then
            echo "expected 200, got ${code}"
            echo "${headers}"
            replica_forward_stop
            return 1
        fi
    done

    # The second replica has an empty counter of its own — but the
    # budget is spent, so the request has to be refused.
    headers="$(replica_request "${port_b}" "/global-ratelimit" "x-poc-tenant: poc")"
    code="${headers##*$'\n'}"
    echo "replica ${pod_b} after the budget was spent: ${code}"
    if [ "${code}" != "429" ]; then
        echo "expected 429 — either the budget is not shared between the replicas or the rate limit service is not working"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi
    # The x-ratelimit-* headers are the ones the limit asked for
    # (xRateLimitHeaders: DraftVersion03). The remaining budget is
    # zero — and the counter that says so lives in Redis, shared by
    # both replicas.
    #
    # There is deliberately *no* x-envoy-ratelimited header here: Envoy
    # Gateway generates the filter with
    # disable_x_envoy_ratelimited_header: true, so the header the Envoy
    # documentation talks about is not emitted.
    if ! grep -qiE "^x-ratelimit-remaining: 0([^0-9]|$)" <<<"${headers}"; then
        echo "the refusal does not report an exhausted budget"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi
    if ! grep -qiE "^x-ratelimit-limit: 2([^0-9]|$)" <<<"${headers}"; then
        echo "the refusal does not report the configured limit"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi

    # A request without the tenant header does not match the rule: it
    # is neither counted nor limited.
    headers="$(replica_request "${port_b}" "/global-ratelimit")"
    code="${headers##*$'\n'}"
    echo "replica ${pod_b} without the tenant header: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200 for a request that does not match the rule, got ${code}"
        replica_forward_stop
        return 1
    fi

    replica_forward_stop
    echo "the budget was spent on one replica and refused on the other one"
}

# The global rate limit per user: one bucket per distinct value of the
# user header.
#
# The selector of the rule is a header with the type Distinct: the
# value of the header is not compared with a fixed one, it *is* the
# name of the bucket. Every user gets a budget of his own — and the
# budgets live in Redis, so they are shared between the replicas.
#
# That is the third axis of the rate limit of Envoy Gateway: where the
# bucket lives (local: in the memory of the proxy, global: in Redis)
# and how coarse it is (one bucket for the whole rule, or one bucket
# per value of a selector). T47 is local and coarse, T78 is global and
# coarse, this one is global and fine.
#
# The case spends the budget of one user on one replica, asks the
# other replica about the same user (it has to be refused — the bucket
# is shared), and then asks about a second user (it has to be served:
# the budget of the first user is not his).
case_global_rate_limit_per_user() {
    local ns pods pod_a pod_b port_a port_b headers code i
    local -a pod_list

    ns="$(envoy_proxy_namespace "${POC_GLOBAL_GATEWAY}")" || {
        echo "no envoy pods found"; return 1; }
    pods="$(kubectl -n "$ns" get pods \
        -l "gateway.envoyproxy.io/owning-gateway-name=${POC_GLOBAL_GATEWAY}" \
        -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)"
    read -r -a pod_list <<<"${pods}"
    if [ "${#pod_list[@]}" -lt 2 ]; then
        echo "the global rate limit needs two replicas, got ${#pod_list[@]}"
        return 1
    fi
    pod_a="${pod_list[0]}"
    pod_b="${pod_list[1]}"

    # Both port-forwards are open at the same time: the requests have
    # to follow each other closely, or the bucket could refill in
    # between.
    port_a="$(replica_forward_start "${POC_GLOBAL_GATEWAY}" "${pod_a}" "${POC_GLOBAL_PORT}")" || {
        replica_forward_stop; return 1; }
    port_b="$(replica_forward_start "${POC_GLOBAL_GATEWAY}" "${pod_b}" "${POC_GLOBAL_PORT}")" || {
        replica_forward_stop; return 1; }

    # The budget of the user is two requests: both of them go to the
    # first replica.
    for i in 1 2; do
        headers="$(replica_request "${port_a}" "/per-user-ratelimit" "x-poc-user: alice")"
        code="${headers##*$'\n'}"
        echo "alice, replica ${pod_a}, request ${i}: ${code}"
        if [ "${code}" != "200" ]; then
            echo "expected 200, got ${code}"
            echo "${headers}"
            replica_forward_stop
            return 1
        fi
    done

    # The second replica has an empty counter of its own — but the
    # bucket of the user is in Redis and it is spent, so the request
    # has to be refused.
    headers="$(replica_request "${port_b}" "/per-user-ratelimit" "x-poc-user: alice")"
    code="${headers##*$'\n'}"
    echo "alice, replica ${pod_b}: ${code}"
    if [ "${code}" != "429" ]; then
        echo "expected 429 — either the bucket of the user is not shared between the replicas or the rate limit service is not working"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi
    if ! grep -qiE "^x-ratelimit-remaining: 0([^0-9]|$)" <<<"${headers}"; then
        echo "the refusal does not report an exhausted budget"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi

    # The bucket of alice is hers alone: the second user has a budget
    # of his own, and the first request of it has to be served — even
    # though the budget of alice is spent.
    headers="$(replica_request "${port_b}" "/per-user-ratelimit" "x-poc-user: bob")"
    code="${headers##*$'\n'}"
    echo "bob, replica ${pod_b}: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200 — the budget of alice must not be the budget of bob"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi
    # One of the two requests is left in the bucket of *bob* — not in
    # the exhausted one of alice.
    if ! grep -qiE "^x-ratelimit-remaining: 1([^0-9]|$)" <<<"${headers}"; then
        echo "the served request does not report the remaining budget of the user"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi

    # The bucket of bob is in Redis as well, so it is shared too: the
    # second request of bob is the last one of his budget, and it is
    # served — by the other replica. The third one has to be refused.
    headers="$(replica_request "${port_a}" "/per-user-ratelimit" "x-poc-user: bob")"
    code="${headers##*$'\n'}"
    echo "bob, replica ${pod_a}, request 2: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200, got ${code}"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi
    headers="$(replica_request "${port_a}" "/per-user-ratelimit" "x-poc-user: bob")"
    code="${headers##*$'\n'}"
    echo "bob, replica ${pod_a}, request 3: ${code}"
    if [ "${code}" != "429" ]; then
        echo "expected 429 — the budget of bob is not shared between the replicas"
        echo "${headers}"
        replica_forward_stop
        return 1
    fi

    # A request without the user header has no bucket at all: the
    # selector does not match it, so it is neither counted nor
    # limited.
    headers="$(replica_request "${port_a}" "/per-user-ratelimit")"
    code="${headers##*$'\n'}"
    echo "without the user header, replica ${pod_a}: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200 for a request that does not match the selector, got ${code}"
        replica_forward_stop
        return 1
    fi

    replica_forward_stop
    echo "every user has a bucket of his own, and the buckets are shared between the replicas"
}

# How much of a request body the gateway may buffer.
#
# The limit is 1 KiB, the body of the case is 2 KiB. On the route with
# the default mode (BufferAndLimit) the gateway buffers the whole body
# itself, so the limit is a maximum body size and a body that is too
# large is refused with 413. On the route with LimitOnly the limit is
# only the cap of the buffer: nothing in the filter chain buffers the
# body, so it is streamed upstream and gets through.
case_request_buffer() {
    local url big code

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # A body that is larger than the limit: 2 KiB against 1 KiB.
    big="$(printf 'a%.0s' {1..2048})"

    # The default mode: the gateway buffers the body itself.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' \
        --data-binary "${big}" "${url}/buffer-and-limit" 2>/dev/null)"
    echo "2 KiB body on the buffering route: ${code}"
    if [ "${code}" != "413" ]; then
        echo "expected 413 for a body that is larger than the buffer limit, got ${code}"
        return 1
    fi

    # A small body goes through — the limit is not a "no body" rule.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' \
        --data-binary "small" "${url}/buffer-and-limit" 2>/dev/null)"
    echo "small body on the buffering route: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200 for a small body, got ${code}"
        return 1
    fi

    # The same body on the route that only raises the limit: the body
    # is streamed upstream, so it gets through.
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -o /dev/null -w '%{http_code}' \
        --data-binary "${big}" "${url}/buffer-limit-only" 2>/dev/null)"
    echo "2 KiB body on the LimitOnly route: ${code}"
    if [ "${code}" != "200" ]; then
        echo "expected 200 on the LimitOnly route — nothing buffers the body there, got ${code}"
        return 1
    fi

    echo "the buffering route refused the big body, the LimitOnly route let it through"
}

# The order of the filters in the chain (EnvoyProxy.spec.filterOrder).
#
# The default order puts the fault filter in front of the CORS filter,
# so a request that carries both policies is aborted before the CORS
# filter can answer the preflight request. The Gateway of this case
# moves the CORS filter in front of the fault filter — the preflight is
# answered, and a real request still hits the injected fault.
#
# The contrast is the same pair of policies on the main Gateway, where
# the order is the default one: there the preflight is aborted.
case_filter_order() {
    local url_default url_reordered headers chain cors_at fault_at

    url_default="$(gateway_service_url_for "${POC_GATEWAY}")" || {
        echo "gateway service not found"; return 1; }
    url_reordered="$(gateway_service_url_for "${POC_FILTERORDER_GATEWAY}" "${POC_FILTERORDER_PORT}")" || {
        echo "gateway service not found"; return 1; }

    # The default order: the fault filter runs first and aborts the
    # preflight request.
    headers="$(gw_response_headers "${url_default}/filter-order-default" -X OPTIONS \
        -H "Origin: https://poc.example.com" \
        -H "Access-Control-Request-Method: GET")"
    echo "default order, preflight: $(head -1 <<<"${headers}")"
    if ! grep -qi '^HTTP/.* 503' <<<"${headers}"; then
        echo "expected 503 — the fault filter does not run before the CORS filter"
        echo "${headers}" | head -5
        return 1
    fi

    # The reordered chain: the CORS filter answers the preflight.
    headers="$(gw_response_headers "${url_reordered}/filter-order" -X OPTIONS \
        -H "Origin: https://poc.example.com" \
        -H "Access-Control-Request-Method: GET")"
    echo "reordered chain, preflight: $(head -1 <<<"${headers}")"
    if ! grep -qi '^HTTP/.* 200' <<<"${headers}"; then
        echo "expected 200 — the CORS filter does not answer the preflight"
        echo "${headers}" | head -5
        return 1
    fi
    if ! grep -qi "^access-control-allow-origin: https://poc.example.com" <<<"${headers}"; then
        echo "the preflight response carries no Access-Control-Allow-Origin"
        echo "${headers}" | head -5
        return 1
    fi

    # A real request still hits the injected fault: only the order
    # changed, not the policies.
    headers="$(gw_response_headers "${url_reordered}/filter-order")"
    echo "reordered chain, plain request: $(head -1 <<<"${headers}")"
    if ! grep -qi '^HTTP/.* 503' <<<"${headers}"; then
        echo "expected 503 — the injected fault does not fire any more"
        echo "${headers}" | head -5
        return 1
    fi

    # The chain itself: the CORS filter is in front of the fault filter
    # in the reordered proxy, and behind it in the main one.
    chain="$(envoy_longest_filter_chain "${POC_FILTERORDER_GATEWAY}")"
    if [ -z "${chain}" ]; then
        echo "the config dump of the reordered gateway could not be read"
        return 1
    fi
    echo "reordered chain: ${chain}"
    cors_at="$(filter_position "${chain}" "envoy.filters.http.cors")"
    fault_at="$(filter_position "${chain}" "envoy.filters.http.fault")"
    if [ -z "${cors_at}" ] || [ -z "${fault_at}" ] || [ "${cors_at}" -ge "${fault_at}" ]; then
        echo "the CORS filter does not run before the fault filter"
        return 1
    fi
    chain="$(envoy_longest_filter_chain "${POC_GATEWAY}")"
    if [ -z "${chain}" ]; then
        echo "the config dump of the main gateway could not be read"
        return 1
    fi
    echo "default chain: ${chain}"
    cors_at="$(filter_position "${chain}" "envoy.filters.http.cors")"
    fault_at="$(filter_position "${chain}" "envoy.filters.http.fault")"
    if [ -z "${cors_at}" ] || [ -z "${fault_at}" ] || [ "${fault_at}" -ge "${cors_at}" ]; then
        echo "the fault filter does not run before the CORS filter"
        return 1
    fi

    echo "the CORS filter answers the preflight only when it runs before the fault filter"
}

# How strictly the Lua scripts are validated (EnvoyProxy.spec.lua).
#
# Strict is the default: the control plane *runs* the script in a
# sandbox, and a script that uses one of the functions the sandbox
# takes away is refused there — it never reaches the proxy, so the
# proxy has no Lua filter at all. InsecureSyntax only looks at the
# syntax: the same script goes straight to the proxy and runs there.
case_lua_validation() {
    local url_strict url_insecure headers chains accepted reason message

    url_strict="$(gateway_service_url_for "${POC_LUA_STRICT_GATEWAY}" "${POC_LUA_STRICT_PORT}")" || {
        echo "gateway service not found"; return 1; }
    url_insecure="$(gateway_service_url_for "${POC_LUA_INSECURE_GATEWAY}" "${POC_LUA_INSECURE_PORT}")" || {
        echo "gateway service not found"; return 1; }

    # The status of the policy is where the control plane says what it
    # made of the script.
    accepted="$(envoy_extension_policy_accepted eg-poc-lua-strict status)"
    reason="$(envoy_extension_policy_accepted eg-poc-lua-strict reason)"
    message="$(envoy_extension_policy_accepted eg-poc-lua-strict message)"
    echo "strict policy: Accepted=${accepted} reason=${reason}"
    echo "  ${message}"
    if [ "${accepted}" != "False" ] || [ "${reason}" != "Invalid" ]; then
        echo "the strict policy was accepted — the script was not refused"
        return 1
    fi
    accepted="$(envoy_extension_policy_accepted eg-poc-lua-insecure status)"
    echo "insecure policy: Accepted=${accepted}"
    if [ "${accepted}" != "True" ]; then
        echo "the insecure policy was not accepted"
        return 1
    fi

    # Strict: the script was refused by the control plane, so the
    # proxy has no Lua filter at all.
    #
    # The chains are looked at one by one: the bootstrap of the proxy
    # lists every filter the build knows about — the Lua filter is
    # among them, whether the Gateway uses it or not.
    chains="$(envoy_http_filter_chains "${POC_LUA_STRICT_GATEWAY}")"
    if [ -z "${chains}" ]; then
        echo "the config dump of the strict gateway could not be read"
        return 1
    fi
    if grep -q "envoy.filters.http.lua" <<<"${chains}"; then
        echo "the strict proxy runs a Lua filter — the script was not refused"
        echo "${chains}" | head -3
        return 1
    fi
    # The route the refused policy hangs on answers 500: Envoy Gateway
    # does not serve a route whose policy is invalid, it answers the
    # request itself (the config dump shows a direct_response).
    headers="$(gw_response_headers "${url_strict}/lua-strict")"
    echo "strict gateway: $(head -1 <<<"${headers}")"
    if ! grep -qi '^HTTP/.* 500' <<<"${headers}"; then
        echo "expected 500 — the route with the refused policy is not served"
        echo "${headers}" | head -5
        return 1
    fi
    if grep -qi "^x-poc-lua-probe:" <<<"${headers}"; then
        echo "the script ran even though the strict validation should have refused it"
        echo "${headers}" | head -5
        return 1
    fi

    # InsecureSyntax: the script went straight to the proxy and ran.
    chains="$(envoy_http_filter_chains "${POC_LUA_INSECURE_GATEWAY}")"
    if [ -z "${chains}" ]; then
        echo "the config dump of the insecure gateway could not be read"
        return 1
    fi
    if ! grep -q "envoy.filters.http.lua" <<<"${chains}"; then
        echo "the insecure proxy has no Lua filter — the script did not reach it"
        echo "${chains}" | head -3
        return 1
    fi
    headers="$(gw_response_headers "${url_insecure}/lua-insecure")"
    echo "insecure gateway: $(head -1 <<<"${headers}")"
    if ! grep -qi '^HTTP/.* 200' <<<"${headers}"; then
        echo "expected 200 on the insecure route"
        echo "${headers}" | head -5
        return 1
    fi
    if ! grep -qi "^x-poc-lua-probe:" <<<"${headers}"; then
        echo "the script did not run in the proxy"
        echo "${headers}" | head -5
        return 1
    fi

    echo "the strict validation refused the script, the insecure one let it through"
}

# Fault injection — practising for failures without causing them.
#
# One route is delayed by two seconds, the other is aborted with 503
# before it ever reaches the backend. nginx has no equivalent: there
# you have to break the backend for real.
case_fault_injection() {
    local url out code elapsed
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 20 -o /dev/null -w '%{http_code} %{time_total}' \
        "${url}/fault-delay" 2>/dev/null)"
    code="${out%% *}"
    elapsed="${out##* }"
    echo "delayed request: ${code} in ${elapsed}s"
    if [ "$code" != "200" ]; then
        echo "expected 200 from the delayed route, got ${code}"
        return 1
    fi
    # The injected delay is two seconds; a wide margin still catches
    # "the delay did not happen at all".
    if ! awk "BEGIN{exit !(${elapsed} > 1.5)}"; then
        echo "the injected delay did not show up (${elapsed}s)"
        return 1
    fi

    gw_request "${url}/fault-abort" || true
    if [ "$REQ_CODE" != "503" ]; then
        echo "expected 503 from the aborted route, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if grep -q "backend-v1" <<<"$REQ_BODY"; then
        echo "the aborted request still reached the backend: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "the injected delay and abort both took effect"
}

# Client IP detection — nginx's `set_real_ip_from` counterpart.
#
# Behind a proxy the TCP peer is not the client; the client is in the
# X-Forwarded-For header. The policy trusts one hop of it and stops
# the gateway from appending its own view of the peer address.
#
# The request carries a two-address XFF, as if a proxy had added one:
#
#     X-Forwarded-For: 198.51.100.1, 203.0.113.7
#
# The backend must see the untrusted part, and *not* the address of
# the client pod — that address is what the gateway appends when the
# policy is not there.
case_client_ip_detection() {
    local url body client_ip
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    client_ip="$(kubectl -n "$POC_NAMESPACE" get pod "$POC_CLIENT" \
        -o jsonpath='{.status.podIP}' 2>/dev/null)"
    if [ -z "${client_ip}" ]; then
        echo "could not determine the client pod address"
        return 1
    fi

    gw_request "${url}/headers" \
        -H 'X-Forwarded-For: 198.51.100.1, 203.0.113.7' || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    echo "backend saw: $(printf '%s' "${body}" | head -1)"

    if ! grep -q "xff=198.51.100.1" <<<"${body}"; then
        echo "the forwarded-for header did not reach the backend: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    if grep -q "${client_ip}" <<<"${body}"; then
        echo "the gateway appended its own address to the forwarded-for header"
        return 1
    fi
    echo "the client address was taken from the forwarded-for header, and nothing was appended"
}

# Path normalization — nginx's `merge_slashes` counterpart, plus the
# handling of escaped slashes.
#
# A path like /a//b or /a%2Fb is the classic disagreement between the
# router and the application: some frameworks decode %2F into a slash
# and route differently than the gateway did. The policy rejects the
# escaped form outright; the adjacent slashes are merged (the default).
case_path_normalization() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # An escaped slash is rejected before it reaches the backend.
    gw_request "${url}/a%2Fb" || true
    if [ "$REQ_CODE" != "400" ]; then
        echo "expected 400 for a path with an escaped slash, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # Adjacent slashes are merged: the backend sees one slash. The path
    # has to match a route, so it is built on top of an existing one.
    gw_request "${url}/headers//x" --path-as-is || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a path with adjacent slashes, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "path=/headers/x" <<<"${body}"; then
        echo "the backend did not see a normalized path: $(printf '%s' "${body}" | head -1)"
        return 1
    fi
    echo "the escaped slash was rejected and the adjacent slashes were merged"
}

# A Wasm extension in the data plane.
#
# The plugin runs in its own sandbox and marks the response. That the
# header is there at all means the module was fetched, verified against
# its sha256 and executed.
case_wasm_extension() {
    local url headers
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    headers="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 20 -D - -o /dev/null "${url}/wasm" 2>/dev/null)"
    echo "response headers: $(printf '%s' "${headers}" | grep -i '^x-wasm-custom' | tr -d '\r')"
    if ! printf '%s' "${headers}" | grep -qi "^x-wasm-custom: FOO"; then
        echo "the response carries no marker from the Wasm plugin"
        return 1
    fi
    echo "the Wasm plugin ran and marked the response"
}

# Response compression — nginx's `gzip` counterpart.
#
# The gateway compresses the answer, but only for a client that says
# it can handle it. curl decompresses on the fly, so --raw is needed
# to see the Content-Encoding header at all.
case_response_compression() {
    local url headers
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    headers="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --raw --max-time 15 -D - -o /dev/null \
        -H 'Accept-Encoding: gzip' "${url}/compress" 2>/dev/null)"
    echo "with Accept-Encoding: $(printf '%s' "${headers}" | grep -i '^content-encoding' | tr -d '\r')"
    if ! printf '%s' "${headers}" | grep -qi "^content-encoding: gzip"; then
        echo "the response was not compressed"
        return 1
    fi

    # Without the header the client does not want gzip — and gets none.
    headers="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --raw --max-time 15 -D - -o /dev/null \
        -H 'Accept-Encoding: identity' "${url}/compress" 2>/dev/null)"
    if printf '%s' "${headers}" | grep -qi "^content-encoding: gzip"; then
        echo "the response was compressed although the client did not ask for it"
        return 1
    fi
    echo "the response was compressed only for a client that accepts gzip"
}

# Bandwidth limit — nginx's `limit_rate` counterpart.
#
# The same backend is reachable with and without the limit, so the
# comparison says something: the limit is what makes the difference.
case_bandwidth_limit() {
    local url slow fast
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The echo backend reflects the probe header, so a 4 KiB header
    # makes for a 4 KiB answer — and the answer is what the limit
    # throttles (1 KiB/s → about four seconds).
    local req='curl -sS --max-time 60 -o /dev/null -w "%{time_total}" -H "x-probe: $(yes x | head -c 4096 | tr -d "\n")"'
    fast="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        sh -c "${req} ${url}/bandwidth-free" 2>/dev/null)"
    slow="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        sh -c "${req} ${url}/bandwidth" 2>/dev/null)"
    echo "without the limit: ${fast}s, with the limit: ${slow}s"

    if ! awk "BEGIN{exit !(${slow} > ${fast} * 5 + 0.5)}"; then
        echo "the throttled response was not noticeably slower"
        return 1
    fi
    echo "the response was throttled to the configured rate"
}

# Session persistence — the sticky-session counterpart.
#
# Ten requests with the same cookie must all end up on the same
# backend. A plain load balancer would spread them over the two
# replicas, so the assertion is about the *stickiness*, not about luck.
case_session_persistence() {
    local url body pod first="" i
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The session cookie is issued by the gateway: its value holds the
    # address of the backend that served the request, so the client has
    # to send it back. curl's cookie jar does that.
    for i in $(seq 1 10); do
        body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 10 -c /tmp/poc-jar -b /tmp/poc-jar \
            "${url}/sticky" 2>/dev/null)"
        pod="$(printf '%s' "$body" | jq -r '.pod // empty' 2>/dev/null)"
        if [ -z "$pod" ]; then
            echo "the backend did not report which replica served the request: ${body}"
            return 1
        fi
        if [ -z "$first" ]; then
            first="$pod"
        elif [ "$pod" != "$first" ]; then
            echo "the session moved from ${first} to ${pod} on request ${i}"
            return 1
        fi
    done
    echo "ten requests with the same cookie all reached ${first}"
    echo "the session stuck to one backend"
}

# Traffic mirroring — nginx's `mirror` module counterpart.
#
# The request is served by the normal backend and a copy of it goes to
# the mirror backend. The copy's response is discarded, so the proof
# that the mirroring happened is Envoy's own counter for the mirror
# cluster — which lives on whichever replica served the request, hence
# the lookup across all of them.
case_request_mirror() {
    local url mirrored
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/mirror" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /mirror, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    mirrored="$(envoy_admin_all_pods "/stats" "mirror.*upstream_rq_total" |
        awk -F': ' '{sum += $2} END {print sum + 0}')"
    echo "the mirror cluster served ${mirrored} request(s)"
    if [ "${mirrored}" -lt 1 ]; then
        echo "no request was mirrored"
        return 1
    fi
    echo "the request was served and mirrored to the second backend"
}

# Credential injection — the gateway adds a credential to the request.
#
# The client does not send the header at all; the backend sees it
# anyway, because the gateway put it there.
case_credential_injection() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/inject" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /inject, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    echo "backend saw: $(printf '%s' "${body}" | head -1)"

    if ! grep -q "injected=" <<<"${body}"; then
        echo "the backend saw no injected header at all"
        return 1
    fi
    if grep -q "injected= " <<<"${body}" || grep -q "injected=\\n" <<<"${body}"; then
        echo "the injected header is empty"
        return 1
    fi
    echo "the gateway injected the credential into the request"
}

# gRPC ⇄ JSON transcoding — a REST client talking to a gRPC service.
#
# The client posts JSON, the gateway transcodes it into a gRPC call to
# the backend, and the gRPC answer comes back as JSON. nginx cannot do
# this at all.
case_grpc_json_transcoder() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The transcoder wants both headers: it rejects anything else
    # with 415.
    body="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 15 -X POST \
        -H 'Content-Type: application/json' -H 'Accept: application/json' -d '{}' \
        "${url}/gateway_api_conformance.echo_basic.grpcecho.GrpcEcho/Echo" 2>/dev/null)"
    echo "response: $(printf '%s' "${body}" | head -c 200)"

    if ! grep -q "fullyQualifiedMethod" <<<"${body}"; then
        echo "the response is not the transcoded gRPC answer: $(printf '%s' "${body}" | head -c 200)"
        return 1
    fi
    if ! grep -q "gateway_api_conformance.echo_basic.grpcecho.GrpcEcho/Echo" <<<"${body}"; then
        echo "the transcoder called the wrong method: $(printf '%s' "${body}" | head -c 200)"
        return 1
    fi
    echo "a JSON request was transcoded into gRPC and back"
}

# The PROXY protocol — nginx's `proxy_protocol` counterpart.
#
# The gateway speaks the protocol towards the backend: the backend is
# nginx with `listen ... proxy_protocol` and reads the address back
# out of the header.
#
# What the backend must see is the *client's* address — not the
# gateway's, which is what it would see over a plain connection.
case_proxy_protocol() {
    local url body client_ip
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    client_ip="$(kubectl -n "$POC_NAMESPACE" get pod "$POC_CLIENT" \
        -o jsonpath='{.status.podIP}' 2>/dev/null)"
    if [ -z "${client_ip}" ]; then
        echo "could not determine the client pod address"
        return 1
    fi

    gw_request "${url}/proxy" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /proxy, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    echo "backend saw: $(printf '%s' "${body}" | head -1)"

    if ! grep -q "proxy=${client_ip}" <<<"${body}"; then
        echo "the backend did not get the client address from the PROXY header"
        return 1
    fi
    echo "the client address reached the backend through the PROXY protocol"
}

# Cross-namespace references — the ReferenceGrant.
#
# A route may only reach a backend in another namespace when that
# namespace says so. The grant in eg-poc-shared names one Service; a
# second Service in the same namespace stays off limits.
#
# Both halves are needed: "the granted one works" alone would also be
# true if Envoy Gateway did not check at all, and "the other one is
# rejected" alone would not show that the reference itself is valid.
case_reference_grant() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # Granted: the route is accepted and the request reaches the
    # backend in the other namespace.
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_ROUTE_SHARED}" 30 || return 1
    gw_request "${url}/shared" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /shared, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "shared-backend" <<<"${body}"; then
        echo "the request did not reach the shared backend: $(printf '%s' "${body}" | head -1)"
        return 1
    fi

    # Not granted: the same kind of reference is rejected, and the
    # route says so.
    wait_for_route_refs_rejected "${POC_NAMESPACE}" "${POC_ROUTE_SHARED_DENIED}" 30 || return 1
    echo "the cross-namespace reference worked with the grant and was rejected without one"
}

# Wait until a route reports ResolvedRefs=False — the reference was
# refused.
wait_for_route_refs_rejected() {
    local ns="$1" name="$2" timeout="${3:-30}" i
    for i in $(seq 1 "$timeout"); do
        if kubectl -n "$ns" get httproute "$name" -o json 2>/dev/null |
            jq -e '[.status.parents[]?.conditions[]? |
                    select(.type == "ResolvedRefs" and .status == "False")] | length > 0' \
            >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    echo "HTTPRoute/${name} never reported ResolvedRefs=False"
    kubectl -n "$ns" get httproute "$name" -o json 2>/dev/null |
        jq -c '[.status.parents[]?.conditions[]? | {type, status, reason, message}]' 2>/dev/null
    return 1
}

# A TCP payload must round-trip through Envoy unchanged.
#
# The backend answers with "<pod-name>\n" followed by the echoed
# payload, so the response proves two things at once: the bytes made it
# through the L4 proxy untouched, and the request was served by a
# concrete backend replica.
case_tcp_proxy_routing() {
    local url marker out pod
    url="$(tcp_gateway_address)" || { echo "gateway service not found"; return 1; }
    marker="poc-tcp-$$"

    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
        sh -c "printf '%s\n' '${marker}' | socat -T5 - TCP:${url}" 2>/dev/null)"
    echo "response: $(printf '%s' "$out" | tr '\n' '|')"

    if ! grep -q "$marker" <<<"$out"; then
        echo "the payload was not echoed back"
        return 1
    fi
    pod="$(printf '%s' "$out" | head -1)"
    if [ -z "$pod" ]; then
        echo "the response carries no backend identity"
        return 1
    fi
    echo "payload round-tripped through Envoy, served by ${pod}"
}

# Count the distinct endpoints Envoy knows for a route's cluster.
#
# The admin endpoint is read in its text form: one line per endpoint,
# "<cluster>::<address>:<port>::...". The JSON form of /clusters is the
# envoy.admin.v3.Clusters message — {"cluster_statuses": [...]}, an
# object wrapping an array, easy to mis-parse — and the text form is
# stable across Envoy versions.
#
# Usage: envoy_cluster_endpoint_count <admin-output> <cluster-prefix>
envoy_cluster_endpoint_count() {
    local text="$1" prefix="$2"
    grep -oE "^${prefix}/rule/[^:]*::[0-9.]+:[0-9]+" <<<"$text" | sort -u | wc -l
}

# Envoy must have programmed an L4 cluster for the TCPRoute with the
# backend replicas as endpoints — that is the load balancing setup.
#
# The cluster name follows Envoy Gateway's scheme
# <route kind>/<namespace>/<route>/rule/<index>.
case_tcp_cluster_endpoints() {
    local out prefix hosts
    out="$(envoy_admin_get "/clusters" 19001)" || return 1

    prefix="tcproute/${POC_NAMESPACE}/${POC_ROUTE_TCP}"
    hosts="$(envoy_cluster_endpoint_count "$out" "$prefix")"
    echo "cluster ${prefix}/rule/* has ${hosts} endpoint(s)"
    grep -m4 -E "^${prefix}/rule/" <<<"$out" | sed 's/^/    /'

    if [ "${hosts:-0}" -lt 2 ]; then
        echo "expected the cluster to know both backend replicas"
        echo "clusters in Envoy:"
        grep -oE "^[a-z]+/[a-z0-9./-]+::" <<<"$out" | sort -u | sed 's/^/    /' | head -20
        return 1
    fi
    echo "TCP cluster is programmed with both replicas"
}

# The TCP listener must also be reachable from outside the cluster,
# through the k3s ServiceLB host port.
case_tcp_external_access() {
    local addr marker out pod
    addr="$(gateway_address "$POC_GATEWAY")" || {
        echo "no load balancer address available"
        return 1
    }
    marker="poc-tcp-ext-$$"

    # bash's /dev/tcp keeps the runner free of extra tooling.
    if ! exec 3<>"/dev/tcp/${addr}/${POC_TCP_PORT}" 2>/dev/null; then
        echo "cannot connect to ${addr}:${POC_TCP_PORT}"
        return 1
    fi
    printf '%s\n' "$marker" >&3
    # The server keeps the connection open, so read the two lines we
    # expect and let the timeout cut the rest.
    out="$(timeout 10 cat <&3 | head -2)"
    exec 3<&- 2>/dev/null || true

    echo "response: $(printf '%s' "$out" | tr '\n' '|')"
    if ! grep -q "$marker" <<<"$out"; then
        echo "the payload was not echoed back over the external path"
        return 1
    fi
    pod="$(printf '%s' "$out" | head -1)"
    echo "payload round-tripped from outside the cluster, served by ${pod}"
}

# ---------------------------------------------------------------------------
# gRPC / TLS cases
# ---------------------------------------------------------------------------

# A gRPC call must be routed to the gRPC backend.
#
# grpcurl is used as the client: the conformance echo server registers
# the gRPC server reflection service, so no .proto file is needed. The
# image is distroless (no shell), so it runs as a one-shot pod instead
# of a long-lived client container.
#
# The pod is created, waited for and then read with `kubectl logs`
# rather than `kubectl run --rm -i`: with --rm, kubectl's own
# "pod deleted" notice lands in the same stream as the pod's output,
# and a failing call would be indistinguishable from an empty one.
case_grpc_route() {
    local ref host pod_v1 pod_v2 out phase
    ref="$(envoy_service_ref "$POC_GATEWAY")" || { echo "gateway service not found"; return 1; }
    host="${ref#*/}.${ref%%/*}.svc.cluster.local"

    pod_v1="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-grpc-v1 \
        -o jsonpath='{.items[0].metadata.name}')"
    pod_v2="$(kubectl -n "$POC_NAMESPACE" get pod -l app=echo-grpc-v2 \
        -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$pod_v1" ] && [ -n "$pod_v2" ] || { echo "no gRPC backend pods found"; return 1; }

    kubectl -n "$POC_NAMESPACE" delete pod "$POC_GRPC_PROBE" --ignore-not-found >/dev/null 2>&1
    kubectl -n "$POC_NAMESPACE" run "$POC_GRPC_PROBE" --restart=Never \
        --image="$POC_GRPC_IMAGE" -- \
        -plaintext -d '{}' "${host}:${POC_GRPC_PORT}" \
        gateway_api_conformance.echo_basic.grpcecho.GrpcEcho/Echo >/dev/null 2>&1 || {
        echo "could not start the grpcurl probe pod"
        return 1
    }

    # Wait for the probe to finish (either way).
    local i
    for i in $(seq 1 30); do
        phase="$(kubectl -n "$POC_NAMESPACE" get pod "$POC_GRPC_PROBE" \
            -o jsonpath='{.status.phase}' 2>/dev/null)"
        case "$phase" in
            Succeeded|Failed) break ;;
        esac
        sleep 2
    done

    out="$(kubectl -n "$POC_NAMESPACE" logs "$POC_GRPC_PROBE" 2>&1)"
    kubectl -n "$POC_NAMESPACE" delete pod "$POC_GRPC_PROBE" --ignore-not-found >/dev/null 2>&1

    echo "phase=${phase} response: $(printf '%s' "$out" | head -5 | tr '\n' '|')"

    if [ "$phase" != "Succeeded" ]; then
        echo "the grpcurl probe pod did not succeed"
        return 1
    fi
    if [ -z "$out" ]; then
        echo "the gRPC call returned nothing"
        return 1
    fi
    # The method-matched rule must have won: the call has to be served
    # by v1, not by the backend of the catch-all rule.
    if ! grep -q "$pod_v1" <<<"$out"; then
        echo "the response does not mention ${pod_v1} (the method-matched backend)"
        return 1
    fi
    if grep -q "$pod_v2" <<<"$out"; then
        echo "the response mentions ${pod_v2} — the catch-all rule matched instead"
        return 1
    fi
    echo "gRPC call routed to ${pod_v1} by the method-matched rule"
}

# TLS passthrough: Envoy routes on the SNI and forwards the encrypted
# stream to the backend, which terminates TLS itself.
#
# curl --resolve pins the SNI to the route's hostname while still
# connecting to the gateway's ClusterIP.
case_tls_passthrough() {
    local ref host ip out
    ref="$(envoy_service_ref "$POC_GATEWAY")" || { echo "gateway service not found"; return 1; }
    host="${ref#*/}.${ref%%/*}.svc.cluster.local"
    # Connect to the in-cluster ClusterIP, not to the gateway's status
    # address: on k3s that address is the node IP behind the
    # ServiceLB, so it adds a host-port mapping between the client and
    # Envoy. The external path is already covered by the TCP case; this
    # one is about the passthrough itself.
    ip="$(kubectl -n "${ref%%/*}" get svc "${ref#*/}" -o jsonpath='{.spec.clusterIP}')"
    [ -n "$ip" ] || { echo "the gateway service has no ClusterIP"; return 1; }

    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS -k --max-time 15 \
        --resolve "${POC_TLS_HOSTNAME}:${POC_TLS_PORT}:${ip}" \
        "https://${POC_TLS_HOSTNAME}:${POC_TLS_PORT}/tls-check" 2>&1)"
    echo "response: $(printf '%s' "$out" | head -c 300)"

    if ! grep -q "tls-check" <<<"$out"; then
        echo "the request did not reach the TLS backend"
        # Three things worth knowing when this fails:
        #   1. where the client actually connected
        #   2. whether the backend answers TLS at all (bypassing Envoy)
        #   3. which endpoints the route's cluster resolved to
        echo "--- curl verbose ---"
        kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -v -sS -k --max-time 10 \
            --resolve "${POC_TLS_HOSTNAME}:${POC_TLS_PORT}:${ip}" \
            "https://${POC_TLS_HOSTNAME}:${POC_TLS_PORT}/tls-check" 2>&1 | head -12
        local backend_ip
        backend_ip="$(kubectl -n "$POC_NAMESPACE" get svc echo-tls-passthrough \
            -o jsonpath='{.spec.clusterIP}' 2>/dev/null)"
        if [ -n "$backend_ip" ]; then
            echo "--- direct to the backend, bypassing Envoy ---"
            kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
                curl -sS -k --max-time 10 "https://${backend_ip}:8443/direct" 2>&1 | head -4
        fi
        echo "--- s_client through the gateway ---"
        timeout 10 openssl s_client -connect "${ip}:${POC_TLS_PORT}" \
            -servername "$POC_TLS_HOSTNAME" -brief </dev/null 2>&1 | head -6
        echo "--- cluster endpoints ---"
        envoy_admin_get "/clusters" 2>/dev/null | grep "^tlsroute/" | cut -d: -f1-2
        return 1
    fi
    if ! grep -qi "tls" <<<"$out"; then
        echo "the backend did not report a TLS connection"
        return 1
    fi
    echo "TLS passthrough OK (SNI ${POC_TLS_HOSTNAME})"
}

# ---------------------------------------------------------------------------
# Path rewriting cases
# ---------------------------------------------------------------------------

# The path filter family of Spring Cloud Gateway: RewritePath,
# StripPrefix, PrefixPath, SetPath and StripContextPath.
#
# Gateway API covers the same ground with two different mechanisms:
#
#   * the standard URLRewrite filter (ReplaceFullPath / ReplacePrefixMatch)
#   * Envoy Gateway's own HTTPRouteFilter (ReplaceRegexMatch)
#
# Which one fits depends on what the rewrite has to do — a fixed
# prefix is standard API, anything that depends on the shape of the
# path needs the regex.
#
# All five cases talk to echo-hdr, which reflects the path it was
# called with, so the assertion reads the path *after* the rewrite.

# RewritePath: rewrite the path with a regex and a capture group.
#
#     RewritePath=/api/(?<rest>.*), /v2/${rest}
#
# The standard API has no regex rewrite, so this one goes through
# Envoy Gateway's HTTPRouteFilter (see 61-rewrite-path.yaml).
case_rewrite_path() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/api/users/42" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /api/users/42, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/v2/users/42" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/v2/users/42, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    # The rewrite touches the path only — the query string survives.
    gw_request "${url}/api/users?page=2" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /api/users?page=2, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/v2/users?page=2" <<<"$REQ_BODY"; then
        echo "expected the query string to survive the rewrite, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "the path was rewritten by the regex, the query string was not"
}

# StripPrefix: drop the leading path segments.
#
#     StripPrefix=1
#
# One segment is what the standard filter manages — it replaces the
# prefix it matched. Two segments are not possible that way, because
# the second segment is unknown to the route.
case_strip_prefix() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # One segment, the standard URLRewrite filter.
    gw_request "${url}/strip1/api/users" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /strip1/api/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/api/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/api/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    # Two segments, the regex rewrite.
    gw_request "${url}/strip2/tenant/api/users" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /strip2/tenant/api/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/api/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/api/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "one and two leading segments were stripped"
}

# PrefixPath: put a prefix in front of the path.
#
#     PrefixPath=/api
case_prefix_path() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The SCG semantics: the path is kept, /api goes in front of it.
    gw_request "${url}/pre/users" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /pre/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/api/pre/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/api/pre/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    # The portable variant: the matched prefix is swapped for the
    # backend's own one, the rest of the path is untouched.
    gw_request "${url}/pfx/users" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /pfx/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/api/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/api/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "the path got the backend's prefix in front of it"
}

# SetPath: replace the whole path with a fixed one.
#
#     SetPath=/fixed/path
case_set_path() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # Nothing of the original path survives — not even the part behind
    # the matched prefix.
    gw_request "${url}/set/anything/deep" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /set/anything/deep, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/fixed/path" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/fixed/path, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "the path was replaced as a whole"
}

# StripContextPath: drop the first segment of the path — the context
# path the application is deployed under.
#
#     StripContextPath
#
# The segment goes by position, so the gateway never had to learn its
# name: the route is a catch-all, scoped to one hostname.
case_strip_context_path() {
    local url
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The context path the application is deployed under.
    gw_request "${url}/app/users" -H "Host: ctx.example.com" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /app/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi

    # Another context path — the route does not know its name either.
    gw_request "${url}/tenant/v1/users" -H "Host: ctx.example.com" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for /tenant/v1/users, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "backend saw: $(printf '%s' "$REQ_BODY" | head -1)"
    if ! grep -q "path=/v1/users" <<<"$REQ_BODY"; then
        echo "expected the backend to see path=/v1/users, got: $(printf '%s' "$REQ_BODY" | head -1)"
        return 1
    fi
    echo "the first segment was stripped without the route knowing its name"
}

# ---------------------------------------------------------------------------
# EnvoyPatchPolicy
# ---------------------------------------------------------------------------

# The escape hatch.
#
# Envoy Gateway's own APIs stop short of some Envoy features; the
# EnvoyPatchPolicy patches the *generated xDS* directly, with JSON Patch
# semantics. The patch here adds a response header to the route
# configuration of the `patch` listener — a listener this case owns.
#
# Three things are asserted:
#
#   1. the policy is Programmed — the patch was found and applied
#   2. the patched listener answers with the patched header
#   3. the main listener does *not* have it — the patch hit one xDS
#      resource, not all of them
case_envoy_patch_policy() {
    local url main_url headers main_headers body
    url="$(gateway_service_url_port "${POC_PATCH_PORT}")" || { echo "gateway service not found"; return 1; }
    main_url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The status of the policy says more than the response header: a
    # patch that names an xDS resource that does not exist is reported
    # as ResourceNotFound, not as an error.
    wait_for_envoypatchpolicy_programmed "${POC_NAMESPACE}" "${POC_PATCH_POLICY}" 60 || {
        kubectl -n "${POC_NAMESPACE}" get envoypatchpolicy "${POC_PATCH_POLICY}" -o yaml | sed -n '/^status:/,$p'
        echo "the EnvoyPatchPolicy never became Programmed — is the extension API enabled?"
        echo "  (helm install: --set config.envoyGateway.extensionApis.enableEnvoyPatchPolicy=true)"
        return 1
    }

    headers="$(gw_response_headers "${url}/patch")"
    echo "--- response headers of the patched listener ---"
    printf '%s\n' "${headers}" | head -15
    if ! grep -qi '^HTTP/.* 200' <<<"${headers}"; then
        echo "expected 200 on the patch listener, got: $(head -1 <<<"${headers}")"
        return 1
    fi
    if ! grep -qi '^x-poc-patch-policy: *applied' <<<"${headers}"; then
        echo "the response has no x-poc-patch-policy header — the xDS patch did not take effect"
        return 1
    fi

    # The request really went through the gateway ...
    body="$(gw_request "${url}/patch" >/dev/null 2>&1; printf '%s' "${REQ_BODY}")"
    if ! grep -q "backend-v1" <<<"${body}"; then
        echo "the request did not reach the backend: $(printf '%s' "${body}" | head -1)"
        return 1
    fi

    # ... and the patch stayed where it was put: the main listener has a
    # route configuration of its own, and it must not have grown the
    # header.
    main_headers="$(gw_response_headers "${main_url}/v1")"
    if grep -qi '^x-poc-patch-policy:' <<<"${main_headers}"; then
        echo "the main listener has the patched header too — the patch was not scoped to one xDS resource"
        return 1
    fi
    echo "the xDS patch added the header on the patched listener only"
}

# ---------------------------------------------------------------------------
# SDS certificate reference
# ---------------------------------------------------------------------------

# The fingerprint of a certificate, read from a PEM on stdin.
#
# openssl prints "sha256 Fingerprint=AB:CD:..."; only the part behind
# the "=" is the fingerprint, and it has to be compared in one spelling.
_cert_fingerprint_of_pem() {
    openssl x509 -noout -fingerprint -sha256 2>/dev/null \
        | sed 's/^.*=//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]'
}

# The fingerprint of the certificate Envoy presents on the SDS listener.
#
# The handshake goes through a port-forward to the proxy Service: the
# runner has no route into the cluster, and the Service of this proxy
# fleet is a ClusterIP.
#
# Usage: presented_cert_fingerprint <local-port>
presented_cert_fingerprint() {
    local port="$1" ref ns svc pf_pid fp i
    ref="$(envoy_service_ref "$POC_SDS_GATEWAY")" || return 1
    ns="${ref%%/*}"
    svc="${ref#*/}"

    kubectl -n "$ns" port-forward "svc/${svc}" "${port}:${POC_SDS_PORT}" >/dev/null 2>&1 &
    pf_pid=$!
    # Wait for the forward to accept connections instead of guessing
    # with a fixed sleep.
    for i in $(seq 1 30); do
        # The probe runs in a subshell: bash reports a refused
        # connection itself, and that message would show up in the log
        # every time — the port-forward is simply not up yet.
        if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
            break
        fi
        sleep 1
    done

    fp="$(timeout 20 openssl s_client -connect "127.0.0.1:${port}" \
            -servername "${POC_SDS_SERVERNAME}" </dev/null 2>/dev/null \
        | _cert_fingerprint_of_pem)"

    kill "$pf_pid" >/dev/null 2>&1 || true
    wait "$pf_pid" >/dev/null 2>&1 || true

    [ -n "$fp" ] || return 1
    printf '%s\n' "${fp}"
}

# The fingerprint of the certificate the SDS server holds — the file it
# writes next to its socket.
served_cert_fingerprint() {
    local ref ns pod
    ref="$(envoy_pod_ref "$POC_SDS_GATEWAY")" || return 1
    ns="${ref%%/*}"
    pod="${ref#*/}"
    kubectl -n "$ns" exec "$pod" -c sds-server -- cat /var/run/poc-sds/tls.crt 2>/dev/null \
        | _cert_fingerprint_of_pem
}

# The UID of the Envoy pod of the SDS gateway — it changes when the pod
# is replaced.
sds_envoy_pod_uid() {
    local ns
    ns="$(envoy_proxy_namespace "$POC_SDS_GATEWAY")" || return 1
    kubectl -n "$ns" get pods -l gateway.envoyproxy.io/owning-gateway-name="$POC_SDS_GATEWAY" \
        -o jsonpath='{.items[0].metadata.uid}' 2>/dev/null
}

# The certificate does not come from Kubernetes: Envoy asks an external
# SDS server for it, over a Unix socket, in xDS terms.
#
# Three things are asserted:
#
#   1. the listener serves traffic — the handshake worked and the
#      request reached the backend
#   2. the certificate Envoy presents is the one the SDS server holds
#   3. after a rotation the certificate changes — and the Envoy pod is
#      not replaced for it
#
# The third one is the point of SDS: the certificate can be replaced
# without touching the data plane. (Envoy Gateway's own example server
# reads the certificate once at startup, so the rotation is the reason
# for the server in tests/e2e/gateway/sds-server.)
case_sds_certificate() {
    local url fp_presented fp_served fp_before fp_after pod_before pod_after i

    # The listener only becomes active once Envoy has the certificate
    # from the SDS server.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_SDS_GATEWAY}" 300 || {
        echo "the SDS Gateway was never programmed — is the SDS server running next to Envoy?"
        kubectl -n "${POC_NAMESPACE}" get gateway "${POC_SDS_GATEWAY}" -o yaml | sed -n '/^status:/,$p'
        return 1
    }

    url="$(sds_gateway_service_url)" || { echo "no proxy Service for the SDS gateway"; return 1; }
    echo "the SDS listener is at ${url}"

    # 1. the listener serves traffic
    gw_request "${url}/sds" -k
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the SDS listener, got ${REQ_CODE}: ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "backend-v1" <<<"${REQ_BODY}"; then
        echo "the request did not reach the backend: $(printf '%s' "${REQ_BODY}" | head -1)"
        return 1
    fi
    echo "the listener terminated the handshake and forwarded the request"

    # 2. the certificate Envoy presents is the one the SDS server holds
    fp_presented="$(presented_cert_fingerprint "${POC_SDS_PORT_LOCAL}")" || {
        echo "could not read the certificate from the SDS listener"
        return 1
    }
    fp_served="$(served_cert_fingerprint)" || {
        echo "could not read the certificate from the SDS server"
        return 1
    }
    echo "presented: ${fp_presented}"
    echo "served   : ${fp_served}"
    if [ "${fp_presented}" != "${fp_served}" ]; then
        echo "Envoy presents a certificate the SDS server does not hold"
        return 1
    fi
    echo "Envoy presents exactly the certificate the SDS server holds"

    # 3. the rotation reaches Envoy without a restart
    pod_before="$(sds_envoy_pod_uid)" || { echo "no Envoy pod for the SDS gateway"; return 1; }
    fp_before="${fp_presented}"

    local ref pod
    ref="$(envoy_pod_ref "$POC_SDS_GATEWAY")" || { echo "no Envoy pod for the SDS gateway"; return 1; }
    pod="${ref#*/}"
    echo "asking the SDS server for a new certificate"
    kubectl -n "${ref%%/*}" exec "$pod" -c sds-server -- \
        touch /var/run/poc-sds/rotate || { echo "could not write the rotation marker"; return 1; }

    fp_after=""
    for i in $(seq 1 30); do
        sleep 2
        # Alternate the local port: the previous port-forward was just
        # killed, and its port may need a moment to become free again.
        if [ $((i % 2)) -eq 0 ]; then
            fp_after="$(presented_cert_fingerprint "${POC_SDS_PORT_LOCAL2}")" || fp_after=""
        else
            fp_after="$(presented_cert_fingerprint "${POC_SDS_PORT_LOCAL3}")" || fp_after=""
        fi
        [ -n "${fp_after}" ] && [ "${fp_after}" != "${fp_before}" ] && break
    done
    if [ -z "${fp_after}" ] || [ "${fp_after}" = "${fp_before}" ]; then
        echo "the certificate was not replaced after the rotation (still ${fp_before})"
        return 1
    fi
    echo "the certificate was replaced: ${fp_before} → ${fp_after}"

    # ... and the Envoy pod is the same one: the certificate was
    # updated over the SDS stream, not by restarting the proxy.
    pod_after="$(sds_envoy_pod_uid)" || { echo "no Envoy pod for the SDS gateway"; return 1; }
    if [ "${pod_before}" != "${pod_after}" ]; then
        echo "the Envoy pod was replaced (${pod_before} → ${pod_after}) — the certificate was not rotated over SDS"
        return 1
    fi
    echo "the Envoy pod was not replaced (${pod_after})"

    # The server's own copy has to be the new certificate, too.
    fp_served="$(served_cert_fingerprint)" || { echo "could not read the certificate from the SDS server"; return 1; }
    if [ "${fp_served}" != "${fp_after}" ]; then
        echo "the SDS server holds ${fp_served}, Envoy presents ${fp_after}"
        return 1
    fi
    echo "the SDS server and Envoy agree on the new certificate"
}

# ---------------------------------------------------------------------------
# Resilience cases
# ---------------------------------------------------------------------------

# Replace the Envoy proxy pods one at a time while traffic is flowing —
# no request may fail.
#
# The pods are deleted rather than the Deployment being restarted: Envoy
# Gateway owns the Deployment and reconciles it, so a rollout annotation
# would just be reverted.
case_rolling_update_no_loss() {
    local url tmp pod before after failed total
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    tmp="$(mktemp)"

    before="$(envoy_pod_uids)"

    # Hammer the gateway in the background while the pods are replaced.
    kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        i=0
        while [ \$i -lt 150 ]; do
            curl -sS --max-time 5 -o /dev/null -w '%{http_code}\n' '${url}/v1' || echo 000
            sleep 0.2
            i=\$((i + 1))
        done" > "${tmp}" 2>/dev/null &
    local loop_pid=$!

    for pod in $(envoy_pod_names); do
        echo "deleting envoy pod ${pod}"
        kubectl -n "$(envoy_proxy_namespace "$POC_GATEWAY")" delete pod "$pod" --wait=false >/dev/null 2>&1
        # wait for the replacement to become ready
        local i
        for i in $(seq 1 60); do
            if [ "$(envoy_ready_pods)" -ge 2 ]; then break; fi
            sleep 2
        done
    done

    wait "$loop_pid" 2>/dev/null
    after="$(envoy_pod_uids)"

    total="$(grep -c '' "${tmp}")"
    failed="$(grep -cv '^200$' "${tmp}")"
    rm -f "${tmp}"

    echo "sent ${total} requests during the rollout, ${failed} failed"
    if [ "${before}" = "${after}" ]; then
        echo "the proxy pods were not replaced (${before})"
        return 1
    fi
    echo "proxy pods replaced: ${before} → ${after}"
    if [ "${failed}" -ne 0 ]; then
        echo "${failed} request(s) failed while the proxies were replaced"
        return 1
    fi
    echo "no request failed during the pod replacement"
}

# UIDs of the Envoy proxy pods (changes when they are replaced).
envoy_pod_uids() {
    local ns
    ns="$(envoy_proxy_namespace "$POC_GATEWAY")" || return 1
    kubectl -n "$ns" get pods -l gateway.envoyproxy.io/owning-gateway-name="$POC_GATEWAY" \
        -o jsonpath='{range .items[*]}{.metadata.uid}{" "}{end}' 2>/dev/null
}

# Names of the Envoy proxy pods.
envoy_pod_names() {
    local ns
    ns="$(envoy_proxy_namespace "$POC_GATEWAY")" || return 1
    kubectl -n "$ns" get pods -l gateway.envoyproxy.io/owning-gateway-name="$POC_GATEWAY" \
        -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}' 2>/dev/null
}

# Number of ready Envoy proxy pods.
envoy_ready_pods() {
    local ns
    ns="$(envoy_proxy_namespace "$POC_GATEWAY")" || { echo 0; return 1; }
    kubectl -n "$ns" get pods -l gateway.envoyproxy.io/owning-gateway-name="$POC_GATEWAY" \
        -o jsonpath='{range .items[?(@.status.phase=="Running")]}{.status.containerStatuses[0].ready}{"\n"}{end}' 2>/dev/null \
        | grep -c '^true$'
}

# The Envoy Gateway control plane must survive a restart: the data plane
# keeps serving with the configuration it already has, and the new
# controller picks the Gateway back up.
#
# A proxy that loses its xDS stream does not always get its
# configuration back: it keeps its listeners, but the route
# configuration never arrives again and the proxy answers with
# "route_not_found". Such a fleet gets a fresh Pod at the end of the
# case — a new Envoy subscribes from scratch and gets everything — so
# that the cases that run after this one find a working data plane.
case_control_plane_restart() {
    local old_pod new_pod url code i
    old_pod="$(kubectl -n "$EG_NAMESPACE" get pod -l control-plane=envoy-gateway \
        -o jsonpath='{.items[0].metadata.name}')"
    [ -n "$old_pod" ] || { echo "no Envoy Gateway controller pod found"; return 1; }
    echo "deleting the controller pod ${old_pod}"

    kubectl -n "$EG_NAMESPACE" delete pod "$old_pod" --wait=false >/dev/null 2>&1

    # Wait for the old pod to actually be gone: with --wait=false the
    # deletion is asynchronous, and the old pod is still Ready for a
    # moment — polling right away would just find it again.
    local i
    for i in $(seq 1 60); do
        kubectl -n "$EG_NAMESPACE" get pod "$old_pod" >/dev/null 2>&1 || break
        sleep 1
    done

    # Poll for a Ready controller pod instead of `kubectl wait -l ...`:
    # kubectl wait resolves the label selector once, at the start, and
    # then fails with "not found" when the pod it is waiting for is
    # replaced — which is exactly what happens here.
    new_pod=""
    for i in $(seq 1 90); do
        new_pod="$(kubectl -n "$EG_NAMESPACE" get pod -l control-plane=envoy-gateway -o json 2>/dev/null |
            jq -r --arg old "$old_pod" '[.items[] | select(.metadata.name != $old) | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .metadata.name] | first // empty')"
        [ -n "$new_pod" ] && break
        sleep 2
    done
    if [ -z "$new_pod" ]; then
        echo "no Ready controller pod came back"
        kubectl -n "$EG_NAMESPACE" get pods -o wide
        return 1
    fi
    echo "controller is back as ${new_pod}"
    if [ "$new_pod" = "$old_pod" ]; then
        echo "the controller pod was not replaced"
        return 1
    fi

    # The Gateway must still be programmed ...
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_GATEWAY}" 120 || return 1

    # ... and traffic must still flow.
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
        curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/v1" 2>/dev/null)"
    if [ "$code" != "200" ]; then
        echo "traffic did not recover after the controller restart (${code})"
        return 1
    fi
    echo "the gateway survived the control plane restart"
}

# Scaling the backend down must turn into a 503 from Envoy.
case_backend_unavailable_503() {
    local url i code
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    echo "scaling echo-v2 down to 0 replicas"
    kubectl -n "$POC_NAMESPACE" scale deployment/echo-v2 --replicas=0 >/dev/null

    for i in $(seq 1 30); do
        code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/v2" 2>/dev/null)"
        if [ "$code" = "503" ]; then
            echo "backend down → 503 after ${i} attempt(s)"
            kubectl -n "$POC_NAMESPACE" scale deployment/echo-v2 --replicas=1 >/dev/null
            return 0
        fi
        sleep 2
    done

    kubectl -n "$POC_NAMESPACE" scale deployment/echo-v2 --replicas=1 >/dev/null
    echo "expected 503 while the backend is down, last status was ${code}"
    return 1
}

# ... and scaling it back up must restore traffic.
case_backend_recovery_200() {
    local url i code
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    for i in $(seq 1 60); do
        code="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- \
            curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/v2" 2>/dev/null)"
        if [ "$code" = "200" ]; then
            echo "backend recovered → 200 after ${i} attempt(s)"
            return 0
        fi
        sleep 2
    done
    echo "backend did not recover, last status was ${code}"
    return 1
}

# ---------------------------------------------------------------------------
# The gaps of the standard Gateway API
# ---------------------------------------------------------------------------

# The timeout of the whole request: `HTTPRoute.rules[].timeouts.request`.
#
# The backend of the case is the slow one — it needs five seconds to
# answer. The route asks for two, so the gateway gives up first and
# answers 504.
#
# The second rule of the route switches the timeout off with "0s",
# which does not mean "time out right away" but "no timeout at all":
# the request waits for the slow backend and gets its answer.
case_httproute_timeout_request() {
    local url dump timeout
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request_timed "${url}/timeout-request"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "504" ]; then
        echo "expected 504 for a request that runs into the timeout, got ${REQ_CODE}"
        return 1
    fi
    # The backend needs five seconds, the timeout is two. The bound is
    # generous because it also covers the time to talk to the pod.
    if [ "${REQ_MILLIS}" -gt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — the timeout did not kick in"
        return 1
    fi

    # The same backend, but with the timeout switched off.
    gw_request_timed "${url}/timeout-disabled"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for a request without a timeout, got ${REQ_CODE}"
        return 1
    fi
    if [ "${REQ_MILLIS}" -lt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — it did not wait for the slow backend"
        return 1
    fi

    # What Envoy got: two seconds for the first rule, zero for the
    # second one.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-request/rule/0" | jq -r '.route.timeout // ""')"
    if [ "${timeout}" != "2s" ]; then
        echo "the route of the first rule has the timeout '${timeout}', expected '2s'"
        return 1
    fi
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-request/rule/1" | jq -r '.route.timeout // ""')"
    if [ "${timeout}" != "0s" ]; then
        echo "the route of the second rule has the timeout '${timeout}', expected '0s'"
        return 1
    fi
    echo "the timeout cut the request short, and '0s' switched it off"
}

# The timeout of a single request to the backend:
# `HTTPRoute.rules[].timeouts.backendRequest`.
#
# The same field means two different things:
#
#   without a retry → the timeout of the whole request (the same knob
#                     as `timeouts.request`)
#   with a retry    → the timeout of *one* attempt (Envoy's
#                     per_try_timeout); the timeout of the whole
#                     request is left alone
#
# The counters say which of the two fired: `upstream_rq_timeout` for
# the timeout of the route, `upstream_rq_per_try_timeout` for the
# timeout of a single attempt.
case_httproute_timeout_backend_request() {
    local url before after rq_before rq_after try_before try_after dump timeout per_try
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    before="$(envoy_admin_all_pods "/stats?filter=upstream_rq_(per_try_)?timeout" \
        "upstream_rq_(per_try_)?timeout" "${POC_GATEWAY}")"
    rq_before="$(stat_sum "${before}" "cluster.${POC_CLUSTER_TIMEOUT_BACKEND}.upstream_rq_timeout")"
    try_before="$(stat_sum "${before}" "cluster.${POC_CLUSTER_TIMEOUT_BACKEND}.upstream_rq_per_try_timeout")"

    gw_request_timed "${url}/timeout-backend"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "504" ]; then
        echo "expected 504 for a request that runs into the timeout, got ${REQ_CODE}"
        return 1
    fi
    if [ "${REQ_MILLIS}" -gt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — the timeout did not kick in"
        return 1
    fi

    after="$(envoy_admin_all_pods "/stats?filter=upstream_rq_(per_try_)?timeout" \
        "upstream_rq_(per_try_)?timeout" "${POC_GATEWAY}")"
    rq_after="$(stat_sum "${after}" "cluster.${POC_CLUSTER_TIMEOUT_BACKEND}.upstream_rq_timeout")"
    try_after="$(stat_sum "${after}" "cluster.${POC_CLUSTER_TIMEOUT_BACKEND}.upstream_rq_per_try_timeout")"
    # Without a retry the backend timeout is the timeout of the route —
    # and the counter of the route is the one that moves.
    if [ "${rq_after}" -le "${rq_before}" ]; then
        echo "the timeout of the route did not fire"
        return 1
    fi
    if [ "${try_after}" -ne "${try_before}" ]; then
        echo "the timeout of a single attempt fired on a route without a retry"
        return 1
    fi

    before="$(envoy_admin_all_pods "/stats?filter=upstream_rq_(per_try_)?timeout" \
        "upstream_rq_(per_try_)?timeout" "${POC_GATEWAY}")"
    rq_before="$(stat_sum "${before}" "cluster.${POC_CLUSTER_TIMEOUT_RETRY}.upstream_rq_timeout")"
    try_before="$(stat_sum "${before}" "cluster.${POC_CLUSTER_TIMEOUT_RETRY}.upstream_rq_per_try_timeout")"

    gw_request_timed "${url}/timeout-retry"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "504" ]; then
        echo "expected 504 for a request that runs into the timeout, got ${REQ_CODE}"
        return 1
    fi
    if [ "${REQ_MILLIS}" -gt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — the timeout did not kick in"
        return 1
    fi

    after="$(envoy_admin_all_pods "/stats?filter=upstream_rq_(per_try_)?timeout" \
        "upstream_rq_(per_try_)?timeout" "${POC_GATEWAY}")"
    rq_after="$(stat_sum "${after}" "cluster.${POC_CLUSTER_TIMEOUT_RETRY}.upstream_rq_timeout")"
    try_after="$(stat_sum "${after}" "cluster.${POC_CLUSTER_TIMEOUT_RETRY}.upstream_rq_per_try_timeout")"
    # With a retry the field is the timeout of a single attempt, so the
    # counter of the attempt moves and the one of the route does not.
    if [ "${try_after}" -le "${try_before}" ]; then
        echo "the timeout of the single attempt did not fire"
        return 1
    fi
    if [ "${rq_after}" -ne "${rq_before}" ]; then
        echo "the timeout of the route fired although the route has no timeout of its own"
        return 1
    fi

    # The config dump says the same thing: the first rule has the
    # timeout of the route, the second one has no timeout at all — just
    # the per-try timeout of the retry policy.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-backend/rule/0" | jq -r '.route.timeout // ""')"
    if [ "${timeout}" != "2s" ]; then
        echo "the route of the first rule has the timeout '${timeout}', expected '2s'"
        return 1
    fi
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-backend/rule/1" | jq -r '.route.timeout // ""')"
    if [ -n "${timeout}" ]; then
        echo "the route of the second rule has the timeout '${timeout}' — it should have none"
        return 1
    fi
    per_try="$(envoy_route "${dump}" "eg-poc-timeout-backend/rule/1" |
        jq -r '.route.retry_policy.per_try_timeout // ""')"
    if [ "${per_try}" != "2s" ]; then
        echo "the retry policy of the second rule has the per-try timeout '${per_try}', expected '2s'"
        return 1
    fi
    echo "without a retry the timeout is the one of the route, with a retry it is the one of the attempt"
}

# The standard API and the Envoy Gateway policy fight over the same
# Envoy setting: `HTTPRoute.rules[].timeouts.request` and
# `BackendTrafficPolicy.spec.timeout.http.requestTimeout`.
#
# The standard one wins: the route of the case asks for two seconds,
# the policy asks for thirty, and the request is cut off after two.
#
# The second rule of the route has no timeout of its own, so the
# policy's thirty seconds apply — and the slow backend (five seconds)
# answers in time.
case_httproute_timeout_priority() {
    local url dump timeout
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request_timed "${url}/timeout-priority"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "504" ]; then
        echo "expected 504 — the timeout of the route (2s) has to win over the policy (30s), got ${REQ_CODE}"
        return 1
    fi
    if [ "${REQ_MILLIS}" -gt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — the timeout of the route did not kick in"
        return 1
    fi

    gw_request_timed "${url}/timeout-policy"
    echo "status=${REQ_CODE} time=${REQ_MILLIS}ms"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 — the policy allows 30s and the backend needs 5s, got ${REQ_CODE}"
        return 1
    fi
    if [ "${REQ_MILLIS}" -lt 4000 ]; then
        echo "the request took ${REQ_MILLIS}ms — it did not wait for the slow backend"
        return 1
    fi

    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-priority/rule/0" | jq -r '.route.timeout // ""')"
    if [ "${timeout}" != "2s" ]; then
        echo "the route of the first rule has the timeout '${timeout}', expected '2s'"
        return 1
    fi
    timeout="$(envoy_route "${dump}" "eg-poc-timeout-priority/rule/1" | jq -r '.route.timeout // ""')"
    if [ "${timeout}" != "30s" ]; then
        echo "the route of the second rule has the timeout '${timeout}', expected '30s' (the policy)"
        return 1
    fi
    echo "the timeout of the standard API wins over the one of the policy"
}

# A match on a query parameter: `HTTPRoute.rules[].matches[].queryParams`.
#
# The route has two rules with the same path: the first one asks for
# the query parameter "team=blue", the second one is the fallback for
# everything else. The two backends answer with their own name, so the
# answer says which rule served the request.
case_httproute_query_param() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    gw_request "${url}/query-param?team=blue" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for ?team=blue, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend-v1" <<<"$body"; then
        echo "unexpected body for ?team=blue: $(printf '%s' "$body" | head -1)"
        return 1
    fi

    # The same path, but with another value: the fallback rule serves.
    gw_request "${url}/query-param?team=red" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for ?team=red, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend-v2" <<<"$body"; then
        echo "unexpected body for ?team=red: $(printf '%s' "$body" | head -1)"
        return 1
    fi

    # And without a query parameter at all.
    gw_request "${url}/query-param" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 without a query parameter, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend-v2" <<<"$body"; then
        echo "unexpected body without a query parameter: $(printf '%s' "$body" | head -1)"
        return 1
    fi
    echo "the query parameter picked the first rule, everything else the second one"
}

# A filter that only fires for a request with a given cookie:
# `HTTPRouteFilter.spec.matches`.
#
# The match of a filter can hold nothing but a cookie — the type of the
# field carries no other condition.
#
# The filter answers with a status code and a body of its own, so the
# answer says whether the filter fired:
#
#   Cookie: session=v1  → 418 "the cookie filter fired"
#   (no cookie)         → 200 "backend-v2"
case_httproutefilter_cookie_match() {
    local url body
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The request that carries the cookie: the filter answers.
    gw_request "${url}/cookie-filter" -H "Cookie: session=v1" || true
    if [ "$REQ_CODE" != "418" ]; then
        echo "expected 418 for a request with the cookie, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "the cookie filter fired" <<<"$body"; then
        echo "unexpected body: $(printf '%s' "$body" | head -1)"
        return 1
    fi

    # The same path, but without the cookie: the filter stays quiet
    # and the second rule of the route serves.
    gw_request "${url}/cookie-filter" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a request without the cookie, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    body="$REQ_BODY"
    if ! grep -q "backend-v2" <<<"$body"; then
        echo "unexpected body: $(printf '%s' "$body" | head -1)"
        return 1
    fi

    # A cookie with another value is not the cookie of the filter.
    gw_request "${url}/cookie-filter" -H "Cookie: session=v2" || true
    if [ "$REQ_CODE" != "200" ]; then
        echo "expected 200 for a request with another cookie value, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    echo "the filter fired for the request with the cookie and stayed quiet for the others"
}

# A UDP route: `UDPRoute`.
#
# The last of the four route kinds of the Gateway API that the POC
# covers — the TCP route (T21), the gRPC route (T24) and the TLS route
# (T25) are there, the UDP route was not.
#
# The backend is a socat that reads a datagram and writes it back, so
# the payload that comes back is the payload that was sent.
#
# The Gateway of the case has a proxy fleet of its own: a proxy that
# speaks UDP cannot serve the other routes, and the client of the case
# is a pod inside the cluster, so the fleet does not need a
# LoadBalancer.
case_udproute() {
    local ref host out before after
    local rx_before rx_after tx_before tx_after no_route_before no_route_after
    ref="$(envoy_service_ref "${POC_UDP_GATEWAY}")" || {
        echo "the service of gateway/${POC_UDP_GATEWAY} was not found"
        return 1
    }
    host="${ref#*/}.${ref%%/*}.svc.cluster.local"

    before="$(envoy_admin_all_pods "/stats?filter=udp.service" \
        "udp.service.downstream_sess" "${POC_UDP_GATEWAY}")"
    rx_before="$(stat_sum "${before}" "udp.service.downstream_sess_rx_datagrams")"
    tx_before="$(stat_sum "${before}" "udp.service.downstream_sess_tx_datagrams")"
    no_route_before="$(stat_sum "${before}" "udp.service.downstream_sess_no_route")"

    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_TCP_CLIENT" -- \
        sh -c "printf 'poc-udp-ping' | socat -T5 - UDP4-DATAGRAM:${host}:${POC_UDP_PORT}" 2>/dev/null)"
    echo "response: $(printf '%s' "$out" | tr '\n' '|')"

    if ! grep -q "poc-udp-ping" <<<"$out"; then
        echo "the payload was not echoed back"
        return 1
    fi

    after="$(envoy_admin_all_pods "/stats?filter=udp.service" \
        "udp.service.downstream_sess" "${POC_UDP_GATEWAY}")"
    rx_after="$(stat_sum "${after}" "udp.service.downstream_sess_rx_datagrams")"
    tx_after="$(stat_sum "${after}" "udp.service.downstream_sess_tx_datagrams")"
    no_route_after="$(stat_sum "${after}" "udp.service.downstream_sess_no_route")"

    if [ "${rx_after}" -le "${rx_before}" ]; then
        echo "the proxy did not count a datagram of its own"
        return 1
    fi
    if [ "${tx_after}" -le "${tx_before}" ]; then
        echo "the proxy did not send a datagram back"
        return 1
    fi
    # A datagram without a route is dropped — the payload would not
    # have come back in that case, but the counter says it outright.
    if [ "${no_route_after}" -ne "${no_route_before}" ]; then
        echo "the proxy had no route for the datagram"
        return 1
    fi
    echo "the datagram went through the UDP listener and came back unchanged"
}

# A canary release: the testers are pinned to the new backend, the
# users get a small slice of it.
#
# The route has two rules on the same path. The first one asks for the
# header "x-canary: true" and goes to the new backend; the second one
# splits the traffic 90:10 between the old and the new one.
#
# The two mechanisms are not the same thing and mixing them up is the
# usual mistake:
#
#   - the targeting is deterministic — every marked request reaches the
#     new backend, there is no lottery in it;
#   - the share is a lottery — the rest of the traffic is split by
#     weight, request by request.
#
# The case checks both, and then looks at what Envoy was told to do:
# the header matcher of the first rule and the weights of the two
# endpoints of the second one.
case_httproute_canary_routing() {
    local url marked=20 count=200
    local out dump eds hdr weights
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # The marked traffic: every request has to reach the new backend.
    # One exec with a loop inside the pod — 20 `kubectl exec` calls
    # would add half a minute to the run.
    #
    # The body and the status code end up on one line: the backend
    # ends its answer with a newline, and `tr` takes it away, so that
    # the line of curl's `-w` does not become a line of its own.
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        i=0
        while [ \$i -lt ${marked} ]; do
            curl -sS --max-time 10 -H 'x-canary: true' -w '|%{http_code}' '${url}/canary' | tr -d '\n'
            echo
            i=\$((i + 1))
        done" 2>/dev/null)"
    count_responses "${out}"
    echo "marked: backend-v1=${RESP_V1}, backend-v2=${RESP_V2}, failed=${RESP_BAD} (of ${marked})"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a marked request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    if [ "${RESP_V1}" -ne 0 ] || [ "${RESP_V2}" -ne "$marked" ]; then
        echo "the marked traffic must all reach the new backend, but ${RESP_V1} of ${marked} went to the old one"
        return 1
    fi

    # The rest of the traffic: 200 requests, a tenth of them to the new
    # backend.
    out="$(kubectl -n "$POC_NAMESPACE" exec "$POC_CLIENT" -- sh -c "
        i=0
        while [ \$i -lt ${count} ]; do
            curl -sS --max-time 10 -w '|%{http_code}' '${url}/canary' | tr -d '\n'
            echo
            i=\$((i + 1))
        done" 2>/dev/null)"
    count_responses "${out}"
    echo "unmarked: backend-v1=${RESP_V1}, backend-v2=${RESP_V2}, failed=${RESP_BAD} (of ${count})"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    # A tenth of 200 is 20. The bound is wide (a few percent to a
    # quarter) because the split is a lottery: 20 ± 4 is what the
    # weights say, not what every run has to deliver.
    if [ "${RESP_V2}" -lt 4 ] || [ "${RESP_V2}" -gt 46 ]; then
        echo "the new backend got ${RESP_V2} of ${count} requests, expected about 20"
        return 1
    fi
    if [ "${RESP_V1}" -lt 154 ] || [ "${RESP_V1}" -gt 196 ]; then
        echo "the old backend got ${RESP_V1} of ${count} requests, expected about 180"
        return 1
    fi

    # What Envoy was told to do: the first rule matches on the header,
    # the second one has no header at all.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    hdr="$(envoy_route "${dump}" "eg-poc-canary/rule/0" | \
        jq -r '.match.headers[0].name // ""')"
    if [ "$hdr" != "x-canary" ]; then
        echo "the first rule matches on the header '${hdr}', expected 'x-canary'"
        return 1
    fi
    hdr="$(envoy_route "${dump}" "eg-poc-canary/rule/0" | \
        jq -r '.match.headers[0].string_match.exact // ""')"
    if [ "$hdr" != "true" ]; then
        echo "the first rule matches on 'x-canary: ${hdr}', expected 'true'"
        return 1
    fi
    hdr="$(envoy_route "${dump}" "eg-poc-canary/rule/1" | \
        jq -r '.match.headers // [] | length')"
    if [ "$hdr" != "0" ]; then
        echo "the second rule has ${hdr} header matches, expected none"
        return 1
    fi

    # The weights of the second rule: Envoy Gateway does not use
    # weighted_clusters for this — it puts one endpoint per backendRef
    # into the cluster and gives the localities the weights of the
    # backendRefs.
    eds="$(envoy_admin_fetch "/config_dump?include_eds" "${POC_GATEWAY}")" || {
        echo "cannot read the endpoints of ${POC_GATEWAY}"
        return 1
    }
    weights="$(printf '%s' "${eds}" | jq -r --arg c "httproute/${POC_NAMESPACE}/eg-poc-canary/rule/1" \
        --arg p "httproute/${POC_NAMESPACE}/eg-poc-canary/rule/1/" '
        [ .. | objects | select(.cluster_name? == $c) | .endpoints[]?
          | {region: (.locality.region | ltrimstr($p)), w: .load_balancing_weight} ]
        | unique_by(.region) | sort_by(.region)
        | map("\(.region)=\(.w)") | join(" ")')"
    echo "the endpoints of the second rule: ${weights}"
    if [ "${weights}" != "backend/0=90 backend/1=10" ]; then
        echo "the weights of the second rule are '${weights}', expected 'backend/0=90 backend/1=10'"
        return 1
    fi
    echo "the marked traffic is pinned to the new backend, the rest is split 90:10"
}

# The active health check: the criterion (the status code), the
# thresholds, the probe timeout, the recovery and the probe type.
#
# The evidence is the counters of the health checker, not the traffic:
# a host that is out of the pool still gets requests (Envoy falls back
# to it when nothing else is left), so "the requests still came
# through" says nothing about the health check.
#
# The body of the case runs in a subshell: the port-forward to the
# admin endpoint has to be closed when the case ends, and the subshell
# does that on every way out of it.
case_active_health_check() (
    local url dump hc thc statuses path timeout interval unhealthy healthy
    local failures_before successes_before network_before
    local tcp_failures_before tcp_successes_before
    local deadline successes_while_out
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # What Envoy was told to do. Envoy Gateway leaves `expectedStatuses`
    # out of the policy and writes a criterion of "200 only" into the
    # cluster — Envoy itself would accept 200 to 399.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    hc="$(printf '%s' "${dump}" | jq -c --arg c "${POC_CLUSTER_HC_HTTP}" '
        [ .. | objects | select(.name? == $c) ] | .[0].health_checks[0] // empty')"
    if [ -z "${hc}" ]; then
        echo "the cluster ${POC_CLUSTER_HC_HTTP} has no health check"
        return 1
    fi
    statuses="$(printf '%s' "${hc}" | jq -r '
        .http_health_check.expected_statuses | map("\(.start)-\(.end)") | join(",")')"
    if [ "${statuses}" != "200-201" ]; then
        echo "the health check accepts '${statuses}', expected 200 only"
        return 1
    fi
    path="$(printf '%s' "${hc}" | jq -r '.http_health_check.path // ""')"
    if [ "${path}" != "/probe" ]; then
        echo "the probe asks for '${path}', expected '/probe'"
        return 1
    fi
    timeout="$(printf '%s' "${hc}" | jq -r '.timeout // ""')"
    interval="$(printf '%s' "${hc}" | jq -r '.interval // ""')"
    unhealthy="$(printf '%s' "${hc}" | jq -r '.unhealthy_threshold // ""')"
    healthy="$(printf '%s' "${hc}" | jq -r '.healthy_threshold // ""')"
    echo "the health check: ${timeout} timeout, ${interval} interval, ${unhealthy} failures, ${healthy} successes"
    if [ "${timeout}" != "1s" ] || [ "${interval}" != "5s" ] ||
       [ "${unhealthy}" != "3" ] || [ "${healthy}" != "3" ]; then
        echo "the health check of the cluster is not the one of the policy"
        return 1
    fi
    # The TCP probe looks at the connection, so it has no status code to
    # accept — there is nothing to configure but the connection itself.
    thc="$(printf '%s' "${dump}" | jq -c --arg c "${POC_CLUSTER_HC_TCP}" '
        [ .. | objects | select(.name? == $c) ] | .[0].health_checks[0] // empty')"
    if [ -z "${thc}" ] ||
       [ "$(printf '%s' "${thc}" | jq -r '.tcp_health_check != null')" != "true" ]; then
        echo "the cluster ${POC_CLUSTER_HC_TCP} has no TCP health check"
        return 1
    fi
    if [ "$(printf '%s' "${thc}" | jq -r '.http_health_check != null')" = "true" ]; then
        echo "the TCP probe has an HTTP health check"
        return 1
    fi

    # The routes answer. The traffic is also what makes the health
    # checker use the interval of the policy: a cluster that never had
    # traffic is probed every 60 seconds (Envoy's "no traffic
    # interval"), not every five.
    #
    # The backend is healthy again before the first request: a run that
    # failed halfway leaves a marker file in the container, and the next
    # run would start with a backend that answers a 302.
    health_backend "${url}" healthy || {
        echo "cannot change the answer of the backend"
        return 1
    }
    gw_request "${url}${POC_HC_HTTP_PATH}" >/dev/null
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the route ${POC_HC_HTTP_PATH} answered with ${REQ_CODE}, expected 200"
        return 1
    fi
    gw_request "${url}${POC_HC_TCP_PATH}" >/dev/null
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the route ${POC_HC_TCP_PATH} answered with ${REQ_CODE}, expected 200"
        return 1
    fi

    # The counters of one proxy pod. Every replica of the fleet runs
    # its own health checker, so the case watches one of them.
    trap 'admin_close' EXIT
    admin_open "${POC_GATEWAY}" || {
        echo "cannot reach the admin endpoint of ${POC_GATEWAY}"
        return 1
    }
    hc_sample
    # A cluster that never had traffic is probed every 60 seconds
    # (Envoy's "no traffic interval"), not every five — and the load
    # balancer spreads the requests over the replicas, so the traffic
    # has to reach the pod the case watches. The case sends requests
    # until that pod has answered one of each route.
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if [ "${HC_HTTP_UPSTREAM_RQ}" -gt 0 ] && [ "${HC_TCP_UPSTREAM_RQ}" -gt 0 ]; then
            break
        fi
        gw_request "${url}${POC_HC_HTTP_PATH}" >/dev/null
        gw_request "${url}${POC_HC_TCP_PATH}" >/dev/null
        hc_sample
        sleep 0.2
    done
    if [ "${HC_HTTP_UPSTREAM_RQ}" -eq 0 ] || [ "${HC_TCP_UPSTREAM_RQ}" -eq 0 ]; then
        echo "the proxy that is watched never answered a request (http ${HC_HTTP_UPSTREAM_RQ}, tcp ${HC_TCP_UPSTREAM_RQ})"
        return 1
    fi
    failures_before="${HC_HTTP_FAILURE}"
    successes_before="${HC_HTTP_SUCCESS}"
    network_before="${HC_HTTP_NETWORK_FAILURE}"
    tcp_failures_before="${HC_TCP_FAILURE}"
    tcp_successes_before="${HC_TCP_SUCCESS}"
    # The host has to be in the pool before the case measures anything:
    # a run that failed halfway leaves the backend answering a 302, and
    # the host of that run is still out of the pool. It takes three
    # good probes to come back.
    deadline=$((SECONDS + 120))
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_sample
        [ "${HC_HTTP_HEALTHY}" = "1" ] && break
        sleep 0.2
    done
    if [ "${HC_HTTP_HEALTHY}" != "1" ]; then
        echo "the host did not come back into the pool before the case started"
        return 1
    fi
    failures_before="${HC_HTTP_FAILURE}"
    successes_before="${HC_HTTP_SUCCESS}"
    echo "before: http[attempts=${HC_HTTP_ATTEMPT}, failures=${failures_before}, successes=${successes_before}, healthy=${HC_HTTP_HEALTHY}] tcp[attempts=${HC_TCP_ATTEMPT}, failures=${tcp_failures_before}, successes=${tcp_successes_before}, healthy=${HC_TCP_HEALTHY}]"

    # The backend answers a 302 now — a status code the criterion does
    # not accept.
    health_backend "${url}" broken || {
        echo "cannot change the answer of the backend"
        return 1
    }
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_sample
        [ "${HC_HTTP_HEALTHY}" = "0" ] && break
        sleep 0.2
    done
    if [ "${HC_HTTP_HEALTHY}" != "0" ]; then
        echo "the host is still in the pool after $((HC_HTTP_FAILURE - failures_before)) failures"
        return 1
    fi
    echo "the host left the pool after $((HC_HTTP_FAILURE - failures_before)) failures (the threshold is ${unhealthy})"
    # A status code that the criterion does not accept takes the host
    # out right away: Envoy counts the failure and ignores the
    # threshold.
    if [ "$((HC_HTTP_FAILURE - failures_before))" -ge "${unhealthy}" ]; then
        echo "the host needed ${unhealthy} failures to leave the pool — the threshold was counted"
        return 1
    fi
    if [ "${HC_HTTP_TOTAL}" != "1" ]; then
        echo "the cluster has ${HC_HTTP_TOTAL} hosts, expected one"
        return 1
    fi
    if [ "${HC_HTTP_EXCLUDED}" != "0" ]; then
        echo "the host was excluded by the outlier detection (${HC_HTTP_EXCLUDED}) — that is a different mechanism"
        return 1
    fi

    # The TCP probe kept working: it looks at the connection and not at
    # the answer, so the 302 of the backend is none of its business.
    deadline=$((SECONDS + 30))
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_sample
        [ "${HC_TCP_SUCCESS}" -gt "${tcp_successes_before}" ] && break
        sleep 0.2
    done
    if [ "${HC_TCP_SUCCESS}" -le "${tcp_successes_before}" ]; then
        echo "the TCP probe did not run while the HTTP probe was failing"
        return 1
    fi
    if [ "${HC_TCP_FAILURE}" != "${tcp_failures_before}" ]; then
        echo "the TCP probe failed (${HC_TCP_FAILURE} failures, was ${tcp_failures_before}) — it does not look at the answer"
        return 1
    fi
    if [ "${HC_TCP_HEALTHY}" != "1" ]; then
        echo "the TCP cluster has no healthy host"
        return 1
    fi
    echo "the TCP probe kept succeeding (${HC_TCP_SUCCESS} successes) while the HTTP probe was failing"

    # The backend answers slowly now: the answer takes five seconds,
    # the probe waits one. A probe that times out is a failure — and a
    # failure without an answer.
    health_backend "${url}" slow || {
        echo "cannot change the answer of the backend"
        return 1
    }
    failures_before="${HC_HTTP_FAILURE}"
    network_before="${HC_HTTP_NETWORK_FAILURE}"
    successes_before="${HC_HTTP_SUCCESS}"
    # Two probes have to time out: one is not enough to tell a timeout
    # from the probe that was on its way when the backend changed its
    # answer.
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_sample
        [ "$((HC_HTTP_NETWORK_FAILURE - network_before))" -ge 2 ] && break
        sleep 0.2
    done
    if [ "$((HC_HTTP_NETWORK_FAILURE - network_before))" -lt 2 ]; then
        echo "the probe did not time out (network failures: ${HC_HTTP_NETWORK_FAILURE}, was ${network_before})"
        return 1
    fi
    echo "the probe timed out: failures ${failures_before} → ${HC_HTTP_FAILURE}, network failures ${network_before} → ${HC_HTTP_NETWORK_FAILURE}"
    if [ "$((HC_HTTP_FAILURE - failures_before))" -lt "$((HC_HTTP_NETWORK_FAILURE - network_before))" ]; then
        echo "a probe that timed out was not counted as a failure"
        return 1
    fi
    if [ "${HC_HTTP_SUCCESS}" != "${successes_before}" ]; then
        echo "a probe that timed out was counted as a success"
        return 1
    fi

    # The backend answers normally again. The host comes back — but not
    # after one success: the policy asks for three.
    successes_before="${HC_HTTP_SUCCESS}"
    health_backend "${url}" healthy || {
        echo "cannot change the answer of the backend"
        return 1
    }
    deadline=$((SECONDS + 90))
    successes_while_out=0
    while [ "$SECONDS" -lt "$deadline" ]; do
        hc_sample
        if [ "${HC_HTTP_HEALTHY}" = "0" ]; then
            successes_while_out="${HC_HTTP_SUCCESS}"
            sleep 0.2
            continue
        fi
        break
    done
    if [ "${HC_HTTP_HEALTHY}" != "1" ]; then
        echo "the host did not come back into the pool"
        return 1
    fi
    echo "the host came back after $((HC_HTTP_SUCCESS - successes_before)) successes"
    if [ "$((HC_HTTP_SUCCESS - successes_before))" -lt "${healthy}" ]; then
        echo "the host came back after fewer than ${healthy} successes"
        return 1
    fi
    if [ "$((successes_while_out - successes_before))" -gt 2 ]; then
        echo "the host was still out of the pool after $((successes_while_out - successes_before)) successes"
        return 1
    fi
    echo "a wrong status code takes the host out at once, a timeout is a failure, and it takes ${healthy} successes to get it back"
)

# The edges of the weight.
#
# `backendRefs[].weight` is a share, and the shares of a rule are
# relative to each other. The case looks at the four corners of that
# arithmetic:
#
#   /wa   90 : 10   — the ordinary split
#   /wb   50 : 50   — the even split
#   /wc  100 :  0   — a share of zero next to the share of everything
#   /wd    0       — the *only* backendRef of the rule has the weight 0
#
# The last one is the interesting one. A rule whose only backendRef has
# the weight 0 does not mean "this rule gets no traffic" — it means the
# rule has **no backend at all**. Envoy Gateway builds no route to a
# cluster for it: the answer is a 500 with an empty body, written by the
# gateway itself. Not a 404 (the path *is* matched) and not a 503 (there
# is no cluster that could run out of healthy hosts).
#
# The traffic goes out from the runner, through the LoadBalancer
# address of the gateway — the same path the external access cases use.
# The case sends five hundred requests, and five hundred `kubectl exec`
# calls would take minutes.
#
# The bodies of the two backends differ ("backend-w1" and "backend-w2"),
# so the case can tell which one served a request.

# A loop of requests against the gateway: one line per request, the
# body of the answer and its status code ("backend-w1|200").
#
# The status code is part of the line on purpose: a request that never
# reached a backend (a 500 with an empty body) answers with nothing but
# the code, and the line "|500" says exactly that.
#
# Usage: weight_request_loop <url> <count> [curl args...]
weight_request_loop() {
    local url="$1" count="$2"; shift 2
    local i
    for ((i = 0; i < count; i++)); do
        curl -sS --max-time 10 -w '|%{http_code}' "$@" "${url}" 2>/dev/null | tr -d '\n'
        echo
    done
}

# Count the answers of a request loop: one line per request, the body
# and the status code of the request ("backend-w1|200").
#
# The same shape as count_responses, but for the two backends of the
# weight case — it looks for "backend-w1" and "backend-w2".
#
# Usage: weight_count_responses <output-of-the-loop>
# Sets:
#   RESP_W1       the requests that the first backend answered
#   RESP_W2       the requests that the second backend answered
#   RESP_BAD      the requests that answered with anything else — a
#                 status code that is not 200, or a body of neither
#                 backend
#   RESP_BAD_LINE the first of them, for the message of the case
weight_count_responses() {
    local out="$1" line code body
    RESP_W1=0
    RESP_W2=0
    RESP_BAD=0
    RESP_BAD_LINE=""
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        code="${line##*|}"
        body="${line%%|*}"
        if [ "$code" != "200" ]; then
            RESP_BAD=$((RESP_BAD + 1))
            [ -z "${RESP_BAD_LINE}" ] && RESP_BAD_LINE="${line}"
            continue
        fi
        case "$body" in
            *backend-w1*) RESP_W1=$((RESP_W1 + 1)) ;;
            *backend-w2*) RESP_W2=$((RESP_W2 + 1)) ;;
            *)
                RESP_BAD=$((RESP_BAD + 1))
                [ -z "${RESP_BAD_LINE}" ] && RESP_BAD_LINE="${line}"
                ;;
        esac
    done <<< "$out"
}

# The edges of the weight: 90:10, 50:50, 100:0 and a rule whose only
# backendRef has the weight 0.
#
# The traffic is measured (a share is a lottery, request by request)
# and the configuration is read from the data plane (what the weights
# really became): the weight of a backendRef is the weight of an *EDS
# locality*, and a backendRef with the weight 0 is not in the
# localities at all.
case_weight_boundaries() {
    local addr url out dump eds weights code lines
    local i count=200

    # The backends and the route have to be there before the case
    # measures anything.
    kubectl -n "${POC_NAMESPACE}" wait --for=condition=Available \
        deployment/echo-w1 deployment/echo-w2 --timeout=120s >/dev/null || {
        echo "the backends of the weight case did not come up"
        return 1
    }
    wait_for_httproute_accepted "${POC_NAMESPACE}" eg-poc-weight 60 || {
        echo "the route of the weight case was not accepted"
        return 1
    }

    addr="$(gateway_address "${POC_GATEWAY}")" || {
        echo "no load balancer address available"
        return 1
    }
    url="http://${addr}"

    # The ServiceLB of k3s binds the host port a moment after the
    # Service exists — retry instead of failing on the first attempt.
    code=""
    for i in $(seq 1 20); do
        code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url}/wa" 2>/dev/null)"
        [ "$code" = "200" ] && break
        sleep 2
    done
    if [ "$code" != "200" ]; then
        echo "the gateway did not answer on ${url} (last code '${code}')"
        return 1
    fi

    # 90 : 10 — a tenth of the requests belong to the second backend.
    out="$(weight_request_loop "${url}/wa" "${count}")"
    weight_count_responses "${out}"
    echo "/wa (90:10): backend-w1=${RESP_W1}, backend-w2=${RESP_W2}, failed=${RESP_BAD} (of ${count})"
    # Every request has to have answered: a request that never got an
    # answer leaves no line behind, and that must not pass for a
    # smaller sample.
    lines="$(printf '%s\n' "${out}" | grep -c .)"
    if [ "${lines}" -ne "${count}" ]; then
        echo "only ${lines} of ${count} requests answered"
        return 1
    fi
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    # A tenth of 200 is 20. The bound is wide because the split is a
    # lottery — the weights say "about 20", not "exactly 20".
    if [ "${RESP_W2}" -lt 5 ] || [ "${RESP_W2}" -gt 45 ]; then
        echo "the second backend got ${RESP_W2} of ${count} requests, expected about 20"
        return 1
    fi

    # 50 : 50 — the even split.
    out="$(weight_request_loop "${url}/wb" "${count}")"
    weight_count_responses "${out}"
    echo "/wb (50:50): backend-w1=${RESP_W1}, backend-w2=${RESP_W2}, failed=${RESP_BAD} (of ${count})"
    lines="$(printf '%s\n' "${out}" | grep -c .)"
    if [ "${lines}" -ne "${count}" ]; then
        echo "only ${lines} of ${count} requests answered"
        return 1
    fi
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    if [ "${RESP_W2}" -lt 70 ] || [ "${RESP_W2}" -gt 130 ]; then
        echo "the second backend got ${RESP_W2} of ${count} requests, expected about 100"
        return 1
    fi

    # 100 : 0 — the second backend gets nothing, and it is not in the
    # configuration either: the cluster of that rule has exactly one
    # locality, the one of the backend with the weight 100.
    out="$(weight_request_loop "${url}/wc" 100)"
    weight_count_responses "${out}"
    echo "/wc (100:0): backend-w1=${RESP_W1}, backend-w2=${RESP_W2}, failed=${RESP_BAD} (of 100)"
    lines="$(printf '%s\n' "${out}" | grep -c .)"
    if [ "${lines}" -ne 100 ]; then
        echo "only ${lines} of 100 requests answered"
        return 1
    fi
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    if [ "${RESP_W2}" -ne 0 ]; then
        echo "the backend with the weight 0 got ${RESP_W2} requests"
        return 1
    fi

    # What Envoy was told to do: the weight of a backendRef is the
    # weight of an EDS locality, one locality per backendRef. The
    # backendRef with the weight 0 has no locality at all.
    eds="$(envoy_admin_fetch "/config_dump?include_eds" "${POC_GATEWAY}")" || {
        echo "cannot read the endpoints of ${POC_GATEWAY}"
        return 1
    }
    weights="$(printf '%s' "${eds}" | jq -r \
        --arg c "httproute/${POC_NAMESPACE}/eg-poc-weight/rule/2" \
        --arg p "httproute/${POC_NAMESPACE}/eg-poc-weight/rule/2/" '
        [ .. | objects | select(.cluster_name? == $c) | .endpoints[]?
          | {region: (.locality.region | ltrimstr($p)), w: .load_balancing_weight} ]
        | unique_by(.region) | sort_by(.region)
        | map("\(.region)=\(.w)") | join(" ")')"
    echo "the localities of the third rule: ${weights}"
    if [ "${weights}" != "backend/0=100" ]; then
        echo "the localities of the third rule are '${weights}', expected 'backend/0=100'"
        return 1
    fi

    # The rule whose only backendRef has the weight 0 has no backend
    # at all: the gateway answers the request itself, with a 500 and an
    # empty body. The line of the loop is "|500" — the body is empty
    # and the status code is 500.
    out="$(weight_request_loop "${url}/wd" 1)"
    echo "/wd (weight 0 only): '${out}'"
    if [ "${out}" != "|500" ]; then
        echo "the rule answered '${out}', expected '|500' — a 500 with an empty body"
        return 1
    fi

    # The same fact in the configuration: the route of that rule is a
    # direct response with the status 500, and there is no cluster for
    # it at all.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    code="$(printf '%s' "${dump}" | jq -r \
        --arg n "httproute/${POC_NAMESPACE}/eg-poc-weight/rule/3/match/0" '
        [ .. | objects | select(.name? | type == "string" and startswith($n))
          | select(.match? != null) ] | .[0].direct_response.status // "none"')"
    echo "the fourth rule answers itself with the status ${code}"
    if [ "${code}" != "500" ]; then
        echo "the fourth rule answers itself with the status '${code}', expected '500'"
        return 1
    fi
    code="$(printf '%s' "${dump}" | jq -r \
        --arg n "httproute/${POC_NAMESPACE}/eg-poc-weight/rule/3" '
        [ .. | objects | select(.name? == $n) ] | length')"
    if [ "${code}" != "0" ]; then
        echo "there is a cluster for the rule with the weight 0 (${code} object(s) named after it)"
        return 1
    fi

    echo "the shares are lotteries, a share of zero is no share at all, and a rule without a backend is a 500"
}

# The order of the rules of a route.
#
# Envoy Gateway sorts the rules of an HTTPRoute by specificity (path
# type, path length, headers, cookie, query parameters) — so a rule
# that matches on a header has to be written *first* to ever be
# reached. That is what the canary case (T112) found.
# `EnvoyProxy.spec.preserveRouteOrder: true` turns the sorting off: the
# rules are then checked in the order they were written.
#
# The case builds the same two rules twice — once on the main gateway
# (the sorting is on) and once on a Gateway of its own, whose
# EnvoyProxy has `preserveRouteOrder: true` (the sorting is off):
#
#   rule 0: /order, nothing else      → echo-order-plain
#   rule 1: /order + x-canary: true   → echo-order-canary
#
# Both rules answer on the same path, so the header rule is the more
# specific one — it is the only thing that tells the two rules apart.
# With the sorting on, the header rule is checked first and a marked
# request reaches the canary backend; with the sorting off, the
# catch-all rule is checked first and swallows the marked request.
#
# The order in the configuration is the evidence: in the virtual host
# of the main gateway the header rule comes first, in the virtual host
# of the Gateway with `preserveRouteOrder` the catch-all does.

# The position of a route in the virtual host of a config dump.
#
# The routes of an HTTPRoute are named after it
# ("httproute/<ns>/<route>/rule/<n>/match/<m>/*") and they sit in the
# route list of their virtual host. The position is found by the path
# of the route and the number of its rule — never by an absolute
# index: the virtual host of the main gateway holds the routes of
# every HTTPRoute of the POC, and the two rules of this case are not
# the first two of them.
#
# Usage: order_route_position <config-dump> <route> <path> <rule>
# Prints the index of the route, or nothing when it is not there.
order_route_position() {
    local dump="$1" route="$2" path="$3" rule="$4"
    printf '%s' "${dump}" | jq -r --arg p "httproute/${POC_NAMESPACE}/${route}/" \
        --arg path "${path}" --arg rule "/rule/${rule}/" '
        [ .configs[]? | select(."@type" == "type.googleapis.com/envoy.admin.v3.RoutesConfigDump")
          | (.dynamic_route_configs[]?.route_config, .static_route_configs[]?.route_config)
          | .virtual_hosts[]? | .routes | to_entries[]
          | select(.value.name? | type == "string" and startswith($p))
          | select(.value.name | contains($rule))
          | select(.value.match.path_separated_prefix? == $path) ]
        | .[0].key // empty'
}

# The order of the rules of a route.
#
# The same two rules on two Gateways: the main one, where Envoy
# Gateway sorts the rules by specificity, and one of its own, whose
# EnvoyProxy says `preserveRouteOrder: true` — so the rules are
# checked in the order they were written.
case_preserve_route_order() {
    local addr_main addr_order url_main url_order
    local dump_main dump_order pos_main_0 pos_main_1 pos_order_0 pos_order_1
    local code i

    # The Gateway of its own, its backends and its routes have to be
    # there before the case asks anything.
    kubectl -n "${POC_NAMESPACE}" wait --for=condition=Available \
        deployment/echo-order-plain deployment/echo-order-canary --timeout=120s >/dev/null || {
        echo "the backends of the order case did not come up"
        return 1
    }
    wait_for_gateway_programmed "${POC_NAMESPACE}" eg-poc-order 120 || {
        echo "gateway/eg-poc-order was not programmed"
        return 1
    }
    wait_for_envoy_proxy_ready eg-poc-order 120 || {
        echo "the proxy fleet of gateway/eg-poc-order is not ready"
        return 1
    }
    wait_for_httproute_accepted "${POC_NAMESPACE}" eg-poc-order 60 || {
        echo "the route of the order gateway was not accepted"
        return 1
    }
    wait_for_httproute_accepted "${POC_NAMESPACE}" eg-poc-order-default 60 || {
        echo "the route of the main gateway was not accepted"
        return 1
    }

    # The comparison is only a comparison if the two Gateways really
    # differ in this one setting: the main gateway must not have it.
    code="$(kubectl -n "${POC_NAMESPACE}" get envoyproxy eg-poc-proxy \
        -o jsonpath='{.spec.preserveRouteOrder}' 2>/dev/null)"
    if [ "${code}" = "true" ]; then
        echo "the EnvoyProxy of the main gateway has preserveRouteOrder: true — nothing to compare"
        return 1
    fi
    code="$(kubectl -n "${POC_NAMESPACE}" get envoyproxy eg-poc-order-proxy \
        -o jsonpath='{.spec.preserveRouteOrder}' 2>/dev/null)"
    if [ "${code}" != "true" ]; then
        echo "the EnvoyProxy of the order gateway has preserveRouteOrder: '${code}', expected 'true'"
        return 1
    fi

    addr_main="$(gateway_address "${POC_GATEWAY}")" || {
        echo "no load balancer address available"
        return 1
    }
    addr_order="$(gateway_address eg-poc-order)" || {
        echo "no load balancer address for gateway/eg-poc-order"
        return 1
    }
    url_main="http://${addr_main}"
    url_order="http://${addr_order}:8111"

    # The ServiceLB of k3s binds the host port a moment after the
    # Service exists — retry instead of failing on the first attempt.
    code=""
    for i in $(seq 1 20); do
        code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url_order}/order" 2>/dev/null)"
        [ "$code" = "200" ] && break
        sleep 2
    done
    if [ "$code" != "200" ]; then
        echo "the order gateway did not answer on ${url_order} (last code '${code}')"
        return 1
    fi

    # The main gateway: the rules are sorted, so the header rule is
    # checked first and the marked request reaches the canary backend.
    ext_request "${url_main}/order" -H 'x-canary: true' || true
    echo "main gateway, x-canary: true → ${REQ_BODY}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the main gateway answered with ${REQ_CODE}"
        return 1
    fi
    case "${REQ_BODY}" in
        *backend-canary*) ;;
        *)
            echo "the marked request reached '${REQ_BODY}', expected the canary backend"
            return 1
            ;;
    esac

    # The Gateway with preserveRouteOrder: the catch-all rule is
    # written first, so it is checked first and swallows the request.
    ext_request "${url_order}/order" -H 'x-canary: true' || true
    echo "order gateway, x-canary: true → ${REQ_BODY}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the order gateway answered with ${REQ_CODE}"
        return 1
    fi
    case "${REQ_BODY}" in
        *backend-plain*) ;;
        *)
            echo "the marked request reached '${REQ_BODY}', expected the plain backend"
            return 1
            ;;
    esac

    # And the order in the configuration. The positions are found by
    # the path of the routes — the index of a route in the virtual
    # host says nothing on its own.
    dump_main="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    dump_order="$(envoy_admin_fetch "/config_dump" eg-poc-order)" || {
        echo "cannot read the config dump of eg-poc-order"
        return 1
    }
    pos_main_0="$(order_route_position "${dump_main}" eg-poc-order-default /order 0)"
    pos_main_1="$(order_route_position "${dump_main}" eg-poc-order-default /order 1)"
    pos_order_0="$(order_route_position "${dump_order}" eg-poc-order /order 0)"
    pos_order_1="$(order_route_position "${dump_order}" eg-poc-order /order 1)"
    echo "main gateway:  catch-all=${pos_main_0}, header=${pos_main_1}"
    echo "order gateway: catch-all=${pos_order_0}, header=${pos_order_1}"

    if [ -z "${pos_main_0}" ] || [ -z "${pos_main_1}" ]; then
        echo "the two /order routes of the main gateway were not found in its config dump"
        return 1
    fi
    if [ -z "${pos_order_0}" ] || [ -z "${pos_order_1}" ]; then
        echo "the two /order routes of the order gateway were not found in its config dump"
        return 1
    fi
    if [ "${pos_main_1}" -ge "${pos_main_0}" ]; then
        echo "on the main gateway the header rule is not checked before the catch-all (${pos_main_1} vs ${pos_main_0})"
        return 1
    fi
    if [ "${pos_order_0}" -ge "${pos_order_1}" ]; then
        echo "on the order gateway the catch-all is not checked before the header rule (${pos_order_0} vs ${pos_order_1})"
        return 1
    fi

    echo "the rules are sorted by default and kept in the written order with preserveRouteOrder"
}

# The third probe type: the GRPC health check.
#
# The HTTP probe and the TCP probe are measured by the case of the
# T113 manifest. This one measures the GRPC probe — the one that
# speaks the gRPC health protocol: Envoy asks
# `grpc.health.v1.Health/Check` and the backend answers with a status
# (SERVING or NOT_SERVING).
#
# The backend of the case is the Go program of
# tests/e2e/gateway/grpc-health-server: it serves the health service
# and plain HTTP on the same port, and it changes its own answer with
# a request — the host stays the same host, so its counters are not
# reset and the thresholds of the policy can be watched.
#
# The evidence is the counters of the health checker, not the traffic:
# a host that is out of the pool may well still get the requests (the
# load balancer falls back to it when there is nothing else left), so
# "the requests still came through" says nothing about the health
# check.
#
# The body of the case runs in a subshell: the port-forward to the
# admin endpoint has to be closed when the case ends, and the subshell
# does that on every way out of it.
case_active_health_check_grpc() (
    local url dump hc cluster hc_path
    local timeout interval unhealthy healthy
    local failures_before successes_before network_before attempts_before
    local failures_at_exit successes_while_out code
    local deadline
    cluster="httproute/${POC_NAMESPACE}/eg-poc-active-health-check-grpc/rule/0"
    hc_path="/health/grpc"
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # What Envoy was told to do: the GRPC checker, not the HTTP one.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    hc="$(printf '%s' "${dump}" | jq -c --arg c "${cluster}" '
        [ .. | objects | select(.name? == $c) ] | .[0].health_checks[0] // empty')"
    if [ -z "${hc}" ]; then
        echo "the cluster ${cluster} has no health check"
        return 1
    fi
    if [ "$(printf '%s' "${hc}" | jq -r '.grpc_health_check != null')" != "true" ]; then
        echo "the health check of ${cluster} is not a GRPC one: $(printf '%s' "${hc}" | jq -c 'keys')"
        return 1
    fi
    if [ "$(printf '%s' "${hc}" | jq -r '.http_health_check != null')" = "true" ]; then
        echo "the GRPC probe has an HTTP health check"
        return 1
    fi
    timeout="$(printf '%s' "${hc}" | jq -r '.timeout // ""')"
    interval="$(printf '%s' "${hc}" | jq -r '.interval // ""')"
    unhealthy="$(printf '%s' "${hc}" | jq -r '.unhealthy_threshold // ""')"
    healthy="$(printf '%s' "${hc}" | jq -r '.healthy_threshold // ""')"
    echo "the health check: ${timeout} timeout, ${interval} interval, ${unhealthy} failures, ${healthy} successes"
    if [ "${timeout}" != "1s" ] || [ "${interval}" != "5s" ] ||
       [ "${unhealthy}" != "3" ] || [ "${healthy}" != "3" ]; then
        echo "the health check of the cluster is not the one of the policy"
        return 1
    fi

    # The backend is healthy again before the first request: a run that
    # failed halfway leaves the backend answering NOT_SERVING, and the
    # next run would start with a host that is out of the pool.
    grpc_health_backend "${url}" healthy || {
        echo "cannot change the answer of the backend"
        return 1
    }
    gw_request "${url}${hc_path}" >/dev/null
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the route ${hc_path} answered with ${REQ_CODE}, expected 200"
        return 1
    fi

    # The counters of one proxy pod. Every replica of the fleet runs its
    # own health checker, so the case watches one of them.
    trap 'admin_close' EXIT
    admin_open "${POC_GATEWAY}" || {
        echo "cannot reach the admin endpoint of ${POC_GATEWAY}"
        return 1
    }
    # A cluster that never had traffic is probed every 60 seconds
    # (Envoy's "no traffic interval"), not every five — and the load
    # balancer spreads the requests over the replicas, so the traffic
    # has to reach the pod the case watches. The case sends requests
    # until that pod has answered one.
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        grpc_hc_sample "${cluster}"
        [ "${GRPC_HC_UPSTREAM_RQ}" -gt 0 ] && break
        gw_request "${url}${hc_path}" >/dev/null
        sleep 0.2
    done
    if [ "${GRPC_HC_UPSTREAM_RQ}" -eq 0 ]; then
        echo "the proxy that is watched never answered a request"
        return 1
    fi
    # The host has to be in the pool before the case measures anything:
    # a run that failed halfway leaves the backend answering
    # NOT_SERVING, and the host of that run is still out of the pool.
    # It takes three good probes to come back.
    deadline=$((SECONDS + 120))
    while [ "$SECONDS" -lt "$deadline" ]; do
        grpc_hc_sample "${cluster}"
        [ "${GRPC_HC_HEALTHY}" = "1" ] && break
        sleep 0.2
    done
    if [ "${GRPC_HC_HEALTHY}" != "1" ]; then
        echo "the host did not come back into the pool before the case started"
        return 1
    fi
    attempts_before="${GRPC_HC_ATTEMPT}"
    failures_before="${GRPC_HC_FAILURE}"
    successes_before="${GRPC_HC_SUCCESS}"
    network_before="${GRPC_HC_NETWORK_FAILURE}"
    echo "before: attempts=${GRPC_HC_ATTEMPT}, failures=${failures_before}, successes=${successes_before}, healthy=${GRPC_HC_HEALTHY}"

    # The backend answers NOT_SERVING now. The GRPC probe got an
    # answer — the status in it is the answer — so this is a failure
    # and not a failure without an answer.
    grpc_health_backend "${url}" broken || {
        echo "cannot change the answer of the backend"
        return 1
    }
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "$deadline" ]; do
        grpc_hc_sample "${cluster}"
        [ "${GRPC_HC_HEALTHY}" = "0" ] && break
        sleep 0.2
    done
    failures_at_exit="${GRPC_HC_FAILURE}"
    if [ "${GRPC_HC_HEALTHY}" != "0" ]; then
        echo "the host is still in the pool after $((failures_at_exit - failures_before)) failures"
        return 1
    fi
    echo "the host left the pool after $((failures_at_exit - failures_before)) failures (the threshold is ${unhealthy})"
    # The threshold is *not* counted here: an answer that says "I am not
    # serving" is a definitive answer, so the host is unhealthy at
    # once — the same as the wrong status code of the HTTP probe of the
    # T113 case. The `retriableStatuses` of the policy, which is what
    # makes the HTTP threshold count, is a field of the HTTP checker
    # only: the GRPC probe has no way to ask for it.
    if [ "$((failures_at_exit - failures_before))" -ge "${unhealthy}" ]; then
        echo "the host needed ${unhealthy} failures to leave the pool — the threshold was counted"
        return 1
    fi
    if [ "${GRPC_HC_TOTAL}" != "1" ]; then
        echo "the cluster has ${GRPC_HC_TOTAL} hosts, expected one"
        return 1
    fi
    if [ "${GRPC_HC_EXCLUDED}" != "0" ]; then
        echo "the host was excluded by the outlier detection (${GRPC_HC_EXCLUDED}) — that is a different mechanism"
        return 1
    fi
    # The probe got an answer, so this is not a network failure.
    if [ "${GRPC_HC_NETWORK_FAILURE}" != "${network_before}" ]; then
        echo "the probe failed without an answer (network failures ${network_before} → ${GRPC_HC_NETWORK_FAILURE})"
        return 1
    fi
    # The traffic of the route: the host is out of the pool, but the
    # load balancer falls back to it when there is nothing else left.
    gw_request "${url}${hc_path}" >/dev/null
    code="${REQ_CODE}"
    echo "the route answered with ${code} while the host was out of the pool"

    # The backend answers SERVING again. The host comes back — but not
    # after one success: the policy asks for three.
    successes_before="${GRPC_HC_SUCCESS}"
    grpc_health_backend "${url}" healthy || {
        echo "cannot change the answer of the backend"
        return 1
    }
    deadline=$((SECONDS + 90))
    successes_while_out=0
    while [ "$SECONDS" -lt "$deadline" ]; do
        grpc_hc_sample "${cluster}"
        if [ "${GRPC_HC_HEALTHY}" = "0" ]; then
            successes_while_out="${GRPC_HC_SUCCESS}"
            sleep 0.2
            continue
        fi
        break
    done
    if [ "${GRPC_HC_HEALTHY}" != "1" ]; then
        echo "the host did not come back into the pool"
        return 1
    fi
    echo "the host came back after $((GRPC_HC_SUCCESS - successes_before)) successes"
    if [ "$((GRPC_HC_SUCCESS - successes_before))" -lt "${healthy}" ]; then
        echo "the host came back after fewer than ${healthy} successes"
        return 1
    fi
    if [ "$((successes_while_out - successes_before))" -gt 2 ]; then
        echo "the host was still out of the pool after $((successes_while_out - successes_before)) successes"
        return 1
    fi
    if [ "$((GRPC_HC_ATTEMPT - attempts_before))" -le 0 ]; then
        echo "the probe did not run (attempts ${attempts_before} → ${GRPC_HC_ATTEMPT})"
        return 1
    fi
    if [ "${GRPC_HC_NETWORK_FAILURE}" != "${network_before}" ]; then
        echo "a probe failed without an answer (network failures ${network_before} → ${GRPC_HC_NETWORK_FAILURE})"
        return 1
    fi
    echo "the GRPC probe counts the recovery threshold (${healthy} successes) but not the failure threshold (one failure takes the host out)"
)

# The counters of the GRPC health checked cluster.
#
# The stats of the admin endpoint carry the counters of every cluster of
# the proxy, so the name of the cluster is part of every lookup — a
# matcher that stops at the prefix reads the counters of the HTTP
# cluster of the T113 case as well.
#
# Usage: grpc_hc_counters <stats-text> <cluster-name>
# Sets:
#   GRPC_HC_ATTEMPT         the probes the GRPC checker made
#   GRPC_HC_SUCCESS         the probes that answered SERVING
#   GRPC_HC_FAILURE         the probes that answered NOT_SERVING
#   GRPC_HC_NETWORK_FAILURE the probes that failed without an answer
#   GRPC_HC_HEALTHY         the hosts of the cluster that are in the pool
#   GRPC_HC_TOTAL           the hosts of the cluster
#   GRPC_HC_EXCLUDED        the hosts the outlier detection excluded
#   GRPC_HC_UPSTREAM_RQ     the requests the cluster answered
grpc_hc_counters() {
    local stats="$1" cluster="$2"
    GRPC_HC_ATTEMPT="$(stat_sum "${stats}" "cluster.${cluster}.health_check.attempt")"
    GRPC_HC_SUCCESS="$(stat_sum "${stats}" "cluster.${cluster}.health_check.success")"
    GRPC_HC_FAILURE="$(stat_sum "${stats}" "cluster.${cluster}.health_check.failure")"
    GRPC_HC_NETWORK_FAILURE="$(stat_sum "${stats}" "cluster.${cluster}.health_check.network_failure")"
    GRPC_HC_HEALTHY="$(stat_sum "${stats}" "cluster.${cluster}.membership_healthy")"
    GRPC_HC_TOTAL="$(stat_sum "${stats}" "cluster.${cluster}.membership_total")"
    GRPC_HC_EXCLUDED="$(stat_sum "${stats}" "cluster.${cluster}.membership_excluded")"
    GRPC_HC_UPSTREAM_RQ="$(stat_sum "${stats}" "cluster.${cluster}.upstream_rq_total")"
}

# One sample of the counters of the GRPC health checked cluster.
#
# Usage: grpc_hc_sample <cluster-name>
grpc_hc_sample() {
    grpc_hc_counters "$(admin_get "/stats?filter=$1")" "$1"
}

# The answer of the backend of the GRPC health check case.
#
# The backend changes the answer of its health service with a request:
# a request to "/control/break" makes it answer NOT_SERVING from then
# on, a request to "/control/heal" makes it answer SERVING again. The
# host is not replaced and its address does not change — only its
# answer does.
#
# Usage: grpc_health_backend <url> broken|healthy
grpc_health_backend() {
    local url="$1" what="$2" path
    case "${what}" in
        broken) path="/control/break" ;;
        healthy) path="/control/heal" ;;
        *)
            echo "unknown answer: ${what}"
            return 1
            ;;
    esac
    gw_request "${url}/health/grpc${path}" >/dev/null || {
        echo "the control request to ${path} did not come back"
        return 1
    }
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the backend answered with ${REQ_CODE} after the ${what} request"
        return 1
    fi
    return 0
}

# Two knobs of the active health check: the protocol of the probe and
# the connection it uses.
#
# `healthCheck.active.http.protocol` says which HTTP version the probe
# is sent with. Since v1.10 the probe follows the protocol of the
# backend by default (`Auto`): an HTTP/2 request for a backend that is
# marked as h2c, an HTTP/1.1 request for every other backend.
# `HTTP1` and `HTTP2` pin the protocol of the probe.
#
# `healthCheck.active.disableConnectionReuse` says whether every probe
# opens its own connection to the backend. By default the probe keeps
# one connection open and reuses it.
#
# The backend is the conformance echo image of the client protocol case
# (T89): it serves **h2c on port 3001** and turns a request that is not
# h2c away with "400 Expected h2c request". The protocol of the probe
# is therefore not a guess — the backend says it out loud, and its
# answer tells the two protocols apart.
#
# Two Services select the Pods of that backend: "echo-h2c" says that
# the upstream connection is HTTP/2, "echo-hc-ws" says that it is
# HTTP/1.1. Five routes and five policies use them, and the case
# compares the counters of the five clusters:
#
#   auto      h2c backend, no protocol       the probe is HTTP/2
#   http1     h2c backend, protocol HTTP1    the probe is HTTP/1.1
#   noreuse   h2c backend, no reuse          the probe is HTTP/2 and
#                                            every probe opens a
#                                            connection of its own
#   auto-ws   HTTP/1.1 backend, no protocol  the probe is HTTP/1.1
#   http2-ws  HTTP/1.1 backend, protocol
#             HTTP2                          the probe is HTTP/2
#
# The last two are the point of the knob: the same backend and the
# same Service, and only the pinned protocol makes the difference.
#
# The evidence is the counters of the health checker, not the traffic:
# a host that is out of the pool may well still get the requests (the
# load balancer falls back to it when there is nothing else left), and
# a host that is in the pool may well answer with an error (the health
# endpoint and the application endpoint can speak different
# protocols). The case measures both and keeps them apart.
#
# The body of the case runs in a subshell: the port-forward to the
# admin endpoint has to be closed when the case ends, and the subshell
# does that on every way out of it.
case_health_check_protocol_and_connection() (
    local url dump hc cluster stats before after
    local c_auto c_http1 c_noreuse c_autows c_http2ws
    local deadline delta probes cx_noreuse cx_auto pool
    local code_auto code_http1 code_noreuse code_autows code_http2ws
    local successes failures
    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }
    c_auto="httproute/${POC_NAMESPACE}/eg-poc-hc-proto-auto/rule/0"
    c_http1="httproute/${POC_NAMESPACE}/eg-poc-hc-proto-http1/rule/0"
    c_noreuse="httproute/${POC_NAMESPACE}/eg-poc-hc-proto-noreuse/rule/0"
    c_autows="httproute/${POC_NAMESPACE}/eg-poc-hc-proto-auto-ws/rule/0"
    c_http2ws="httproute/${POC_NAMESPACE}/eg-poc-hc-proto-http2-ws/rule/0"

    # What Envoy was told to do. The dump writes the protocol of the
    # probe only when it is HTTP/2 — a probe that goes out as HTTP/1.1
    # has no codec_client_type at all, so the dump cannot tell an
    # explicitly pinned HTTP/1.1 from the one that the protocol of the
    # backend asked for. The answer of the backend is what tells the
    # two apart, and the case measures it below.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }
    hc_proto_check "${dump}" "${c_auto}" "HTTP2" || return 1
    hc_proto_check "${dump}" "${c_http1}" "HTTP1" || return 1
    hc_proto_check "${dump}" "${c_noreuse}" "HTTP2" || return 1
    hc_proto_check "${dump}" "${c_autows}" "HTTP1" || return 1
    hc_proto_check "${dump}" "${c_http2ws}" "HTTP2" || return 1
    echo "the probe of the h2c backend is sent with HTTP/2, the one of the HTTP/1.1 backend with HTTP/1.1"

    # The connection of the probe. Only the policy with
    # `disableConnectionReuse` says something about it, and what it says
    # is that the connection is not reused.
    hc="$(hc_proto_health_check "${dump}" "${c_noreuse}")"
    if [ "$(hc_proto_reuse "${hc}")" != "false" ]; then
        echo "the health check of ${c_noreuse} does not switch the reuse of the connection off"
        return 1
    fi
    for cluster in "${c_auto}" "${c_http1}" "${c_autows}" "${c_http2ws}"; do
        hc="$(hc_proto_health_check "${dump}" "${cluster}")"
        if [ "$(hc_proto_reuse "${hc}")" != "unset" ]; then
            echo "the health check of ${cluster} says something about the reuse of the connection"
            return 1
        fi
    done
    echo "only the policy with disableConnectionReuse touches the connection of the probe"

    # The traffic of the routes. It is also what makes the health
    # checker use the interval of the policy: a cluster that never had
    # traffic is probed every 60 seconds (Envoy's "no traffic
    # interval"), not every five.
    #
    # The answers tell the two things apart that the case is about: the
    # traffic of a route follows the protocol of its Service, the probe
    # of the same route follows the protocol of the policy.
    gw_request "${url}/hcproto/auto" >/dev/null
    code_auto="${REQ_CODE}"
    gw_request "${url}/hcproto/http1" >/dev/null
    code_http1="${REQ_CODE}"
    gw_request "${url}/hcproto/noreuse" >/dev/null
    code_noreuse="${REQ_CODE}"
    gw_request "${url}/hcproto/auto-ws" >/dev/null
    code_autows="${REQ_CODE}"
    gw_request "${url}/hcproto/http2-ws" >/dev/null
    code_http2ws="${REQ_CODE}"
    echo "the routes answered with ${code_auto}, ${code_http1}, ${code_noreuse}, ${code_autows} and ${code_http2ws}"
    # The h2c backend answers the traffic of the h2c Service, and turns
    # the traffic of the HTTP/1.1 Service away with a 400.
    if [ "${code_auto}" != "200" ] || [ "${code_http1}" != "200" ] ||
       [ "${code_noreuse}" != "200" ]; then
        echo "the traffic of the h2c backend did not answer with 200"
        return 1
    fi
    if [ "${code_autows}" != "400" ] || [ "${code_http2ws}" != "400" ]; then
        echo "the traffic of the HTTP/1.1 Service did not answer with the 400 of the backend"
        return 1
    fi

    # The counters of one proxy pod. Every replica of the fleet runs its
    # own health checker, so the case watches one of them — and the
    # traffic has to reach that one: the load balancer spreads the
    # requests over the replicas.
    trap 'admin_close' EXIT
    admin_open "${POC_GATEWAY}" || {
        echo "cannot reach the admin endpoint of ${POC_GATEWAY}"
        return 1
    }
    deadline=$((SECONDS + 60))
    while [ "$SECONDS" -lt "${deadline}" ]; do
        gw_request "${url}/hcproto/auto" >/dev/null
        gw_request "${url}/hcproto/http1" >/dev/null
        gw_request "${url}/hcproto/noreuse" >/dev/null
        gw_request "${url}/hcproto/auto-ws" >/dev/null
        gw_request "${url}/hcproto/http2-ws" >/dev/null
        stats="$(hc_proto_stats)"
        probes=0
        for cluster in "${c_auto}" "${c_http1}" "${c_noreuse}" "${c_autows}" "${c_http2ws}"; do
            if [ "$(hc_proto_stat "${stats}" "${cluster}" "upstream_rq_total")" -gt 0 ]; then
                probes=$((probes + 1))
            fi
        done
        [ "${probes}" -eq 5 ] && break
        sleep 0.2
    done
    if [ "${probes}" -ne 5 ]; then
        echo "the proxy that is watched did not answer all five routes (${probes} of 5)"
        return 1
    fi

    # The counters before the window. The case waits for two probes of
    # every cluster: one probe is not enough to tell a connection that
    # is reused from a connection that is opened again.
    before="$(hc_proto_stats)"
    deadline=$((SECONDS + 120))
    probes=0
    while [ "$SECONDS" -lt "${deadline}" ]; do
        stats="$(hc_proto_stats)"
        probes=0
        for cluster in "${c_auto}" "${c_http1}" "${c_noreuse}" "${c_autows}" "${c_http2ws}"; do
            delta="$(hc_proto_delta "${before}" "${stats}" "${cluster}" "health_check.attempt")"
            [ "${delta}" -ge 2 ] && probes=$((probes + 1))
        done
        [ "${probes}" -eq 5 ] && break
        sleep 0.5
    done
    after="$(hc_proto_stats)"
    if [ "${probes}" -ne 5 ]; then
        echo "the probes did not run in every cluster (${probes} of 5)"
        return 1
    fi

    # The protocol of the probe: the backend answers 200 to a probe
    # that is h2c and 400 to every other one, so the counters say which
    # protocol the probe was sent with.
    #
    # The h2c backend, no protocol in the policy: the probe follows the
    # protocol of the backend and is sent with HTTP/2.
    delta="$(hc_proto_delta "${before}" "${after}" "${c_auto}" "health_check.success")"
    if [ "${delta}" -lt 2 ]; then
        echo "the probe of the h2c backend succeeded ${delta} times, expected at least two"
        return 1
    fi
    if [ "$(hc_proto_delta "${before}" "${after}" "${c_auto}" "health_check.failure")" != "0" ]; then
        echo "the probe of the h2c backend failed, but it is sent with HTTP/2 and the backend answers 200"
        return 1
    fi
    echo "the probe of the h2c backend is sent with HTTP/2: ${delta} successes, no failures"

    # The h2c backend, protocol HTTP1: the probe goes out as HTTP/1.1
    # and the backend turns it away with a 400. That is a failure with
    # an answer — not a failure without one — and the host leaves the
    # pool at once (the threshold of the policy is not counted, the
    # same as the wrong status code of the T113 case).
    delta="$(hc_proto_delta "${before}" "${after}" "${c_http1}" "health_check.failure")"
    if [ "${delta}" -lt 2 ]; then
        echo "the probe with protocol HTTP1 failed ${delta} times, expected at least two"
        return 1
    fi
    if [ "$(hc_proto_delta "${before}" "${after}" "${c_http1}" "health_check.success")" != "0" ]; then
        echo "the probe with protocol HTTP1 succeeded, but the backend turns a request that is not h2c away"
        return 1
    fi
    if [ "$(hc_proto_delta "${before}" "${after}" "${c_http1}" "health_check.network_failure")" != "0" ]; then
        echo "the probe with protocol HTTP1 failed without an answer, but the backend answers with a 400"
        return 1
    fi
    if [ "$(hc_proto_stat "${after}" "${c_http1}" "membership_healthy")" != "0" ]; then
        echo "the host of the cluster with protocol HTTP1 is still in the pool"
        return 1
    fi
    echo "the probe with protocol HTTP1 is sent with HTTP/1.1: ${delta} failures, no successes, no failures without an answer, the host is out of the pool"

    # The HTTP/1.1 backend, no protocol in the policy: the probe
    # follows the protocol of the backend and goes out as HTTP/1.1 —
    # and the backend turns it away with a 400.
    delta="$(hc_proto_delta "${before}" "${after}" "${c_autows}" "health_check.failure")"
    if [ "${delta}" -lt 2 ]; then
        echo "the probe of the HTTP/1.1 backend failed ${delta} times, expected at least two"
        return 1
    fi
    if [ "$(hc_proto_delta "${before}" "${after}" "${c_autows}" "health_check.success")" != "0" ]; then
        echo "the probe of the HTTP/1.1 backend succeeded, but the backend turns a request that is not h2c away"
        return 1
    fi
    if [ "$(hc_proto_stat "${after}" "${c_autows}" "membership_healthy")" != "0" ]; then
        echo "the host of the cluster with the HTTP/1.1 backend is still in the pool"
        return 1
    fi
    echo "the probe of the HTTP/1.1 backend is sent with HTTP/1.1: ${delta} failures, the host is out of the pool"

    # The HTTP/1.1 backend, protocol HTTP2: the probe goes out as
    # HTTP/2 and the backend answers 200 — even though the traffic of
    # the route is HTTP/1.1 and gets a 400. The health check is green
    # and every request fails.
    delta="$(hc_proto_delta "${before}" "${after}" "${c_http2ws}" "health_check.success")"
    if [ "${delta}" -lt 2 ]; then
        echo "the probe with protocol HTTP2 succeeded ${delta} times, expected at least two"
        return 1
    fi
    if [ "$(hc_proto_delta "${before}" "${after}" "${c_http2ws}" "health_check.failure")" != "0" ]; then
        echo "the probe with protocol HTTP2 failed, but the backend answers a request that is h2c with 200"
        return 1
    fi
    if [ "$(hc_proto_stat "${after}" "${c_http2ws}" "membership_healthy")" != "1" ]; then
        echo "the host of the cluster with protocol HTTP2 is not in the pool"
        return 1
    fi
    echo "the probe with protocol HTTP2 is sent with HTTP/2: ${delta} successes, the host is in the pool — while the traffic of the route answers with ${code_http2ws}"

    # The connection of the probe. The cluster of the policy with
    # `disableConnectionReuse` opens a connection for every probe, the
    # other one keeps one connection and reuses it.
    #
    # The counter is the number of the HTTP/2 connections of the
    # cluster, and it counts the connections of the probes as well as
    # the ones of the traffic.
    delta="$(hc_proto_delta "${before}" "${after}" "${c_noreuse}" "health_check.attempt")"
    cx_noreuse="$(hc_proto_delta "${before}" "${after}" "${c_noreuse}" "http2.nghttp2_upstream_connections")"
    cx_auto="$(hc_proto_delta "${before}" "${after}" "${c_auto}" "http2.nghttp2_upstream_connections")"
    echo "the connections of the cluster: ${cx_noreuse} without the reuse, ${cx_auto} with it (${delta} probes)"
    if [ "${cx_noreuse}" -lt "${delta}" ]; then
        echo "the cluster with disableConnectionReuse opened ${cx_noreuse} connections for ${delta} probes"
        return 1
    fi
    if [ "${cx_auto}" -ge "${delta}" ]; then
        echo "the cluster without disableConnectionReuse opened ${cx_auto} connections for ${delta} probes"
        return 1
    fi
    # The probe does not use the pool of the cluster: the connections
    # of the traffic are counted by another counter, and that one does
    # not follow the probes.
    pool="$(hc_proto_delta "${before}" "${after}" "${c_noreuse}" "upstream_cx_total")"
    if [ "${pool}" -ge "$(hc_proto_delta "${before}" "${after}" "${c_noreuse}" "health_check.attempt")" ]; then
        echo "the pool of the cluster opened ${pool} connections for the probes — the probe does not use the pool"
        return 1
    fi
    echo "every probe of the cluster with disableConnectionReuse opens a connection of its own, and the pool of the cluster does not move"

    # Every probe is either a success or a failure, and the two add up
    # to the number of the probes.
    for cluster in "${c_auto}" "${c_http1}" "${c_noreuse}" "${c_autows}" "${c_http2ws}"; do
        delta="$(hc_proto_delta "${before}" "${after}" "${cluster}" "health_check.attempt")"
        successes="$(hc_proto_delta "${before}" "${after}" "${cluster}" "health_check.success")"
        failures="$(hc_proto_delta "${before}" "${after}" "${cluster}" "health_check.failure")"
        if [ "${delta}" -ne "$((successes + failures))" ]; then
            echo "the successes and the failures of ${cluster} do not add up to its probes"
            return 1
        fi
        if [ "$(hc_proto_stat "${after}" "${cluster}" "membership_total")" != "1" ]; then
            echo "the cluster ${cluster} does not have exactly one host"
            return 1
        fi
        if [ "$(hc_proto_stat "${after}" "${cluster}" "membership_excluded")" != "0" ]; then
            echo "the host of ${cluster} was excluded by the outlier detection — that is a different mechanism"
            return 1
        fi
    done
    echo "the probe follows the protocol of the backend, the knob pins it, and the connection of the probe is its own unless the policy says otherwise"
)

# The health check of a cluster, out of the config dump.
#
# The name of a cluster shows up in more than one place of the dump,
# and not every place carries health checks, so the health checks of
# every object with that name are collected and the first one is
# taken.
#
# Usage: hc_proto_health_check <config-dump> <cluster-name>
hc_proto_health_check() {
    printf '%s' "$1" | jq -c --arg c "$2" '
        [ .. | objects | select(.name? == $c) ] | map(.health_checks[]?) | .[0] // empty'
}

# The protocol of the probe, out of the health check of a cluster.
#
# The dump leaves the field out when the probe goes out as HTTP/1.1,
# so the absence of the field is the way to say HTTP/1.1.
#
# Usage: hc_proto_codec <health-check>
hc_proto_codec() {
    printf '%s' "$1" | jq -r '.http_health_check.codec_client_type // "HTTP1"'
}

# The reuse of the connection of the probe, out of the health check of a
# cluster: "unset", "true" or "false".
#
# The alternative operator of jq is not usable here: it gives the
# right side when the left side is false, and false is one of the
# answers the field can have.
#
# Usage: hc_proto_reuse <health-check>
hc_proto_reuse() {
    printf '%s' "$1" | jq -r '
        if .reuse_connection == null then "unset" else (.reuse_connection | tostring) end'
}

# The check of the health check of a cluster: it is an HTTP probe, it
# asks for "/probe", and it is sent with the protocol the case expects.
#
# Usage: hc_proto_check <config-dump> <cluster-name> <expected-protocol>
hc_proto_check() {
    local dump="$1" cluster="$2" want="$3" hc codec
    hc="$(hc_proto_health_check "${dump}" "${cluster}")"
    if [ -z "${hc}" ]; then
        echo "the cluster ${cluster} has no health check"
        return 1
    fi
    if [ "$(printf '%s' "${hc}" | jq -r '.http_health_check != null')" != "true" ]; then
        echo "the health check of ${cluster} is not an HTTP one"
        return 1
    fi
    if [ "$(printf '%s' "${hc}" | jq -r '.http_health_check.path // ""')" != "/probe" ]; then
        echo "the probe of ${cluster} does not ask for '/probe'"
        return 1
    fi
    codec="$(hc_proto_codec "${hc}")"
    if [ "${codec}" != "${want}" ]; then
        echo "the probe of ${cluster} is sent with ${codec}, expected ${want}"
        return 1
    fi
    return 0
}

# The counters of the clusters of the case.
#
# The stats of the admin endpoint carry the counters of every cluster of
# the proxy, so the name of the cluster is part of every lookup — the
# names of the clusters of this case begin with one another
# ("eg-poc-hc-proto-auto" is the beginning of
# "eg-poc-hc-proto-auto-ws"), and a matcher that stops at the prefix
# reads the counters of the wrong cluster.
#
# Usage: hc_proto_stats
hc_proto_stats() {
    admin_get "/stats?filter=hc-proto-"
}

# One counter of one cluster, out of the text of the stats.
#
# Usage: hc_proto_stat <stats-text> <cluster-name> <counter>
hc_proto_stat() {
    stat_sum "$1" "cluster.$2.$3"
}

# The difference of one counter between two samples.
#
# Usage: hc_proto_delta <before-stats> <after-stats> <cluster-name> <counter>
hc_proto_delta() {
    local before a b
    b="$(stat_sum "$1" "cluster.$3.$4")"
    a="$(stat_sum "$2" "cluster.$3.$4")"
    printf '%s' "$((a - b))"
}

# The runner line of the case:
#   run_case "T122 the protocol of the probe and its connection (BackendTrafficPolicy)" case_health_check_protocol_and_connection

# ---------------------------------------------------------------------------
# The upstream connection parameters of a BackendTrafficPolicy
# ---------------------------------------------------------------------------

# The cluster of one of the routes of the upstream parameters case.
#
# The name of a cluster follows the route it belongs to:
# "httproute/<namespace>/<route>/rule/<index>".
#
# Usage: t119_cluster <config-dump> <route-name>
t119_cluster() {
    local dump="$1" route="$2"
    printf '%s' "${dump}" | jq -c --arg c "httproute/${POC_NAMESPACE}/${route}/rule/0" '
        [ .. | objects
          | select(.["@type"]? == "type.googleapis.com/envoy.config.cluster.v3.Cluster")
          | select(.name? == $c) ] | .[0] // empty' 2>/dev/null
}

# A field of the cluster of one of the routes of the upstream
# parameters case. A field that is not there reads "none".
#
# Usage: t119_cluster_field <config-dump> <route-name> <jq-path>
t119_cluster_field() {
    local dump="$1" route="$2" path="$3" value
    value="$(t119_cluster "${dump}" "${route}" |
        jq -r "${path} | if . == null then \"none\" else tostring end" 2>/dev/null)"
    printf '%s' "${value:-none}"
}

# The threshold of the compressor filter of the listener.
#
# Envoy Gateway writes the compressor filter once for the whole
# listener, so this is the threshold of the *listener* — not of a
# route. A listener without a compressor has no such filter, and the
# threshold reads "none".
#
# Usage: t119_compressor_threshold <config-dump>
t119_compressor_threshold() {
    printf '%s' "$1" | jq -r '
        [ .configs[] | select(.["@type"]? | test("ListenersConfigDump"))
          | .dynamic_listeners[] | .active_state.listener.default_filter_chain.filters[]?
          | .typed_config.http_filters[]?
          | select(.typed_config?["@type"]? == "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor")
          | .typed_config.response_direction_config.common_config.min_content_length ]
        | .[0] // "none"' 2>/dev/null
}

# The compressor settings of one route — the per-route config of the
# filter. An empty one reads "{}".
#
# Usage: t119_route_compressor <config-dump> <route-name>
t119_route_compressor() {
    local dump="$1" route="$2"
    printf '%s' "${dump}" | jq -r --arg r "${route}" '
        [ .. | objects
          | select(.name? | type == "string" and contains($r))
          | .route?.typed_per_filter_config?["envoy.filters.http.compressor.gzip"]?
          | .overrides?.response_direction_config? ]
        | map(select(. != null)) | .[0] // "{}"' 2>/dev/null
}

# The path that makes the answer of the nginx backend of the case
# exactly <size> bytes long. The answer is "len=" + the path + a
# newline, so the path has to be <size> - 5 characters long.
#
# The prefix is followed by a slash: a `PathPrefix` of the Gateway API
# matches on the element boundaries, so "/u-compress" does not match
# "/u-compressabc" — only "/u-compress/" and what follows it.
#
# Usage: t119_path <path-prefix> <size>
t119_path() {
    local prefix="$1" size="$2" len
    len=$(( size - 6 - ${#prefix} ))
    printf '%s/%*s' "${prefix}" "${len}" '' | tr ' ' 'a'
}

# The upstream connection parameters of a BackendTrafficPolicy.
#
# Four settings of the policy end up in the cluster of the route:
# `http1` and `http2` (the settings of the upstream connection),
# `dns` (the resolver of the name of an FQDN backend) and
# `compressor` (the compressor of the response).
#
# The measurement says two things the API reference does not promise:
#
#   * the policy does **not** choose the protocol of the upstream
#     connection — the backendRef does. The `http1`/`http2` blocks
#     carry the settings of the protocol that was chosen anyway, and a
#     block that names the other protocol is dropped without a word.
#   * the threshold of the compressor (`minContentLength`) is a setting
#     of the *listener*, not of the route. Two policies with two
#     thresholds on one listener cannot both be in force, and the route
#     whose threshold lost behaves as if its policy had no threshold.
#
# The evidence is the cluster in the config dump and the protocol the
# backend reports in its answer.
case_backend_traffic_policy_upstream_params() {
    local url dump policy headers path value a b threshold
    local proto='.typed_extension_protocol_options."envoy.extensions.upstreams.http.v3.HttpProtocolOptions".explicit_http_config'

    url="$(gateway_service_url)" || { echo "gateway service not found"; return 1; }

    # A policy that was not accepted never reaches the data plane: the
    # routes would then behave the same for a reason that has nothing
    # to do with the settings under test.
    for policy in eg-poc-upstream-http1 eg-poc-upstream-http1-opts \
        eg-poc-upstream-http2 eg-poc-upstream-http2-force \
        eg-poc-upstream-dns eg-poc-upstream-compress \
        eg-poc-upstream-compress-big; do
        if [ "$(backend_traffic_policy_accepted "${policy}" status)" != "True" ]; then
            echo "the policy ${policy} was not accepted: $(backend_traffic_policy_accepted "${policy}" reason) — $(backend_traffic_policy_accepted "${policy}" message)"
            return 1
        fi
    done

    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_GATEWAY}"
        return 1
    }

    # 1. `http1` on a backend that speaks h2c.
    #
    # The policy says HTTP/1.1, the Service says h2c. The upstream
    # stays HTTP/2: the backend reports the protocol it saw, and the
    # cluster of the route still holds the options of HTTP/2.
    gw_request "${url}/u-http1" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the upstream did not speak HTTP/2 — the policy asked for HTTP/1.1: ${REQ_BODY}"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-http1 "${proto}.http_protocol_options")"
    if [ "${value}" != "none" ]; then
        echo "the cluster of the http1 route holds the options of HTTP/1 (${value})"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-http1 "${proto}.http2_protocol_options")"
    if [ "${value}" = "none" ]; then
        echo "the cluster of the http1 route has no options of HTTP/2 — the upstream is not HTTP/2"
        return 1
    fi
    echo "http1: {} on an h2c backend: the upstream stayed HTTP/2"

    # The control: the same backend, without a policy. Without it the
    # line above could be the answer of the backend and not of the
    # policy.
    gw_request "${url}/u-http1-plain" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the control route did not speak HTTP/2: ${REQ_BODY}"
        return 1
    fi

    # 2. The `http1` block *is* translated — when the protocol of the
    # upstream is HTTP/1.1 anyway.
    #
    # The backend of this route says HTTP/1.1 (`appProtocol:
    # kubernetes.io/ws`), and the setting of the policy (the trailers
    # of the response are passed on) shows up in the cluster.
    gw_request "${url}/u-http1-opts" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the HTTP/1.1 backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/1.1" <<<"${REQ_BODY}"; then
        echo "the upstream did not speak HTTP/1.1: ${REQ_BODY}"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-http1-opts "${proto}.http_protocol_options.enable_trailers")"
    if [ "${value}" != "true" ]; then
        echo "the setting of HTTP/1 did not reach the cluster (enable_trailers=${value})"
        return 1
    fi
    echo "http1: {enableTrailers: true} on an HTTP/1.1 backend: the setting reached the cluster"

    # 3. `http2` on a backend that speaks h2c: the settings arrive.
    gw_request "${url}/u-http2" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the h2c backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/2.0" <<<"${REQ_BODY}"; then
        echo "the upstream did not speak HTTP/2: ${REQ_BODY}"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-http2 "${proto}.http2_protocol_options.max_concurrent_streams")"
    if [ "${value}" != "42" ]; then
        echo "the cluster holds max_concurrent_streams=${value}, expected 42"
        return 1
    fi
    echo "http2: {maxConcurrentStreams: 42} on an h2c backend: the setting reached the cluster"

    # 4. `http2` on a backend that speaks HTTP/1.1: the block is
    # dropped — the upstream stays HTTP/1.1 and the settings are gone.
    gw_request "${url}/u-http2-force" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the HTTP/1.1 backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    if ! grep -q "HTTP/1.1" <<<"${REQ_BODY}"; then
        echo "the upstream did not speak HTTP/1.1: ${REQ_BODY}"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-http2-force "${proto}.http2_protocol_options.max_concurrent_streams")"
    if [ "${value}" != "none" ]; then
        echo "the cluster holds max_concurrent_streams=${value}, expected the block to be dropped"
        return 1
    fi
    echo "http2: {maxConcurrentStreams: 7} on an HTTP/1.1 backend: the block was dropped"

    # 5. `dns`: the resolver of the name of an FQDN backend.
    #
    # The three settings are all not the default: the defaults are 30s,
    # true and V4_PREFERRED, and a setting that equals the default
    # would prove nothing.
    gw_request "${url}/u-dns" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 from the FQDN backend, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns '.cluster_type.typed_config.dns_refresh_rate')"
    if [ "${value}" != "90s" ]; then
        echo "the cluster refreshes the name every ${value}, expected 90s"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns '.cluster_type.typed_config.dns_lookup_family')"
    if [ "${value}" != "ALL" ]; then
        echo "the cluster resolves with ${value}, expected ALL"
        return 1
    fi
    # `respectDnsTtl: false` is the default of the protobuf, so it is
    # not written at all — the control writes it out as true.
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns '.cluster_type.typed_config.respect_dns_ttl')"
    if [ "${value}" != "none" ]; then
        echo "the cluster respects the TTL of the name (${value}), expected it not to"
        return 1
    fi
    # The control: the same backend without a policy.
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns-plain '.cluster_type.typed_config.dns_refresh_rate')"
    if [ "${value}" != "30s" ]; then
        echo "the control cluster refreshes the name every ${value}, expected 30s"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns-plain '.cluster_type.typed_config.dns_lookup_family')"
    if [ "${value}" != "V4_PREFERRED" ]; then
        echo "the control cluster resolves with ${value}, expected V4_PREFERRED"
        return 1
    fi
    value="$(t119_cluster_field "${dump}" eg-poc-upstream-dns-plain '.cluster_type.typed_config.respect_dns_ttl')"
    if [ "${value}" != "true" ]; then
        echo "the control cluster respects the TTL of the name (${value}), expected true"
        return 1
    fi
    echo "dns: 90s, ALL and no TTL — against the defaults 30s, V4_PREFERRED and the TTL"

    # 6. `compressor`: the threshold of the policy.
    #
    # The compressor filter of Envoy is *one* filter for the whole
    # listener, and the threshold of the policy lands in it. Two
    # policies with two thresholds on one listener therefore cannot
    # both be in force — and the route whose threshold lost behaves as
    # if its policy had no threshold at all.
    #
    # The two thresholds of the case are 60 and 100 bytes. Which one
    # is in force depends on the order the two policies were written
    # in, so the case does not ask for a specific one: it asks that
    # the listener holds *one* of them, that both routes behave the
    # same, and that the behaviour contradicts one of the two
    # policies.
    value="$(t119_compressor_threshold "${dump}")"
    threshold="${value}"
    echo "the threshold of the listener: ${threshold}"
    if [ "${threshold}" != "60" ] && [ "${threshold}" != "100" ]; then
        echo "the listener holds a threshold of ${threshold}, expected one of the two of the policies (60, 100)"
        return 1
    fi
    # The per-route config of the two routes: neither of them carries
    # a threshold of its own — the threshold is the listener's.
    for route in eg-poc-upstream-compress eg-poc-upstream-compress-big; do
        value="$(t119_route_compressor "${dump}" "${route}")"
        if [ "${value}" != "{}" ]; then
            echo "the route ${route} carries a threshold of its own: ${value}"
            return 1
        fi
    done

    # An answer below both thresholds: not compressed on either route.
    for route in u-compress u-compress-big; do
        path="$(t119_path "/${route}" 40)"
        headers="$(gw_response_headers "${url}${path}" -H 'Accept-Encoding: gzip')"
        if grep -qi "^content-encoding: gzip" <<<"${headers}"; then
            echo "the 40 byte answer of ${path} was compressed"
            return 1
        fi
    done

    # An answer above both thresholds: compressed on both routes.
    for route in u-compress u-compress-big; do
        path="$(t119_path "/${route}" 150)"
        headers="$(gw_response_headers "${url}${path}" -H 'Accept-Encoding: gzip')"
        if ! grep -qi "^content-encoding: gzip" <<<"${headers}"; then
            echo "the 150 byte answer of ${path} was not compressed"
            return 1
        fi
    done

    # An answer between the two thresholds: the same on both routes.
    #
    # If the listener holds 100, the route whose policy says 60 does
    # not compress an answer of 80 bytes — its own threshold is gone.
    # If the listener holds 60, the route whose policy says 100 does
    # compress it — that threshold is gone. Either way one of the two
    # policies is not in force.
    a="$(gw_response_headers "${url}$(t119_path "/u-compress" 80)" -H 'Accept-Encoding: gzip')"
    b="$(gw_response_headers "${url}$(t119_path "/u-compress-big" 80)" -H 'Accept-Encoding: gzip')"
    if grep -qi "^content-encoding: gzip" <<<"${a}" && ! grep -qi "^content-encoding: gzip" <<<"${b}"; then
        echo "the two routes answered the 80 byte answer differently — the threshold is not the listener's"
        return 1
    fi
    if ! grep -qi "^content-encoding: gzip" <<<"${a}" && grep -qi "^content-encoding: gzip" <<<"${b}"; then
        echo "the two routes answered the 80 byte answer differently — the threshold is not the listener's"
        return 1
    fi
    if grep -qi "^content-encoding: gzip" <<<"${a}"; then
        echo "the 80 byte answer is compressed on both routes — the threshold of 100 is not in force"
    else
        echo "the 80 byte answer is not compressed on either route — the threshold of 60 is not in force"
    fi

    # The compressor is a setting of the route: a route without a
    # compressor policy is never compressed, however big its answer.
    path="$(t119_path "/u-dns-plain" 150)"
    headers="$(gw_response_headers "${url}${path}" -H 'Accept-Encoding: gzip')"
    if grep -qi "^content-encoding: gzip" <<<"${headers}"; then
        echo "the 150 byte answer of ${path} was compressed — the route has no compressor policy"
        return 1
    fi
    echo "compressor: the threshold is the listener's (${threshold}), and a route without a policy is never compressed"
}

# ---------------------------------------------------------------------------
# The compression of the response: the algorithms and the choice
# ---------------------------------------------------------------------------

# The answer of the gateway: the headers it came with, the size of the
# body and the ETag.
#
# The body of a compressed answer is binary, so it is written to a
# file and only its size is kept.
#
# Usage: compress_probe <url> <accept-encoding>
#   COMP_ENCODING — the content-encoding of the answer ("" if none)
#   COMP_ETAG     — the ETag of the answer ("" if none)
#   COMP_SIZE     — the size of the body that came back
COMP_ENCODING=""
COMP_ETAG=""
COMP_SIZE=""
compress_probe() {
    local url="$1" ae="$2" body headers
    body="$(mktemp)"
    headers="$(curl -sS --max-time 15 -D - -o "${body}" \
        -H "Accept-Encoding: ${ae}" "${url}" 2>/dev/null | tr -d '\r')"
    COMP_ENCODING="$(printf '%s\n' "${headers}" | grep -i '^content-encoding:' |
        head -1 | sed 's/^[^:]*: *//')"
    COMP_ETAG="$(printf '%s\n' "${headers}" | grep -i '^etag:' |
        head -1 | sed 's/^[^:]*: *//')"
    COMP_SIZE="$(wc -c < "${body}" | tr -d ' ')"
    rm -f "${body}"
}

# The path that makes the answer of the nginx backend of the
# compression case exactly <size> bytes long. The answer is "len=" +
# the path + a newline, so the path has to be <size> - 5 characters
# long.
#
# Usage: compress_path <size>
compress_path() {
    printf '/%*s' "$(( $1 - 6 ))" '' | tr ' ' 'a'
}

# The compressor filters of a listener, in the order they are in the
# chain: the algorithm of each of them and whether it is the one that
# wins the tie between two algorithms with the same q-value.
#
# Usage: compress_filters <config-dump> <port>
compress_filters() {
    printf '%s' "$1" | jq -r --argjson p "$2" '
        [ .configs[] | select(.["@type"]? | test("ListenersConfigDump"))
          | .dynamic_listeners[]
          | select(.active_state.listener.address.socket_address.port_value == $p)
          | .active_state.listener.default_filter_chain.filters[]?.typed_config.http_filters[]?
          | select(.typed_config?["@type"]? == "type.googleapis.com/envoy.extensions.filters.http.compressor.v3.Compressor")
          | "\(.name | split(".") | last)=\(.typed_config.choose_first // false)" ]
        | join(" ")' 2>/dev/null
}

# The tuning of the algorithm of a route — the per-route config of the
# compressor filter.
#
# Usage: compress_route_library <config-dump> <route-name> <filter>
compress_route_library() {
    printf '%s' "$1" | jq -r --arg r "$2" --arg f "$3" '
        [ .. | objects
          | select(.name? | type == "string" and contains($r))
          | (.route?.typed_per_filter_config? // .typed_per_filter_config?) as $tpc
          | $tpc[$f]?.overrides?.compressor_library?.typed_config ]
        | map(select(. != null)) | .[0] // "{}"' 2>/dev/null
}

# The metadata that Envoy Gateway writes into the xDS resources: where
# the resource came from (the Gateway API object it was translated
# from) and which policies were attached to it.
#
# It sits under metadata.filter_metadata["envoy-gateway"], with two
# keys: "resources" (the origin) and "policies" (what was attached).
#
# The origin of a route is on the route itself and on the cluster that
# belongs to it (the cluster is named after the route rule); the
# policies are on the route only.
#
# Usage: gw_meta <config-dump> <regexp of the xds name>
gw_meta() {
    printf '%s' "$1" | jq -r --arg n "$2" '
        [ .. | objects
          | select(.name? | type == "string" and test($n))
          | .metadata?.filter_metadata?["envoy-gateway"]? ]
        | map(select(. != null)) | .[0] // "{}"' 2>/dev/null
}

# The same metadata, but the one of a listener: it sits on the virtual
# host of the route configuration, and the sectionName of the origin
# is the name of the listener.
#
# A gateway has several listeners and every one of them has a virtual
# host of its own, so the listener is named: the virtual host of a
# listener is called "<namespace>/<gateway>/<listener>/<host>". The
# name of the virtual host says which listener it serves, the metadata
# says where it came from — and the case checks that the two agree.
#
# Usage: gw_meta_vhost <config-dump> <gateway name> <listener name>
gw_meta_vhost() {
    printf '%s' "$1" | jq -r --arg g "$2" --arg l "$3" '
        [ .configs[]?
          | select(.["@type"]? | test("RoutesConfigDump"))
          | .dynamic_route_configs[]?
          | .route_config.virtual_hosts[]?
          | select(.name? | test("/" + $g + "/" + $l + "/"))
          | .metadata?.filter_metadata?["envoy-gateway"]? ]
        | map(select(. != null))
        | map(select(.resources[0].kind == "Gateway" and .resources[0].name == $g))
        | .[0] // "{}"' 2>/dev/null
}

# The compression of the response: the algorithms, the choice between
# them, and the two rules that decide whether an answer is compressed
# at all.
#
# The measurement says five things:
#
#   * Envoy Gateway knows **three** algorithms — Gzip, Brotli and
#     Zstd — and each of them is a compressor filter of its own in
#     the chain of the listener. The answer says which one was used.
#   * the q-value of `Accept-Encoding` decides: the algorithm with the
#     highest q-value that the policy knows wins.
#   * when two of them have the **same** q-value, the **order of the
#     list** of the policy decides — the order of the header does
#     not. The listener with [Brotli, Gzip] answers br, the one with
#     [Gzip, Brotli] answers gzip, and both get the same header.
#   * the **threshold** is the size of the answer: 30 bytes by
#     default. The documentation says that 30 is the smallest value
#     that can be configured ("enforced by Envoy Proxy") — it is not:
#     10 is configured, and a 10 byte answer is compressed.
#   * the **ETag**: a strong one is dropped when the answer is
#     compressed (the body changed), a weak one is kept.
case_response_compression_algorithms() {
    local addr url_all url_gzip url_min
    local code path want ae filters lib dump

    # 1. The Gateways of the case and their routes.
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_COMPRESS_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_COMPRESS_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-all" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-gzip-first" 180 || return 1
    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_COMPRESS_MIN_GATEWAY}" 300 || return 1
    wait_for_envoy_proxy_ready "${POC_COMPRESS_MIN_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-compress-min" 180 || return 1

    addr="$(gateway_address "${POC_COMPRESS_GATEWAY}")" || {
        echo "no load balancer address for gateway/${POC_COMPRESS_GATEWAY}"
        return 1
    }
    url_all="http://${addr}:${POC_COMPRESS_PORT}"
    url_gzip="http://${addr}:${POC_COMPRESS_GZIP_PORT}"
    addr="$(gateway_address "${POC_COMPRESS_MIN_GATEWAY}")" || {
        echo "no load balancer address for gateway/${POC_COMPRESS_MIN_GATEWAY}"
        return 1
    }
    url_min="http://${addr}:${POC_COMPRESS_MIN_PORT}"

    # The ServiceLB of k3s binds the host port a moment after the
    # Service exists — retry instead of failing on the first attempt.
    code=""
    for i in $(seq 1 20); do
        code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "${url_all}/" 2>/dev/null)"
        [ "${code}" = "200" ] && break
        sleep 2
    done
    if [ "${code}" != "200" ]; then
        echo "the compress gateway did not answer (last code '${code}')"
        return 1
    fi

    # 2. The three algorithms. The answer is 200 bytes long, so it is
    #    over the threshold of the compressor.
    path="$(compress_path 200)"
    for pair in "br br" "gzip gzip" "zstd zstd"; do
        want="${pair%% *}"
        ae="${pair##* }"
        compress_probe "${url_all}${path}" "${ae}"
        echo "Accept-Encoding: ${ae} -> content-encoding: '${COMP_ENCODING}' (${COMP_SIZE} bytes)"
        if [ "${COMP_ENCODING}" != "${want}" ]; then
            echo "expected content-encoding: ${want}, got '${COMP_ENCODING}'"
            return 1
        fi
    done

    # 3. The q-value decides which of them is used.
    compress_probe "${url_all}${path}" "br;q=1.0, gzip;q=0.8"
    echo "Accept-Encoding: br;q=1.0, gzip;q=0.8 -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "br" ]; then
        echo "the higher q-value (br) did not win: '${COMP_ENCODING}'"
        return 1
    fi
    compress_probe "${url_all}${path}" "br;q=0.8, gzip;q=1.0"
    echo "Accept-Encoding: br;q=0.8, gzip;q=1.0 -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "gzip" ]; then
        echo "the higher q-value (gzip) did not win: '${COMP_ENCODING}'"
        return 1
    fi

    # 4. The tie between two algorithms with the same q-value is
    #    broken by the order of the list of the policy — the same
    #    header goes to both listeners, and they answer differently.
    compress_probe "${url_all}${path}" "gzip, br"
    echo "[Brotli, Gzip] with 'gzip, br' -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "br" ]; then
        echo "the first algorithm of the list (Brotli) did not win the tie: '${COMP_ENCODING}'"
        return 1
    fi
    compress_probe "${url_gzip}${path}" "gzip, br"
    echo "[Gzip, Brotli] with 'gzip, br' -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "gzip" ]; then
        echo "the first algorithm of the list (Gzip) did not win the tie: '${COMP_ENCODING}'"
        return 1
    fi

    # 5. The ETag. A strong one says the answer is exactly this — and
    #    the compression changes the answer, so the tag has to go. A
    #    weak one says the answer is *like* this, and that survives.
    compress_probe "${url_all}/etag-strong${path}" "gzip"
    echo "a strong ETag, compressed -> content-encoding: '${COMP_ENCODING}', ETag: '${COMP_ETAG}'"
    if [ "${COMP_ENCODING}" != "gzip" ]; then
        echo "the answer was not compressed: '${COMP_ENCODING}'"
        return 1
    fi
    if [ -n "${COMP_ETAG}" ]; then
        echo "the strong ETag survived the compression: '${COMP_ETAG}'"
        return 1
    fi
    compress_probe "${url_all}/etag-strong${path}" "identity"
    echo "a strong ETag, not compressed -> ETag: '${COMP_ETAG}'"
    if [ "${COMP_ETAG}" != '"poc-strong-etag"' ]; then
        echo "the backend did not send its strong ETag: '${COMP_ETAG}'"
        return 1
    fi
    compress_probe "${url_all}/etag-weak${path}" "gzip"
    echo "a weak ETag, compressed -> content-encoding: '${COMP_ENCODING}', ETag: '${COMP_ETAG}'"
    if [ "${COMP_ETAG}" != 'W/"poc-weak-etag"' ]; then
        echo "the weak ETag did not survive the compression: '${COMP_ETAG}'"
        return 1
    fi

    # 6. The threshold is the size of the answer. 30 bytes by
    #    default — and the threshold of the policy is 10 bytes, which
    #    the documentation says cannot be configured at all.
    compress_probe "${url_all}$(compress_path 30)" "gzip"
    echo "a 30 byte answer -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "gzip" ]; then
        echo "the 30 byte answer was not compressed"
        return 1
    fi
    compress_probe "${url_all}$(compress_path 29)" "gzip"
    echo "a 29 byte answer -> content-encoding: '${COMP_ENCODING}'"
    if [ -n "${COMP_ENCODING}" ]; then
        echo "the 29 byte answer was compressed"
        return 1
    fi
    compress_probe "${url_min}$(compress_path 10)" "gzip"
    echo "a 10 byte answer, threshold 10 -> content-encoding: '${COMP_ENCODING}'"
    if [ "${COMP_ENCODING}" != "gzip" ]; then
        echo "the 10 byte answer was not compressed — the threshold of 10 is not in force"
        return 1
    fi
    compress_probe "${url_min}$(compress_path 9)" "gzip"
    echo "a 9 byte answer, threshold 10 -> content-encoding: '${COMP_ENCODING}'"
    if [ -n "${COMP_ENCODING}" ]; then
        echo "the 9 byte answer was compressed — the threshold of 10 is not in force"
        return 1
    fi

    # 7. The configuration behind the answers: one filter per
    #    algorithm, and the filter that wins the tie — the one of the
    #    algorithm that is first in the list.
    #
    #    The order of the filters in the chain is *not* the order of
    #    the list: the chain is always written in the same order
    #    (brotli, gzip, zstd), and the list only decides which filter
    #    is marked with `choose_first`.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_COMPRESS_GATEWAY}")" || {
        echo "cannot read the config dump of ${POC_COMPRESS_GATEWAY}"
        return 1
    }
    filters="$(compress_filters "${dump}" "${POC_COMPRESS_PORT}")"
    echo "the filters of the listener ${POC_COMPRESS_PORT}: ${filters}"
    if [ "${filters}" != "brotli=true gzip=false zstd=false" ]; then
        echo "expected 'brotli=true gzip=false zstd=false', got '${filters}'"
        return 1
    fi
    filters="$(compress_filters "${dump}" "${POC_COMPRESS_GZIP_PORT}")"
    echo "the filters of the listener ${POC_COMPRESS_GZIP_PORT}: ${filters}"
    if [ "${filters}" != "brotli=false gzip=true" ]; then
        echo "expected 'brotli=false gzip=true', got '${filters}'"
        return 1
    fi

    # The tuning of an algorithm is a setting of the *route*: the
    # policy of the "all" route asks for the fastest level of zlib.
    lib="$(compress_route_library "${dump}" "eg-poc-compress-all" "envoy.filters.http.compressor.gzip")"
    echo "the tuning of gzip on the route: ${lib}"
    if ! printf '%s' "${lib}" | grep -q "BEST_SPEED"; then
        echo "the compression level of the policy did not reach Envoy: ${lib}"
        return 1
    fi
    lib="$(compress_route_library "${dump}" "eg-poc-compress-gzip-first" "envoy.filters.http.compressor.gzip")"
    echo "the tuning of gzip on the other route: ${lib}"
    if printf '%s' "${lib}" | grep -q "compression_level"; then
        echo "the route without a level in its policy carries one anyway: ${lib}"
        return 1
    fi

    echo "compression: three algorithms, the q-value and the order of the list choose one, the threshold is the size of the answer, a strong ETag does not survive the compression"
}

# ---------------------------------------------------------------------------
# The metadata of the Gateway API resources in the xDS configuration
# ---------------------------------------------------------------------------

# Envoy Gateway writes the origin of every xDS resource into it: the
# Gateway API object the resource was translated from (kind, name,
# namespace, and the section name for a listener), and the policies
# that were attached to it.
#
# The origin of a route is on the route rule and on every match of it
# (the policies are on the match); the origin of a listener is on the
# virtual host of the route configuration.
case_gateway_api_metadata() {
    local dump rule match listener
    local kind name namespace section annotated plain policies_rule policies_match

    wait_for_httproute_accepted "${POC_NAMESPACE}" "eg-poc-metadata" 180 || return 1

    dump="$(envoy_admin_fetch "/config_dump" "${POC_GATEWAY}")" || {
        echo "no config dump for ${POC_GATEWAY}"
        return 1
    }

    # 1. The origin of the route: the Gateway API object it came from.
    rule="$(gw_meta "${dump}" "/eg-poc-metadata/rule/0$")"
    kind="$(printf '%s' "${rule}" | jq -r '.resources[0].kind // ""' 2>/dev/null)"
    name="$(printf '%s' "${rule}" | jq -r '.resources[0].name // ""' 2>/dev/null)"
    namespace="$(printf '%s' "${rule}" | jq -r '.resources[0].namespace // ""' 2>/dev/null)"
    echo "the origin of the route: kind=${kind} name=${name} namespace=${namespace}"
    if [ "${kind}" != "HTTPRoute" ] || [ "${name}" != "eg-poc-metadata" ] \
        || [ "${namespace}" != "${POC_NAMESPACE}" ]; then
        echo "the route does not say where it came from: ${rule}"
        return 1
    fi

    # 2. Only the annotations with the "gateway.envoyproxy.io/" prefix
    #    are part of the metadata.
    annotated="$(printf '%s' "${rule}" | jq -r '.resources[0].annotations["poc-metadata"] // ""' 2>/dev/null)"
    plain="$(printf '%s' "${rule}" | jq -r '.resources[0].annotations["not-prefixed"] // ""' 2>/dev/null)"
    echo "the annotation with the prefix: '${annotated}', the one without: '${plain}'"
    if [ "${annotated}" != "poc" ]; then
        echo "the annotation with the gateway.envoyproxy.io/ prefix is not in the metadata"
        return 1
    fi
    if [ -n "${plain}" ]; then
        echo "an annotation without the prefix is in the metadata: '${plain}'"
        return 1
    fi

    # 3. The policies are on the route, not on the cluster that belongs
    #    to it.
    match="$(gw_meta "${dump}" "/eg-poc-metadata/rule/0/match/")"
    policies_rule="$(printf '%s' "${rule}" | jq -r '[.policies[]? | .kind + "/" + .name] | join(",")' 2>/dev/null)"
    policies_match="$(printf '%s' "${match}" | jq -r '[.policies[]? | .kind + "/" + .name] | join(",")' 2>/dev/null)"
    echo "the policies of the cluster: '${policies_rule}', of the route: '${policies_match}'"
    if [ "${policies_rule}" != "" ]; then
        echo "the cluster carries policies: ${policies_rule}"
        return 1
    fi
    if [ "${policies_match}" != "BackendTrafficPolicy/eg-poc-metadata" ]; then
        echo "the route does not carry the policy of the route: '${policies_match}'"
        return 1
    fi

    # 4. The origin of the listener is on the virtual host — and the
    #    sectionName there is the name of the listener.
    listener="$(gw_meta_vhost "${dump}" "${POC_GATEWAY}" "http")"
    kind="$(printf '%s' "${listener}" | jq -r '.resources[0].kind // ""' 2>/dev/null)"
    name="$(printf '%s' "${listener}" | jq -r '.resources[0].name // ""' 2>/dev/null)"
    section="$(printf '%s' "${listener}" | jq -r '.resources[0].sectionName // ""' 2>/dev/null)"
    echo "the origin of the listener: kind=${kind} name=${name} sectionName=${section}"
    if [ "${kind}" != "Gateway" ] || [ "${name}" != "${POC_GATEWAY}" ] \
        || [ "${section}" != "http" ]; then
        echo "the listener does not say where it came from: ${listener}"
        return 1
    fi

    # 5. The sectionName tells the listeners of a gateway apart — the
    #    other listener of the same gateway has its own.
    other="$(gw_meta_vhost "${dump}" "${POC_GATEWAY}" "grpc")"
    other_section="$(printf '%s' "${other}" | jq -r '.resources[0].sectionName // ""' 2>/dev/null)"
    echo "the sectionName of the other listener: '${other_section}'"
    if [ "${other_section}" != "grpc" ]; then
        echo "the listeners of a gateway do not have their own section name: '${other_section}'"
        return 1
    fi

    # 6. The sectionName of the route is **not** in its origin — the
    #    one that is there belongs to the listener.
    section="$(printf '%s' "${rule}" | jq -r '.resources[0].sectionName // ""' 2>/dev/null)"
    echo "the sectionName of the route: '${section}'"
    if [ -n "${section}" ]; then
        echo "the origin of the route carries a sectionName: '${section}'"
        return 1
    fi

    echo "metadata: the route and the listener say where they came from, only the prefixed annotations come with them, the policies sit on the match, the listeners tell each other apart by their section name"
}

# ---------------------------------------------------------------------------
# The ordered header operations of a ClientTrafficPolicy
# ---------------------------------------------------------------------------

# One field of the answer of the echo backend of the header mutations
# case.
#
# The backend separates its fields with ";" and not with a space,
# because a header with two values comes as "A, B" — with a space in
# it — and a space would break the reading of the fields.
#
# Usage: t120_field <body> <name>
t120_field() {
    local body="$1" name="$2" value
    value="$(printf '%s\n' "${body}" | tr ';' '\n' | grep -E "^${name}=" | head -1 | cut -d= -f2-)" || true
    printf '%s' "${value}"
}

# The connection manager of the data plane listener of a Gateway.
#
# The proxy has listeners of its own besides the one of the Gateway —
# the readiness one — and they keep the defaults, so the listener of
# the case is picked by its name: "<namespace>/<gateway>/<listener>".
#
# Usage: t120_listener_hcm <config-dump> <gateway>
t120_listener_hcm() {
    local dump="$1" gw="$2"
    printf '%s' "${dump}" | jq -c --arg g "${gw}" '
        [ .configs[] | select(.["@type"]? | test("ListenersConfigDump"))
          | .dynamic_listeners[]
          | select(.name | test("/" + $g + "/"))
          | .active_state.listener.default_filter_chain.filters[]?
          | .typed_config
          | select(.["@type"]? | test("HttpConnectionManager")) ]
        | .[0] // empty' 2>/dev/null
}

# The limit of the request headers of the listener, in KiB.
#
# Usage: t120_max_request_headers_kb <config-dump> <gateway>
t120_max_request_headers_kb() {
    local dump="$1" gw="$2" value
    value="$(t120_listener_hcm "${dump}" "${gw}" | jq -r '.max_request_headers_kb // "none"' 2>/dev/null)"
    printf '%s' "${value:-none}"
}

# The ordered list of the request header operations of a Gateway — one
# word per operation, in the order the policy wrote them:
#
#   set:<name>      the header is overwritten
#   add:<name>      the header is appended to
#   absent:<name>   the header is written only if it is not there
#   remove:<name>   the header is removed
#   match:<prefix>  every header whose name starts with the prefix is
#                   removed
#
# Usage: t120_request_mutations <config-dump> <gateway>
t120_request_mutations() {
    local dump="$1" gw="$2"
    t120_listener_hcm "${dump}" "${gw}" | jq -r '
        [ .early_header_mutation_extensions[]?
          | .typed_config.mutations[]?
          | if .remove? then "remove:" + .remove
            elif .remove_on_match? then "match:" + (.remove_on_match.key_matcher.prefix // "")
            elif .append.append_action == "OVERWRITE_IF_EXISTS_OR_ADD" then "set:" + .append.header.key
            elif .append.append_action == "ADD_IF_ABSENT" then "absent:" + .append.header.key
            else "add:" + .append.header.key
            end ]
        | join(" ")' 2>/dev/null
}

# The ordered list of the response header operations of a Gateway — the
# same words as the request ones.
#
# Usage: t120_response_mutations <config-dump> <gateway>
t120_response_mutations() {
    local dump="$1" gw="$2"
    t120_listener_hcm "${dump}" "${gw}" | jq -r '
        [ .http_filters[]?
          | select(.name == "envoy.filters.http.header_mutation")
          | .typed_config.mutations.response_mutations[]?
          | if .remove? then "remove:" + .remove
            elif .append.append_action == "OVERWRITE_IF_EXISTS_OR_ADD" then "set:" + .append.header.key
            else "add:" + .append.header.key
            end ]
        | join(" ")' 2>/dev/null
}

# The ordered header operations of a ClientTrafficPolicy and the limit
# of the request headers.
#
# v1.10 added an ordered list of header operations to the header
# settings of a listener:
#
#   ClientTrafficPolicy.spec.headers.earlyRequestHeaders.mutations
#   ClientTrafficPolicy.spec.headers.lateResponseHeaders.mutations
#
# The list is applied in the order it is written in, so a header can be
# written, appended to, removed and written again — every step in the
# order the policy says. The flat fields (set, add, addIfAbsent,
# remove, removeOnMatch) are applied after the list, and only one
# action per header name is allowed: a flat field on a header that the
# list touches is dropped.
#
# The settings belong to a listener, not to a route, so this case has
# a Gateway of its own — the same reason the header case (T74) has
# one.
case_client_traffic_policy_header_mutations() {
    local url dump seq reset drop flat muts late headers big mid

    url="$(gateway_service_url_for "${POC_MUTATIONS_GATEWAY}" "${POC_MUTATIONS_PORT}")" || {
        echo "gateway service not found"
        return 1
    }

    # The ordered list of the request headers: "write A" and then
    # "append B" — the backend has to see both, in that order; and
    # "remove" and then "write C" — the value the client sent has to
    # be gone; and "remove every header that starts with x-drop".
    gw_request "${url}/mutations" \
        -H "x-seq: original" -H "x-reset: original" -H "x-drop: gone" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for the request with the headers, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    seq="$(t120_field "${REQ_BODY}" seq)"
    reset="$(t120_field "${REQ_BODY}" reset)"
    drop="$(t120_field "${REQ_BODY}" drop)"
    flat="$(t120_field "${REQ_BODY}" flat)"
    echo "the backend saw: ${REQ_BODY}"
    if [ "${seq}" != "A, B" ]; then
        echo "expected the backend to see the header as \"A, B\", got \"${seq}\""
        return 1
    fi
    if [ "${reset}" != "C" ]; then
        echo "expected the backend to see the reset header as \"C\", got \"${reset}\""
        return 1
    fi
    if [ -n "${drop}" ]; then
        echo "the header that had to be removed is still there: \"${drop}\""
        return 1
    fi
    # The flat field on a header that no operation of the list touches
    # reaches the backend — the flat fields are not dead.
    if [ "${flat}" != "F" ]; then
        echo "expected the flat header to reach the backend as \"F\", got \"${flat}\""
        return 1
    fi

    # The late response headers: the list is applied there too, and
    # the client sees both values of the header.
    headers="$(gw_response_headers "${url}/mutations")"
    echo "the response headers of the request:"
    printf '%s\n' "${headers}" | grep -iE '^x-late' | sed 's/^/  /'
    if ! grep -qiE "^x-late:[[:space:]]*L[[:space:]]*$" <<<"${headers}"; then
        echo "the response header is not \"L\": ${headers}"
        return 1
    fi
    if ! grep -qiE "^x-late:[[:space:]]*M[[:space:]]*$" <<<"${headers}"; then
        echo "the response header is not \"M\" as well: ${headers}"
        return 1
    fi

    # The limit of the request headers: 1 KiB on this listener, and
    # the default is 60 KiB. A request with more than the limit is
    # answered with 431 (not 400 and not 413).
    big="$(printf '%2048s' '' | tr ' ' 'x')"
    gw_request "${url}/mutations" -H "x-poc-big: ${big}" || true
    if [ "${REQ_CODE}" != "431" ]; then
        echo "expected 431 for 2 KiB of request headers, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi
    mid="$(printf '%512s' '' | tr ' ' 'x')"
    gw_request "${url}/mutations" -H "x-poc-mid: ${mid}" || true
    if [ "${REQ_CODE}" != "200" ]; then
        echo "expected 200 for 512 bytes of request headers, got ${REQ_CODE} ${REQ_ERROR}"
        return 1
    fi

    # The configuration of the listener: the limit, the order of the
    # operations and the late response headers.
    dump="$(envoy_admin_fetch "/config_dump" "${POC_MUTATIONS_GATEWAY}")" || {
        echo "no config dump for ${POC_MUTATIONS_GATEWAY}"
        return 1
    }
    if [ "$(t120_max_request_headers_kb "${dump}" "${POC_MUTATIONS_GATEWAY}")" != "1" ]; then
        echo "the listener does not carry the limit of 1 KiB: $(t120_max_request_headers_kb "${dump}" "${POC_MUTATIONS_GATEWAY}")"
        return 1
    fi
    # The order of the operations, and the flat field on the header
    # that the list touches: it is not there — it was dropped.
    muts="$(t120_request_mutations "${dump}" "${POC_MUTATIONS_GATEWAY}")"
    if [ "${muts}" != "set:x-seq add:x-seq remove:x-reset set:x-reset match:x-drop add:x-flat" ]; then
        echo "the request operations are not the ones of the policy, in the order of the policy: ${muts}"
        return 1
    fi
    late="$(t120_response_mutations "${dump}" "${POC_MUTATIONS_GATEWAY}")"
    if [ "${late}" != "set:x-late add:x-late" ]; then
        echo "the response operations are not the ones of the policy, in the order of the policy: ${late}"
        return 1
    fi

    echo "the operations are applied in the order of the policy, the flat field on an untouched header is kept and the one on a touched header is dropped, and the limit of the headers is 1 KiB"
}

# ---------------------------------------------------------------------------
# UDP security policy
# ---------------------------------------------------------------------------

# The log of the client pod of the UDP policy case.
#
# The pod sends its datagram over and over until it gets an answer —
# the proxy of the gateway may not be up yet — and writes what came
# back into its log. "client-done" is its last line.
#
# Usage: udproute_securitypolicy_client_log <pod> <timeout>
udproute_securitypolicy_client_log() {
    local pod="$1" timeout="${2:-120}" log="" i=0
    while [ "${i}" -lt "${timeout}" ]; do
        log="$(kubectl -n "${POC_NAMESPACE}" logs "${pod}" 2>/dev/null)" || true
        case "${log}" in
            *client-done*) printf '%s' "${log}"; return 0 ;;
        esac
        i=$((i + 3))
        sleep 3
    done
    printf '%s' "${log}"
    return 1
}

# Send one UDP datagram and print what came back.
#
# The runner does not need socat for that: bash can talk UDP on its
# own, /dev/udp is a socket. The read waits three seconds — a
# datagram that is dropped is never answered, so the wait is what
# tells the two apart. Nothing is printed when the datagram was
# dropped.
#
# Usage: udproute_securitypolicy_udp_send <host> <port> <payload>
udproute_securitypolicy_udp_send() {
    local host="$1" port="$2" payload="$3" reply=""
    exec 3<>"/dev/udp/${host}/${port}" 2>/dev/null || return 1
    printf '%s' "${payload}" >&3 2>/dev/null || true
    reply="$(timeout 3 cat <&3 2>/dev/null)" || true
    exec 3<&- 2>/dev/null || true
    exec 3>&- 2>/dev/null || true
    printf '%s' "${reply}"
}

# The CIDRs of the matcher of a UDP listener.
#
# The rule of a SecurityPolicy shows up in the config dump of the
# proxy as the matcher of the UDP proxy: a source IP matcher with the
# CIDRs of the rule. A listener whose policy was not programmed has no
# matcher at all — and then the answer is an empty string.
#
# The dump may be the whole thing or the listeners alone ("/config_dump
# ?resource=dynamic_listeners"): the shape is not the same, and the
# query is a tenth of the size — worth it when the dump is read over
# and over while a policy is on its way to the proxy.
#
# Usage: udproute_securitypolicy_matcher_cidrs <dump> <port>
udproute_securitypolicy_matcher_cidrs() {
    local dump="$1" port="$2"
    printf '%s' "${dump}" | jq -r --argjson p "${port}" '
        [ .configs[]
          | ( .dynamic_listeners[]? // . )
          | select(.active_state.listener.address.socket_address.port_value == $p)
          | .active_state.listener.listener_filters[]?
          | select(.name == "envoy.filters.udp_listener.udp_proxy")
          | .typed_config.matcher.matcher_list.matchers[]?
          | .predicate.single_predicate.custom_match.typed_config.cidr_ranges[]?
          | "\(.address_prefix)/\(.prefix_len)" ]
        | join(",")' 2>/dev/null
}

# Change the CIDR that the rule of the policy allows.
#
# The rule of the manifest allows the whole Pod CIDR. That is not
# enough to tell the two clients of the case apart in every
# environment: the source address the gateway sees for the runner
# depends on the path its datagram takes, and in the CI environment
# the runner *is* the node — the address is rewritten into the Pod
# CIDR on the way (see docs/protocols.md). Narrowing the rule to the
# address of the client pod makes the other client provably outside
# the rule, in every environment.
#
# Usage: udproute_securitypolicy_set_rule <policy> <cidr>
udproute_securitypolicy_set_rule() {
    local policy="$1" cidr="$2"
    kubectl -n "${POC_NAMESPACE}" patch securitypolicy "${policy}" \
        --type=json \
        -p "[{\"op\":\"replace\",\"path\":\"/spec/authorization/rules/0/principal/clientCIDRs\",\"value\":[\"${cidr}\"]}]" \
        2>&1
}

# Wait until the matcher of a UDP listener has a CIDR.
#
# Changing the policy and seeing it in the config dump are two
# different things: the control plane has to translate it and Envoy
# has to take it. The wait is what tells "the policy was changed"
# from "the policy is in force".
#
# Usage: udproute_securitypolicy_wait_for_cidr <gateway> <port> <cidr> [timeout]
udproute_securitypolicy_wait_for_cidr() {
    local gw="$1" port="$2" cidr="$3" timeout="${4:-60}"
    local i=0 dump="" cidrs=""
    while [ "${i}" -lt "${timeout}" ]; do
        dump="$(envoy_admin_fetch "/config_dump?resource=dynamic_listeners" "${gw}" 2>/dev/null)" || dump=""
        cidrs="$(udproute_securitypolicy_matcher_cidrs "${dump}" "${port}")"
        if [ "${cidrs}" = "${cidr}" ]; then
            printf '%s' "${cidrs}"
            return 0
        fi
        i=$((i + 2))
        sleep 2
    done
    echo "the matcher of the listener ${port} has '${cidrs}', not '${cidr}'" >&2
    return 1
}

# The address of a pod, once it has one.
#
# Usage: udproute_securitypolicy_pod_ip <pod> [timeout]
udproute_securitypolicy_pod_ip() {
    local pod="$1" timeout="${2:-60}" ip="" i=0
    while [ "${i}" -lt "${timeout}" ]; do
        ip="$(kubectl -n "${POC_NAMESPACE}" get pod "${pod}" \
            -o jsonpath='{.status.podIP}' 2>/dev/null)"
        if [ -n "${ip}" ]; then
            printf '%s' "${ip}"
            return 0
        fi
        i=$((i + 2))
        sleep 2
    done
    echo "the pod ${pod} has no address" >&2
    return 1
}

# Wait until the log of a client pod shows something.
#
# The client of the case sends a datagram every three seconds and
# writes what came back into its log: "reply=[...]" when the datagram
# was let through, "attempt N: no reply" when it was dropped.
#
# Usage: udproute_securitypolicy_wait_for_log <pod> <pattern> [timeout]
udproute_securitypolicy_wait_for_log() {
    local pod="$1" pattern="$2" timeout="${3:-60}"
    local log="" i=0
    while [ "${i}" -lt "${timeout}" ]; do
        log="$(kubectl -n "${POC_NAMESPACE}" logs "${pod}" 2>/dev/null)" || true
        if grep -q "${pattern}" <<<"${log}"; then
            printf '%s' "${log}"
            return 0
        fi
        i=$((i + 2))
        sleep 2
    done
    printf '%s' "${log}"
    return 1
}

# The client of the UDP policy case that the rule of the policy names.
#
# The rule has to name the address of the client, and only the runtime
# knows that address — so this pod is created by the case and not by a
# manifest. It sends a datagram every three seconds and writes what
# came back into its log, so the case can watch the rule work: a rule
# that names another address drops the datagram, the same rule that
# names this one lets it through.
#
# Usage: udproute_securitypolicy_probe_client <name>
udproute_securitypolicy_probe_client() {
    local name="$1"
    # A pod of an earlier run would keep sending datagrams and would
    # keep the counters of the case moving.
    kubectl -n "${POC_NAMESPACE}" delete pod "${name}" \
        --ignore-not-found --wait=true >/dev/null 2>&1 || true
    kubectl -n "${POC_NAMESPACE}" apply -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${name}
  namespace: ${POC_NAMESPACE}
  labels:
    app: ${name}
spec:
  containers:
    - name: socat
      image: alpine/socat:1.7.4.3-r0
      env:
        - name: POC_UDP_POLICY_HOST
          valueFrom:
            fieldRef:
              fieldPath: status.hostIP
        - name: POC_UDP_POLICY_PORT
          value: "${POC_UDP_POLICY_PORT}"
      command: ["/bin/sh", "-c"]
      args:
        - |
          i=0
          while [ "\$i" -lt 200 ]; do
            reply="\$(printf 'poc-udp-policy' | socat -T3 - UDP4-DATAGRAM:"\${POC_UDP_POLICY_HOST}":"\${POC_UDP_POLICY_PORT}" 2>/dev/null)"
            if [ -n "\${reply}" ]; then
              echo "reply=[\${reply}]"
            else
              echo "attempt \${i}: no reply"
            fi
            i=\$((i + 1))
            sleep 3
          done
      resources:
        requests:
          cpu: 10m
          memory: 8Mi
        limits:
          cpu: 100m
          memory: 32Mi
  restartPolicy: Never
EOF
}

# A SecurityPolicy on a UDPRoute: who may send datagrams.
#
# The policy allows one CIDR, and two clients send datagrams: a pod
# inside the cluster and the runner, outside it. The first one gets its
# payload back, the second one gets nothing at all: a denied datagram
# is dropped, not answered. There is no 403 on the UDP path — the
# client waits until its timeout.
#
# Which CIDR the rule names is the heart of the case. The manifest
# allows the whole Pod CIDR, and that is **not** enough to tell the two
# clients apart in every environment: the address the gateway sees for
# a client is not the address the client sent from, and the path can
# rewrite it. In the CI environment the runner *is* the node — k3s is
# installed on the machine that runs the test — and kube-proxy
# rewrites the traffic the node sends to a Service into the Pod CIDR
# (the address of the node's bridge). The runner's datagram therefore
# comes from an address *inside* the Pod CIDR, and a rule that allows
# the Pod CIDR lets it in. In a cluster that is not the machine running
# the case, the runner's address is kept and the same rule drops it.
#
# So the case changes the rule while it runs, and it watches the same
# client under two different rules:
#
#   - a rule that names an address that is nobody's: the client's
#     datagram is dropped (its own log says "no reply");
#   - the same rule narrowed to the address of the client: the same
#     datagram comes back ("reply=[...]").
#
# The client is created by the case, because the address the rule has
# to name is only known at runtime. Under the rule that names it, the
# runner is outside the rule by construction — whatever its address
# turned into on the way — and its datagram is dropped.
#
# The counters say it outright: the denied datagram is counted as a
# datagram without a route, and it never becomes a session — so
# neither the number of received datagrams nor the number of sent ones
# moves, and the backend does not see the datagram at all.
#
# The case looks at a second route as well: its policy uses an HTTP
# header as its principal, and a datagram has no headers. The API
# server takes that policy (the CRD does not care what the target is),
# the control plane does not ("headers not supported for UDP") — and
# the route it was meant for is left without any authorization at all.
case_udproute_securitypolicy() {
    local gateway="${POC_UDP_POLICY_GATEWAY}"
    local route="${POC_UDP_POLICY_ROUTE}"
    local policy="${POC_UDP_POLICY_AUTHZ}"
    local l4_policy="${POC_UDP_POLICY_AUTHZ_L4}"
    local client="${POC_UDP_POLICY_CLIENT}"
    local probe="${POC_UDP_POLICY_CLIENT}-probe"
    local host log reply out before after probe_ip i
    local rx_before rx_after tx_before tx_after
    local no_route_before no_route_after sess_before sess_after
    local crx_before crx_after ctx_before ctx_after
    local reason message

    # The address of the LoadBalancer: k3s's ServiceLB opens it on the
    # node, and it is the only path to the proxy that a client outside
    # the cluster can use.
    host="$(gateway_address "${gateway}")" || {
        echo "the LoadBalancer address of gateway/${gateway} was not found"
        return 1
    }
    echo "LoadBalancer address: ${host}"

    # 1. The client inside the cluster: its source address is in the
    #    Pod CIDR the policy allows, so the datagram goes through and
    #    the payload comes back.
    log="$(udproute_securitypolicy_client_log "${client}" 120)" || {
        echo "the client pod did not finish"
        return 1
    }
    echo "client log: $(printf '%s' "${log}" | tr '\n' '|')"
    if ! grep -q "reply=\[poc-udp-policy\]" <<<"${log}"; then
        echo "the datagram of the client pod did not come back"
        return 1
    fi

    # 2. The rule of the policy, narrowed to an address that is
    #    nobody's. The client of the case cannot get in — and it says
    #    so itself.
    echo "--- the rule names an address that is nobody's ---"
    out="$(udproute_securitypolicy_set_rule "${policy}" "192.0.2.1/32")" || {
        echo "the rule of the policy was not changed: ${out}"
        return 1
    }
    echo "${out}"
    if ! udproute_securitypolicy_wait_for_cidr "${gateway}" "${POC_UDP_POLICY_PORT}" "192.0.2.1/32" 60; then
        echo "the matcher of the listener was not changed"
        return 1
    fi

    # The client of the case: created here, because the rule has to
    # name its address and only the runtime knows that address.
    out="$(udproute_securitypolicy_probe_client "${probe}")" || {
        echo "the client of the case was not created: ${out}"
        return 1
    }
    echo "${out}"
    probe_ip="$(udproute_securitypolicy_pod_ip "${probe}" 60)" || {
        echo "the client of the case did not get an address"
        return 1
    }
    echo "the address of the client: ${probe_ip}"

    # Its first datagram is dropped: the rule names another address.
    log="$(udproute_securitypolicy_wait_for_log "${probe}" "no reply" 60)" || {
        echo "the client of the case did not report a dropped datagram"
        return 1
    }
    echo "client log: $(printf '%s' "${log}" | tr '\n' '|')"

    # 3. The same rule, narrowed to the address of the client: now the
    #    very same datagram comes back. Same listener, same client,
    #    one address changed.
    echo "--- the rule names the address of the client ---"
    out="$(udproute_securitypolicy_set_rule "${policy}" "${probe_ip}/32")" || {
        echo "the rule of the policy was not changed: ${out}"
        return 1
    }
    echo "${out}"
    if ! udproute_securitypolicy_wait_for_cidr "${gateway}" "${POC_UDP_POLICY_PORT}" "${probe_ip}/32" 60; then
        echo "the matcher of the listener was not changed"
        return 1
    fi
    log="$(udproute_securitypolicy_wait_for_log "${probe}" "reply=\[poc-udp-policy\]" 60)" || {
        echo "the client of the case did not get its datagram back"
        return 1
    }
    echo "client log: $(printf '%s' "${log}" | tr '\n' '|')"

    # The client is done: its datagrams would only move the counters
    # the case reads below.
    kubectl -n "${POC_NAMESPACE}" delete pod "${probe}" --wait=true >/dev/null 2>&1 || true
    sleep 5

    # The counters of the proxy before the denied datagram. The stats
    # of both UDP listeners share their names, so the sums are of the
    # whole proxy — but only one listener is used here.
    before="$(envoy_admin_all_pods "/stats?filter=udp" \
        "udp.service.downstream_sess|udp.sess_(rx|tx)_datagrams" "${gateway}")"
    rx_before="$(stat_sum "${before}" "udp.service.downstream_sess_rx_datagrams")"
    tx_before="$(stat_sum "${before}" "udp.service.downstream_sess_tx_datagrams")"
    no_route_before="$(stat_sum "${before}" "udp.service.downstream_sess_no_route")"
    sess_before="$(stat_sum "${before}" "udp.service.downstream_sess_total")"
    crx_before="$(route_cluster_stat "${before}" "${route}" "udp.sess_rx_datagrams")"
    ctx_before="$(route_cluster_stat "${before}" "${route}" "udp.sess_tx_datagrams")"

    # 4. The client outside the cluster: the rule names the address of
    #    the client inside, and the runner's address is not that one —
    #    whatever its address turned into on the way. So the datagram
    #    is dropped. Nothing comes back — not an error, not a reply:
    #    the client waits until its timeout.
    reply="$(udproute_securitypolicy_udp_send "${host}" "${POC_UDP_POLICY_PORT}" "poc-udp-denied")"
    echo "the denied datagram was answered with: [${reply}]"
    if [ -n "${reply}" ]; then
        echo "the denied datagram was answered"
        return 1
    fi

    after="$(envoy_admin_all_pods "/stats?filter=udp" \
        "udp.service.downstream_sess|udp.sess_(rx|tx)_datagrams" "${gateway}")"
    rx_after="$(stat_sum "${after}" "udp.service.downstream_sess_rx_datagrams")"
    tx_after="$(stat_sum "${after}" "udp.service.downstream_sess_tx_datagrams")"
    no_route_after="$(stat_sum "${after}" "udp.service.downstream_sess_no_route")"
    sess_after="$(stat_sum "${after}" "udp.service.downstream_sess_total")"
    crx_after="$(route_cluster_stat "${after}" "${route}" "udp.sess_rx_datagrams")"
    ctx_after="$(route_cluster_stat "${after}" "${route}" "udp.sess_tx_datagrams")"
    echo "counters: no_route ${no_route_before} → ${no_route_after}, rx ${rx_before} → ${rx_after}, tx ${tx_before} → ${tx_after}, sessions ${sess_before} → ${sess_after}, backend ${crx_before} → ${crx_after}"

    # The datagram was dropped before a session was made: the proxy
    # counted it as a datagram without a route, and nothing else moved.
    if [ "${no_route_after}" -ne "$((no_route_before + 1))" ]; then
        echo "the denied datagram was not counted as a datagram without a route (${no_route_before} → ${no_route_after})"
        return 1
    fi
    if [ "${rx_after}" -ne "${rx_before}" ] || [ "${tx_after}" -ne "${tx_before}" ]; then
        echo "the denied datagram was counted as a session (rx ${rx_before} → ${rx_after}, tx ${tx_before} → ${tx_after})"
        return 1
    fi
    if [ "${sess_after}" -ne "${sess_before}" ]; then
        echo "the denied datagram opened a session (${sess_before} → ${sess_after})"
        return 1
    fi
    if [ "${crx_after}" -ne "${crx_before}" ] || [ "${ctx_after}" -ne "${ctx_before}" ]; then
        echo "the denied datagram reached the backend (${crx_before} → ${crx_after})"
        return 1
    fi

    # 5. The policy that cannot work on a UDP route: the API server
    #    takes it, the control plane does not.
    if ! wait_for_policy_condition "${policy}" "Accepted" "True" 60; then
        echo "the policy with a client CIDR was not accepted"
        return 1
    fi
    if ! wait_for_policy_condition "${l4_policy}" "Accepted" "False" 60; then
        echo "the policy with a header principal was accepted on a UDP route"
        return 1
    fi
    reason="$(security_policy_condition "${l4_policy}" "Accepted" reason)"
    message="$(security_policy_condition "${l4_policy}" "Accepted" message)"
    echo "the rejected policy says: ${reason} — ${message}"
    if [ "${reason}" != "Invalid" ]; then
        echo "the policy was rejected for another reason: ${reason}"
        return 1
    fi
    if ! grep -q "headers not supported for UDP" <<<"${message}"; then
        echo "unexpected message: ${message}"
        return 1
    fi

    # The API server takes the same policy: the CRD has no rule that
    # says "a header principal does not work on a UDP route" — the
    # control plane is the one that finds out.
    out="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: SecurityPolicy
metadata:
  name: ${l4_policy}-probe
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: UDPRoute
      name: ${POC_UDP_POLICY_ROUTE_L4}
  authorization:
    defaultAction: Deny
    rules:
      - name: allow-by-header
        action: Allow
        principal:
          headers:
            - name: x-poc-user
              values:
                - alice
EOF
)"
    echo "the API server says: ${out}"
    if ! grep -q "created" <<<"${out}"; then
        echo "the API server refused a policy with a header principal: ${out}"
        return 1
    fi

    # 6. The route whose policy was rejected is left without any
    #    authorization: a datagram from the same client that was denied
    #    a moment ago goes through.
    reply="$(udproute_securitypolicy_udp_send "${host}" "${POC_UDP_POLICY_L4_PORT}" "poc-udp-l4")"
    echo "the datagram to the route without a policy was answered with: [${reply}]"
    if [ "${reply}" != "poc-udp-l4" ]; then
        echo "the route without a policy did not answer"
        return 1
    fi

    # 7. The rule of the manifest back — the cluster is left the way
    #    the manifest says it is.
    echo "--- the rule of the manifest back ---"
    out="$(udproute_securitypolicy_set_rule "${policy}" "10.42.0.0/16")" || {
        echo "the rule of the policy was not changed back: ${out}"
        return 1
    }
    echo "${out}"
    if ! udproute_securitypolicy_wait_for_cidr "${gateway}" "${POC_UDP_POLICY_PORT}" "10.42.0.0/16" 60; then
        echo "the rule of the manifest was not restored"
        return 1
    fi

    # 8. The measurement: with the Pod CIDR allowed, the datagram of
    #    the runner comes back in the CI environment — its address was
    #    rewritten into the Pod CIDR on the way — and is dropped in a
    #    cluster that is not the machine running the case. Which one
    #    it is says nothing about the policy: it says where the runner
    #    is seen from. The counters have to agree with the answer.
    before="$(envoy_admin_all_pods "/stats?filter=udp" \
        "udp.service.downstream_sess|udp.sess_(rx|tx)_datagrams" "${gateway}")"
    no_route_before="$(stat_sum "${before}" "udp.service.downstream_sess_no_route")"
    crx_before="$(route_cluster_stat "${before}" "${route}" "udp.sess_rx_datagrams")"
    reply="$(udproute_securitypolicy_udp_send "${host}" "${POC_UDP_POLICY_PORT}" "poc-udp-measured")"
    echo "the datagram of the runner under the Pod CIDR was answered with: [${reply}]"

    # The counters are read over and over until they agree with the
    # answer: the datagram itself is counted a moment after it was
    # sent.
    i=0
    while [ "${i}" -lt 10 ]; do
        after="$(envoy_admin_all_pods "/stats?filter=udp" \
            "udp.service.downstream_sess|udp.sess_(rx|tx)_datagrams" "${gateway}")"
        no_route_after="$(stat_sum "${after}" "udp.service.downstream_sess_no_route")"
        crx_after="$(route_cluster_stat "${after}" "${route}" "udp.sess_rx_datagrams")"
        if [ -n "${reply}" ]; then
            [ "${crx_after}" -ne "${crx_before}" ] && break
        else
            [ "${no_route_after}" -ne "${no_route_before}" ] && break
            [ "${crx_after}" -ne "${crx_before}" ] && break
        fi
        i=$((i + 1))
        sleep 1
    done

    if [ -n "${reply}" ]; then
        echo "with the Pod CIDR allowed, the datagram of the runner was answered: the gateway sees the runner inside the Pod CIDR"
        if [ "${crx_after}" -ne "$((crx_before + 1))" ]; then
            echo "the answered datagram did not reach the backend (${crx_before} → ${crx_after})"
            return 1
        fi
    elif [ "${no_route_after}" -eq "$((no_route_before + 1))" ]; then
        echo "with the Pod CIDR allowed, the datagram of the runner was dropped: the gateway sees the runner outside the Pod CIDR"
    elif [ "${crx_after}" -ne "${crx_before}" ]; then
        echo "the answer of the runner came too late: the datagram did reach the backend"
    else
        echo "the datagram of the runner was neither answered nor counted as a datagram without a route (no_route ${no_route_before} → ${no_route_after}, backend ${crx_before} → ${crx_after})"
        return 1
    fi

    echo "the datagram of the client in the cluster came back, the one from outside was dropped, and the route whose policy was rejected is open"
}


# ---------------------------------------------------------------------------
# Client IP allowlist
# ---------------------------------------------------------------------------

# One request to a route of the client-CIDR case, with a given client
# address.
#
# The address goes into the X-Forwarded-For header: the header is what
# the ClientTrafficPolicy of the gateway takes the client address from.
# An empty address means "no header at all" — then the address Envoy
# sees is the one of the connection itself.
#
# The status code of the answer is in REQ_CODE.
#
# Usage: securitypolicy_client_cidr_request <url> <path> <client-address>
securitypolicy_client_cidr_request() {
    local url="$1" path="$2" source="$3"
    if [ -n "${source}" ]; then
        ext_request "${url}${path}" -H "X-Forwarded-For: ${source}"
    else
        ext_request "${url}${path}"
    fi
}

# The client IP allowlist of an HTTPRoute: `principal.clientCIDRs`.
#
# The authorization rules of T71 used the request headers; this is the
# other half of the principal — the address of the client, "who may
# connect".
#
# The gateway of the case is the main one, and its ClientTrafficPolicy
# takes the client address from the X-Forwarded-For header: k3s's
# ServiceLB proxies the TCP connections in user space, so the address
# Envoy sees is the one of the ServiceLB pod — inside the Pod CIDR,
# whatever the client was. The header is the only thing left that says
# who the client is, and the client writes it — so the case uses it to
# play the different sources.
#
# The four routes of the case differ in exactly one thing:
#
#   /client-cidr          defaultAction Deny, the rules let the Pod
#                         CIDR in
#   /client-cidr/shadow   the same CIDR, but the first rule denies it
#   /client-cidr/default  defaultAction Allow, the rules deny a CIDR
#   /client-cidr/implicit no defaultAction at all
#
# What the case checks:
#
#   - a client in the allowed CIDR gets its request through;
#   - a client outside it gets a 403;
#   - the rules are evaluated in order: the first match decides;
#   - a client that matches no rule falls back to defaultAction — and
#     when defaultAction is not set, the fallback is a denial.
case_securitypolicy_client_cidr() {
    local url host
    # Inside the Pod CIDR: the rules of the case let it in.
    local allowed="10.42.0.81"
    # In no rule at all: it only meets the default action.
    local unmatched="198.51.100.9"
    # The range that the rule of /client-cidr/default denies.
    local denied_range="192.0.2.7"

    host="$(gateway_address "${POC_GATEWAY}")" || {
        echo "no load balancer address available"
        return 1
    }
    url="http://${host}"
    echo "gateway: ${url}"

    # 1. The client in the allowed CIDR gets its request through.
    securitypolicy_client_cidr_request "${url}" "/client-cidr" "${allowed}"
    echo "the allowed source (${allowed}) -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the allowed client was not answered with 200"
        return 1
    fi

    # 2. A client outside it gets a 403.
    securitypolicy_client_cidr_request "${url}" "/client-cidr" "${unmatched}"
    echo "the unmatched source (${unmatched}) -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "403" ]; then
        echo "the unmatched client was not answered with a 403"
        return 1
    fi

    # 3. The rules are evaluated in order: the first match decides. The
    #    shadow route names the same CIDR twice — once denied, once
    #    allowed — and the denied one comes first.
    securitypolicy_client_cidr_request "${url}" "/client-cidr/shadow" "${allowed}"
    echo "the same source on the shadow route -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "403" ]; then
        echo "the second rule of the shadow route was used — the first match does not decide"
        return 1
    fi

    # 4. A client that matches no rule falls back to defaultAction. The
    #    default route allows it...
    securitypolicy_client_cidr_request "${url}" "/client-cidr/default" "${unmatched}"
    echo "the unmatched source on the default route -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the unmatched client was not answered with the default action"
        return 1
    fi

    #    ...and the rule of the same route still decides for the range
    #    it names.
    securitypolicy_client_cidr_request "${url}" "/client-cidr/default" "${denied_range}"
    echo "the denied range (${denied_range}) on the default route -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "403" ]; then
        echo "the rule of the default route was not used"
        return 1
    fi

    #    Without a defaultAction the fallback is a denial.
    securitypolicy_client_cidr_request "${url}" "/client-cidr/implicit" "${unmatched}"
    echo "the unmatched source without a defaultAction -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "403" ]; then
        echo "a policy without a defaultAction let the request through"
        return 1
    fi

    # 5. The address Envoy really sees: without the header it is the
    #    address of the ServiceLB pod, and that one is inside the Pod
    #    CIDR. So the IP allowlist cannot tell an outside client from
    #    an inside one on this path.
    securitypolicy_client_cidr_request "${url}" "/client-cidr" ""
    echo "no X-Forwarded-For at all -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the request without the header was not answered with 200 — the peer address is not the one of the ServiceLB pod"
        return 1
    fi

    # 6. The trusted hop of the client IP detection is the ServiceLB
    #    proxy, so the client address is the *last* entry of the
    #    header: the one the proxy wrote.
    securitypolicy_client_cidr_request "${url}" "/client-cidr" "${unmatched}, ${allowed}"
    echo "the allowed address last in the header -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the last address of the header did not decide"
        return 1
    fi
    securitypolicy_client_cidr_request "${url}" "/client-cidr" "${allowed}, ${unmatched}"
    echo "the unmatched address last in the header -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "403" ]; then
        echo "the last address of the header did not decide"
        return 1
    fi

    echo "the allowlist lets the allowed source in, denies the others, and the first match decides"
}


# ---------------------------------------------------------------------------
# The HTTP/3 advertisement
# ---------------------------------------------------------------------------

# The `alt-svc` header of a Gateway: what it says, and what it must not
# say.
#
# `ClientTrafficPolicy.spec.http3` makes the Gateway listen for QUIC on
# the port of its HTTPS listener and tell the clients about it with an
# `alt-svc` response header — the same header a CDN uses to point at
# its own HTTP/3 endpoint.
#
# The advertisement is a property of the *listener*, not of the
# Gateway, so the case needs three listeners:
#
#   http3      http3: {}                → the port of the listener
#   http3port  http3: {advertisedPort}  → that port (the one of the load
#                                         balancer in front of the proxy)
#   plain      no policy at all         → no advertisement
#
# The second half is about the other end of the advertisement: a backend
# may announce HTTP/3 as well, and *that* announcement must not reach
# the client — it names a port on the backend, and the client would
# read it as a port on the Gateway. Envoy Gateway records it (the
# recording is what lets it speak HTTP/3 to that backend) and strips
# it.
case_http3_alt_svc() {
    local url_http3 url_port url_plain dump cache

    wait_for_gateway_programmed "${POC_NAMESPACE}" "${POC_HTTP3_GATEWAY}" 300 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HTTP3_ROUTE}" 180 || return 1
    wait_for_httproute_accepted "${POC_NAMESPACE}" "${POC_HTTP3_ALT_ROUTE}" 180 || return 1
    wait_until 60 "ClientTrafficPolicy/eg-poc-http3 Accepted" \
        _client_traffic_policy_accepted "eg-poc-http3" || return 1
    wait_until 60 "ClientTrafficPolicy/eg-poc-http3-port Accepted" \
        _client_traffic_policy_accepted "eg-poc-http3-port" || return 1

    url_http3="$(gateway_service_url_tls_for "${POC_HTTP3_GATEWAY}" "${POC_HTTP3_PORT}")" || {
        echo "no service for the gateway ${POC_HTTP3_GATEWAY}"
        return 1
    }
    url_port="$(gateway_service_url_tls_for "${POC_HTTP3_GATEWAY}" "${POC_HTTP3_ADVERTISED_LISTENER_PORT}")" || {
        echo "no service for the gateway ${POC_HTTP3_GATEWAY}"
        return 1
    }
    url_plain="$(gateway_service_url_tls_for "${POC_HTTP3_GATEWAY}" "${POC_HTTP3_PLAIN_PORT}")" || {
        echo "no service for the gateway ${POC_HTTP3_GATEWAY}"
        return 1
    }

    # 1. The listener with HTTP/3: the advertisement names the port the
    #    client is talking to.
    alt_svc_of "${url_http3}/http3/echo" -k
    echo "the listener with HTTP/3 (${POC_HTTP3_PORT}) -> ${ALT_SVC_CODE}, alt-svc: ${ALT_SVC_PORTS:-none}"
    if [ "${ALT_SVC_CODE}" != "200" ]; then
        echo "the listener with HTTP/3 was not answered with 200"
        return 1
    fi
    if ! alt_svc_has_port "${ALT_SVC_PORTS}" "${POC_HTTP3_PORT}"; then
        echo "the advertisement names '${ALT_SVC_PORTS:-none}' and not the port of the listener (${POC_HTTP3_PORT})"
        return 1
    fi

    # 2. The listener behind a load balancer that exposes it on another
    #    port: the advertisement names *that* port — the listener and
    #    the Service keep their own.
    alt_svc_of "${url_port}/http3/echo" -k
    echo "the listener behind the load balancer (${POC_HTTP3_ADVERTISED_LISTENER_PORT}) -> ${ALT_SVC_CODE}, alt-svc: ${ALT_SVC_PORTS:-none}"
    if [ "${ALT_SVC_CODE}" != "200" ]; then
        echo "the second listener was not answered with 200"
        return 1
    fi
    if ! alt_svc_has_port "${ALT_SVC_PORTS}" "${POC_HTTP3_ADVERTISED_PORT}"; then
        echo "the advertisement does not name the port of the load balancer (${POC_HTTP3_ADVERTISED_PORT})"
        return 1
    fi
    if alt_svc_has_port "${ALT_SVC_PORTS}" "${POC_HTTP3_ADVERTISED_LISTENER_PORT}"; then
        echo "the advertisement names the port of the listener (${POC_HTTP3_ADVERTISED_LISTENER_PORT}) — the advertisedPort was ignored"
        return 1
    fi

    # 3. The listener without a policy: no advertisement at all. The
    #    client has nothing to switch to.
    alt_svc_of "${url_plain}/http3/echo" -k
    echo "the listener without a policy -> ${ALT_SVC_CODE}, alt-svc: ${ALT_SVC_PORTS:-none}"
    if [ "${ALT_SVC_CODE}" != "200" ]; then
        echo "the listener without a policy was not answered with 200"
        return 1
    fi
    if [ -n "${ALT_SVC_PORTS}" ]; then
        echo "a listener without HTTP/3 advertised '${ALT_SVC_PORTS}'"
        return 1
    fi

    # 4. The backend that advertises HTTP/3 itself: the client sees the
    #    advertisement of the Gateway — and only that one. The port of
    #    the backend would be read by the client as a port of the
    #    Gateway.
    alt_svc_of "${url_http3}/http3/alt-svc" -k
    echo "the backend that advertises HTTP/3 -> ${ALT_SVC_CODE}, alt-svc: ${ALT_SVC_PORTS:-none}"
    if [ "${ALT_SVC_CODE}" != "200" ]; then
        echo "the route to the backend that advertises HTTP/3 was not answered with 200"
        return 1
    fi
    if ! alt_svc_has_port "${ALT_SVC_PORTS}" "${POC_HTTP3_PORT}"; then
        echo "the advertisement of the Gateway is missing — the answer carries '${ALT_SVC_PORTS:-none}'"
        return 1
    fi
    if alt_svc_has_port "${ALT_SVC_PORTS}" "${POC_HTTP3_BACKEND_PORT}"; then
        echo "the advertisement of the backend (${POC_HTTP3_BACKEND_PORT}) reached the client"
        return 1
    fi

    # 5. The same backend on the listener without HTTP/3: nothing at all
    #    reaches the client. The advertisement of the backend is
    #    stripped even where the Gateway has none of its own to add.
    alt_svc_of "${url_plain}/http3/alt-svc" -k
    echo "the backend that advertises HTTP/3, without HTTP/3 in front -> ${ALT_SVC_CODE}, alt-svc: ${ALT_SVC_PORTS:-none}"
    if [ "${ALT_SVC_CODE}" != "200" ]; then
        echo "the route to the backend that advertises HTTP/3 was not answered with 200"
        return 1
    fi
    if [ -n "${ALT_SVC_PORTS}" ]; then
        echo "the advertisement of the backend (${POC_HTTP3_BACKEND_PORT}) reached the client"
        return 1
    fi

    # 6. The advertisement of the backend is *recorded*, not ignored:
    #    the cluster of that route carries an alt-svc cache — the place
    #    where the advertisement is kept — and the cluster of the route
    #    to a backend that says nothing does not.
    dump="$(envoy_admin_fetch /config_dump "${POC_HTTP3_GATEWAY}")" || {
        echo "cannot read the configuration of ${POC_HTTP3_GATEWAY}"
        return 1
    }
    cache="$(cluster_alt_svc_cache "${dump}" "${POC_HTTP3_CLUSTER_ALT}")"
    echo "the cluster of the route to the backend that advertises -> alt-svc cache: ${cache:-none}"
    if [ -z "${cache}" ]; then
        echo "the cluster has no alt-svc cache — the advertisement of the backend is not recorded"
        return 1
    fi
    cache="$(cluster_alt_svc_cache "${dump}" "${POC_HTTP3_CLUSTER}")"
    echo "the cluster of the route to the backend that says nothing -> alt-svc cache: ${cache:-none}"
    if [ -n "${cache}" ]; then
        echo "the cluster of a backend that says nothing has an alt-svc cache"
        return 1
    fi

    echo "the Gateway advertises its own port, the advertisedPort replaces it, and the advertisement of a backend is recorded and stripped"
}


# ---------------------------------------------------------------------------
# The ways HTTP/3 stays off
# ---------------------------------------------------------------------------

# Does the policy carry a warning? The HTTP/3 that could not be turned
# on is not an error: the policy is accepted and the rest of it still
# applies. What says so is a condition of the type "Warning".
#
# Usage: _backend_traffic_policy_warns <policy>
_backend_traffic_policy_warns() {
    [ "$(backend_traffic_policy_condition "$1" Warning status)" = "True" ]
}

# The warning of a policy: the reason has to be the one of HTTP/3, and
# the message has to say why the HTTP/3 could not be turned on and name
# the route it is about.
#
# Usage: http3_off_warning <policy> <clause> <route>
http3_off_warning() {
    local policy="$1" clause="$2" route="$3"
    local reason message
    reason="$(backend_traffic_policy_condition "${policy}" Warning reason)"
    message="$(backend_traffic_policy_condition "${policy}" Warning message)"
    echo "${policy}: ${reason} — ${message}"
    if [ "${reason}" != "UnsupportedHTTP3Backend" ]; then
        echo "the warning of ${policy} has the reason '${reason}'"
        return 1
    fi
    if ! grep -qF "${clause}" <<<"${message}"; then
        echo "the warning of ${policy} does not say '${clause}'"
        return 1
    fi
    if ! grep -qF "${route}" <<<"${message}"; then
        echo "the warning of ${policy} does not name the route ${route}"
        return 1
    fi
    return 0
}

# The HTTP/3 settings of a cluster: the http3_protocol_options (the
# settings of QUIC) and the alt-svc cache (the place where the
# advertisement of a backend is kept). Both are missing when HTTP/3 is
# off for that cluster.
#
# The number of the settings that are there: zero means that the
# cluster knows nothing about HTTP/3.
#
# Usage: cluster_http3_configured <config-dump> <cluster-name>
cluster_http3_configured() {
    printf '%s' "$1" | jq -r --arg c "$2" '
        [ .configs[]? | select(.["@type"]? | test("ClustersConfigDump"))
          | .dynamic_active_clusters[]?
          | select(.cluster.name? == $c)
          | .cluster.typed_extension_protocol_options // {} ]
        | [ .[] | .. | objects
            | select(has("http3_protocol_options") or has("alternate_protocols_cache_options")) ]
        | length' 2>/dev/null
}

# The five ways the HTTP/3 towards a backend does not happen.
#
# `BackendTrafficPolicy.spec.http3` asks for HTTP/3, and the manual
# draws the boundary of it: three of the ways are a **warning** (the
# policy is accepted, the rest of it applies, and the policy says
# that the HTTP/3 was left off), two of them are a **refusal** (the
# API server does not accept the policy at all).
#
#   1. the backend has no TLS                  → warning
#   2. the backend skips the verification      → warning
#   3. the backend speaks HTTP/2               → warning
#   4. useClientProtocol together with http3   → refused
#   5. proxyProtocol together with http3       → refused
#
# The routes hang on the plain HTTP listener of the main Gateway: the
# case is about the control plane.
case_http3_off() {
    local url dump policy route cluster lb settings refusal

    url="$(gateway_service_url)" || {
        echo "no service for the gateway ${POC_GATEWAY}"
        return 1
    }

    for route in "${POC_HTTP3_OFF_NOTLS}" "${POC_HTTP3_OFF_SKIP}" \
        "${POC_HTTP3_OFF_H2C}" "${POC_HTTP3_OFF_H2C_SERVICE}"; do
        wait_for_httproute_accepted "${POC_NAMESPACE}" "${route}" 180 || return 1
    done

    # 1. The backend without TLS: QUIC always runs over TLS, so there
    #    is nothing to speak.
    policy="${POC_HTTP3_OFF_NOTLS}"
    if ! wait_until 60 "BackendTrafficPolicy/${policy} Warning=True" \
        _backend_traffic_policy_warns "${policy}"; then
        return 1
    fi
    if [ "$(backend_traffic_policy_accepted "${policy}" status)" != "True" ]; then
        echo "the policy was not accepted: $(backend_traffic_policy_accepted "${policy}" reason)"
        return 1
    fi
    if ! http3_off_warning "${policy}" \
        "HTTP/3 is disabled because HTTP/3 requires TLS to the backend" \
        "${POC_NAMESPACE}/${POC_HTTP3_OFF_NOTLS}"; then
        return 1
    fi

    # 2. The backend that does not verify its certificate: HTTP/3
    #    needs a verified backend.
    policy="${POC_HTTP3_OFF_SKIP}"
    if ! wait_until 60 "BackendTrafficPolicy/${policy} Warning=True" \
        _backend_traffic_policy_warns "${policy}"; then
        return 1
    fi
    if ! http3_off_warning "${policy}" \
        "insecureSkipVerify cannot be used together with http3" \
        "${POC_NAMESPACE}/${POC_HTTP3_OFF_SKIP}"; then
        return 1
    fi

    # 3. The backend that speaks HTTP/2 cleartext. The appProtocol of
    #    the Backend wins over the one of the Service port, but both of
    #    them are read: the two routes say the same thing in the two
    #    places and both of them are warned about.
    #
    #    The warning of these two carries **two** reasons: an h2c
    #    backend is cleartext, so the TLS of the first reason is
    #    missing as well.
    policy="${POC_HTTP3_OFF_H2C}"
    if ! wait_until 60 "BackendTrafficPolicy/${policy} Warning=True" \
        _backend_traffic_policy_warns "${policy}"; then
        return 1
    fi
    if ! http3_off_warning "${policy}" \
        "backends with an HTTP/2 or gRPC appProtocol cannot be used together with http3" \
        "${POC_NAMESPACE}/${POC_HTTP3_OFF_H2C}"; then
        return 1
    fi
    if ! http3_off_warning "${policy}" \
        "HTTP/3 is disabled because HTTP/3 requires TLS to the backend" \
        "${POC_NAMESPACE}/${POC_HTTP3_OFF_H2C}"; then
        return 1
    fi

    policy="${POC_HTTP3_OFF_H2C_SERVICE}"
    if ! wait_until 60 "BackendTrafficPolicy/${policy} Warning=True" \
        _backend_traffic_policy_warns "${policy}"; then
        return 1
    fi
    if ! http3_off_warning "${policy}" \
        "backends with an HTTP/2 or gRPC appProtocol cannot be used together with http3" \
        "${POC_NAMESPACE}/${POC_HTTP3_OFF_H2C_SERVICE}"; then
        return 1
    fi

    # 4. and 5. The two combinations that cannot work at all: the API
    #    server refuses the policy, so it never reaches the control
    #    plane.
    refusal="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: BackendTrafficPolicy
metadata:
  name: eg-poc-http3-off-useclientprotocol
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: ${POC_HTTP3_OFF_NOTLS}
  http3:
    mode: Auto
  useClientProtocol: true
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a policy that asks for HTTP/3 and useClientProtocol"
        return 1
    fi
    echo "the API server refused the policy: ${refusal}"
    if ! grep -q "useClientProtocol cannot be used together with http3" <<<"${refusal}"; then
        echo "the API server refused the policy for another reason: ${refusal}"
        return 1
    fi

    refusal="$(kubectl apply --dry-run=server -f - 2>&1 <<EOF
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: BackendTrafficPolicy
metadata:
  name: eg-poc-http3-off-proxyprotocol
  namespace: ${POC_NAMESPACE}
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: ${POC_HTTP3_OFF_NOTLS}
  http3:
    mode: Auto
  proxyProtocol:
    version: V2
EOF
)"
    if [ "$?" -eq 0 ]; then
        echo "the API server accepted a policy that asks for HTTP/3 and the PROXY protocol"
        return 1
    fi
    echo "the API server refused the policy: ${refusal}"
    if ! grep -q "proxyProtocol cannot be used together with http3" <<<"${refusal}"; then
        echo "the API server refused the policy for another reason: ${refusal}"
        return 1
    fi

    # The rest of the policy still applies: the load balancing
    # algorithm of the policy is in the configuration of the cluster,
    # even though the HTTP/3 of that policy was refused. (The default
    # of a route without such a setting is LeastRequest, so the
    # witness has to be another algorithm.)
    dump="$(envoy_admin_fetch /config_dump "${POC_GATEWAY}")" || {
        echo "cannot read the configuration of ${POC_GATEWAY}"
        return 1
    }
    cluster="httproute/${POC_NAMESPACE}/${POC_HTTP3_OFF_NOTLS}/rule/0"
    lb="$(lb_cluster_policy "${dump}" "${cluster}" | jq -r '.name // "none"')"
    echo "the cluster of ${POC_HTTP3_OFF_NOTLS} balances with ${lb:-none}"
    if [ "${lb}" != "envoy.load_balancing_policies.random" ]; then
        echo "the rest of the policy did not reach the cluster (${lb:-none})"
        return 1
    fi

    # And the HTTP/3 is really off: none of the four clusters carries
    # a single HTTP/3 setting.
    for route in "${POC_HTTP3_OFF_NOTLS}" "${POC_HTTP3_OFF_SKIP}" \
        "${POC_HTTP3_OFF_H2C}" "${POC_HTTP3_OFF_H2C_SERVICE}"; do
        cluster="httproute/${POC_NAMESPACE}/${route}/rule/0"
        lb="$(lb_cluster_policy "${dump}" "${cluster}" | jq -r '.name // "none"')"
        settings="$(cluster_http3_configured "${dump}" "${cluster}")"
        echo "the cluster of ${route}: ${lb:-none}, HTTP/3 settings: ${settings:-0}"
        if [ -z "${lb}" ]; then
            echo "there is no cluster for the route ${route}"
            return 1
        fi
        if [ "${settings:-0}" != "0" ]; then
            echo "the cluster of ${route} carries ${settings} HTTP/3 settings — the HTTP/3 is not off"
            return 1
        fi
    done

    # The route still works: the policy was not thrown away, the
    # HTTP/3 was only left out of it.
    gw_request "${url}/http3-off/notls" || true
    echo "the route whose policy asked for HTTP/3 -> ${REQ_CODE}"
    if [ "${REQ_CODE}" != "200" ]; then
        echo "the route was not answered with 200: ${REQ_ERROR}"
        return 1
    fi

    echo "the three situations warn on the policy, the two impossible combinations are refused by the API server, and the HTTP/3 is off in the data plane"
}


# ---------------------------------------------------------------------------
# The load balancer algorithms
# ---------------------------------------------------------------------------

# Wait until a Service has the number of endpoints the case needs.
#
# A pod that is not ready is a pod the algorithms do not see: a round
# robin over three pods gives a third to each of them and over four a
# quarter, so one missing endpoint changes every number of the case.
#
# Usage: lb_wait_endpoints <service> <count> [timeout-seconds]
lb_wait_endpoints() {
    local svc="$1" want="$2" timeout="${3:-60}"
    local deadline=$(( $(date +%s) + timeout )) n=""
    while :; do
        n="$(kubectl -n "${POC_NAMESPACE}" get endpoints "${svc}" -o json 2>/dev/null |
            jq '[.subsets[]?.addresses[]?] | length' 2>/dev/null)"
        if [ "${n:-0}" -ge "${want}" ]; then
            echo "service/${svc} has ${n} endpoints"
            return 0
        fi
        if [ "$(date +%s)" -ge "${deadline}" ]; then
            echo "service/${svc} has ${n:-0} endpoints, expected ${want}"
            return 1
        fi
        sleep 2
    done
}

# Fire a burst of requests at a URL and print the answers.
#
# The requests of the burst overlap: the gap between them is shorter
# than the answer of the slow backend, so that the backend is busy
# while the burst runs. That is the state the least request algorithm
# looks at.
#
# One answer per line: the body and the status code, separated by a
# pipe — the format count_responses reads.
#
# Usage: lb_burst <url> <count> <gap-ms>
lb_burst() {
    local url="$1" count="$2" gap_ms="$3"
    local i delay tmp f
    local files=()
    local pids=()
    for i in $(seq 1 "${count}"); do
        tmp="$(mktemp)"
        files+=("${tmp}")
        delay="$(printf '%d.%03d' $(( (i * gap_ms) / 1000 )) $(( (i * gap_ms) % 1000 )))"
        (
            sleep "${delay}"
            curl -sS --max-time 30 -w '|%{http_code}' "${url}" 2>/dev/null | tr -d '\n'
            printf '\n'
        ) >"${tmp}" 2>&1 &
        pids+=("$!")
    done
    # Wait for the requests of this burst and for nothing else: a bare
    # `wait` would wait for every job of the shell, and the caller may
    # have others running (the unit test runs a HTTP server).
    wait "${pids[@]}"
    for f in "${files[@]}"; do
        cat "${f}"
        rm -f "${f}"
    done
}

# The load balancing policy of a cluster: the name of the extension and
# its configuration.
#
# Usage: lb_cluster_policy <config-dump> <cluster-name>
lb_cluster_policy() {
    local dump="$1" cluster="$2"
    printf '%s' "${dump}" | jq -c --arg c "${cluster}" '
        [ .configs[] | select(."@type"? | test("ClustersConfigDump"))
          | .dynamic_active_clusters[]?.cluster | select(.name? == $c)
          | .load_balancing_policy.policies[0].typed_extension_config ] | .[0] // empty'
}

# The weights of the endpoints of a cluster, as the admin endpoint
# reports them.
#
# The weights of the ORCA endpoints are computed by Envoy from the
# load reports of the backends — they are not in the configuration.
#
# Usage: lb_cluster_weights <cluster-name>
lb_cluster_weights() {
    local cluster="$1"
    admin_get "/clusters" |
        grep -F "${cluster}::" | grep -F "::weight::" |
        sed 's/.*::weight:://' | sort -n | uniq | tr '\n' ' '
}

# The load balancer algorithms of a BackendTrafficPolicy: which
# endpoint of the cluster answers the request.
#
# Five algorithms, five routes, one question:
#
#   /lb/rr      RoundRobin          the slow backend gets its quarter
#   /lb/lr      LeastRequest        the same four pods, much less traffic
#   /lb/random  Random              the split is a lottery
#   /lb/hash    ConsistentHash      the same key, the same backend
#   /lb/orca    BackendUtilization  the backend that says it is idle wins
#
# The traffic comes from the runner and not from the client pod in the
# cluster: the case needs dozens of requests that overlap in time, and
# one `kubectl exec` per request would cost more than the whole case.
#
# Every pair of backends sits behind a *single* Service. Envoy Gateway
# gives every backendRef of a rule a locality of its own, and the host
# level algorithms balance inside one locality — two backendRefs would
# be split 50:50 by the locality weights, whatever the algorithm says.
#
# The slow backend answers in two seconds. Round robin does not care
# whether a backend is busy, least request does.
#
# Envoy draws two hosts at random and picks the one with fewer
# requests in flight, so a busy host is picked with the square of its
# share of the pool: one in four with two hosts, one in sixteen with
# four. The pair therefore has three fast pods and not one — with two
# hosts the difference between the two algorithms (a half against a
# quarter) is too small to tell from the noise of the lottery.
case_load_balancer_algorithms() (
    local addr base out dump policy got want route entry
    local rr_slow lr_slow weights w_min w_max body first
    local round i deadline missing orca_cluster

    # The routes of the case have to be accepted: a route that is not
    # programmed yet answers with a 404.
    for route in lb-rr lb-lr lb-random lb-hash lb-orca; do
        wait_for_httproute_accepted "${POC_NAMESPACE}" "${route}" 120 || {
            echo "the route ${route} is not accepted"
            return 1
        }
    done

    addr="$(gateway_address "${POC_GATEWAY}")" || {
        echo "no address for the gateway"
        return 1
    }
    base="http://${addr}"
    echo "the traffic goes to ${base}"

    # Every backend has to be in the pool: the split of an algorithm
    # depends on the number of the endpoints.
    lb_wait_endpoints lb-pair 4 || return 1
    lb_wait_endpoints lb-random 2 || return 1
    lb_wait_endpoints lb-orca 2 || return 1

    # ------------------------------------------------------------------
    # Round robin: every pod of the pair gets its share, busy or not.
    # ------------------------------------------------------------------
    out="$(lb_burst "${base}/lb/rr" 60 15)"
    count_responses "${out}"
    echo "round robin: backend-v1=${RESP_V1}, backend-v2=${RESP_V2}, failed=${RESP_BAD} (of 60)"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    rr_slow="${RESP_V2}"
    # One of the four pods is the slow one, so it gets a quarter of the
    # traffic.
    if [ "${rr_slow}" -lt 12 ] || [ "${rr_slow}" -gt 18 ]; then
        echo "the slow backend got ${rr_slow} of 60 requests under round robin, expected about 15"
        return 1
    fi

    # ------------------------------------------------------------------
    # Least request: the same four pods, and the slow one gets much
    # less than its quarter.
    # ------------------------------------------------------------------
    out="$(lb_burst "${base}/lb/lr" 60 15)"
    count_responses "${out}"
    echo "least request: backend-v1=${RESP_V1}, backend-v2=${RESP_V2}, failed=${RESP_BAD} (of 60)"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    lr_slow="${RESP_V2}"
    # One request in sixteen: the square of the share of the busy host.
    if [ "${lr_slow}" -gt 9 ]; then
        echo "the slow backend got ${lr_slow} of 60 requests under least request, expected about 5"
        return 1
    fi
    if [ "${lr_slow}" -ge "${rr_slow}" ]; then
        echo "least request sent ${lr_slow} requests to the slow backend, round robin sent ${rr_slow} — the two algorithms behave the same"
        return 1
    fi

    # ------------------------------------------------------------------
    # Random: the split is a lottery.
    #
    # The band is a quarter to three quarters of the requests — wide on
    # purpose: a band that is too tight turns the noise of the lottery
    # into a failed case. Measured over sixteen rounds of 48 requests,
    # the first backend got 19 to 30.
    # ------------------------------------------------------------------
    out="$(
        for round in 1 2 3 4; do
            for i in $(seq 1 12); do
                ext_request "${base}/lb/random" || true
                printf '%s|%s\n' "${REQ_BODY}" "${REQ_CODE}"
            done
        done
    )"
    count_responses "${out}"
    echo "random: backend-v1=${RESP_V1}, backend-v2=${RESP_V2}, failed=${RESP_BAD} (of 48)"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    if [ "${RESP_V1}" -lt 14 ] || [ "${RESP_V1}" -gt 34 ]; then
        echo "the first backend got ${RESP_V1} of 48 requests under random, expected about 24"
        return 1
    fi

    # ------------------------------------------------------------------
    # Consistent hash: the same key, the same backend.
    # ------------------------------------------------------------------
    first=""
    for i in $(seq 1 10); do
        ext_request "${base}/lb/hash" -H "x-lb-hash: poc-session-1" || true
        body="${REQ_BODY}"
        if [ -z "${first}" ]; then
            first="${body}"
        elif [ "${body}" != "${first}" ]; then
            echo "the same header value reached two backends ('${first}' and '${body}')"
            return 1
        fi
    done
    echo "the same header value reached ${first} ten times"

    # ------------------------------------------------------------------
    # ORCA: the backends report their load in the response header
    # `endpoint-load-metrics`, and Envoy weighs them by it.
    # ------------------------------------------------------------------
    trap 'admin_close' EXIT
    admin_open "${POC_GATEWAY}" || {
        echo "cannot reach the admin endpoint of the gateway"
        return 1
    }
    orca_cluster="httproute/${POC_NAMESPACE}/lb-orca/rule/0"

    # The weights are only used when an endpoint has been reporting for
    # the blackout period of the policy (one second), so the route is
    # warmed up first and the case waits for the weights to appear.
    weights=""
    w_min=""
    w_max=""
    deadline=$((SECONDS + 30))
    while [ "${SECONDS}" -lt "${deadline}" ]; do
        lb_burst "${base}/lb/orca" 10 10 >/dev/null
        weights="$(lb_cluster_weights "${orca_cluster}")"
        w_min="$(printf '%s' "${weights}" | awk '{print $1}')"
        w_max="$(printf '%s' "${weights}" | awk '{print $NF}')"
        if [ -n "${w_min}" ] && [ "${w_min}" != "${w_max}" ] && [ "${w_max}" != "1" ]; then
            break
        fi
        sleep 1
    done
    if [ -z "${w_min}" ] || [ "${w_min}" = "${w_max}" ]; then
        echo "the endpoints of the ORCA cluster have the same weight (${weights})"
        return 1
    fi
    echo "the weights of the endpoints: ${weights}"
    # The idle backend says 0.1, the hot one 0.9: the weights are
    # 10000 against 1111, and the idle one is worth nine times as much.
    if [ "${w_max}" -lt $(( w_min * 5 )) ]; then
        echo "the weights of the endpoints are '${weights}', expected a ratio of about nine"
        return 1
    fi

    out="$(lb_burst "${base}/lb/orca" 40 20)"
    count_responses "${out}"
    echo "ORCA: idle=${RESP_V1}, hot=${RESP_V2}, failed=${RESP_BAD} (of 40)"
    if [ "${RESP_BAD}" -ne 0 ]; then
        echo "a request did not answer with a backend: ${RESP_BAD_LINE}"
        return 1
    fi
    if [ "${RESP_V1}" -lt 28 ] || [ "${RESP_V2}" -gt 12 ]; then
        echo "the idle backend got ${RESP_V1} of 40 requests under ORCA, expected about 36"
        return 1
    fi

    # ------------------------------------------------------------------
    # What Envoy was told to do: the algorithm of every cluster.
    #
    # The policies reach the data plane a moment after they are
    # accepted, so the case waits for them.
    # ------------------------------------------------------------------
    local -a expected=(
        "lb-rr:envoy.load_balancing_policies.round_robin"
        "lb-lr:envoy.load_balancing_policies.least_request"
        "lb-random:envoy.load_balancing_policies.random"
        "lb-hash:envoy.load_balancing_policies.maglev"
        "lb-orca:envoy.load_balancing_policies.client_side_weighted_round_robin"
    )
    deadline=$((SECONDS + 60))
    missing=""
    while [ "${SECONDS}" -lt "${deadline}" ]; do
        dump="$(admin_get "/config_dump")"
        missing=""
        for entry in "${expected[@]}"; do
            route="${entry%%:*}"
            want="${entry##*:}"
            got="$(lb_cluster_policy "${dump}" \
                "httproute/${POC_NAMESPACE}/${route}/rule/0" | jq -r '.name // "none"')"
            if [ "${got}" != "${want}" ]; then
                missing="${missing} ${route}(${got})"
            fi
        done
        [ -z "${missing}" ] && break
        sleep 2
    done
    if [ -n "${missing}" ]; then
        echo "the clusters of the case do not use the expected algorithms:${missing}"
        return 1
    fi
    echo "the five clusters use round_robin, least_request, random, maglev and client_side_weighted_round_robin"

    # The ORCA cluster carries the settings of the policy: the blackout
    # period and the interval the weights are recalculated in.
    policy="$(lb_cluster_policy "${dump}" "${orca_cluster}")"
    got="$(printf '%s' "${policy}" | jq -r '.typed_config.blackout_period // "none"')"
    want="$(printf '%s' "${policy}" | jq -r '.typed_config.weight_update_period // "none"')"
    echo "the ORCA cluster: blackout ${got}, weight update ${want}"
    if [ "${got}" != "1s" ] || [ "${want}" != "0.500s" ]; then
        echo "the ORCA cluster is not configured like the policy (blackout ${got}, update ${want})"
        return 1
    fi

    echo "round robin gave the slow backend ${rr_slow} of 60 requests, least request ${lr_slow}, and ORCA gave the idle backend ${RESP_V1} of 40"
)

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

validate() {
    echo
    echo "=========================================="
    echo " Envoy Gateway POC — validation matrix"
    echo "=========================================="

    run_case "T01 cluster node is Ready"                case_cluster_node_ready
    run_case "T02 Envoy Gateway controller is Available" case_controller_ready
    run_case "T03 GatewayClass is Accepted"            case_gatewayclass_accepted
    run_case "T04 Gateway is Programmed"               case_gateway_programmed
    run_case "T05 Envoy proxy fleet is ready"          case_envoy_proxy_ready
    run_case "T06 HTTPRoutes are Accepted"             case_httproute_accepted
    run_case "T07 path prefix routing (/v1, /v2)"      case_path_prefix_routing
    run_case "T08 header match routing (/hdr)"         case_header_match_routing
    run_case "T09 weighted traffic split (/split)"     case_weighted_traffic_split
    run_case "T10 hostname routing (Host header)"      case_hostname_routing
    run_case "T11 URLRewrite filter (/rewrite)"        case_url_rewrite_filter
    run_case "T12 request header propagation"          case_header_propagation_to_backend
    run_case "T13 RequestRedirect filter (/old)"       case_request_redirect_filter
    run_case "T14 unmatched path returns 404"          case_unmatched_path_404
    run_case "T15 HTTPS listener (TLS termination)"    case_https_listener
    run_case "T16 external LoadBalancer access"        case_external_loadbalancer_access
    run_case "T17 Envoy access log emitted"            case_access_log_emitted
    run_case "T18 Envoy Prometheus metrics"            case_prometheus_metrics
    run_case "T19 backend down returns 503"            case_backend_unavailable_503
    run_case "T20 backend recovery returns 200"        case_backend_recovery_200
    run_case "T21 TCP payload round-trips (TCPRoute)"   case_tcp_proxy_routing
    run_case "T22 TCP cluster has both replicas"       case_tcp_cluster_endpoints
    run_case "T23 TCP external LoadBalancer access"    case_tcp_external_access
    run_case "T24 gRPC call routed (GRPCRoute)"         case_grpc_route
    run_case "T25 TLS passthrough (TLSRoute)"           case_tls_passthrough
    run_case "T26 proxy rollout without traffic loss"   case_rolling_update_no_loss
    run_case "T27 control plane restart self-heals"     case_control_plane_restart
    run_case "T28 basic auth enforced (SecurityPolicy)" case_basic_auth
    run_case "T29 CORS enforced (SecurityPolicy)"     case_cors
    run_case "T30 direct response (HTTPRouteFilter)" case_direct_response
    run_case "T31 response headers modified (filter)"  case_response_header_modifier
    run_case "T32 request timeout (BackendTrafficPolicy)" case_request_timeout
    run_case "T33 retry on 5xx (BackendTrafficPolicy)"  case_retry
    run_case "T34 consistent hash (BackendTrafficPolicy)" case_consistent_hash
    run_case "T35 backend TLS validated (BackendTLSPolicy)" case_backend_tls_validation
    run_case "T36 insecureSkipVerify (Backend CRD)"  case_insecure_skip_verify
    run_case "T37 failover on unhealthy backend"       case_failover
    run_case "T38 consistent hash by cookie"          case_consistent_hash_cookie
    run_case "T39 upstream error replaced"          case_response_override
    run_case "T40 external auth (extAuth)"           case_ext_auth
    run_case "T41 upstream from Host header"         case_dynamic_resolver
    run_case "T42 mTLS to the backend"                case_mtls_backend
    run_case "T43 client certificate required"        case_client_certificate_validation
    run_case "T44 Lua filter (EnvoyExtensionPolicy)" case_lua_extension
    run_case "T45 Lua filter calls a backend"       case_lua_extension_backend
    run_case "T46 external processing (extProc)"     case_ext_proc
    run_case "T47 rate limit (BackendTrafficPolicy)" case_rate_limit
    run_case "T48 circuit breaker (BackendTrafficPolicy)" case_circuit_breaker
    run_case "T49 fault injection (BackendTrafficPolicy)" case_fault_injection
    run_case "T50 cross-namespace reference (ReferenceGrant)" case_reference_grant
    run_case "T51 client IP detection (ClientTrafficPolicy)" case_client_ip_detection
    run_case "T52 path normalization (ClientTrafficPolicy)" case_path_normalization
    run_case "T53 PROXY protocol (BackendTrafficPolicy)" case_proxy_protocol
    run_case "T54 gRPC JSON transcoder (HTTPRouteFilter)" case_grpc_json_transcoder
    run_case "T55 credential injection (HTTRouteFilter)" case_credential_injection
    run_case "T56 traffic mirroring (RequestMirror)" case_request_mirror
    run_case "T57 session persistence (HTTPRoute)" case_session_persistence
    run_case "T58 bandwidth limit (BackendTrafficPolicy)" case_bandwidth_limit
    run_case "T59 response compression (BackendTrafficPolicy)" case_response_compression
    run_case "T60 Wasm extension (EnvoyExtensionPolicy)" case_wasm_extension
    run_case "T61 RewritePath (path regex rewrite)"  case_rewrite_path
    run_case "T62 StripPrefix (URLRewrite / regex)"   case_strip_prefix
    run_case "T63 PrefixPath (URLRewrite / regex)"    case_prefix_path
    run_case "T64 SetPath (ReplaceFullPath)"          case_set_path
    run_case "T65 StripContextPath (path regex)"      case_strip_context_path
    run_case "T66 EnvoyPatchPolicy (xDS JSON patch)"  case_envoy_patch_policy
    run_case "T67 SDS certificate from an external server" case_sds_certificate
    run_case "T68 extProc without the processor (failOpen)" case_ext_proc_fail_open
    run_case "T69 API key enforced (SecurityPolicy)" case_api_key_auth
    run_case "T70 JWT enforced (SecurityPolicy)" case_jwt_auth
    run_case "T71 authorization rules (SecurityPolicy)" case_authorization
    run_case "T72 CSRF protection (SecurityPolicy)" case_csrf
    run_case "T82 loopback Host denied (DynamicResolver)" case_dynamic_resolver_loopback_deny
    run_case "T73 downstream PROXY protocol (ClientTrafficPolicy)" case_proxy_protocol_downstream
    run_case "T74 request header handling (ClientTrafficPolicy)" case_client_traffic_policy_headers
    run_case "T75 passive health check (BackendTrafficPolicy)" case_passive_health_check
    run_case "T76 circuit breaker thresholds (BackendTrafficPolicy)" case_circuit_breaker_thresholds
    run_case "T77 retry timeout and trigger (BackendTrafficPolicy)" case_retry_per_try
    run_case "T78 global rate limit (BackendTrafficPolicy)" case_global_rate_limit
    run_case "T79 request buffer limit (BackendTrafficPolicy)" case_request_buffer
    run_case "T80 filter order (EnvoyProxy)" case_filter_order
    run_case "T81 Lua validation level (EnvoyProxy)" case_lua_validation
    run_case "T83 client-side timeouts (ClientTrafficPolicy)" case_client_traffic_policy_timeout
    run_case "T84 connection limit (ClientTrafficPolicy)" case_client_traffic_policy_connection_limit
    run_case "T85 adjacent slashes (ClientTrafficPolicy)" case_client_traffic_policy_merge_slashes
    run_case "T86 request scheme (ClientTrafficPolicy)" case_client_traffic_policy_scheme
    run_case "T87 x-forwarded-client-cert (ClientTrafficPolicy)" case_client_traffic_policy_xfcc
    run_case "T88 routing type (BackendTrafficPolicy)" case_backend_traffic_policy_routing_type
    run_case "T89 upstream protocol (BackendTrafficPolicy)" case_backend_traffic_policy_use_client_protocol
    run_case "T90 preconnect (BackendTrafficPolicy)" case_backend_traffic_policy_preconnect
    run_case "T91 admission control (BackendTrafficPolicy)" case_backend_traffic_policy_admission_control
    run_case "T92 rewrite hostname (HTTPRouteFilter)" case_httproutefilter_rewrite_hostname
    run_case "T93 backend priority (HTTPRouteFilter)" case_httproutefilter_backend_priority
    run_case "T94 Lua filter context (EnvoyExtensionPolicy)" case_envoyextensionpolicy_lua_filter_context
    run_case "T95 extProc shadow mode (EnvoyExtensionPolicy)" case_envoyextensionpolicy_extproc_shadow
    run_case "T96 graceful shutdown (EnvoyProxy)" case_envoyproxy_shutdown
    run_case "T97 merged Gateways (EnvoyProxy)" case_envoyproxy_merge_gateways
    run_case "T98 merged backends (EnvoyProxy)" case_envoyproxy_merge_backends
    run_case "T99 backend SNI (Backend)" case_backend_tls_sni
    run_case "T100 CORS credentials, exposed headers and origin regex (SecurityPolicy)" case_cors_more
    run_case "T101 extAuth without the auth service (failOpen)" case_ext_auth_fail_open
    run_case "T102 policies attached by label (targetSelectors)" case_policy_target_selectors
    run_case "T103 a Backend that points at a Service (KubernetesService)" case_backend_kubernetes_service
    run_case "T104 the protocol of the backend (appProtocols)" case_backend_app_protocols
    run_case "T105 merging a route's policy into the one of its Gateway (mergeType)" case_securitypolicy_merge_type
    run_case "T106 request timeout (HTTPRoute timeouts.request)" case_httproute_timeout_request
    run_case "T107 backend request timeout (HTTPRoute timeouts.backendRequest)" case_httproute_timeout_backend_request
    run_case "T108 the timeout of the route wins over the one of the policy" case_httproute_timeout_priority
    run_case "T109 routing by query parameter (HTTPRoute queryParams)" case_httproute_query_param
    run_case "T110 a filter that fires for a given cookie (HTTPRouteFilter matches)" case_httproutefilter_cookie_match
    run_case "T111 a UDP route round-trips its payload (UDPRoute)" case_udproute
    run_case "T112 a canary release (header match and weighted split)" case_httproute_canary_routing
    run_case "T113 the active health check (criterion, thresholds, probe timeout)" case_active_health_check
    run_case "T114 the boundaries of the weight (90:10, 50:50, 100:0 and a rule without a backend)" case_weight_boundaries
    run_case "T115 the order of the rules of a route (preserveRouteOrder)" case_preserve_route_order
    run_case "T116 the GRPC health check (the third probe type)" case_active_health_check_grpc
    run_case "T119 the upstream connection parameters (http1, http2, dns, compressor)" case_backend_traffic_policy_upstream_params
    run_case "T120 the ordered header mutations and the request header limit" case_client_traffic_policy_header_mutations
    run_case "T122 the protocol of the probe and its connection (BackendTrafficPolicy)" case_health_check_protocol_and_connection
    run_case "T117 a security policy on a UDP route (client CIDRs)" case_udproute_securitypolicy
    run_case "T118 a client IP allowlist (SecurityPolicy clientCIDRs)" case_securitypolicy_client_cidr
    run_case "T121 the load balancer algorithms (round robin, least request, random, hash, ORCA)" case_load_balancer_algorithms
    run_case "T123 the compression of the response (the algorithms, the q-value, the order, the threshold, the ETag)" case_response_compression_algorithms
    run_case "T129 the metadata of the Gateway API resources in the xDS configuration" case_gateway_api_metadata
    run_case "T124 the TLS parameters of the frontend (the versions and the ciphers)" case_client_traffic_policy_tls
    run_case "T125 the TLS termination on a TCP listener (the gateway decrypts, the backend gets plain bytes)" case_tcp_tls_termination
    run_case "T126 the HTTP CONNECT tunnel (the gateway proxies the CONNECT or terminates it)" case_http_connect_tunnel
    run_case "T127 the timeouts of a gRPC call (the request timeout, the maximum duration of a stream, the idle timeout)" case_grpc_timeouts
    run_case "T128 the health check log (a line per probe, a line per transition)" case_health_check_log
    run_case "T130 the defaults of the overload manager (the connections, the heap, the actions)" case_overload_manager_defaults
    run_case "T131 the global rate limit per user (a Distinct header, one bucket per user)" case_global_rate_limit_per_user
    run_case "T132 the HTTP/3 advertisement (the alt-svc header of the Gateway and the one of a backend)" case_http3_alt_svc
    run_case "T133 the ways the HTTP/3 towards a backend stays off (three warnings and two refusals)" case_http3_off
    run_case "T135 the CORS filter of the standard API (and the CORS of a SecurityPolicy on the same route)" case_cors_standard

    echo
    echo "=========================================="
    echo " POC RESULTS: ${PASS_COUNT} passed, ${FAIL_COUNT} failed"
    echo "=========================================="
    for line in "${RESULTS[@]}"; do
        echo "  ${line}"
    done

    [ "$FAIL_COUNT" -eq 0 ]
}

usage() {
    echo "usage: $0 [setup|validate|all]"
    echo
    echo "  setup     create the TLS secret, apply the manifests, wait for the"
    echo "            Gateway to be programmed"
    echo "  validate  run the assertion matrix against a running gateway"
    echo "  all       setup + validate (default)"
}

# Only run when executed directly — sourcing the file only defines the
# helpers, which is what the unit tests do.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    case "${1:-all}" in
        setup)    setup ;;
        validate) validate ;;
        all)      setup && validate ;;
        *)
            usage
            exit 2
            ;;
    esac
fi
