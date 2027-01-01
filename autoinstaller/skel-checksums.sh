#!/bin/sh
# Lists the SHA-256 checksum of every version of every file that was ever
# shipped in the Web folder skeletons, for autoinstaller/skel-checksums.txt.
# The installer uses that list to tell shipped files from customised ones.
#
#   autoinstaller/skel-checksums.sh REPOSITORY... > /tmp/skel-checksums.txt
#
# i-MSCP's history is not in this repository, which starts at 1.6.0, so name a
# clone of i-MSCP that has the upstream branches and tags as well as this
# checkout. The list was made with saygoweb/imscp, which has the remotes
# https://github.com/i-MSCP/imscp and saygoweb/imscp-sgw fetched too.
#
# Only committed versions are seen. After a change to the skeletons, either run
# this again or add the new files' checksums by hand: test/ci/skel-checksums.t
# fails until they are listed. Never remove a line.
set -eu

[ $# -gt 0 ] || { echo "usage: $0 REPOSITORY..." >&2; exit 2; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for repo in "$@"; do
    # The skeletons moved from configs/debian/apache/skel (1.1) to
    # configs/debian/skel (1.2 to 1.5), then to configs/debian/default/skel.
    # Every commit of every ref, merges included (-m), as "blob path" lines.
    git -C "$repo" log --all --full-history -m --raw --no-abbrev --no-renames --format= -- \
        configs/debian/apache/skel configs/debian/skel configs/debian/default/skel > "$tmp/log"
    # Regular files only ($2 is the new mode); install.xml is not installed
    awk '$2 ~ /^100/ { print $4, $6 }' "$tmp/log" \
        | sed -E 's#configs/debian/(apache/|default/)?skel/##' \
        | grep -v ' install\.xml$' | sort -u > "$tmp/blobs"
    while read -r blob path; do
        git -C "$repo" cat-file blob "$blob" > "$tmp/blob"
        printf '%s  %s\n' "$(sha256sum < "$tmp/blob" | cut -d ' ' -f 1)" "$path" >> "$tmp/list"
    done < "$tmp/blobs"
done

echo '# Made by autoinstaller/skel-checksums.sh: see there. SHA-256, then the path in the skeleton.'
LC_ALL=C sort -u -k 2 -k 1,1 "$tmp/list"
