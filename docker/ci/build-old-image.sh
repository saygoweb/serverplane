#!/usr/bin/env bash
#
# Build a server with a version from before the rename, for migrate-test.sh: from
# that version's tag in this repository, with its own docker/ci/build-image.sh.
#
#   docker/ci/build-old-image.sh <version> <suite> <image:tag>
#
# <version> is one from 1.6.0 to 1.6.9, which serverplane-migrate supports, and
# <suite> is bookworm or trixie. It takes about 15 minutes. A shallow checkout
# gets the tag from "origin".

set -euo pipefail

usage() { sed -n 's/^# *\(docker\/ci\/build-old-image.sh .*\)/usage: \1/p' "${BASH_SOURCE[0]}" >&2; exit 2; }
log() { printf '\n\033[36m==>\033[0m %s\n' "$*"; }

[ $# -eq 3 ] || usage
version="$1" suite="$2" image="$3"
[[ "$version" =~ ^1\.6\.[0-9]$ ]] || usage
case "$suite" in bookworm | trixie) ;; *) usage ;; esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"

# The installer works as root in the checkout, so only root can remove what it
# leaves there. The image that the version builds first is the one at hand
cleanup() {
    docker run --rm -v "$WORK:/work" --entrypoint find "imscp-ci-base:$suite" /work -mindepth 1 -delete 2>/dev/null || true # old name
    rmdir "$WORK" 2>/dev/null || echo "$WORK could not be removed" >&2
}
trap cleanup EXIT

git -C "$ROOT" rev-parse -q --verify "refs/tags/$version" >/dev/null \
    || git -C "$ROOT" fetch -q --depth 1 origin "refs/tags/$version:refs/tags/$version"
log "checking out $version"
git init -q "$WORK/checkout"
# A clone of a shallow checkout would be refused
git -C "$WORK/checkout" fetch -q --depth 1 "file://$ROOT" "refs/tags/$version"
git -C "$WORK/checkout" checkout -q FETCH_HEAD

DEBIAN_SUITE="$suite" "$WORK/checkout/docker/ci/build-image.sh" "$image"
