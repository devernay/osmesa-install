#!/bin/bash
# Is each platform's archive already in the GitHub release TAG? Used by .github/workflows/release.yml
# on tags, so that a re-run, or a run on the tag by hand, rebuilds only the platforms that are
# missing: the archives are not bit-for-bit reproducible, and release/publish.sh never replaces one.
# A platform is in the release when its archive and ARCHIVE.sha256 can both be downloaded
# anonymously (an upload that broke off can't): only then can its job skip the build.
#
# Usage: release/published.sh TAG PLATFORM...
#   PLATFORM: a platform of release/platforms.sh, or a shell pattern for several (e.g. 'macos*').
# Needs curl. GITHUB_REPOSITORY: owner/repo (devernay/osmesa-install). If GITHUB_OUTPUT is set (in a
# workflow step), also writes published=true or published=false there.
# Exit status: 0 if every platform is in the release, 1 if one is missing (or can't be checked),
# 2 on a usage error (a PLATFORM that matches no platform).

set -eu

[ $# -ge 2 ] || { echo "Usage: $0 TAG PLATFORM..." >&2; exit 2; }
tag=$1; shift
repo=${GITHUB_REPOSITORY:-devernay/osmesa-install}
url="https://github.com/$repo/releases/download/$tag"
# shellcheck source=release/platforms.sh
. "$(dirname "$0")/platforms.sh"

missing=
for pattern in "$@"; do
    found=
    for p in $release_platforms; do
        # shellcheck disable=SC2254 # a pattern on purpose
        case "$p" in $pattern) ;; *) continue;; esac
        found=1
        name="osmesa-install-$tag-$p.tar.xz"
        # HEAD requests (-I), following the redirection to the file; --retry: transient errors only,
        # not a 404; -S: say why a check failed (the job then builds)
        if curl -fsSIL --retry 3 --max-time 60 -o /dev/null "$url/$name" &&
           curl -fsSIL --retry 3 --max-time 60 -o /dev/null "$url/$name.sha256"; then
            echo "$p: $name is already in release $tag"
        else
            echo "$p: not in release $tag"
            missing="$missing $p"
        fi
    done
    [ -n "$found" ] || { echo "Error: no release platform matches $pattern" >&2; exit 2; }
done
if [ -n "$missing" ]; then
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "published=false" >> "$GITHUB_OUTPUT"
    exit 1
fi
[ -z "${GITHUB_OUTPUT:-}" ] || echo "published=true" >> "$GITHUB_OUTPUT"
[ -z "${GITHUB_ACTIONS:-}" ] || echo "::notice::already in release $tag: $*"
