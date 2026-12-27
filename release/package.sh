#!/bin/bash
# Package an OSMesa installation made by osmesa-install.sh (static, mangled, llvmpipe) and its LLVM
# into a self-contained archive NAME.tar.xz, with one top-level directory NAME containing:
#   osmesa/include/                GL/osmesa.h, the mangled GL headers, GLU headers
#   osmesa/lib/                    libMangledOSMesa32.a, libMangledGLU.a
#   osmesa/lib/pkgconfig/osmesa.pc Libs.private lists the LLVM and system libraries of a static link
#   osmesa/lib/cmake/OSMesa/       OSMesaConfig.cmake (find_package(OSMesa CONFIG))
#   llvm/bin/llvm-config[.exe]     llvm/lib/libLLVM*.a (static), llvm/include/
#   link-flags.txt, licenses/, README.txt
# With MSVC_CRT=md or mt, an MSVC (cl) build made by release/windows-msvc-build.sh with that CRT
# (/MD or /MT): MangledOSMesa32.lib and MangledGLU.lib, only the LLVM*.lib that OSMesa needs,
# link-flags.txt with .lib names for link.exe, and no pkg-config file.
#
# MESA_VERSION: the Mesa version, if OSMESA_PREFIX's lib/pkgconfig/osmesa.pc doesn't have it.
#
# Usage: release/package.sh NAME OSMESA_PREFIX LLVM_PREFIX BUILD_DIR OUT_DIR PLATFORM_DESCRIPTION
#   NAME: archive name (e.g. osmesa-install-osmesa-mesa-25.0.7-llvm-19.1.7-macos14-arm64), BUILD_DIR:
#   the directory where osmesa-install.sh was run (for the Mesa and GLU licenses), OUT_DIR: where
#   NAME.tar.xz goes.

set -eu
set -o pipefail

name="$1"
osmesaprefix="$2"
llvmprefix="$3"
builddir="$4"
outdir="$5"
platform="$6"
scriptdir=$(cd "$(dirname "$0")"; pwd)
msvccrt=${MSVC_CRT:-}
case "$msvccrt" in
    '') msvc=0 osmesalib=libMangledOSMesa32.a glulib=libMangledGLU.a;;
    md) msvc=1 osmesalib=MangledOSMesa32.lib glulib=MangledGLU.lib crtflag=/MD cmakecrt=MultiThreadedDLL;;
    mt) msvc=1 osmesalib=MangledOSMesa32.lib glulib=MangledGLU.lib crtflag=/MT cmakecrt=MultiThreaded;;
    *) echo "Error: MSVC_CRT must be md or mt" >&2; exit 1;;
esac

# the Mesa version: osmesa-install.sh writes it in its osmesa.pc; Mesa's own osmesa.pc (MSVC builds)
# has the OSMesa API version (8.0.0) instead, so release/windows-msvc-build.sh gives MESA_VERSION
mesaversion=${MESA_VERSION:-$(sed -n 's/^Version: //p' "$osmesaprefix/lib/pkgconfig/osmesa.pc")}

# the LLVM components used by Mesa's llvmpipe (see llvm_modules in Mesa's meson.build, and
# osmesa-install.sh): Mesa 26.3.1 adds lto, and all-targets on macOS
llvmcomponents="bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes"
# -Dshared-glapi=disabled: osmesa-install.sh's option before Mesa 25.1, which deprecated it
sharedglapi=" -Dshared-glapi=disabled"
case "$mesaversion" in
    25.[1-9]*|2[6-9].*|[3-9][0-9].*)
        llvmcomponents="$llvmcomponents lto"
        if [ "$(uname)" = Darwin ]; then llvmcomponents="$llvmcomponents all-targets"; fi
        sharedglapi=
        ;;
esac
llvmconfig="$llvmprefix/bin/llvm-config"
[ -x "$llvmconfig" ] || llvmconfig="$llvmprefix/bin/llvm-config.exe"

mkdir -p "$outdir"
outdir=$(cd "$outdir"; pwd)
d="$outdir/$name"
rm -rf "$d" "$outdir/$name.tar.xz"
mkdir -p "$d/osmesa/include" "$d/osmesa/lib" "$d/llvm/bin" "$d/llvm/lib" "$d/licenses"

# OSMesa: headers (GL/gl.h, glext.h, gl_mangle.h, osmesa.h, glu.h, glu_mangle.h, KHR/khrplatform.h)
# and static libraries
cp -R "$osmesaprefix/include/." "$d/osmesa/include/"
cp "$osmesaprefix/lib/$osmesalib" "$osmesaprefix/lib/$glulib" "$d/osmesa/lib/"

# LLVM: llvm-config, the static libraries and the headers (llvm-config finds them relative to itself)
cp "$llvmconfig" "$d/llvm/bin/"
llvmlibdir=$("$llvmconfig" --libdir)
cp -R "$("$llvmconfig" --includedir)" "$d/llvm/"
llvmsyslibs=$("$llvmconfig" --link-static --system-libs | tr '\n' ' ')
if [ "$msvc" = 1 ]; then
    # link.exe takes library names (with -LIBPATH:): LLVMCore.lib ...; llvm-config --libs would give
    # absolute paths. Only these libraries: LLVM*.lib also matches LLVM-C.lib, an import library of
    # LLVM-C.dll. The system libraries are names too (psapi.lib ...).
    llvmlibs=$("$llvmconfig" --link-static --libnames $llvmcomponents | tr '\n' ' ')
    for l in $llvmlibs; do cp "$llvmlibdir/$l" "$d/llvm/lib/"; done
else
    cp "$llvmlibdir"/libLLVM*.a "$d/llvm/lib/"
    llvmlibs=$("$llvmconfig" --link-static --libs $llvmcomponents | tr '\n' ' ')
fi
if [ "$msvc" = 1 ]; then
    # Mesa's futex code (WaitOnAddress) and sockets, unless LLVM's list has them; the CRT comes
    # from the objects' /DEFAULTLIB
    syslibs=
    for l in synchronization.lib ws2_32.lib; do
        case " $llvmsyslibs " in *" $l "*) ;; *) syslibs="$syslibs $l";; esac
    done
else
    case "$(uname)" in
        Darwin) syslibs="-lz -lc++";;
        Linux) syslibs="-lz -lpthread -lm -ldl -lstdc++";;
        *) # MSYS2/MinGW (link with -static): libstdc++ (gcc, e.g. UCRT64) or libc++ (clang, e.g. CLANGARM64)
            case "${MSYSTEM:-}" in CLANG*) syslibs="-lsynchronization -lws2_32 -lc++";; *) syslibs="-lsynchronization -lws2_32 -lstdc++";; esac;;
    esac
fi
# (zlib on macOS and Linux: Mesa's on-disk shader cache, compiled in but off unless the program opts
# in; Mesa 25.0.7 has no shader cache on Windows)
if [ "$msvc" = 1 ]; then
    libs="MangledGLU.lib MangledOSMesa32.lib $llvmlibs $llvmsyslibs $syslibs"
else
    libs="-lMangledGLU -lMangledOSMesa32 $llvmlibs $llvmsyslibs $syslibs"
fi
libs=$(echo $libs) # normalize spaces

# link flags, to use as: -I<dir>/osmesa/include ... -L<dir>/osmesa/lib -L<dir>/llvm/lib $(cat <dir>/link-flags.txt)
# (MSVC: cl ... /link /LIBPATH:<dir>/osmesa/lib /LIBPATH:<dir>/llvm/lib $(cat <dir>/link-flags.txt))
echo "$libs" > "$d/link-flags.txt"

# pkg-config file (pkg-config --static --libs osmesa): relocatable, and prefix= can also be rewritten
# to the unpacked osmesa directory; the LLVM libraries are in ../llvm/lib. Not for MSVC, where
# pkg-config is rarely used and its -l flags would need translating.
if [ "$msvc" = 0 ]; then
mkdir -p "$d/osmesa/lib/pkgconfig"
cat > "$d/osmesa/lib/pkgconfig/osmesa.pc" <<EOF
prefix=\${pcfiledir}/../..
libdir=\${prefix}/lib
includedir=\${prefix}/include
llvmlibdir=\${prefix}/../llvm/lib

Name: osmesa
Description: Mesa Off-screen Rendering Library (static, mangled mgl* symbols, llvmpipe and softpipe)
Version: $mesaversion
Libs: -L\${libdir} -lMangledOSMesa32
Libs.private: -L\${llvmlibdir} $(echo "$libs" | sed -e 's/-lMangledGLU //' -e 's/-lMangledOSMesa32 //')
Cflags: -I\${includedir} -DUSE_MGL_NAMESPACE
EOF
fi

# CMake config: find_package(OSMesa CONFIG) defines the imported targets OSMesa::OSMesa and OSMesa::GLU
mkdir -p "$d/osmesa/lib/cmake/OSMesa"
cmakellvmlibs=
for l in $llvmlibs; do
    case "$l" in
        -lLLVM*) cmakellvmlibs="$cmakellvmlibs \${_osmesa_llvm}/lib/lib${l#-l}.a";;
        LLVM*.lib) cmakellvmlibs="$cmakellvmlibs \${_osmesa_llvm}/lib/$l";;
    esac
done
cmakelinklibs=$(echo $cmakellvmlibs $llvmsyslibs $syslibs | tr ' ' ';')
cmakecrtnote=
if [ "$msvc" = 1 ]; then
    cmakecrtnote="
# Built with MSVC and the $crtflag CRT: link it into targets with the same CRT, also in Debug builds,
# e.g. set(CMAKE_MSVC_RUNTIME_LIBRARY \"\${OSMesa_MSVC_RUNTIME_LIBRARY}\") before creating them
# (needs policy CMP0091, i.e. cmake_minimum_required(VERSION 3.15) or later).
set(OSMesa_MSVC_RUNTIME_LIBRARY $cmakecrt)"
fi
cat > "$d/osmesa/lib/cmake/OSMesa/OSMesaConfig.cmake" <<CMAKEEOF
# OSMesa (static, mangled mgl* symbols) and its static LLVM, from osmesa-install$cmakecrtnote
get_filename_component(_osmesa_prefix "\${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
get_filename_component(_osmesa_llvm "\${_osmesa_prefix}/../llvm" ABSOLUTE)
if(NOT TARGET OSMesa::OSMesa)
  add_library(OSMesa::OSMesa STATIC IMPORTED)
  set_target_properties(OSMesa::OSMesa PROPERTIES
    IMPORTED_LOCATION "\${_osmesa_prefix}/lib/$osmesalib"
    INTERFACE_INCLUDE_DIRECTORIES "\${_osmesa_prefix}/include"
    INTERFACE_COMPILE_DEFINITIONS USE_MGL_NAMESPACE
    INTERFACE_LINK_LIBRARIES "$cmakelinklibs")
endif()
if(NOT TARGET OSMesa::GLU)
  add_library(OSMesa::GLU STATIC IMPORTED)
  set_target_properties(OSMesa::GLU PROPERTIES
    IMPORTED_LOCATION "\${_osmesa_prefix}/lib/$glulib"
    INTERFACE_LINK_LIBRARIES OSMesa::OSMesa)
endif()
set(OSMesa_FOUND TRUE)
CMAKEEOF

# licenses
# shellcheck source=release/mesa-notices.sh
. "$scriptdir/mesa-notices.sh"
mesasrc=$(mesa_source_dir "$builddir")
mesa_notices "$mesasrc" "$d/licenses"
for f in "$builddir"/glu-*/COPYING "$builddir"/glu-*/LICENSE*; do
    [ -f "$f" ] && cp "$f" "$d/licenses/GLU-$(basename "$f")"
done
llvmversion=$("$llvmconfig" --version)
# LLVM-third-party-notices.txt is quoted from one LLVM version: re-quote it when the LLVM changes
if ! grep -F "LLVM $llvmversion (" "$scriptdir/LLVM-third-party-notices.txt" >/dev/null; then
    echo "Error: release/LLVM-third-party-notices.txt isn't quoted from LLVM $llvmversion" >&2
    exit 1
fi
cp "$scriptdir/LLVM-LICENSE.TXT" "$scriptdir/LLVM-third-party-notices.txt" "$d/licenses/"
cp "$scriptdir/GLU-LICENSE.txt" "$d/licenses/GLU-LICENSE.txt"

# the parts of README.txt that differ for MSVC
if [ "$msvc" = 1 ]; then
    llvmlibsdesc="llvm/lib/LLVM*.lib: the ones OSMesa needs"
    contents="  osmesa/include/                 GL/gl.h, glext.h, gl_mangle.h, osmesa.h, glu.h, glu_mangle.h, KHR/
  osmesa/lib/MangledOSMesa32.lib  OSMesa
  osmesa/lib/MangledGLU.lib       GLU
  osmesa/lib/cmake/OSMesa/        find_package(OSMesa CONFIG): imported targets OSMesa::OSMesa, OSMesa::GLU,
                                  and OSMesa_MSVC_RUNTIME_LIBRARY ($cmakecrt)
  llvm/bin/llvm-config.exe        LLVM $llvmversion: llvm-config, static libraries (llvm/lib/LLVM*.lib)
  llvm/lib/, llvm/include/        and headers"
    if [ "$msvccrt" = mt ]; then
        crtnote="The CRT is linked statically: programs using it only need Windows system DLLs."
    else
        crtnote="Programs using it need the Visual C++ runtime DLLs (VCRUNTIME140.dll, MSVCP140.dll) and the UCRT."
    fi
    linkline="Link line (cl, $crtflag):
  cl $crtflag /I<dir>/osmesa/include /DUSE_MGL_NAMESPACE ... /link /LIBPATH:<dir>/osmesa/lib /LIBPATH:<dir>/llvm/lib
     $libs"
    platformnote="
Windows, MSVC: built with cl and the $crtflag CRT (CMake: CMAKE_MSVC_RUNTIME_LIBRARY=$cmakecrt, with
policy CMP0091, CMake 3.15 or later). Compile everything that links it with $crtflag, also in Debug builds
(not ${crtflag}d). With another CRT, the link either fails (LNK2038, RuntimeLibrary mismatch) or only
warns (LNK4098) and gives a program with two CRTs, which can crash: treat LNK4098 as an error.
$crtnote
Link with the MSVC toolset it was built with (see Built with, below) or a newer one; with /MD, the Visual C++
runtime installed must be at least as new as that toolset."
    osmesabuild="release/windows-msvc-build.sh, with cl and -Db_vscrt=$msvccrt (meson: -Dosmesa=true"
    llvmbuild="release/windows-msvc-build.sh (cl, CMAKE_MSVC_RUNTIME_LIBRARY=$cmakecrt, static, RTTI, host
target only, without zlib, zstd, libxml2, libedit)."
else
    llvmlibsdesc="lib/libLLVM*.a"
    contents="  osmesa/include/                 GL/gl.h, glext.h, gl_mangle.h, osmesa.h, glu.h, glu_mangle.h, KHR/
  osmesa/lib/libMangledOSMesa32.a OSMesa
  osmesa/lib/libMangledGLU.a      GLU
  osmesa/lib/pkgconfig/osmesa.pc  pkg-config --static --cflags --libs osmesa (relocatable; Libs.private
                                  has the LLVM and system libraries)
  osmesa/lib/cmake/OSMesa/        find_package(OSMesa CONFIG): imported targets OSMesa::OSMesa, OSMesa::GLU
  llvm/bin/llvm-config            LLVM $llvmversion: llvm-config, static libraries (llvm/lib/libLLVM*.a)
  llvm/lib/, llvm/include/        and headers"
    linkline="Link line:
  -I<dir>/osmesa/include -DUSE_MGL_NAMESPACE ... -L<dir>/osmesa/lib -L<dir>/llvm/lib $libs"
    # (a case statement, not inside $(...), which bash 3.2 fails to parse)
    case "$(uname)" in
    Darwin)
        # MACOSX_DEPLOYMENT_TARGET unset (a local build): the library's minimum macOS (otool's minos,
        # or the version of older load commands), else this macOS. awk reads all of otool's output:
        # exiting early would kill otool with SIGPIPE, which fails the script under pipefail.
        target=${MACOSX_DEPLOYMENT_TARGET:-}
        [ -n "$target" ] || target=$(otool -l "$osmesaprefix/lib/$osmesalib" 2>/dev/null |
            awk '/LC_BUILD_VERSION|LC_VERSION_MIN_MACOSX/ {c=1} c && !v && /^ *(minos|version) / {v=$2} END {print v}')
        [ -n "$target" ] || target=$(sw_vers -productVersion)
        platformnote="
macOS: built with MACOSX_DEPLOYMENT_TARGET=$target, so programs and plug-ins using it need
macOS $target or later (set CMAKE_OSX_DEPLOYMENT_TARGET / MACOSX_DEPLOYMENT_TARGET to at least that).";;
    Linux) platformnote="
Linux: built on Rocky Linux 9 (glibc 2.34) with gcc-toolset-14. The static libraries may use libstdc++
symbols newer than Rocky 9's system GCC 11: link with gcc-toolset-14 (or newer), whose
libstdc++_nonshared.a provides them, so that the result only needs the system libc, libstdc++,
libgcc_s and zlib (libz.so.1); checked: GLIBC <= 2.34, GLIBCXX <= 3.4.29,
CXXABI <= 1.3.13. Built with -fPIC (static libraries can go into shared objects). No libdrm or zstd.";;
    *) platformnote="
Windows: link with -static, so that only Windows system DLLs are needed.";;
    esac
    osmesabuild="osmesa-install.sh with OSMESA_VERSION=$mesaversion (meson: -Dosmesa=true"
    llvmbuild="osmesa-install.sh (static, RTTI, host target only, without zlib, zstd, libxml2, libedit)."
fi
cat > "$d/README.txt" <<EOF
$name

OSMesa (Mesa's off-screen OpenGL renderer), built by osmesa-install
(https://github.com/devernay/osmesa-install), for $platform.

- Mesa $mesaversion OSMesa, static library, llvmpipe and softpipe drivers, thread-safe.
- Mangled: all OpenGL functions are named mgl* (include GL/gl_mangle.h before GL/gl.h, or compile
  with -DUSE_MGL_NAMESPACE), so OSMesa can be used in the same process as the system's OpenGL.
- OSMESA_GALLIUM_DRIVER context attribute: 0 = softpipe, 1 = llvmpipe, 2 = swr (now llvmpipe).
- On-disk shader cache (macOS and Linux; Mesa has none on Windows): compiled in, off by default, so
  nothing is written to disk unless the program opts in. To opt in, set MESA_SHADER_CACHE_DISABLE=false
  and MESA_SHADER_CACHE_DIR (a directory of your own) before the first OSMesaCreateContext, each one
  only if it isn't already set, on the main thread before any other thread uses OSMesa (e.g. in
  the plug-in's load action). Measured: a program compiling 20 GLSL shaders ran about 12 times
  faster with a warm cache, about 10% slower with a cold one, with about 2 MB on disk. Needs zlib
  (-lz, in the link flags). With the cache compiled in, GL_NUM_PROGRAM_BINARY_FORMATS is 1 (0 on
  Windows).
- Linux: a plug-in that links OSMesa statically should destroy every OSMesa context before it is
  unloaded, at the latest in its unload action: a context left alive keeps llvmpipe's threads in
  the host after the plug-in is unloaded.
- GLU 9.0.1, static, mangled (mglu*).
- LLVM $llvmversion, static libraries ($llvmlibsdesc), built without zlib, zstd and libxml2.

Contents:
$contents
  link-flags.txt                  all the libraries to link, in order
  licenses/                       Mesa (MIT: Mesa-license.*; the notices of the files that it took
                                  from other projects: Mesa-third-party-notices.txt; the licence
                                  texts, in recent Mesa versions: Mesa/), GLU (SGI Free Software
                                  License B 2.0), LLVM (Apache 2.0 with LLVM exceptions:
                                  LLVM-LICENSE.TXT; its third-party code: LLVM-third-party-notices.txt)

$linkline
(OSMesa::OSMesa defines USE_MGL_NAMESPACE, which makes GL/gl.h include GL/gl_mangle.h, and GL/glu.h
GL/glu_mangle.h.)
$platformnote

OSMesa build: $osmesabuild
-Dgallium-drivers=llvmpipe,softpipe -Dllvm=enabled -Dshared-llvm=disabled$sharedglapi
-Dplatforms= (windows on Windows) -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dgles1=disabled
-Dgles2=disabled -Dvulkan-drivers= -Dzstd=disabled -Dxmlconfig=disabled -Dexpat=disabled
-Dzlib=enabled -Dshader-cache=enabled -Dshader-cache-default=false (on Windows: -Dzlib=disabled
-Dshader-cache=disabled), with
-DUSE_MGL_NAMESPACE and the patches in patches/mesa-$mesaversion), no libdrm.
LLVM build: $llvmbuild

Built with:
$(cat "$outdir/$name.buildinfo" 2>/dev/null || echo "  (see the release workflow)")
EOF
# a here-document that the shell fails to parse leaves script text in README.txt without failing
# set -e: check that the platform paragraph is there and that no shell code leaked in
if ! grep -qE '^(macOS|Linux|Windows)(, MSVC)?: ' "$d/README.txt" ||
   grep -qE '^[[:space:]]*(esac|;;)|platformnote=' "$d/README.txt"; then
    echo "Error: $d/README.txt has no platform paragraph, or script text:" >&2
    cat "$d/README.txt" >&2
    exit 1
fi

# archive
(cd "$outdir" && tar cf - "$name" | xz -9 -T0 > "$name.tar.xz")
rm -rf "$d"
ls -la "$outdir/$name.tar.xz"
