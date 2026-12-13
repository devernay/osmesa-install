# shellcheck shell=bash
# Sourced by release/publish.sh and release/finalize.sh: helpers for the release assets.

# sha256 FILE...: sha256sum's output (shasum on macOS)
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# fetch_uploaded URL FILE: download an asset just uploaded; its URL may not be served yet (404,
# which curl's --retry doesn't retry)
fetch_uploaded() {
    local try
    for try in 1 2 3 4 5 6; do
        curl -fsSL --retry 5 -o "$2" "$1" && return 0
        [ "$try" = 6 ] || { echo "$(basename "$1") isn't served yet, trying again in 20 s"; sleep 20; }
    done
    echo "Error: can't download the uploaded $(basename "$1")" >&2
    return 1
}
