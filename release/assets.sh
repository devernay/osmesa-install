# shellcheck shell=bash
# Sourced by release/publish.sh, release/finalize.sh, release/published.sh, release/publish-new.sh,
# release/common.sh and release/piglit.sh: helpers for downloads and the release assets.
# Every download checks the HTTP status, not curl's exit status: with --retry, macOS's curl 8.14
# exits with 0 on an HTTP error such as a 404.

# sha256 FILE...: sha256sum's output (shasum on macOS)
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# in_release URL: whether the release serves the asset URL and URL.sha256 (an upload that broke off
# has no .sha256). HEAD requests (-I), following the redirection to the file; --retry: transient
# errors only, not a 404.
in_release() {
    local u
    for u in "$1" "$1.sha256"; do
        [ "$(curl -sIL --retry 3 --max-time 60 -o /dev/null -w '%{http_code}' "$u")" = 200 ] || return 1
    done
}

# fetch URL FILE: download URL to FILE, through FILE.part (no FILE if the download fails)
fetch() {
    if [ "$(curl -sSL --retry 5 -o "$2.part" -w '%{http_code}' "$1")" = 200 ]; then
        mv "$2.part" "$2"
    else
        rm -f "$2.part"
        echo "Error: can't download $1" >&2
        return 1
    fi
}

# fetch_uploaded URL FILE: download an asset just uploaded; its URL may not be served yet (404,
# which curl's --retry doesn't retry)
fetch_uploaded() {
    local try
    for try in 1 2 3 4 5 6; do
        fetch "$1" "$2" 2>/dev/null && return 0
        [ "$try" = 6 ] || { echo "$(basename "$1") isn't served yet, trying again in 20 s"; sleep 20; }
    done
    echo "Error: can't download the uploaded $(basename "$1")" >&2
    return 1
}
