#!/bin/bash
# The Windows MSVC (cl.exe, x64 or ARM64) release build, run by .github/workflows/release.yml in Git
# Bash on a windows-2025 (x64) or windows-11-arm (ARM64) runner, after ilammy/msvc-dev-cmd (cl, link,
# lib, dumpbin in PATH, for the runner's architecture). One step per stage, from the repository's root:
#
#   release/windows-msvc-build.sh deps-llvm   install ninja (pip)
#   release/windows-msvc-build.sh deps        install meson, ninja, mako, pyyaml, packaging (pip), winflexbison3 (choco)
#   release/windows-msvc-build.sh llvm        build LLVM into $LLVM_PREFIX
#   release/windows-msvc-build.sh osmesa      build OSMesa and GLU into $OSMESA_PREFIX (and LLVM if not there)
#   release/windows-msvc-build.sh check       check the libraries; build and run the test programs
#   release/windows-msvc-build.sh package NAME        package out/NAME.tar.xz
#   release/windows-msvc-build.sh test-cmake NAME     test the archive with CMake (find_package(OSMesa))
#   release/windows-msvc-build.sh test-linkflags NAME test the archive with cl and its link-flags.txt
#
# Environment: CI_MESA_VERSION, CI_LLVM_VERSION, MSVC_CRT (md: /MD, mt: /MT) (required),
# MSVC_ARCH (x86_64 or aarch64: the archive's description; x86_64 by default), MSVC_CC (the compiler
# of Mesa and GLU: cl, the default, or clang-cl; LLVM and the tests are always built with cl),
# LLVM_PREFIX ($PWD/llvm-$CI_LLVM_VERSION), OSMESA_PREFIX ($PWD/osmesa), MKJOBS (nproc).
#
# osmesa-install.sh builds with gcc or clang only. This builds the same thing with cl: the same LLVM
# options, the Mesa patches of osmesa-install.sh's PATCHES list (and mgl-namespace.patch), the same
# meson options as its MSYS2 build plus -Db_vscrt, and GLU's sources compiled with cl directly
# (its build is autoconf). Mesa's static library is merged from the OSMesa DLL's link inputs.

set -eu
set -o pipefail

usage() { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 1; }
[ $# -ge 1 ] || usage
stage=$1; shift
: "${CI_MESA_VERSION:?}" "${CI_LLVM_VERSION:?}" "${MSVC_CRT:?}"
case "$MSVC_CRT" in
    md) crtflag=-MD crtname=/MD cmakecrt=MultiThreadedDLL;;
    mt) crtflag=-MT crtname=/MT cmakecrt=MultiThreaded;;
    *) echo "Error: MSVC_CRT must be md or mt" >&2; exit 1;;
esac
case "${MSVC_ARCH:=x86_64}" in
    x86_64) runner=windows-2025 platform="Windows 10 and later, x86_64";;
    aarch64) runner=windows-11-arm platform="Windows 11 on ARM, ARM64";;
    *) echo "Error: MSVC_ARCH must be x86_64 or aarch64" >&2; exit 1;;
esac
case "${MSVC_CC:=cl}" in
    cl|clang-cl) ;;
    *) echo "Error: MSVC_CC must be cl or clang-cl" >&2; exit 1;;
esac
repo=$(pwd)
LLVM_PREFIX=${LLVM_PREFIX:-$repo/llvm-$CI_LLVM_VERSION}
OSMESA_PREFIX=${OSMESA_PREFIX:-$repo/osmesa}
MKJOBS=${MKJOBS:-$(nproc)}
gluversion=9.0.1
mesasrc=$repo/build/mesa-$CI_MESA_VERSION
glusrc=$repo/build/glu-$gluversion
# the LLVM components used by Mesa's llvmpipe (as in release/package.sh; Mesa 26.3.1 adds lto)
llvmcomponents="bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes"
# newmesa=1 for Mesa 25.1 and later, whose OSMesa frontend comes from patches/mesa-<version>/osmesa
case "$CI_MESA_VERSION" in
    25.[1-9]*|2[6-9].*|[3-9][0-9].*) newmesa=1 llvmcomponents="$llvmcomponents lto";;
    *) newmesa=0;;
esac

# Git Bash would rewrite arguments that look like POSIX paths (/MT, /OUT:...) for native programs:
# pass every argument as is, and give native programs Windows paths (win PATH: C:/...).
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
win() { cygpath -m "$1"; }
# Git's /usr/bin/link (coreutils) comes before MSVC's link.exe in Git Bash's PATH
if command -v cl >/dev/null; then
    PATH="$(dirname "$(command -v cl)"):$PATH"
fi

# the system DLLs a test program may need; with /MD, also the Visual C++ runtime and the UCRT
systemdlls='kernel32|user32|gdi32|advapi32|shell32|ole32|oleaut32|uuid|ws2_32|psapi|dbghelp|ntdll|bcrypt|synchronization|opengl32|api-ms-win-core-.*'
crtdlls='vcruntime140|vcruntime140_1|msvcp140|msvcp140_[0-9a-z_]*|ucrtbase|api-ms-win-crt-.*'

# check_dlls EXE: EXE only needs Windows system DLLs, and the Visual C++ runtime DLLs if and only if /MD
check_dlls() {
    local deps
    deps=$(dumpbin -nologo -DEPENDENTS "$(win "$1")" | tr -d '\r' | sed -n 's/^ *\([^ ]*\.[dD][lL][lL]\)$/\1/p' | tr 'A-Z' 'a-z')
    echo "$1:" $deps
    if echo "$deps" | grep -vxE "($systemdlls|$crtdlls)\.dll"; then
        echo "::error::$1 depends on non-system DLLs"; exit 1
    fi
    if [ "$MSVC_CRT" = mt ]; then
        if echo "$deps" | grep -xE "($crtdlls)\.dll"; then
            echo "::error::$1 (/MT) depends on the Visual C++ runtime DLLs"; exit 1
        fi
    else
        echo "$deps" | grep -qx 'vcruntime140\.dll' || { echo "::error::$1 (/MD) doesn't use VCRUNTIME140.dll"; exit 1; }
    fi
}

# build_tests DIR INCLUDE_DIR LIBPATH...: osmesa_mt_test (as C++, with the pthread shim, as a C++
# plug-in would), osdemo (C, GLU) and the plug-in DLL of osmesa_unload_test, linked with the
# libraries of link-flags.txt (LINKFLAGS), and osmesa_unload_test's host; -WX: linker warnings are
# errors, e.g. LNK4098 (a CRT mismatch, which would only warn)
build_tests() {
    local dir=$1 inc=$2 lp='' p
    shift 2
    for p in "$@"; do lp="$lp -LIBPATH:$(win "$p")"; done
    mkdir -p "$dir"
    # shellcheck disable=SC2086 # word splitting of the flags is intended
    cl -nologo -O2 $crtflag -EHsc -TP -DMANGLED -I"$(win "$inc")" -I"$(win "$repo/release/msvc")" \
        "$(win "$repo/osdemo/osmesa_mt_test.c")" -Fo"$(win "$dir/osmesa_mt_test.obj")" -Fe"$(win "$dir/osmesa_mt_test.exe")" \
        -link -WX $lp $LINKFLAGS
    # mangled through USE_MGL_NAMESPACE, as OSMesa::OSMesa does
    # shellcheck disable=SC2086
    cl -nologo -O2 $crtflag -D_USE_MATH_DEFINES -DUSE_MGL_NAMESPACE -I"$(win "$inc")" \
        "$(win "$repo/osdemo/osdemo.c")" -Fo"$(win "$dir/osdemo.obj")" -Fe"$(win "$dir/osdemo.exe")" \
        -link -WX $lp $LINKFLAGS
    # with a PDB, which names the public functions of Mesa and LLVM in run-with-hang-dump.sh's
    # stacks (the other link options are those the linker uses without -DEBUG)
    local pdbflags="-DEBUG -INCREMENTAL:NO -OPT:REF -OPT:ICF"
    # shellcheck disable=SC2086
    cl -nologo -O2 $crtflag -LD -DMANGLED -DOSMESA_UNLOAD_PLUGIN -I"$(win "$inc")" \
        "$(win "$repo/osdemo/osmesa_unload_test.c")" -Fo"$(win "$dir/osmesa_unload_plugin.obj")" \
        -Fe"$(win "$dir/osmesa_unload_plugin.dll")" -link -WX $pdbflags $lp $LINKFLAGS
    # shellcheck disable=SC2086
    cl -nologo -O2 $crtflag "$(win "$repo/osdemo/osmesa_unload_test.c")" -Fo"$(win "$dir/osmesa_unload_test.obj")" \
        -Fe"$(win "$dir/osmesa_unload_test.exe")" -link -WX $pdbflags
}

# run_tests DIR: the multithreaded test (softpipe, llvmpipe, mixed; 8 and 32 threads) and osdemo
run_tests() {
    local d
    for d in 0 1 2; do "$1/osmesa_mt_test.exe" 8 20 $d; done
    "$1/osmesa_mt_test.exe" 32 50 2
    (cd "$1" && ./osdemo.exe osdemo.ppm && test -s osdemo.ppm)
}

# run_unload_test DIR: the plug-in DLL of build_tests loaded, rendered with and unloaded, 20 times
# with softpipe, then 20 times with both drivers (osdemo/osmesa_unload_test.c). Its watchdog doesn't
# cover the process's exit: release/run-with-hang-dump.sh does, and prints its threads' stacks if it
# hangs (the workflow steps also have their own timeout).
run_unload_test() {
    bash "$repo/release/run-with-hang-dump.sh" 600 "$1/osmesa_unload_test.exe" "$(win "$1/osmesa_unload_plugin.dll")" 20 60
}

case "$stage" in
deps-llvm)
    python -m pip install ninja
    ;;
deps)
    python -m pip install meson ninja mako pyyaml packaging
    choco install winflexbison3 -y --no-progress
    meson --version; ninja --version; win_flex --version; win_bison --version
    ;;
llvm)
    mkdir -p build "$LLVM_PREFIX"
    cd build
    src=llvm-project-$CI_LLVM_VERSION.src
    [ -f "$src.tar.xz" ] || curl -fsSL --retry 5 --retry-all-errors -o "$src.tar.xz" \
        "https://github.com/llvm/llvm-project/releases/download/llvmorg-$CI_LLVM_VERSION/$src.tar.xz"
    rm -rf "$src" llvm-build
    # only what an LLVM-only build needs (fewer files, and no symlinks of the other projects, which
    # Git Bash's tar can't create)
    tar xJf "$src.tar.xz" "$src/llvm" "$src/cmake" "$src/third-party" || echo "tar exit status $?"
    test -f "$src/llvm/CMakeLists.txt"
    start=$SECONDS
    # the options of osmesa-install.sh's LLVM build (static, RTTI, host target only, no optional
    # dependencies), with cl and the CRT
    cmake -G Ninja -S "$src/llvm" -B llvm-build -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DCMAKE_MSVC_RUNTIME_LIBRARY=$cmakecrt \
        -DCMAKE_INSTALL_PREFIX="$(win "$LLVM_PREFIX")" \
        -DLLVM_TARGETS_TO_BUILD=host -DLLVM_ENABLE_RTTI=ON -DLLVM_REQUIRES_RTTI=ON \
        -DBUILD_SHARED_LIBS=OFF -DLLVM_ENABLE_FFI=OFF -DLLVM_BINDINGS_LIST=none \
        -DLLVM_ENABLE_BACKTRACES=OFF -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_ZLIB=OFF \
        -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
        -DLLVM_ENABLE_DIA_SDK=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_TESTS=OFF \
        -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_BUILD_TOOLS=OFF -DLLVM_ENABLE_ASSERTIONS=OFF \
        -DLLVM_BUILD_LLVM_C_DYLIB=OFF # (ON by default with MSVC: LLVM-C.dll and its import library)
    cmake --build llvm-build -j "$MKJOBS"
    cmake --build llvm-build --target install
    # tools are not built (LLVM_BUILD_TOOLS=OFF), except llvm-config, which Mesa needs
    cmake --build llvm-build --target llvm-config
    mkdir -p "$LLVM_PREFIX/bin"
    cp llvm-build/bin/llvm-config.exe "$LLVM_PREFIX/bin/"
    "$LLVM_PREFIX/bin/llvm-config.exe" --version --build-mode --has-rtti --system-libs --link-static --libs core
    echo "LLVM build: $(( (SECONDS - start) / 60 )) min"
    ;;
osmesa)
    # LLVM is built here if its cache was missing, as osmesa-install.sh does with LLVM_BUILD=auto
    [ -x "$LLVM_PREFIX/bin/llvm-config.exe" ] || bash "$0" llvm
    llvmconfig=$LLVM_PREFIX/bin/llvm-config.exe
    "$llvmconfig" --version
    if [ "$newmesa" = 1 ]; then
        # Mesa 25.1 and later need meson 1.5.0 or later
        mv=$(meson --version | tr -d '\r')
        [ "$(printf '%s\n' 1.5.0 "$mv" | sort -V | head -n 1)" = 1.5.0 ] || { echo "Error: meson $mv, Mesa $CI_MESA_VERSION needs 1.5.0 or later"; exit 1; }
    fi
    mkdir -p build "$OSMESA_PREFIX"
    cd build
    start=$SECONDS
    [ -f "mesa-$CI_MESA_VERSION.tar.xz" ] || curl -fsSL --retry 5 --retry-all-errors -O "https://archive.mesa3d.org/mesa-$CI_MESA_VERSION.tar.xz"
    rm -rf "$mesasrc"
    tar xJf "mesa-$CI_MESA_VERSION.tar.xz" || echo "tar exit status $?"
    test -f "$mesasrc/meson.build"
    # the patches of osmesa-install.sh's PATCHES list, in its order, that exist for this version,
    # then (Mesa 25.1 and later) those of its block for them, after their OSMesa frontend is copied
    # into the tree, then those of a mangled build (mgl-namespace.patch); not its macOS-only list
    patches="$(sed -n '/^PATCHES="\\$/,/^"$/p' "$repo/osmesa-install.sh" | sed -e '1d' -e '$d' -e 's/[ \\]*$//')"
    if [ "$newmesa" = 1 ]; then
        cp -R "$repo/patches/mesa-$CI_MESA_VERSION/osmesa/." "$mesasrc/"
        patches="$patches $(sed -n '/^if version_gt "$mesaversion" 25.0.99; then$/,/^fi$/s/^    PATCHES="$PATCHES \(.*\)"$/\1/p' "$repo/osmesa-install.sh")"
    fi
    patches="$patches mgl_export.patch mgl-namespace.patch"
    applied=
    for p in $patches; do
        if [ -f "$repo/patches/mesa-$CI_MESA_VERSION/$p" ]; then
            echo "* applying patch $p"
            patch -p1 -d "$mesasrc" < "$repo/patches/mesa-$CI_MESA_VERSION/$p"
            applied="$applied $p"
        fi
    done
    # every patch of this Mesa version is for this build: fail if one wasn't applied (e.g. if the
    # PATCHES list of osmesa-install.sh changed shape and wasn't read)
    for f in "$repo/patches/mesa-$CI_MESA_VERSION"/*.patch; do
        case "$applied " in *" ${f##*/} "*) ;; *) echo "Error: ${f##*/} was not applied (applied:$applied)"; exit 1;; esac
    done
    cd "$mesasrc"
    # mangling, as osmesa-install.sh does on MSYS2: generate gl_mangle.h, export the mgl* names from
    # the DLLs (which aren't shipped, but must link), and look the dispatch table up by unmangled names
    (cd include/GL && sh "$repo/patches/mesa-$CI_MESA_VERSION/gl_mangle.h.in" > gl_mangle.h)
    for def in src/gallium/targets/osmesa/osmesa.def.in src/gallium/targets/libgl-gdi/opengl32.def.in; do
        if [ -f "$def" ]; then sed -e 's/^gl/mgl/' "$def" > "$def.new" && mv "$def.new" "$def"; fi
    done
    # (Mesa 25.1 and later have no glapi_getproc.c)
    if [ -f src/mapi/glapi/glapi_getproc.c ]; then sed -i.bak -e 's/MANGLE/MANGLE_disabled/' src/mapi/glapi/glapi_getproc.c; fi
    # LLVM through our llvm-config: without CMake for meson, it can't find Visual Studio's LLVM
    printf '%s\n' '[binaries]' "llvm-config = '$(win "$llvmconfig")'" "cmake = 'false'" > meson-native.ini
    # osmesa-install.sh's meson options for Windows (no shader cache, no zlib), with cl and the CRT
    # (-Dshared-glapi: deprecated in Mesa 25.1, where it does nothing)
    sharedglapi=-Dshared-glapi=disabled
    [ "$newmesa" = 0 ] || sharedglapi=
    env CC="$MSVC_CC" CXX="$MSVC_CC" meson setup build-meson --native-file meson-native.ini \
        --prefix="$(win "$OSMESA_PREFIX")" -Dlibdir=lib -Dbuildtype=release -Db_vscrt="$MSVC_CRT" \
        -Dosmesa=true -Dplatforms=windows -Dglx=disabled -Degl=disabled -Dgbm=disabled \
        -Dgles1=disabled -Dgles2=disabled $sharedglapi -Dvulkan-drivers= \
        -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dzstd=disabled \
        -Dxmlconfig=disabled -Dexpat=disabled -Dzlib=disabled -Dshader-cache=disabled \
        -Dgallium-drivers=llvmpipe,softpipe -Dllvm=enabled -Dshared-llvm=disabled \
        -Dmicrosoft-clc=disabled -Dbuild-tests=false \
        -Dc_args=-DUSE_MGL_NAMESPACE -Dcpp_args=-DUSE_MGL_NAMESPACE \
        || { tail -n 80 build-meson/meson-logs/meson-log.txt; exit 1; }
    if ! ninja -C build-meson -j "$MKJOBS" > ../mesa-build.log 2>&1; then
        grep -A 25 '^FAILED' ../mesa-build.log | head -n 120; exit 1
    fi
    echo "warnings: $(grep -c ': warning ' ../mesa-build.log || true)"
    meson install -C build-meson
    # Mesa doesn't install the GL headers on Windows: copy them, as osmesa-install.sh does
    mkdir -p "$OSMESA_PREFIX/include/GL" "$OSMESA_PREFIX/include/KHR"
    for h in GL/gl.h GL/glext.h GL/glcorearb.h GL/gl_mangle.h KHR/khrplatform.h; do
        cp "include/$h" "$OSMESA_PREFIX/include/$h"
    done
    # the static library, from the objects and static libraries linked into the OSMesa DLL
    target=$(ninja -C build-meson -t targets all | grep -E '^src/gallium/targets/osmesa/osmesa[^:/]*\.dll: ' | cut -d: -f1 | head -n 1)
    [ -n "$target" ] || { echo "Error: cannot find the OSMesa DLL target in build-meson"; exit 1; }
    : > merge.rsp
    for w in $(ninja -C build-meson -t query "$target" | tr -d '\r' | awk '/^  input:/ {f=1; next} /^  outputs:/ {f=0} f' | sed -e 's/^ *| *//' -e 's/^ *//'); do
        case "$w" in
            /*|?:/*|?:\\*) ;; # external libraries (LLVM, system)
            *.a|*.obj|*.lib) [ -f "build-meson/$w" ] && echo "\"$(win "build-meson/$w")\"" >> merge.rsp;;
        esac
    done
    cat merge.rsp
    lib -nologo -OUT:"$(win "$OSMESA_PREFIX/lib/MangledOSMesa32.lib")" @merge.rsp
    rm -f "$OSMESA_PREFIX"/bin/osmesa.dll "$OSMESA_PREFIX"/lib/osmesa.lib "$OSMESA_PREFIX"/bin/opengl32.dll \
        "$OSMESA_PREFIX"/lib/opengl32.lib "$OSMESA_PREFIX"/bin/libgallium_wgl.dll "$OSMESA_PREFIX"/lib/libgallium_wgl.lib
    echo "Mesa build: $(( (SECONDS - start) / 60 )) min"

    # GLU 9.0.1, mangled, with cl: the sources of its Makefile.am (autoconf can't drive cl)
    cd "$repo/build"
    [ -f "glu-$gluversion.tar.gz" ] || curl -fsSL --retry 5 --retry-all-errors -O "https://archive.mesa3d.org/glu/glu-$gluversion.tar.gz"
    rm -rf "$glusrc"
    tar xzf "glu-$gluversion.tar.gz"
    cd "$glusrc"
    # as osmesa-install.sh: glu_mangle.h misses gluDeleteNurbsTessellatorEXT, and glu.h's dllimport
    # (whenever _DLL is defined, i.e. with /MD) only with GLU_DLL
    sed -e '/#define gluNurbsCallbackDataEXT/a\
#define gluDeleteNurbsTessellatorEXT mgluDeleteNurbsTessellatorEXT
' include/GL/glu_mangle.h > m.new && mv m.new include/GL/glu_mangle.h
    sed -e 's/defined(__MINGW32__)) && defined(_DLL)/defined(__MINGW32__)) \&\& defined(GLU_DLL)/' include/GL/glu.h > g.new && mv g.new include/GL/glu.h
    grep -q 'defined(GLU_DLL)' include/GL/glu.h
    # (Makefile.am has tabs after the source names)
    sed -n '/^libGLU_la_SOURCES/,/^libGLU_la_LIBADD/p' Makefile.am | grep -oE 'src/[^[:space:]\\]+' > sources.txt
    gluflags="-nologo -c -O2 $crtflag -DLIBRARYBUILD -DUSE_MGL_NAMESPACE -D_CRT_SECURE_NO_WARNINGS -Iinclude
        -Isrc/include -Isrc/libnurbs/internals -Isrc/libnurbs/interface -Isrc/libnurbs/nurbtess
        -I$(win "$OSMESA_PREFIX/include")"
    mkdir -p obj # (-Fo: a directory ends with a backslash)
    # shellcheck disable=SC2046,SC2086 # word splitting of the flags and file lists is intended
    "$MSVC_CC" $gluflags '-Foobj\' $(grep '\.c$' sources.txt)
    # shellcheck disable=SC2046,SC2086
    "$MSVC_CC" $gluflags -EHsc -TP '-Foobj\' $(grep '\.cc$' sources.txt)
    lib -nologo -OUT:"$(win "$OSMESA_PREFIX/lib/MangledGLU.lib")" obj/*.obj
    cp include/GL/glu.h include/GL/glu_mangle.h "$OSMESA_PREFIX/include/GL/"
    ;;
check)
    lib=$OSMESA_PREFIX/lib
    symbols() { dumpbin -nologo -LINKERMEMBER:1 "$(win "$1")" | tr -d '\r'; }
    symbols "$lib/MangledOSMesa32.lib" > build/osmesa-syms.txt
    symbols "$lib/MangledGLU.lib" > build/glu-syms.txt
    count() { grep -cE "^ +[0-9A-F]+ $1" "$2" || true; }
    echo "MangledOSMesa32.lib: $(count 'mgl[A-Z]' build/osmesa-syms.txt) mgl*, $(count 'gl[A-Z]' build/osmesa-syms.txt) gl*, $(count OSMesa build/osmesa-syms.txt) OSMesa*"
    echo "MangledGLU.lib: $(count 'mglu[A-Z]' build/glu-syms.txt) mglu*, $(count 'glu[A-Z]' build/glu-syms.txt) glu*"
    test "$(count 'gl[A-Z]' build/osmesa-syms.txt)" = 0
    test "$(count 'mgl[A-Z]' build/osmesa-syms.txt)" -gt 1000
    test "$(count 'glu[A-Z]' build/glu-syms.txt)" = 0
    test "$(count 'mglu[A-Z]' build/glu-syms.txt)" -gt 40
    # the CRT every object asks for (/DEFAULTLIB): libcmt (/MT) or msvcrt (/MD), never the other
    if [ "$MSVC_CRT" = mt ]; then want=libcmt other=msvcrt; else want=msvcrt other=libcmt; fi
    for a in "$lib/MangledOSMesa32.lib" "$lib/MangledGLU.lib" "$LLVM_PREFIX/lib/LLVMCore.lib"; do
        crts=$(dumpbin -nologo -DIRECTIVES "$(win "$a")" | tr -d '\r' | grep -oiE '/DEFAULTLIB:"?(libcmt|msvcrt)[a-z]*' | tr 'A-Z' 'a-z' | sed 's/.*://; s/"//g' | sort | uniq -c)
        echo "$a:" $crts
        echo "$crts" | grep -qw "$want" || { echo "::error::$a doesn't use $want"; exit 1; }
        if echo "$crts" | grep -qw "$other"; then echo "::error::$a uses $other"; exit 1; fi
    done
    # the test programs, against the installation, with the libraries of release/package.sh
    LINKFLAGS="MangledGLU.lib MangledOSMesa32.lib $("$LLVM_PREFIX/bin/llvm-config.exe" --link-static --libnames $llvmcomponents | tr -d '\r') $("$LLVM_PREFIX/bin/llvm-config.exe" --link-static --system-libs | tr -d '\r') synchronization.lib ws2_32.lib"
    rm -rf build/tests
    build_tests build/tests "$OSMESA_PREFIX/include" "$lib" "$LLVM_PREFIX/lib"
    for f in osmesa_mt_test.exe osdemo.exe osmesa_unload_plugin.dll; do check_dlls "build/tests/$f"; done
    # Mesa's PUBLIC is __declspec(dllexport) on Windows: a program or DLL linking the library also
    # exports those functions (harmless for plug-ins, as with the MinGW archives)
    echo "osmesa_mt_test.exe exports: $(dumpbin -nologo -EXPORTS "$(win build/tests/osmesa_mt_test.exe)" | tr -d '\r' | grep -cE ' (mgl|OSMesa)[A-Za-z]' || true) mgl*/OSMesa* functions"
    run_tests build/tests
    run_unload_test build/tests
    # run-with-hang-dump.sh, on a program that waits: exit status 124, its stacks, and a minidump
    st=0
    HANG_DUMP_DIR=build/tests/hang-selftest HANG_DUMP_COPY=0 bash release/run-with-hang-dump.sh 5 \
        "$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/PING.EXE" -n 600 127.0.0.1 > build/tests/hang-selftest.txt 2>&1 || st=$?
    echo "::group::run-with-hang-dump.sh on a waiting ping"; cat build/tests/hang-selftest.txt; echo "::endgroup::"
    [ "$st" = 124 ] || { echo "::error::run-with-hang-dump.sh exited with $st on a waiting program"; exit 1; }
    dmp=
    for f in build/tests/hang-selftest/*.dmp; do [ -s "$f" ] && dmp=$f; done
    frames=$(grep -ci 'PING!' build/tests/hang-selftest.txt || true)
    [ -n "$dmp" ] && [ "$frames" -gt 0 ] && grep -q 'Dump successfully written' build/tests/hang-selftest.txt ||
        { echo "::error::run-with-hang-dump.sh gave no stacks or no minidump"; exit 1; }
    echo "run-with-hang-dump.sh on a waiting ping: exit status 124, $frames PING frames, a $(wc -c < "$dmp" | tr -d ' ')-byte minidump"
    ;;
package)
    name=$1
    mkdir -p out
    if [ "$MSVC_CC" = cl ]; then ccversion=$(cl 2>&1 | tr -d '\r' | head -n 1); else ccversion=$("$MSVC_CC" --version | tr -d '\r' | head -n 1); fi
    echo "  $runner runner, $ccversion, $crtname, for ${platform%%,*}" > "out/$name.buildinfo"
    # (Mesa's osmesa.pc has the OSMesa API version, 8.0.0)
    MSVC_CRT=$MSVC_CRT MESA_VERSION=$CI_MESA_VERSION bash release/package.sh "$name" "$OSMESA_PREFIX" "$LLVM_PREFIX" build out \
        "$platform, MSVC ($MSVC_CC), $crtname CRT"
    tar tJf "out/$name.tar.xz" | sed -n 1,40p
    # link-flags.txt has library names only, no paths (link.exe finds them with -LIBPATH:)
    flags=$(tar xJOf "out/$name.tar.xz" "$name/link-flags.txt" | tr -d '\r')
    echo "link-flags.txt: $flags"
    if echo "$flags" | tr ' ' '\n' | grep -E '[/\\:]|LLVM-C'; then
        echo "::error::link-flags.txt has paths or LLVM-C"; exit 1
    fi
    ;;
test-cmake)
    # find_package(OSMesa CONFIG), OSMesa::GLU, with the CRT from OSMesa_MSVC_RUNTIME_LIBRARY
    name=$1
    t=$repo/build/test-cmake
    rm -rf "$t"; mkdir -p "$t/unpack"
    tar xJf "out/$name.tar.xz" -C "$t/unpack"
    cp osdemo/osmesa_mt_test.c "$t/osmesa_mt_test.cpp"
    cp osdemo/osdemo.c osdemo/gl_wrap.h release/msvc/pthread.h "$t/"
    printf '%s\n' 'cmake_minimum_required(VERSION 3.16)' 'project(t C CXX)' \
        'find_package(OSMesa CONFIG REQUIRED)' \
        "if(NOT OSMesa_MSVC_RUNTIME_LIBRARY STREQUAL \"$cmakecrt\")" \
        '  message(FATAL_ERROR "OSMesa_MSVC_RUNTIME_LIBRARY: ${OSMesa_MSVC_RUNTIME_LIBRARY}")' 'endif()' \
        'set(CMAKE_MSVC_RUNTIME_LIBRARY "${OSMesa_MSVC_RUNTIME_LIBRARY}")' \
        'add_executable(osmesa_mt_test osmesa_mt_test.cpp)' \
        'target_compile_definitions(osmesa_mt_test PRIVATE MANGLED)' \
        'target_include_directories(osmesa_mt_test PRIVATE ${CMAKE_SOURCE_DIR})' \
        'target_link_libraries(osmesa_mt_test PRIVATE OSMesa::OSMesa)' \
        'add_executable(osdemo osdemo.c)' 'target_compile_definitions(osdemo PRIVATE _USE_MATH_DEFINES)' \
        'target_link_libraries(osdemo PRIVATE OSMesa::GLU)' > "$t/CMakeLists.txt"
    cmake -S "$(win "$t")" -B "$(win "$t/build")" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DOSMesa_DIR="$(win "$t/unpack/$name/osmesa/lib/cmake/OSMesa")"
    cmake --build "$(win "$t/build")" -v
    for f in osmesa_mt_test osdemo; do check_dlls "$t/build/$f.exe"; done
    run_tests "$t/build"
    ;;
test-linkflags)
    # cl with only the archive's link-flags.txt (and -LIBPATH: to its two lib directories)
    name=$1
    t=$repo/build/test-linkflags
    rm -rf "$t"; mkdir -p "$t"
    tar xJf "out/$name.tar.xz" -C "$t"
    a=$t/$name
    LINKFLAGS=$(tr -d '\r' < "$a/link-flags.txt")
    build_tests "$t/bin" "$a/osmesa/include" "$a/osmesa/lib" "$a/llvm/lib"
    for f in osmesa_mt_test.exe osdemo.exe osmesa_unload_plugin.dll; do check_dlls "$t/bin/$f"; done
    run_tests "$t/bin"
    run_unload_test "$t/bin"
    ;;
*)
    echo "Error: unknown stage $stage" >&2; exit 1;;
esac
