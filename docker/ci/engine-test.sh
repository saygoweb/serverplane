#!/usr/bin/env bash
#
# Run the engine's integration tests on a throwaway CI image.
#
#   docker/ci/engine-test.sh [options] [-- <test/run.sh arguments>]
#
# Options:
#   --image <ref>   the CI image (default: $SERVERPLANE_CI_IMAGE, else
#                   ghcr.io/saygoweb/serverplane-ci:trixie)
#   --link          replace the image's installed engine/ with this checkout's,
#                   as docker/serverplane link does: a quick loop for engine-only
#                   changes, without building an image. Configuration and
#                   templates stay as the image installed them.
#   --keep          leave the container running afterwards, for a look inside
#
# The test/run.sh arguments default to `integration`. The checkout is mounted at
# /var/www/serverplane-git. CI runs this same script; see .github/workflows/test.yml
# and ci-image.yml.

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${SERVERPLANE_CI_IMAGE:-${IMSCP_CI_IMAGE:-ghcr.io/saygoweb/serverplane-ci:trixie}}" # IMSCP_: old name
LINK=no
KEEP=no

while [ "$#" -gt 0 ]; do
    case "$1" in
        --image)
            [ "$#" -ge 2 ] || die "--image needs a value (see the usage at the top of $0)"
            IMAGE="$2"; shift 2 ;;
        --link) LINK=yes; shift ;;
        --keep) KEEP=yes; shift ;;
        --) shift; break ;;
        *) die "unknown option: $1" ;;
    esac
done
[ "$#" -gt 0 ] || set -- integration

# These tests and this engine are for a server with the new names. Linked into an
# older server, the engine would find neither its configuration nor its files.
ci_layout "$IMAGE"
[ "$CI_NAME" = serverplane ] || die "$IMAGE was built before the rename to ServerPlane.
Build an image from this checkout instead: docker/ci/build-image.sh <image:tag>"

CONTAINER="serverplane-ci-engine-$$"

cleanup() {
    rc=$?
    # Diagnostics only for a container that exists: not when docker run itself
    # failed, or never ran.
    if [ "$rc" -ne 0 ] && docker inspect "$CONTAINER" >/dev/null 2>&1; then
        ci_failed_units "$CONTAINER"
        printf '\n--- newest engine logs\n' >&2
        docker exec "$CONTAINER" sh -c \
            'ls -t /var/log/serverplane/*.log 2>/dev/null | head -3 | while read -r f; do echo "== $f"; tail -n 40 "$f"; done' >&2 || true
    fi
    if [ "$KEEP" = yes ]; then
        log "leaving $CONTAINER running: docker exec -it $CONTAINER bash"
    else
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    fi
    exit "$rc"
}
trap cleanup EXIT

ci_boot "$CONTAINER" "$IMAGE" -v "$PROJECT_ROOT:/var/www/serverplane-git"

if [ "$LINK" = yes ]; then
    log "linking the checkout's engine"
    docker exec "$CONTAINER" sh -c \
        'rm -rf /var/www/serverplane/engine && ln -s /var/www/serverplane-git/engine /var/www/serverplane/engine'
fi

log "test/run.sh $*"
docker exec -w /var/www/serverplane-git "$CONTAINER" sh test/run.sh "$@"
