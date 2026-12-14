#!/usr/bin/env bash
#
# tests/unit/test_manifest_names.sh
#
# Offline unit test for the object names in
# tests/e2e/gateway/manifests/.
#
# Two manifests that create an object of the same kind and the same
# name do not add up to two objects: `kubectl apply` writes the second
# one over the first. What is left is a route that has quietly
# disappeared — and a failure that looks like a routing problem instead
# of a name clash. The POC runs the manifests in one `kubectl apply`,
# so nothing else would have noticed.
#
#   bash tests/unit/test_manifest_names.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFESTS_DIR="${REPO_ROOT}/tests/e2e/gateway/manifests"

fail=0

# Every object in the manifests is written the same way: "kind:" at the
# top of the document, the name two spaces below "metadata:".
pairs="$(awk '
    /^---[[:space:]]*$/ { kind = ""; meta = 0; next }
    /^kind:[[:space:]]+/ { kind = $2; next }
    /^metadata:[[:space:]]*$/ { meta = 1; next }
    /^[A-Za-z]/ { meta = 0 }
    meta && /^  name:[[:space:]]+/ { print kind "\t" $2; meta = 0 }
' "${MANIFESTS_DIR}"/*.yaml | sort)"

objects="$(printf '%s\n' "${pairs}" | grep -c .)"
kinds="$(grep -h '^kind:[[:space:]]' "${MANIFESTS_DIR}"/*.yaml | wc -l)"

if [ "${objects}" -ne "${kinds}" ]; then
    echo "  FAIL only ${objects} of the ${kinds} objects could be read — the parser needs a look"
    fail=$((fail + 1))
else
    echo "  ok   ${objects} objects read from the manifests"
fi

dups="$(printf '%s\n' "${pairs}" | uniq -d)"
if [ -n "${dups}" ]; then
    echo "  FAIL two manifests create an object of the same kind and name:"
    printf '%s\n' "${dups}" | sed 's/^/    /'
    fail=$((fail + 1))
else
    echo "  ok   no object name is used twice"
fi

echo
if [ "${fail}" -eq 0 ]; then
    echo "manifest object names: ALL TESTS PASSED"
else
    echo "manifest object names: ${fail} TEST(S) FAILED"
    exit 1
fi
