#!/bin/bash
# Check the GitHub release TAG and, if it has every platform's archive (and WGL zip, for the
# platforms of wgl_platforms), make it a full release.
# Every archive in the release is downloaded anonymously and checked against its ARCHIVE.sha256 (or,
# for older releases without it, against the release's SHA256SUMS), and SHA256SUMS is rebuilt from
# them. If a platform is missing, the release stays a pre-release, and this fails unless all the
# missing platforms are in ALLOW_MISSING.
#
# Usage: release/finalize.sh TAG
# Needs gh (logged in, or GH_TOKEN) and curl. GITHUB_REPOSITORY: owner/repo (devernay/osmesa-install).
# PLATFORMS: the expected archive suffixes. ALLOW_MISSING: platforms that may be missing (e.g. the
# macOS ones, added later by release/macos-vm.sh). Exit status: 0 if the release is complete or only
# allowed platforms are missing, 1 otherwise.

set -eu
set -o pipefail

tag=$1
repo=${GITHUB_REPOSITORY:-devernay/osmesa-install}
url="https://github.com/$repo/releases/download/$tag"
# shellcheck source=release/platforms.sh
. "$(dirname "$0")/platforms.sh"
PLATFORMS=${PLATFORMS:-$release_platforms}
ALLOW_MISSING=${ALLOW_MISSING:-}
# shellcheck source=release/assets.sh
. "$(dirname "$0")/assets.sh"
check=$(mktemp -d)
trap 'rm -rf "$check" || true' EXIT
cd "$check"

archives() { # the release's archives, sorted (fails if the release can't be read)
    local names
    names=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name') || return 1
    echo "$names" | grep -E '\.(tar\.xz|zip)$' | sort || true
}

# another finalize.sh (e.g. the workflow's and macos-vm.sh's) may add archives meanwhile: redo
# until the list of archives is the same before and after writing SHA256SUMS
for attempt in 1 2 3; do
    assets=$(archives) || { echo "Error: can't read release $tag"; exit 1; }
    [ -n "$assets" ] || { echo "Error: release $tag has no archives"; exit 1; }
    fetch "$url/SHA256SUMS" SHA256SUMS.old 2>/dev/null || : > SHA256SUMS.old
    nochecksum=
    for f in $assets; do
        fetch "$url/$f" "$f"
        if ! fetch "$url/$f.sha256" "$f.sha256" 2>/dev/null; then
            # older release without ARCHIVE.sha256 (use SHA256SUMS), or publish.sh still uploading it
            grep "  $f\$" SHA256SUMS.old > "$f.sha256" || { nochecksum=$f; break; }
        fi
        sha256 -c "$f.sha256"
    done
    if [ -n "$nochecksum" ]; then
        [ "$attempt" = 3 ] && { echo "Error: no checksum for $nochecksum"; exit 1; }
        echo "no checksum for $nochecksum yet, checking again in a minute"
        rm -f ./*; sleep 60; continue
    fi
    sha256 $assets > SHA256SUMS
    cat SHA256SUMS
    gh release upload "$tag" --repo "$repo" --clobber SHA256SUMS
    [ "$(archives)" = "$assets" ] && break
    [ "$attempt" = 3 ] && { echo "Error: the release's archives keep changing"; exit 1; }
    echo "the release's archives changed meanwhile, checking again"
    rm -f ./*
done
rm -f SHA256SUMS
fetch_uploaded "$url/SHA256SUMS" SHA256SUMS
sha256 -c SHA256SUMS

missing= # the platforms with a missing asset, and the missing files
missingfiles=
for p in $PLATFORMS; do
    files="osmesa-install-$tag-$p.tar.xz"
    case " $wgl_platforms " in *" $p "*) files="$files mesa-wgl-$tag-$p.zip";; esac
    for f in $files; do
        echo "$assets" | grep -xF "$f" >/dev/null && continue
        missingfiles="$missingfiles $f"
        case " $missing " in *" $p "*) ;; *) missing="$missing $p";; esac
    done
done
if [ -n "$missing" ]; then
    echo "Release $tag stays a pre-release, missing:$missingfiles"
    for p in $missing; do
        case " $ALLOW_MISSING " in *" $p "*) ;; *) exit 1;; esac
    done
    exit 0
fi
# "Latest" only if no newer osmesa-mesa-* release exists (an older tag may be completed later;
# sort -V puts a revision -r<N> after its base tag)
newest=$(gh release list --repo "$repo" --limit 100 --json tagName --jq '.[].tagName' | grep '^osmesa-mesa-' | sort -V | tail -n 1)
latest=false
[ "$newest" = "$tag" ] && latest=true
gh release edit "$tag" --repo "$repo" --prerelease=false --latest=$latest
echo "Release $tag: every platform is there, published as a full release"
