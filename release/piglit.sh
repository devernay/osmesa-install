#!/bin/bash
# Run piglit (Mesa's OpenGL test suite) on a release archive, with piglit's OSMesa framework
# (patches/piglit-<commit>/), and compare the results with Mesa's llvmpipe CI expectations, so that
# only new failures count. Run from the repository's root, on Linux (as root in a rockylinux:9
# container: "deps" installs what it needs), on macOS (MacPorts' cmake, libpng and a python3
# with mako and numpy, given with PYTHON), or on Windows, for the MSVC archives (Git Bash, with cl,
# link and ninja in PATH, as in release/windows-msvc-build.sh; "deps" installs mako and numpy with
# pip):
#
#   release/piglit.sh deps                 install the tools to build and run piglit
#   release/piglit.sh fetch                clone piglit at PIGLIT_COMMIT in $WORK/piglit, and patch it
#   release/piglit.sh build ARCHIVE        build piglit against ARCHIVE (osmesa-install-*.tar.xz, or
#                                          the directory it unpacks to: osmesa/, llvm/, link-flags.txt)
#   release/piglit.sh expectations         Mesa's llvmpipe expectations, in $WORK/expectations
#   release/piglit.sh run [PROFILE]        run a piglit profile (default: $PROFILE) into
#                                          $WORK/results/PROFILE
#   release/piglit.sh compare [PROFILE]    compare the results with the expectations: fails if there
#                                          are new failures
#   release/piglit.sh all ARCHIVE [PROFILE...]  all of the above (default profiles: $PROFILE)
#   release/piglit.sh local ARCHIVE [PROFILE...]  "all", in a throwaway rockylinux:9 container
#                                          (podman or docker; on the host, e.g. macOS)
#
# Profiles: sanity (29 tests, a few seconds), llvmpipe_gl (quick_gl without its slowest tests, as
# Mesa's CI runs on llvmpipe; the default), quick_gl, or any profile in piglit's tests/.
# The tests that Mesa's CI skips on llvmpipe (*-skips.txt) are excluded (piglit run -x).
#
# Environment: WORK (/root/piglit-work; for "local", on the host: /tmp/osmesa-piglit-local),
# PIGLIT_MESA (25.0.7), PROFILE (llvmpipe_gl), JOBS (4: tests run in parallel), MKJOBS (4),
# TIMEOUT (300 s per test), GALLIUM_DRIVER (llvmpipe; or softpipe), PYTHON (python3: runs piglit
# and piglit-compare.py), CMAKE_PREFIX_PATH (/opt/local on macOS, for libpng).
# Windows only: MSVC_ARCH (x86_64 or aarch64, the archive's; by default that of the Visual Studio
# environment, VSCMD_ARG_TGT_ARCH: Git Bash's uname says x86_64 on ARM64 too), MSVC_CRT (md or mt,
# the archive's CRT, which piglit is built with). WORK defaults to /tmp/piglit-work there.
# "local" only: CONTAINER (podman), IMAGE (docker.io/library/rockylinux:9), PLATFORM (the host's:
# linux/arm64 or linux/amd64), CPUS (4), MEMORY_GB (6).

set -eu
set -o pipefail

PIGLIT_URL=https://gitlab.freedesktop.org/mesa/piglit.git
# PIGLIT_MESA (25.0.7, or 26.3.1 for archives built with OSMESA_VERSION=26.3.1): the Mesa release
# whose CI expectations are used; PIGLIT_COMMIT and the patches are pinned to it.
# PIGLIT_COMMIT: the commit used by that Mesa's CI (.gitlab-ci/container/build-piglit.sh).
# PIGLIT_PATCHES: applied in this order, from patches/piglit-<first 7 characters of PIGLIT_COMMIT>/
# (which also has our expectations). GL_VERSION: what llvmpipe reports.
MESA_VERSION=${PIGLIT_MESA:-25.0.7}
case "$MESA_VERSION" in
25.0.7)
    PIGLIT_COMMIT=68658566da1c9cd6a378b5ca36999617e26440e7
    PIGLIT_PATCHES="osmesa-framework.patch disable-vs_in.patch numpy2-reshape.patch
    htobe32-fallback.patch sample-mask-simple-percent.patch program-binary-formats-skip.patch
    windows-drand48.patch"
    MESA_SHA256=592272df3cf01e85e7db300c449df5061092574d099da275d19e97ef0510f8a6
    GL_VERSION=4.5;;
26.3.1)
    # (this piglit has the numpy 2 fix)
    PIGLIT_COMMIT=c25575c9bfc82d48d6895af98eea5d9ed01f23f8
    PIGLIT_PATCHES="osmesa-framework.patch disable-vs_in.patch htobe32-fallback.patch
    sample-mask-simple-percent.patch program-binary-formats-skip.patch windows-drand48.patch"
    MESA_SHA256=4e4e438eac7b840a9383988cbb7c08dad8041da544b9319fc26d319fa7348961
    GL_VERSION=4.6;;
*) echo "Error: PIGLIT_MESA=$MESA_VERSION: only 25.0.7 and 26.3.1 are supported" >&2; exit 1;;
esac

repo=$(cd "$(dirname "$0")/.." && pwd)
patchdir=$repo/patches/piglit-$(echo "$PIGLIT_COMMIT" | cut -c1-7)
usage() { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 1; }
die() { echo "Error: $*" >&2; exit 1; }
log() { echo "[$(date '+%F %T')] $*"; }
[ $# -ge 1 ] || usage
stage=$1; shift

PROFILE=${PROFILE:-llvmpipe_gl}
JOBS=${JOBS:-4}
MKJOBS=${MKJOBS:-4}
TIMEOUT=${TIMEOUT:-300} # GitHub's 4-CPU runners: a few tests take more than 2 min
export GALLIUM_DRIVER=${GALLIUM_DRIVER:-llvmpipe}
PYTHON=${PYTHON:-python3}
osname=$(uname)
case "$osname" in MINGW*|MSYS*)
    osname=Windows
    # Git's /usr/bin/link (coreutils) comes before MSVC's link.exe in Git Bash's PATH
    if command -v cl >/dev/null; then PATH="$(dirname "$(command -v cl)"):$PATH"; fi;;
esac
# a path for the native Windows programs that don't get it converted (in arguments like -OUT:PATH)
win() { if [ "$osname" = Windows ]; then cygpath -m "$1"; else echo "$1"; fi; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

toolset() {
    # gcc-toolset-14's enable script uses unset variables
    if [ -f /opt/rh/gcc-toolset-14/enable ]; then
        set +u
        # shellcheck disable=SC1091
        . /opt/rh/gcc-toolset-14/enable
        set -u
    fi
}

# the archive's directory: unpacks ARCHIVE.tar.xz in $WORK/archive
archive_dir() {
    local a=$1 d
    case "$a" in
    *.tar.xz)
        [ -f "$a" ] || die "$a not found"
        d=$WORK/archive/$(basename "$a" .tar.xz)
        if [ ! -d "$d" ]; then
            mkdir -p "$WORK/archive"
            tar xJf "$a" -C "$WORK/archive"
        fi;;
    *) d=$a;;
    esac
    [ -f "$d/link-flags.txt" ] && [ -d "$d/osmesa/lib" ] && [ -d "$d/llvm/lib" ] \
        || die "$d is not an osmesa-install release archive (osmesa/, llvm/, link-flags.txt)"
    (cd "$d" && pwd)
}

do_deps() {
    if [ "$osname" = Windows ]; then
        # cmake and git are on the runners, ninja comes with release/windows-msvc-build.sh deps
        "$PYTHON" -m pip install --quiet mako numpy
        return 0
    fi
    dnf install -y dnf-plugins-core epel-release
    dnf config-manager --set-enabled crb
    # piglit: cmake, python3 with mako and numpy, libpng (to write images), git to fetch it
    dnf install -y gcc-toolset-14 cmake make patch diffutils tar xz bzip2 which file git \
        python3 python3-mako python3-numpy libpng-devel zlib-devel pkgconfig
    # spirv-as, for piglit's SPIR-V tests, where it is packaged (else they are expected to fail,
    # see osmesa-fails-nospirv.txt)
    dnf install -y spirv-tools || log "spirv-tools not available: SPIR-V tests are expected to fail"
}

do_fetch() {
    local p=$PIGLIT
    [ -d "$patchdir" ] || die "no patches for piglit $PIGLIT_COMMIT ($patchdir)"
    rm -rf "$p"
    mkdir -p "$WORK"
    # only the pinned commit, with retries (gitlab.freedesktop.org is sometimes unavailable)
    git init --quiet "$p"
    local try
    for try in 1 2 3 4; do
        git -C "$p" fetch --quiet --depth 1 "$PIGLIT_URL" "$PIGLIT_COMMIT" && break
        [ "$try" = 4 ] && die "can't fetch piglit $PIGLIT_COMMIT from $PIGLIT_URL"
        log "piglit: fetch failed, retrying in $((try * 30)) s"
        sleep $((try * 30))
    done
    git -C "$p" checkout --quiet FETCH_HEAD
    for patch in $PIGLIT_PATCHES; do
        log "piglit: applying $patch"
        patch -d "$p" -p1 < "$patchdir/$patch"
    done
}

# libOSMesaPiglit.so: the archive's static OSMesa and LLVM in one shared library, which every
# piglit test links (instead of statically linking LLVM into each of ~1600 programs). The
# archives are built with -fPIC. -u pulls the OSMesa API, and with it every GL function, which
# piglit-dispatch gets from OSMesaGetProcAddress (with gl* names, also with a mangled OSMesa).
build_osmesa_lib() {
    local d=$1 out=$2 lib l libs f
    lib=
    for l in libMangledOSMesa32.a libOSMesa32.a libOSMesa.a MangledOSMesa32.lib OSMesa32.lib OSMesa.lib; do
        if [ -f "$d/osmesa/lib/$l" ]; then lib=$l; break; fi
    done
    [ -n "$lib" ] || die "no OSMesa static library in $d/osmesa/lib"
    # link-flags.txt: -lMangledGLU -lMangledOSMesa32 -lLLVM... and the system libraries; no GLU
    libs=$(sed -e 's/-lMangledGLU //' -e 's/-lGLU //' -e 's/^MangledGLU.lib //' -e 's/^GLU.lib //' \
        "$d/link-flags.txt" | tr -d '\r')
    mkdir -p "$(dirname "$out")"
    if [ "$osname" = Windows ]; then
        command -v cl >/dev/null || die "cl not in PATH: run from the Visual Studio environment (vcvars, or ilammy/msvc-dev-cmd)"
        # a DLL that exports the OSMesa functions piglit calls, and its import library (out with
        # .lib), which the tests link. link-flags.txt names libraries only (-LIBPATH: finds them).
        local def=${out%.dll}.def
        printf '%s\n' "LIBRARY $(basename "$out")" EXPORTS OSMesaCreateContextAttribs OSMesaMakeCurrent \
            OSMesaDestroyContext OSMesaGetProcAddress OSMesaPixelStore > "$def"
        # shellcheck disable=SC2086 # word splitting of the flags is intended
        link -nologo -DLL -OUT:"$(win "$out")" -IMPLIB:"$(win "${out%.dll}.lib")" -DEF:"$(win "$def")" \
            -LIBPATH:"$(win "$d/osmesa/lib")" -LIBPATH:"$(win "$d/llvm/lib")" $libs
        f=$(dumpbin -nologo -exports "$(win "$out")" | tr -d '\r')
        # (the rows of the exports table: ordinal, hint, RVA, name)
        echo "$out ($lib): $(echo "$f" | grep -cE '^ +[0-9]+ +[0-9A-F]+ +[0-9A-F]+ OSMesa[A-Z]' || true)" \
            "OSMesa functions exported"
        return 0
    fi
    if [ "$osname" = Darwin ]; then
        # a dylib named by its absolute path (the tests find it without rpath); symbols have a
        # leading underscore; undefined symbols are errors by default
        # shellcheck disable=SC2086 # word splitting of the flags is intended
        clang++ -dynamiclib -o "$out" -install_name "$out" \
            -Wl,-u,_OSMesaCreateContextAttribs -Wl,-u,_OSMesaMakeCurrent -Wl,-u,_OSMesaDestroyContext \
            -Wl,-u,_OSMesaGetProcAddress -Wl,-u,_OSMesaPixelStore \
            -L"$d/osmesa/lib" -L"$d/llvm/lib" $libs
        f=$(nm -gU "$out")
        echo "$out ($lib): $(echo "$f" | grep -c ' T _mgl[A-Z]' || true) mgl* and" \
            "$(echo "$f" | grep -c ' T _gl[A-Z]' || true) gl* functions exported"
        return 0
    fi
    # shellcheck disable=SC2086 # word splitting of the flags is intended
    g++ -shared -o "$out" -Wl,-soname,"$(basename "$out")" \
        -Wl,-u,OSMesaCreateContextAttribs -Wl,-u,OSMesaMakeCurrent -Wl,-u,OSMesaDestroyContext \
        -Wl,-u,OSMesaGetProcAddress -Wl,-u,OSMesaPixelStore \
        -L"$d/osmesa/lib" -L"$d/llvm/lib" $libs -Wl,--no-undefined
    echo "$out ($lib): $(nm -D --defined-only "$out" | grep -c ' T mgl[A-Z]' || true) mgl* and" \
        "$(nm -D --defined-only "$out" | grep -c ' T gl[A-Z]' || true) gl* functions exported"
}

do_build() {
    local d p=$PIGLIT lib linklib ext=so prefixpath cxxflags winflags=()
    [ $# -ge 1 ] || usage
    toolset
    d=$(archive_dir "$1")
    mkdir -p "$WORK"
    echo "$d" > "$WORK/archive-dir"
    [ -d "$p" ] || do_fetch
    [ "$osname" != Darwin ] || ext=dylib
    lib=$WORK/lib/libOSMesaPiglit.$ext
    if [ "$osname" = Windows ]; then
        lib=$WORK/lib/OSMesaPiglit.dll
        # cl and Ninja, with the archive's CRT; no WGL tests (PIGLIT_USE_OSMESA excludes them)
        local crt=MultiThreadedDLL
        [ "${MSVC_CRT:-md}" != mt ] || crt=MultiThreaded
        winflags=(-G Ninja -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl
                  -DCMAKE_MSVC_RUNTIME_LIBRARY="$crt" -DPIGLIT_BUILD_WGL_TESTS=OFF)
    fi
    build_osmesa_lib "$d" "$lib"
    linklib=$lib
    [ "$osname" != Windows ] || linklib=${lib%.dll}.lib
    prefixpath=${CMAKE_PREFIX_PATH:-}
    cxxflags=
    if [ "$osname" = Darwin ]; then
        prefixpath=${prefixpath:-/opt/local}
        # piglit is built with gcc in Mesa's CI: clang makes some of its narrowing conversions
        # errors (e.g. tests/util/piglit-test-pattern.cpp)
        cxxflags="-Wno-c++11-narrowing"
    fi
    # in the source tree, as Mesa's CI does: "piglit run" runs from there
    cmake -S "$(win "$p")" -B "$(win "$p")" -DCMAKE_BUILD_TYPE=Release ${winflags[@]+"${winflags[@]}"} \
        -DPIGLIT_USE_OSMESA=ON -DPYTHON_EXECUTABLE="$(win "$(command -v "$PYTHON")")" \
        ${prefixpath:+-DCMAKE_PREFIX_PATH="$prefixpath"} \
        -DOSMesa_LIBRARIES="$(win "$linklib")" \
        -DOSMesa_INCLUDE_DIR="$(win "$d/osmesa/include")" \
        ${cxxflags:+-DCMAKE_CXX_FLAGS="$cxxflags"} \
        -DPIGLIT_BUILD_GL_TESTS=ON -DPIGLIT_BUILD_GLES1_TESTS=OFF -DPIGLIT_BUILD_GLES2_TESTS=OFF \
        -DPIGLIT_BUILD_GLES3_TESTS=OFF -DPIGLIT_BUILD_CL_TESTS=OFF -DPIGLIT_BUILD_VK_TESTS=OFF \
        -DPIGLIT_BUILD_DMA_BUF_TESTS=OFF
    cmake --build "$(win "$p")" -j "$MKJOBS" > "$WORK/piglit-build.log" 2>&1 \
        || { tail -n 50 "$WORK/piglit-build.log"; die "piglit build failed, see $WORK/piglit-build.log"; }
    tail -n 3 "$WORK/piglit-build.log"
    # the tests find the DLL next to them
    [ "$osname" != Windows ] || cp "$lib" "$p/bin/"
    echo "piglit: $(find "$p/bin" -type f | wc -l) programs in $p/bin"
    # a quick check that a test runs and gets the expected context: piglit reports tests that can't
    # create a context as skipped, which would make every test skip
    local info
    info=$("$p/bin/glinfo" -auto | tr -d '\r') || die "glinfo failed"
    sed -n '/^Extensions:/q;p' <<< "$info"
    # (no "echo | grep -q": with pipefail, grep -q exiting early could fail the pipe)
    case "$info" in *"GL_RENDERER = $GALLIUM_DRIVER"*) ;; *) die "glinfo: not $GALLIUM_DRIVER";; esac
    if [ "$GALLIUM_DRIVER" = llvmpipe ]; then
        case "$info" in *"GL_VERSION = $GL_VERSION (Compatibility Profile)"*) ;;
            *) die "glinfo: not an OpenGL $GL_VERSION compatibility context";; esac
    fi
}

# Mesa's CI expectations for llvmpipe (and its skips for every driver), from the Mesa release
# tarball (gitlab.freedesktop.org refuses scripted downloads), the one osmesa-install.sh downloaded
# in build/ if it is there
do_expectations() {
    local v=$MESA_VERSION e t ci
    e=$WORK/expectations
    t=$WORK/dl/mesa-$v.tar.xz
    if [ -f "$e/mesa-$v" ]; then return 0; fi
    mkdir -p "$WORK/dl" "$e"
    if [ ! -f "$t" ] && [ -f "$repo/build/mesa-$v.tar.xz" ]; then t=$repo/build/mesa-$v.tar.xz; fi
    if [ ! -f "$t" ]; then
        curl -fL --retry 3 -o "$t.part" "https://archive.mesa3d.org/mesa-$v.tar.xz"
        mv "$t.part" "$t"
    fi
    echo "$MESA_SHA256  $t" | sha256 -c -
    ci=mesa-$v/src/gallium/drivers/llvmpipe/ci
    rm -rf "$WORK/mesa-ci" && mkdir -p "$WORK/mesa-ci"
    tar xJf "$t" -C "$WORK/mesa-ci" "$ci/llvmpipe-fails.txt" "$ci/llvmpipe-flakes.txt" \
        "$ci/llvmpipe-skips.txt" "mesa-$v/.gitlab-ci/all-skips.txt"
    cp "$WORK/mesa-ci/$ci/"llvmpipe-{fails,flakes,skips}.txt "$e/"
    cp "$WORK/mesa-ci/mesa-$v/.gitlab-ci/all-skips.txt" "$e/all-skips.txt"
    rm -rf "$WORK/mesa-ci"
    touch "$e/mesa-$v"
}

do_run() {
    local profile=${1:-$PROFILE} p=$PIGLIT r excludes f line
    r=$WORK/results/$profile
    do_expectations
    excludes=()
    for f in llvmpipe-skips.txt all-skips.txt; do
        while IFS= read -r line; do
            case "$line" in ''|'#'*) continue;; esac
            excludes+=(-x "$line")
        done < "$WORK/expectations/$f"
    done
    rm -rf "$r"
    mkdir -p "$WORK/results"
    log "piglit: running $profile with $GALLIUM_DRIVER ($JOBS jobs, ${TIMEOUT}s timeout) into $r"
    # results go to the log; the summary is in "compare"
    local start=$SECONDS
    # PIGLIT_NO_FAST_SKIP: piglit's runner pre-filters tests with wflinfo (waffle), which has no
    # OSMesa backend; without it, every test with a GL or GLSL version requirement would be skipped
    # as needing more than "0.0". Each test then checks its own requirements when it runs.
    (cd "$p" && PIGLIT_NO_FAST_SKIP=1 "$PYTHON" ./piglit run -p osmesa -j "$JOBS" --timeout "$TIMEOUT" \
        -l verbose "${excludes[@]}" "$profile" "$(win "$r")") > "$WORK/results/$profile.log" 2>&1 \
        || { tail -n 30 "$WORK/results/$profile.log"; die "piglit run failed, see $WORK/results/$profile.log"; }
    log "piglit: $profile ran in $((SECONDS - start)) s"
}

# this platform, as in the expectation file names: linux-x86_64, linux-aarch64, macos-aarch64,
# windows-x86_64, windows-aarch64
platform() {
    local arch
    case "$(uname -m)" in arm64|aarch64) arch=aarch64;; *) arch=$(uname -m);; esac
    case "$osname" in
    Darwin) echo "macos-$arch";;
    Windows)
        case "${MSVC_ARCH:-${VSCMD_ARG_TGT_ARCH:-x64}}" in
        arm64|aarch64) echo windows-aarch64;;
        *) echo windows-x86_64;;
        esac;;
    *) echo "linux-$arch";;
    esac
}

do_compare() {
    local profile=${1:-$PROFILE} e args f suffix plat minpass
    e=$WORK/expectations
    plat=$(platform)
    args=(--fails "$e/llvmpipe-fails.txt" --flakes "$e/llvmpipe-flakes.txt"
          --skips "$e/llvmpipe-skips.txt" --skips "$e/all-skips.txt")
    # ours: failures with OSMesa that Mesa's CI (with a window system, on x86_64 Linux) doesn't
    # have, in general (osmesa-fails.txt) and per architecture, OS or platform
    # (osmesa-fails-<arch>.txt, -<os>.txt, -<os>-<arch>.txt, e.g. -linux-aarch64.txt); an entry that no longer fails as
    # listed (passes, skips, or fails as Mesa expects) is an error
    for suffix in "" "-${plat#*-}" "-${plat%%-*}" "-$plat"; do
        f=$patchdir/osmesa-fails$suffix.txt
        [ ! -f "$f" ] || args+=(--ours "$f")
    done
    if command -v spirv-as >/dev/null; then
        log "piglit: spirv-as found, the SPIR-V tests are expected to pass"
    else
        log "piglit: spirv-as not found, the SPIR-V tests are expected to fail (osmesa-fails-nospirv.txt)"
        args+=(--ours "$patchdir/osmesa-fails-nospirv.txt")
    fi
    # tests that pass: fewer means tests skip or don't run instead of passing (osmesa-passes.txt)
    minpass=$(awk -v p="$profile" -v t="$plat" '$1 == p && $2 == t {print $3}' \
        "$patchdir/osmesa-passes.txt")
    if [ -n "$minpass" ]; then
        args+=(--min-pass "$minpass")
    else
        log "piglit: no minimum number of passing tests for $profile on $plat (osmesa-passes.txt)"
    fi
    if [ "$osname" = Windows ]; then
        local i
        for i in "${!args[@]}"; do case "${args[$i]}" in /*) args[i]=$(win "${args[$i]}");; esac; done
    fi
    "$PYTHON" -I "$(win "$repo/release/piglit-compare.py")" "$(win "$WORK/results/$profile")" "${args[@]}" \
        --list-out "$(win "$WORK/results/$profile.txt")"
}

do_local() {
    [ $# -ge 1 ] || usage
    local a=$1; shift
    local container=${CONTAINER:-podman} image=${IMAGE:-docker.io/library/rockylinux:9}
    local platform=${PLATFORM:-} host
    case "$(uname -m)" in arm64|aarch64) host=linux/arm64;; *) host=linux/amd64;; esac
    platform=${platform:-$host}
    case "$WORK" in "$HOME"/Documents*) die "WORK must not be in ~/Documents";; esac
    [ -f "$a" ] || die "$a not found (a release archive, osmesa-install-*-linux-*.tar.xz)"
    command -v "$container" >/dev/null || die "$container not found"
    mkdir -p "$WORK/src" "$WORK/out"
    WORK=$(cd "$WORK" && pwd -P) # e.g. /private/tmp/...: podman machine shares /private, not /tmp
    cp "$a" "$WORK/out/"
    # the sources: this checkout's release/ and patches/ (uncommitted changes included)
    rm -rf "$WORK/src" && mkdir -p "$WORK/src"
    cp -R "$repo/release" "$repo/patches" "$WORK/src/"
    log "piglit in a $image container ($platform; log: $WORK/out/piglit.log)"
    # label=disable: SELinux hosts would deny access to the shared directory
    # shellcheck disable=SC2016 # expanded in the container
    "$container" run --rm --platform "$platform" --security-opt label=disable \
        --cpus "${CPUS:-4}" --memory "${MEMORY_GB:-6}g" -v "$WORK:/host" \
        -e PIGLIT_MESA="$MESA_VERSION" \
        -e MKJOBS="$MKJOBS" -e JOBS="$JOBS" -e TIMEOUT="$TIMEOUT" -e GALLIUM_DRIVER="$GALLIUM_DRIVER" \
        -e ARCHIVE="/host/out/$(basename "$a")" -e PROFILES="$*" \
        "$image" bash -c '
            set -eu
            cp -R /host/src /root/w && cd /root/w
            bash release/piglit.sh deps > /root/deps.log 2>&1 || { tail -n 30 /root/deps.log; exit 1; }
            status=0
            WORK=/root/piglit-work bash release/piglit.sh all "$ARCHIVE" $PROFILES || status=$?
            mkdir -p /host/out/results
            cp -R /root/piglit-work/results/. /host/out/results/
            cp /root/piglit-work/piglit-build.log /host/out/ 2>/dev/null || true
            exit $status' > "$WORK/out/piglit.log" 2>&1 \
        || { tail -n 60 "$WORK/out/piglit.log"; die "piglit failed, see $WORK/out/piglit.log"; }
    tail -n 30 "$WORK/out/piglit.log"
}

if [ "$stage" = local ]; then WORK=${WORK:-/tmp/osmesa-piglit-local}
elif [ "$osname" = Windows ]; then WORK=${WORK:-/tmp/piglit-work} # (/root is in Git's directory)
else WORK=${WORK:-/root/piglit-work}; fi
PIGLIT=$WORK/piglit
case "$stage" in
deps) do_deps;;
fetch) do_fetch;;
build) do_build "$@";;
expectations) do_expectations;;
run) do_run "$@";;
compare) do_compare "$@";;
all)
    [ $# -ge 1 ] || usage
    a=$1; shift
    [ $# -ge 1 ] || set -- "$PROFILE"
    do_fetch
    do_build "$a"
    status=0
    for profile in "$@"; do
        do_run "$profile"
        do_compare "$profile" || status=1
    done
    exit $status;;
local) do_local "$@";;
*)
    die "unknown stage $stage";;
esac
