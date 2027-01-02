#!/usr/bin/env bash
#
# Start the installation of this checkout in a clean Debian, as docs/Debian/INSTALL.md
# says, and end it at the installer's first question.
#
#   docker/ci/install-start-test.sh [<suite>]...
#
# The suites are bookworm and trixie by default. The images that the other tests
# use have packages that a new server doesn't have, so they don't show when the
# installer needs one before it has installed it. At its first question it has
# installed those that it needs itself. What follows is build-image.sh's to test.

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ $# -gt 0 ] || set -- bookworm trixie
CONTAINER=
output="$(mktemp)"

cleanup() {
    [ -z "$CONTAINER" ] || docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    rm -f "$output"
}
trap cleanup EXIT

# section <number>: the commands of a step of the installation guide
section() {
    awk -v title="### $1. " '
        /^## ServerPlane Upgrade/ { exit }
        /^##/ { inside = index($0, title) == 1 }
        /^```/ { code = !code; next }
        inside && code' "$ROOT/docs/Debian/INSTALL.md"
}
[[ "$(section 2)" == *"apt-get "*" install "* ]] || die "INSTALL.md doesn't name the packages in step 2"
[[ "$(section 5)" == "perl serverplane-autoinstall "* ]] || die "INSTALL.md doesn't start the installer in step 5"

for suite; do
    log "debian:$suite"
    CONTAINER="serverplane-start-$suite-$$"
    docker pull -q "debian:$suite" >/dev/null
    docker run -d --name "$CONTAINER" "debian:$suite" sleep infinity >/dev/null

    docker exec -e DEBIAN_FRONTEND=noninteractive "$CONTAINER" \
        sh -euc "$(section 1)"$'\n'"$(section 2)" > "$output" 2>&1 \
        || { tail -n 20 "$output" >&2; die "the packages of INSTALL.md can't be installed"; }
    docker exec "$CONTAINER" mkdir /usr/local/src/serverplane
    git -C "$ROOT" ls-files -z --cached --others --exclude-standard \
        | tar -C "$ROOT" --null -T - --owner=0 --group=0 -c | docker exec -i "$CONTAINER" tar -C /usr/local/src/serverplane -x

    docker exec -t -e TERM=xterm -w /usr/local/src/serverplane "$CONTAINER" sh -c "stty rows 40 columns 120 && $(section 5)" > "$output" 2>&1 &
    installer=$!
    # Not the text on the screen, which has the control codes of a terminal in it
    until docker exec "$CONTAINER" sh -c 'grep -qa "Welcome to [t]he" /proc/[0-9]*/cmdline 2>/dev/null'; do
        if ! kill -0 "$installer" 2>/dev/null || [ "$SECONDS" -gt 900 ]; then
            tail -n 20 "$output" >&2
            die "the installer doesn't get to its first question on debian:$suite"
        fi
        sleep 1
    done
    docker rm -f "$CONTAINER" >/dev/null
    CONTAINER=
    wait "$installer" || true
    log "the installer asks its first question"
done
log "passed in ${SECONDS}s"
