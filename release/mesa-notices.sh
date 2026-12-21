# shellcheck shell=bash
# Mesa's licence files, for the release archives (sourced by package.sh and wgl-package.sh).
#
# mesa_notices MESA_SRC LICENSE_DIR copies Mesa's licence page (docs/license.rst, or docs/license.html
# in Mesa 18) to LICENSE_DIR/Mesa-license.rst (.html) and its licenses/ directory (the full texts of
# the licences that its files use, in recent Mesa versions) to LICENSE_DIR/Mesa/, and writes
# LICENSE_DIR/Mesa-third-party-notices.txt: the notices of the files that Mesa took from other
# projects under licences other than MIT, which the binaries contain (BSD licences ask for their
# notice in the documentation of a binary distribution).

# the files whose notice is the comment at their top: BSD-3 (SoftFloat, and float64.glsl, which is
# based on it), BSD-2 (xxHash), BSD-2 with its own attribution (Jimenez's MLAA), BSL-1.0 (the C11
# threads: src/c11/impl/ in recent versions, include/c11/ in Mesa 18), public domain (SHA-1); a file
# that a Mesa version doesn't have is skipped
mesa_notice_files="src/util/softfloat.c src/compiler/glsl/float64.glsl src/util/xxhash.h
src/gallium/auxiliary/postprocess/pp_mlaa.h src/c11/impl/threads_posix.c src/c11/impl/threads_win32.c
src/c11/impl/time.c include/c11/threads_posix.h include/c11/threads_win32.h src/util/sha1/sha1.c"

# mesa_source_dir BUILD_DIR prints the Mesa source tree of BUILD_DIR (mesa-*, not mesa-demos-*),
# and fails unless there is exactly one
mesa_source_dir() {
    local f found=
    for f in "$1"/mesa-*/VERSION; do
        case $f in */mesa-demos-*) continue;; esac
        [ -f "$f" ] || continue
        if [ -n "$found" ]; then
            echo "mesa_source_dir: more than one Mesa source tree in $1: $found, $(dirname "$f")" >&2
            return 1
        fi
        found=$(dirname "$f")
    done
    [ -n "$found" ] || { echo "mesa_source_dir: no Mesa source tree in $1" >&2; return 1; }
    echo "$found"
}

mesa_notices() {
    local src=$1 dir=$2 f out blake3
    mkdir -p "$dir"
    if [ -f "$src/docs/license.rst" ]; then
        cp "$src/docs/license.rst" "$dir/Mesa-license.rst"
    elif [ -f "$src/docs/license.html" ]; then
        cp "$src/docs/license.html" "$dir/Mesa-license.html"
    else
        echo "mesa_notices: no docs/license.rst or docs/license.html in $src" >&2
        return 1
    fi
    if [ -d "$src/licenses" ]; then
        rm -rf "$dir/Mesa"
        cp -R "$src/licenses" "$dir/Mesa"
    fi
    out=$dir/Mesa-third-party-notices.txt
    {
        echo "Mesa $(head -n 1 "$src/VERSION" 2>/dev/null): notices of the files that Mesa took from other projects"
        echo
        echo "Most of Mesa is under the MIT license (Mesa-license.rst or .html, and Mesa/MIT when present)."
        echo "The files below, which these binaries are built from, come from other projects under other"
        echo "licences."
        echo "The full texts of those licences are in the Mesa/ directory, when this Mesa version has one;"
        echo "that directory also has licences (GPL) of Mesa files that these binaries are not built from."
        echo "Each notice is quoted from the top of its file, except BLAKE3's, which is quoted from its"
        echo "upstream repository."
        for f in $mesa_notice_files; do
            [ -f "$src/$f" ] || continue
            echo
            echo "==== $f"
            echo
            # the first comment block (a leading one-line comment, such as a version tag, is skipped)
            awk 'started == 0 && /^\/\*.*\*\/[[:space:]]*$/ { next }
                 started == 0 && /^\/\*/ { started = 1 }
                 started == 1 { print }
                 started == 1 && /\*\// { exit }' "$src/$f"
        done
        if [ -f "$src/src/util/blake3/README" ]; then
            blake3=$(sed -n '/version [0-9]/{ s/.*version \([0-9][0-9.]*[0-9]\).*/\1/p; q; }' "$src/src/util/blake3/README")
            [ -n "$blake3" ] || { echo "mesa_notices: no BLAKE3 version in $src/src/util/blake3/README" >&2; return 1; }
            echo
            echo "==== src/util/blake3/"
            echo
            echo "BLAKE3 $blake3 (https://github.com/BLAKE3-team/BLAKE3/tree/$blake3), copied without its"
            echo "licence files. Its README.md at that tag says: \"This work is released into the public"
            echo "domain with CC0 1.0. Alternatively, it is licensed under\" the Apache License 2.0"
            echo "(Mesa/Apache-2.0); from 1.5.2 on, also under the Apache License 2.0 with LLVM exceptions."
        fi
    } > "$out"
}
