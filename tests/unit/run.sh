#!/usr/bin/env bash
#
# tests/unit/run.sh
#
# Run all offline unit tests. These need neither a cluster nor a
# network connection — they cover the parsing logic that would
# otherwise only be exercised through a full POC run.
#
#   bash tests/unit/run.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
failed=0

for t in "${REPO_ROOT}"/tests/unit/test_*.sh; do
    echo "=========================================="
    echo " $(basename "$t")"
    echo "=========================================="
    if ! bash "$t"; then
        failed=$((failed + 1))
    fi
    echo
done

if [ "$failed" -ne 0 ]; then
    echo "${failed} unit test file(s) FAILED"
    exit 1
fi
echo "all unit tests passed"
