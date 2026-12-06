#!/bin/bash
# Check an OSMesa installation made by osmesa-install.sh (static, mangled) and its test programs, as
# the CI and release builds need it:
# - mangled: no gl*/glu* functions, only mgl*/mglu*;
# - zlib (Mesa's shader cache): on macOS and Linux the system's is used and no copy is bundled; on
#   Windows (no shader cache) it is neither used nor bundled.
# With ARCH, also:
# - the test programs (the osdemos) are for ARCH; on macOS, so are the libraries (lipo -archs: ARCH
#   only) and LLVM_PREFIX's libLLVMCore.a, if LLVM_PREFIX is set;
# - macOS, if MACOSX_DEPLOYMENT_TARGET is set: the minimum macOS of those libraries is that;
# - the test programs only need system libraries (macOS: /usr/lib and /System; Linux: the C and C++
#   runtimes and zlib; Windows: system DLLs), as plug-in bundles require.
# Platform-specific release checks (Linux: libdrm, symbol versions, DT_RELR) stay with their caller.
#
# Usage: release/check-install.sh OSMESA_PREFIX BUILD_DIR [ARCH]
#   BUILD_DIR: where osmesa-install.sh was run (the osdemos are in mesa-demos-*/src/osdemos).
#   ARCH: arm64 or x86_64 (macOS), x86_64 or aarch64 (Linux, Windows).
# Used by .github/workflows/build.yml, extended.yml and release.yml, release/linux-build.sh and
# release/macos-vm.sh. Runs with bash 3.2 and BSD tools.

set -eu
set -o pipefail

[ $# -ge 2 ] || { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 1; }
lib=$1/lib
demos=$(echo "$2"/mesa-demos-*/src/osdemos)
arch=${3:-}
err() { echo "::error::$*"; exit 1; }

case "$(uname)" in
    Darwin) os=macos sym=_ exe=;;
    Linux) os=linux sym= exe=;;
    *) os=windows sym= exe=.exe;;
esac
# binutils, or LLVM's tools (MSYS2 CLANGARM64)
nm=$(command -v nm || command -v llvm-nm) || err "neither nm nor llvm-nm is in PATH"
count() { # LIBRARY PATTERN: the number of nm -g lines matching the extended regular expression
    "$nm" -g "$1" 2>/dev/null | grep -cE "$2" || true
}

osmesa=$lib/libMangledOSMesa32.a glu=$lib/libMangledGLU.a
ls -la "$lib"
for a in "$osmesa" "$glu"; do test -s "$a" || err "$a is missing or empty"; done

# mangled: no gl*/glu* functions, only mgl*/mglu*
[ "$(count "$osmesa" " T ${sym}gl[A-Z]")" = 0 ] || err "libMangledOSMesa32.a defines gl* functions"
[ "$(count "$osmesa" " T ${sym}mgl[A-Z]")" -gt 1000 ] || err "libMangledOSMesa32.a lacks the mgl* functions"
[ "$(count "$glu" " T ${sym}glu[A-Z]")" = 0 ] || err "libMangledGLU.a defines glu* functions"
[ "$(count "$glu" " T ${sym}mglu[A-Z]")" -gt 10 ] || err "libMangledGLU.a lacks the mglu* functions"

# zlib
if [ "$os" = windows ]; then
    [ "$(count "$osmesa" " [TU] (inflate|deflate)")" = 0 ] || err "libMangledOSMesa32.a uses or bundles zlib"
else
    [ "$(count "$osmesa" " T ${sym}(inflate|deflate)")" = 0 ] || err "libMangledOSMesa32.a bundles zlib"
    [ "$(count "$osmesa" " U ${sym}inflate\$")" -gt 0 ] || err "libMangledOSMesa32.a doesn't use zlib"
fi

[ -n "$arch" ] || { echo "check-install: the libraries in $lib are OK"; exit 0; }

# macOS: the libraries' architecture and minimum macOS
if [ "$os" = macos ]; then
    for a in "$osmesa" "$glu" ${LLVM_PREFIX:+"$LLVM_PREFIX/lib/libLLVMCore.a"}; do
        archs=$(lipo -archs "$a")
        minos=$(otool -l "$a" | awk '/minos/ {print $2}' | sort -u | tr '\n' ' ')
        echo "$a: $archs, minos $minos"
        [ "$archs" = "$arch" ] || err "$a is for $archs, not $arch"
        [ -z "${MACOSX_DEPLOYMENT_TARGET:-}" ] || [ "$minos" = "$MACOSX_DEPLOYMENT_TARGET " ] ||
            err "$a has minos $minos, not $MACOSX_DEPLOYMENT_TARGET"
    done
fi

# the test programs: architecture, and only system libraries
for f in osdemo osdemo16 osdemo32 osmesa_mt_test; do
    p=$demos/$f$exe
    test -x "$p" || err "$p is missing"
    case "$os" in
    macos)
        [ "$(lipo -archs "$p")" = "$arch" ] || err "$f is for $(lipo -archs "$p"), not $arch"
        deps=$(otool -L "$p" | tail -n +2 | grep -Ev '^[[:space:]]*(/usr/lib/|/System/)' || true);;
    linux)
        case "$arch" in aarch64) a='ARM aarch64';; *) a=x86-64;; esac
        file "$p" | grep -q "$a" || err "$f is not for $arch: $(file "$p")"
        # the system runtime (libc, libm, libpthread, libdl, librt, libstdc++, libgcc_s) and zlib
        deps=$(ldd "$p" | grep -vE '^[[:space:]]*(linux-vdso|/lib(64)?/ld-linux|lib(c|m|pthread|dl|rt|stdc\+\+|gcc_s|z)\.so)' || true);;
    windows)
        case "$arch" in aarch64) a='Aarch64|ARM64';; *) a=x86-64;; esac
        file "$p" | grep -qE "$a" || err "$f is not for $arch: $(file "$p")"
        # no MSYS2 DLLs
        objdump=$(command -v objdump || command -v llvm-objdump)
        deps=$("$objdump" -p "$p" | sed -n 's/^[[:space:]]*DLL Name: //p' |
            grep -viE '^(kernel32|user32|gdi32|advapi32|shell32|ole32|oleaut32|uuid|ws2_32|psapi|dbghelp|ntdll|bcrypt|synchronization|msvcrt|ucrtbase|opengl32|api-ms-win-.*)\.dll$' || true);;
    esac
    [ -z "$deps" ] || err "$f depends on non-system libraries: $(echo $deps)"
done
echo "check-install: $1 and the test programs are OK"
