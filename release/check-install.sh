#!/bin/bash
# Check an OSMesa installation made by osmesa-install.sh (static, mangled) and its test programs, as
# the CI and release builds need it:
# - mangled: no gl*/glu* functions, only mgl*/mglu*, and osmesa.pc gives -DUSE_MGL_NAMESPACE;
# - zlib (Mesa's shader cache): on macOS and Linux the system's is used and no copy is bundled; on
#   Windows (no shader cache) it is neither used nor bundled;
# - hidden internals (Mesa 25 and later: the versions we build, 25.0.7, 26.3.1 and main, have
#   hidden-internals.patch; ELF and Mach-O, Windows has no symbol visibility): the mgl*/OSMesa* functions have default visibility
#   in libMangledOSMesa32.a, and nothing else of Mesa's does, so that a program or shared object
#   linking it exports nothing else of Mesa's.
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
grep -q '^Cflags:.*-DUSE_MGL_NAMESPACE' "$lib/pkgconfig/osmesa.pc" || err "osmesa.pc doesn't give -DUSE_MGL_NAMESPACE"

# zlib
if [ "$os" = windows ]; then
    [ "$(count "$osmesa" " [TU] (inflate|deflate)")" = 0 ] || err "libMangledOSMesa32.a uses or bundles zlib"
else
    [ "$(count "$osmesa" " T ${sym}(inflate|deflate)")" = 0 ] || err "libMangledOSMesa32.a bundles zlib"
    [ "$(count "$osmesa" " U ${sym}inflate\$")" -gt 0 ] || err "libMangledOSMesa32.a doesn't use zlib"
fi

# hidden internals: the defined, non-local symbols that a shared object linking the library would
# export ("BIND NAME"); the listing must work and include the mgl* functions
# (Mesa 25 and later: the versions we build, 25.0.7, 26.3.1 and main, whose osmesa.pc says e.g.
# 27.0.0-devel, have hidden-internals.patch)
version=$(sed -n 's/^Version: //p' "$lib/pkgconfig/osmesa.pc")
if [ "${version%%.*}" -ge 25 ] 2>/dev/null && [ "$os" != windows ]; then
    if [ "$os" = macos ]; then
        # nm -m: "external" is default visibility, "private external" and "weak external
        # automatically hidden" are hidden
        visible=$(nm -m "$osmesa" | awk '!/\(undefined\)/ && / external / &&
            !/ (private external|weak external automatically hidden) / {
                print ($(NF-2) == "weak" ? "WEAK" : "GLOBAL"), $NF }' | sort -u) ||
            err "nm -m can't list the symbols of libMangledOSMesa32.a"
    else
        # readelf -sW: Num Value Size Type Bind Vis Ndx Name (PROTECTED symbols are exported too)
        readelf=$(command -v readelf || command -v llvm-readelf) || err "neither readelf nor llvm-readelf is in PATH"
        visible=$("$readelf" -sW "$osmesa" | awk '($5 == "GLOBAL" || $5 == "WEAK" || $5 == "UNIQUE") &&
            $6 != "HIDDEN" && $6 != "INTERNAL" && $7 != "UND" { print $5, $8 }' | sort -u) ||
            err "$readelf -sW can't list the symbols of libMangledOSMesa32.a"
    fi
    [ "$(echo "$visible" | grep -cE "^[A-Z]+ ${sym}mgl[A-Z]" || true)" -gt 1000 ] ||
        err "the mgl* functions of libMangledOSMesa32.a don't have default visibility"
    # nothing else of Mesa's: the weak copies of inline functions, vtables and typeinfo from the
    # C++ standard library and LLVM headers (namespaces std and llvm) are allowed, because they come
    # from the toolchain, not from Mesa, like the symbols of the static LLVM libraries
    leaks=$(echo "$visible" | grep -vE "^[A-Z]+ ${sym}(mgl|OSMesa)" |
        grep -vE "^WEAK ${sym}_Z(Th[nv][0-9_]+)?(T[VIS])?(N|NK)?(St|4llvm)" | awk '{print $2}' || true)
    [ -z "$leaks" ] || err "libMangledOSMesa32.a defines symbols with default (or protected) visibility: $(echo $leaks)"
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
