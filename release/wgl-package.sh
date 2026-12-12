#!/bin/bash
# Check and package the WGL opengl32.dll of an osmesa-install.sh WGL=1 MANGLED=0 build (MSYS2): a
# software OpenGL (llvmpipe) that replaces the system's opengl32.dll when it sits next to a program.
# Checks: the architecture, gl* (not mgl*) exports, only Windows system DLLs, and osdemo/wgl_test.c
# run against the DLLs (a WGL context, GL_RENDERER llvmpipe, a quad drawn and read back).
#
# Usage: release/wgl-package.sh PREFIX BUILD_DIR ARCH OUT_ZIP
#   PREFIX: the OSMESA_PREFIX of the build; BUILD_DIR: where osmesa-install.sh ran (Mesa's license);
#   ARCH: x86_64 or aarch64; OUT_ZIP: the zip to write. CC: the C compiler (cc by default).
# Needs objdump or llvm-objdump, file, and zip.

set -eu

[ $# = 4 ] || { echo "Usage: $0 PREFIX BUILD_DIR ARCH OUT_ZIP" >&2; exit 2; }
prefix=$1 builddir=$2 arch=$3 out=$4
dir=$(cd "$(dirname "$0")" && pwd)
err() { echo "wgl-package: error: $*" >&2; exit 1; }
objdump=$(command -v objdump || command -v llvm-objdump) || err "no objdump"
case "$arch" in aarch64) a='Aarch64|ARM64';; x86_64) a=x86-64;; *) err "unknown ARCH $arch";; esac

dlls="opengl32.dll libgallium_wgl.dll"
for f in $dlls; do
    p=$prefix/bin/$f
    [ -f "$p" ] || err "$p is missing (build with WGL=1 MANGLED=0)"
    file "$p" | grep -qE "$a" || err "$f is not for $arch: $(file "$p")"
    # only Windows system DLLs (and libgallium_wgl.dll, which the program's directory also has)
    dump=$("$objdump" -p "$p") || err "$objdump -p $f failed"
    deps=$(echo "$dump" | sed -n 's/^[[:space:]]*DLL Name: //p' |
        grep -viE '^(kernel32|user32|gdi32|advapi32|shell32|ole32|oleaut32|uuid|ws2_32|psapi|dbghelp|ntdll|bcrypt|synchronization|msvcrt|ucrtbase|libgallium_wgl|api-ms-win-.*)\.dll$' || true)
    [ -z "$deps" ] || err "$f depends on non-system DLLs: $(echo "$deps" | tr '\n' ' ')"
done
exports=$("$objdump" -p "$prefix/bin/opengl32.dll") || err "$objdump -p opengl32.dll failed"
echo "$exports" | grep -qE '[[:space:]]glBegin$' || err "opengl32.dll doesn't export glBegin"
! echo "$exports" | grep -qE '[[:space:]]mglBegin$' || err "opengl32.dll exports mgl* names (build with MANGLED=0)"

# the smoke test: wgl_test.exe links the import library of the system's opengl32.dll, and loads the
# opengl32.dll of its own directory
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
for f in $dlls; do cp "$prefix/bin/$f" "$t/"; done
"${CC:-cc}" -O2 -o "$t/wgl_test.exe" "$dir/../osdemo/wgl_test.c" -lopengl32 -lgdi32 -luser32
(cd "$t" && ./wgl_test.exe llvmpipe) || err "wgl_test failed"

# the zip: the DLLs, the licenses, a README
d=$t/mesa-wgl
mkdir -p "$d/licenses"
for f in $dlls; do cp "$prefix/bin/$f" "$d/"; done
for f in "$builddir"/mesa-*/docs/license.rst; do
    [ -f "$f" ] && cp "$f" "$d/licenses/Mesa-license.rst"
done
[ -f "$d/licenses/Mesa-license.rst" ] || err "no Mesa license in $builddir"
cp "$dir/LLVM-LICENSE.TXT" "$d/licenses/LLVM-LICENSE.TXT"
mesa=$(head -n 1 "$builddir"/mesa-*/VERSION 2>/dev/null || true)
cat > "$d/README.txt" <<EOF
Mesa ${mesa:-} software OpenGL for Windows ($arch): opengl32.dll (WGL) and libgallium_wgl.dll,
with the llvmpipe driver (GALLIUM_DRIVER=softpipe selects softpipe). Put both DLLs next to the
program, which then uses them instead of the system's opengl32.dll. They depend only on Windows
system DLLs; LLVM is linked statically.
Built by osmesa-install (https://github.com/devernay/osmesa-install), WGL=1 MANGLED=0.
Licenses: Mesa (MIT, licenses/Mesa-license.rst), LLVM (Apache 2.0 with LLVM exceptions,
licenses/LLVM-LICENSE.TXT).
EOF
mkdir -p "$(dirname "$out")"
out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out")
rm -f "$out"
(cd "$t" && zip -qr "$out" mesa-wgl)
echo "wgl-package: $out"
