#!/usr/bin/env bash
#
# tests/unit/test_request_helpers.sh
#
# Offline unit test for the request helpers in tests/e2e/gateway/poc.sh:
# the body/status-code split must survive empty bodies, multi-line
# bodies and failed requests.
#
# The fake kubectl emulates `curl -w` faithfully, including the "%%"
# escaping — that escaping is what broke the split once already: curl
# writes a single "%" for "%%", so a marker containing "%%" silently
# changes on the wire and every status code degrades to "000".
#
#   bash tests/unit/test_request_helpers.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAKEBIN="$(mktemp -d)"
FAKE_DIR="$(mktemp -d)"
export PATH="${FAKEBIN}:${PATH}"
export FAKE_DIR

cleanup() {
    rm -rf "$FAKEBIN" "$FAKE_DIR"
}
trap cleanup EXIT

cat > "${FAKEBIN}/kubectl" <<'FAKE'
#!/usr/bin/env bash
# Fake kubectl: emulates `curl -sS -w '\n<marker>%{http_code}'`.
#
# curl collapses "%%" into a literal "%" in the -w format string, so
# the marker is printed through the same transformation.
body="$(cat "$FAKE_DIR/body")"
code="$(cat "$FAKE_DIR/code")"
marker="$(cat "$FAKE_DIR/marker")"

printf '%s' "$body"
printf '\n'
printf '%s' "$marker" | sed 's/%%/%/g'
printf '%s' "$code"
exit 0
FAKE
chmod +x "${FAKEBIN}/kubectl"

# shellcheck source=../e2e/gateway/poc.sh
. "${REPO_ROOT}/tests/e2e/gateway/poc.sh"

fail=0
check() {
    local what="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  ok   ${what}"
    else
        echo "  FAIL ${what}: expected '${expected}', got '${actual}'"
        fail=$((fail + 1))
    fi
}

MARK="$CODE_MARKER"

echo "== single line body =="
_split_response "hello${MARK}200"
check "code" "200" "$REQ_CODE"
check "body" "hello" "$REQ_BODY"

echo "== multi line body =="
_split_response "line1
line2${MARK}404"
check "code" "404" "$REQ_CODE"
check "body" "line1
line2" "$REQ_BODY"

echo "== empty body =="
_split_response "${MARK}204"
check "code" "204" "$REQ_CODE"
check "body" "" "$REQ_BODY"

echo "== body containing the marker text =="
_split_response "a${MARK}b${MARK}500"
check "code" "500" "$REQ_CODE"
check "body" "a${MARK}b" "$REQ_BODY"

echo "== no code at all (connection failure) =="
_split_response "curl: (7) Failed to connect"
check "code falls back to 000" "000" "$REQ_CODE"

echo "== empty response =="
_split_response ""
check "code falls back to 000" "000" "$REQ_CODE"
check "body is empty" "" "$REQ_BODY"

echo "== a marker containing %% does not survive curl (why the marker has none) =="
# curl writes a single "%" for "%%", so the marker changes on the wire
# and the split silently degrades to "000" for every response.
broken_marker="%%EGPOC_CODE%%"
_split_response "hello${broken_marker}200"
check "a percent marker breaks the split" "000" "$REQ_CODE"

echo "== the marker must survive curl's -w escaping =="
# A "%" in the marker would be rewritten by curl, so the split would
# never match and every status code would silently become "000".
check "marker contains no percent sign" "" "$(printf '%s' "$CODE_MARKER" | tr -d -c '%')"

# The full path: a response as curl would really write it.
printf 'backend-v1' > "${FAKE_DIR}/body"
printf '200' > "${FAKE_DIR}/code"
printf '%s' "$CODE_MARKER" > "${FAKE_DIR}/marker"
out="$(kubectl -n eg-poc exec poc-client -- curl -sS "${FAKE_DIR}/body")"
_split_response "$out"
check "code parsed from a real curl-style response" "200" "$REQ_CODE"
check "body parsed from a real curl-style response" "backend-v1" "$REQ_BODY"

echo "== a large body must not break the split =="
# The Prometheus endpoint answers with hundreds of KB — bigger than the
# pipe buffer, which is where a `printf | grep -q` pipeline would die
# with SIGPIPE and (under pipefail) look like a failure.
head -c 200000 /dev/zero | tr '\0' 'x' > "${FAKE_DIR}/body"
printf '200' > "${FAKE_DIR}/code"
out="$(kubectl -n eg-poc exec poc-client -- curl -sS "${FAKE_DIR}/body")"
_split_response "$out"
check "code parsed from a large response" "200" "$REQ_CODE"

echo "== grep -q on a large input must not look like a failure =="
big="$(head -c 200000 /dev/zero | tr '\0' 'x')"
if grep -q "needle" <<<"$big"; then
    echo "  FAIL large input should not match"
    fail=$((fail + 1))
else
    echo "  ok   large input does not match"
fi
if grep -q "needle" <<<"${big}needle"; then
    echo "  ok   large input with a match is found"
else
    echo "  FAIL large input with a match was not found"
    fail=$((fail + 1))
fi

echo "== one field of the echo backend's answer =="
# The backend answers "key=value key=value ..." on one line. A field
# that the backend did not get is empty — that is an answer too, and
# several cases assert that a header did *not* arrive.
answer="backend=echo-hdr method=GET path=/lua-ctx host=rewritten.example.com xfh= luactx=hello-from-the-control-plane"
check "a field with a value" "rewritten.example.com" "$(echo_hdr_field "${answer}" "host")"
check "a field that is empty" "" "$(echo_hdr_field "${answer}" "xfh")"
check "the field after the empty one" "hello-from-the-control-plane" "$(echo_hdr_field "${answer}" "luactx")"
check "a field that is not in the answer" "" "$(echo_hdr_field "${answer}" "nothing")"
check "the first field" "echo-hdr" "$(echo_hdr_field "${answer}" "backend")"

echo "== a value that contains an equal sign =="
# Everything after the *first* "=" belongs to the value.
check "the value keeps its own equal signs" "a=b" \
    "$(echo_hdr_field "key=a=b other=2" "key")"

echo "== a field name must not match a longer one =="
# Asking for "host" must not pick up the value of "hostname=".
check "the shorter name has its own value" "first.example.com" \
    "$(echo_hdr_field "hostname=other.example.com host=first.example.com" "host")"
check "the longer name is found" "other.example.com" \
    "$(echo_hdr_field "hostname=other.example.com host=first.example.com" "hostname")"

echo "== an empty answer =="
check "no field in an empty body" "" "$(echo_hdr_field "" "host")"

echo "== the host of a URL =="
# The Host header of the request is the host of the URL — without the
# port, and without the path. Envoy's automatic SNI (the SNI of a
# backend that has no SNI of its own) is that host.
check "a URL without a port" "eg-poc-abc.eg-poc.svc.cluster.local" \
    "$(url_host "http://eg-poc-abc.eg-poc.svc.cluster.local")"
check "a URL with a port" "eg-poc-abc.eg-poc.svc.cluster.local" \
    "$(url_host "http://eg-poc-abc.eg-poc.svc.cluster.local:8109")"
check "a URL with a path" "eg-poc-abc.eg-poc.svc.cluster.local" \
    "$(url_host "http://eg-poc-abc.eg-poc.svc.cluster.local/k8ssvc")"
check "a URL with a port and a path" "eg-poc-abc.eg-poc.svc.cluster.local" \
    "$(url_host "http://eg-poc-abc.eg-poc.svc.cluster.local:8109/k8ssvc")"
check "an https URL" "eg-poc-abc.eg-poc.svc.cluster.local" \
    "$(url_host "https://eg-poc-abc.eg-poc.svc.cluster.local")"

echo
if [ "$fail" -eq 0 ]; then
    echo "poc.sh request helpers: ALL TESTS PASSED"
else
    echo "poc.sh request helpers: ${fail} TEST(S) FAILED"
    exit 1
fi
