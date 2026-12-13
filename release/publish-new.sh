#!/bin/bash
# The release workflow's publish jobs: add the archives (and the WGL zips) in DIR to the GitHub
# release TAG, except those already in it: the earlier attempts' artifacts of a re-run, which may
# differ from the published ones (release/publish.sh never replaces one). If none is left, check
# that the release has every platform of PATTERN.
#
# Usage: release/publish-new.sh TAG PATTERN DIR
#   PATTERN: the platforms of the job, as for release/published.sh (e.g. 'macos*', 'windows-*').
# Needs what release/publish.sh and release/published.sh need (gh, curl).

set -eu

[ $# = 3 ] || { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 2; }
tag=$1 pattern=$2 dir=$3
here=$(dirname "$0")
repo=${GITHUB_REPOSITORY:-devernay/osmesa-install}
url="https://github.com/$repo/releases/download/$tag"

set --
for f in "$dir"/*.tar.xz "$dir"/*.zip; do
    [ -e "$f" ] || continue
    case "$f" in
    *.tar.xz)
        p=${f#"$dir"/osmesa-install-"$tag"-}; p=${p%.tar.xz}
        if bash "$here/published.sh" "$tag" "$p"; then continue; fi;;
    *) # a WGL zip (not a release platform): in the release when it and its .sha256 are
        u="$url/$(basename "$f")"
        if curl -fsSIL --retry 3 --max-time 60 -o /dev/null "$u" &&
           curl -fsSIL --retry 3 --max-time 60 -o /dev/null "$u.sha256"; then
            echo "$(basename "$f") is already in release $tag"; continue
        fi;;
    esac
    set -- "$@" "$f"
done
if [ $# = 0 ]; then
    bash "$here/published.sh" "$tag" "$pattern" || { echo "::error::no archive of $pattern was built"; exit 1; }
    exit 0
fi
bash "$here/publish.sh" "$tag" "$@"
