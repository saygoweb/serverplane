#!/usr/bin/env bash
#
# Check that a CI image stands on its own: boot it with no checkout mounted and
# make sure the services, the database and the panel's bootstrap all answer.
#
#   docker/ci/smoke-test.sh <image:tag>

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ "$#" -eq 1 ] || die "usage: smoke-test.sh <image:tag>"
CONTAINER="serverplane-ci-smoke-$$"

cleanup() {
    rc=$?
    [ "$rc" -eq 0 ] || ci_failed_units "$CONTAINER"
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    exit "$rc"
}
trap cleanup EXIT

ci_boot "$CONTAINER" "$1"

ci_check_server "$CONTAINER"
