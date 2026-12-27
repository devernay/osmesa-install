#!/bin/bash

# environment variables used by this script:
# - OSMESA_PREFIX: where to install osmesa (must exist and be writable, /opt/osmesa by default)
# - LLVM_PREFIX: where llvm is / should be installed (/opt/llvm by default)
# - LLVM_BUILD: whether to build LLVM (0/1/auto, auto by default: use the LLVM in LLVM_PREFIX if it
#   is suitable for this Mesa version and, if LLVM_VERSION is set, of that version (else it is
#   rebuilt there), build it if there is no LLVM in LLVM_PREFIX, and stop with an error if there is
#   an unsuitable one, which is only replaced with LLVM_BUILD=1)
# - LLVM_SYSTEM: with LLVM_BUILD=auto, if LLVM_PREFIX has no suitable LLVM, use the newest suitable
#   LLVM installed by MacPorts, Homebrew, or the system (0/1, 0 by default). LLVM is still linked
#   statically, but the result depends on that LLVM's dependencies (e.g. libzstd, libxml2) and
#   minimum macOS version, so it is not suitable for redistribution.
# - OSMESA_VERSION: Mesa version (25.0.7, the last Mesa with OSMesa, by default: built with meson, it
#   needs meson, ninja and a python3 (PYTHON) with the mako, yaml and packaging modules; 18.3.6 for the
#   autoconf build, and the default on macOS before 10.12, where Mesa 25 was never tested; 26.3.1, opt-in:
#   Mesa 25.1 removed OSMesa, which is put back from patches/mesa-26.3.1, and it needs meson 1.5.0 or later;
#   main, unsupported, for tracking: a snapshot of Mesa's main branch, with the patches of 26.3.1)
# - SILENT_LOG: redirect output and error to a log file next to this script (osmesa-install.log, or
#   osmesa-install_N.log if it exists) (0/1, 0 by default)
# - BUILD_OSMESA: build and install OSMesa (0/1, 1 by default)
# - BUILD_GLU: build and install GLU (0/1, 1 by default)
# - BUILD_OSDEMO: try to compile and run osdemo (0/1, 1 by default)
# - MANGLED: build a mangled OSMesa and GLU (function names start with mgl instead of gl) (0/1, 1 by default)
# - SHARED: build shared OSMesa libraries (0/1, 0 by default)
# - WGL: also keep Mesa's WGL opengl32.dll and libgallium_wgl.dll in OSMESA_PREFIX/bin, a software
#   OpenGL that replaces the system's opengl32.dll (0/1, 0 by default; MSYS2 meson builds, with
#   MANGLED=0, since a mangled opengl32.dll exports mgl* names)
# - OSMESA_DRIVER: 1: classic swrast (Mesa < 21), 2: softpipe, 3: llvmpipe, 4: swr (Mesa < 22, not
#   on macOS; 4 means llvmpipe on macOS and with Mesa 22 and later) (4 by default, see osmesadriver below)
# - LLVM_VERSION: the LLVM to build (19.1.7 for Mesa 19 and later, 6.0.1 for older Mesa by default)
# - DEBUG: build with -g instead of -O3, and debug builds of LLVM and Mesa (0/1, 0 by default)
# - MKJOBS: number of parallel make and ninja jobs (4 by default)
# - PYTHON: the python3 of the meson builds, with the mako, yaml and packaging modules (python3 in
#   PATH by default); Mesa's configure (Mesa 18 and earlier) ignores it unless it is Python 2
# - CC, CXX: the C and C++ compilers (gcc and g++ by default; on macOS, they are replaced by clang
#   and clang++ with Xcode 4.2 or later, and by MacPorts' clang-mp-9.0 before macOS 10.12)
# - OSDEMO_LD: the C++ driver that links the osdemos ($CXX by default; clang++-mp-9.0
#   -stdlib=libc++ before macOS 10.12)
# - MACOSX_DEPLOYMENT_TARGET, SDKROOT: the minimum macOS version and the SDK (SDKROOT: from
#   xcrun --show-sdk-path on macOS 10.12 and later by default)
# - CFLAGS, CXXFLAGS: the compiler flags (CFLAGS: -O3, or -g with DEBUG=1, if unset; CXXFLAGS:
#   CFLAGS if unset); LDFLAGS: extra linker flags
# - PKG_CONFIG_PATH: also searched by the meson build of Mesa and by GLU's configure
# - INTERACTIVE: show the build options and ask for confirmation before building (0/1, 0 by default)

set -e # Exit immediately if a command exits with a non-zero status
set -u # Treat unset variables as an error when substituting.
#set -x # Print commands and their arguments as they are executed.

# prefix to the osmesa installation
osmesaprefix="${OSMESA_PREFIX:-/opt/osmesa}"
# mesa version
# (Darwin 16 is macOS 10.12: older macOS keeps the tested Mesa 18.3.6 autoconf build by default)
defaultmesaversion=25.0.7
if [ "$(uname)" = Darwin ] && [ "$(uname -r | awk -F . '{print $1}')" -lt 16 ]; then
    defaultmesaversion=18.3.6
fi
mesaversion="${OSMESA_VERSION:-$defaultmesaversion}"
# OSMESA_VERSION=main: Mesa's main branch (unsupported, it shows what the next release needs), built
# with the patches and the OSMesa frontend of the newest release in patches/ (mesamainbase), except
# the files that patches/mesa-main has, which replace theirs. version_gt counts main as newer than
# every release, and mesamajor is the major version for the numeric tests.
mesamainbase=26.3.1
mesamajor=${mesaversion%%.*}
if [ "$mesaversion" = main ]; then
    mesamajor=9999
fi
# mesa-demos version
demoversion=8.4.0
# glu version
gluversion=9.0.1 # 9.0.2 doesn't support mangled GL, but supports building with meson
# set debug to 1 to compile a version with debugging symbols
debug=${DEBUG:-0}
# set clean to 1 to clean the source directories first (recommended)
clean=1
# number of parallel make jobs, set to 4 by default
mkjobs="${MKJOBS:-4}"
# set osmesadriver to:
# - 1 to use "classic" osmesa rasterizer instead of the Gallium driver
# - 2 to use the "softpipe" Gallium driver
# - 3 to use the "llvmpipe" Gallium driver (also includes the softpipe driver, which can
#     be selected at run-time by setting the environment variable GALLIUM_DRIVER to "softpipe")
# - 4 to use the "swr" Gallium driver (also includes the softpipe driver, which can
#     be selected at run-time by setting the environment variable GALLIUM_DRIVER to "softpipe")
#   swr only exists in Mesa < 22 and not on macOS: 4 means llvmpipe there (e.g. for Mesa 25.0.7)
osmesadriver=${OSMESA_DRIVER:-4}
# do we want a mangled mesa + GLU ?
mangled="${MANGLED:-1}"
# do we want to build shared libs?
shared="${SHARED:-0}"
# do we keep Mesa's WGL opengl32.dll (MSYS2)?
wgl="${WGL:-0}"
# the prefix to the LLVM installation
llvmprefix="${LLVM_PREFIX:-/opt/llvm}"
# do we want to build the proper LLVM static libraries too? or are they already installed ?
buildllvm="${LLVM_BUILD:-auto}"
# Mesa 19 and later (meson build) need LLVM 15 or later, Mesa 18 and earlier need LLVM 14 or earlier
if [ "$mesamajor" -ge 19 ]; then
    # LLVM 19 is the version used by Mesa 25.0's CI (LLVM 15.0.7 to 23.1.4 were tested here)
    llvmversion="${LLVM_VERSION:-19.1.7}"
else
    llvmversion="${LLVM_VERSION:-6.0.1}"
fi
# Mesa versions where OSMesa is built with meson
mesonbuild=0
if [ "$mesamajor" -ge 19 ]; then
    mesonbuild=1
fi
# redirect output and error to log file; exit script on error.
silentlogging="${SILENT_LOG:-0}"
buildosmesa="${BUILD_OSMESA:-1}"
buildglu="${BUILD_GLU:-1}"
buildosdemo="${BUILD_OSDEMO:-1}"
interactive="${INTERACTIVE:-0}"
osname=$(uname)
# 1 when Mesa is built with its on-disk shader cache (zlib): meson builds, except on Windows, where
# Mesa 25.0.7 refuses it (see the meson options below)
shadercache=0
if [ "$mesonbuild" = 1 ]; then
    case "$osname" in
        Msys*|MSYS*|MINGW*) ;;
        *) shadercache=1;;
    esac
fi
# This script
scriptdir=$(cd "$(dirname "$0")"; pwd)
# scriptname is the script name without the suffix (if any)
scriptname=$(basename "$0")
scriptname="${scriptname%.*}"
# Sources are downloaded and built in the current directory: don't do that in the script directory.
if [ "$(pwd)" = "$scriptdir" ]; then
    echo "Error: do not run this script from its own directory. Create a build directory and run it from there:"
    echo "  mkdir build && cd build && bash ../$(basename "$0")"
    exit 1
fi
if [ "$silentlogging" = 1 ]; then
    # Don't overwrite the log of a previous run: use osmesa-install.log, then osmesa-install_1.log, etc.
    logfile="$scriptdir/$scriptname.log"
    i=1
    while [ -e "$logfile" ]; do
        logfile="$scriptdir/${scriptname}_$i.log"
        i=$((i + 1))
    done
    echo "Output is redirected to $logfile"
    if [ "$interactive" = 1 ]; then
        echo "Note: INTERACTIVE is ignored with SILENT_LOG=1"
        interactive=0
    fi
    # Exit script on error, redirect output and error to log file. Open log for realtime updates.
    set -e
    exec </dev/null &>"$logfile"
fi

if [ "$debug" = 1 ]; then
    CFLAGS="${CFLAGS:--g}"
else
    CFLAGS="${CFLAGS:--O3}"
fi
CXXFLAGS="${CXXFLAGS:-${CFLAGS}}"

if [ -z "${CC:-}" ]; then
    CC=gcc
fi
if [ -z "${CXX:-}" ]; then
    CXX=g++
fi

if [ "$osname" = Darwin ]; then
    osver=$(uname -r | awk -F . '{print $1}')
    # Possible $osver values:
    # 9: Mac OS X 10.5 Leopard
    # 10: Mac OS X 10.6 Snow Leopard
    # 11: Mac OS X 10.7 Lion
    # 12: OS X 10.8 Mountain Lion
    # 13: OS X 10.9 Mavericks
    # 14: OS X 10.10 Yosemite
    # 15: OS X 10.11 El Capitan
    # 16: macOS 10.12 Sierra
    # 17: macOS 10.13 High Sierra
    # 18: macOS 10.14 Mojave
    # 19: macOS 10.15 Catalina
    # 20: macOS 11 Big Sur
    # 21: macOS 12 Monterey
    # 22: macOS 13 Ventura
    # 23: macOS 14 Sonoma
    
    if [ "$osver" = 10 ]; then
        # On Snow Leopard (10.6), build universal
        archs="-arch i386 -arch x86_64"
        CFLAGS="$CFLAGS $archs"
        CXXFLAGS="$CXXFLAGS $archs"
    fi
    XCODE_VER=$(xcodebuild -version 2>/dev/null | sed -e 's/Xcode //' | head -n 1)
    case "$XCODE_VER" in
        4.2*|[5-9].*|[1-9][0-9].*)
            # clang became the default compiler on Xcode 4.2
            CC=clang
            CXX=clang++
            ;;
    esac

    # Note: the macOS deployment target (used eg for option -mmacosx-version-min=10.<X>) is set
    # in the script from the MACOSX_DEPLOYMENT_TARGET environment variable.
    # To set it from the command-line, use e.g. "env MACOSX_DEPLOYMENT_TARGET=10.8 ../osmesa-install.sh"

    # Similarly, the SDK root can be set using the SDKROOT environment variable, as in
    # "env MACOSX_DEPLOYMENT_TARGET=10.8 SDKROOT=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX10.12.sdk ../osmesa-install.sh"

    if [ "$osmesadriver" = 4 ]; then
        #     "swr" (aka OpenSWR) is not supported on macOS,
        #     https://github.com/OpenSWR/openswr/issues/2
        #     https://github.com/OpenSWR/openswr-mesa/issues/11
        osmesadriver=3
    fi
    # We want at least Xcode 9 (LLVM 4, macOS 10.12) to compile LLVM 4 or 6.
    # On anything older than macOS 10.12, use a stable version of MacPorts clang if there is one;
    # without it, carry on with Xcode's compiler (e.g. gcc and LLVM 3.4.2 on 10.6, or softpipe).
    if [ "$osver" -lt 16 ]; then
        # On Snow Leopard, libc++ is installed by MacPorts (see https://trac.macports.org/wiki/LibcxxOnOlderSystems)
        if [[ $(type -P clang-mp-9.0) ]]; then
            CC=clang-mp-9.0
            CXX=clang++-mp-9.0
            OSDEMO_LD="clang++-mp-9.0 -stdlib=libc++"
        else
            echo "Warning: MacPorts clang 9 was not found, using $CC: LLVM 4 and later may not build."
            echo "Install it with: sudo port install clang-9.0"
        fi
    fi
fi

# On macOS 10.12 and later, if no SDK was given, use the default SDK reported by xcrun, so that the
# SDK used for the build is explicit and is shown in the options below.
if [ "$osname" = Darwin ] && [ "$osver" -ge 16 ] && [ -z "${SDKROOT:-}" ]; then
    SDKROOT=$(xcrun --show-sdk-path 2>/dev/null || true)
    if [ -n "$SDKROOT" ]; then
        export SDKROOT
    else
        unset SDKROOT
    fi
fi

if [ "$mesamajor" -ge 21 ] && [ "$osmesadriver" = 1 ]; then
    echo "Error: the classic osmesa (swrast) driver was removed in Mesa 21.0, use OSMESA_DRIVER=2 (softpipe) or 3 (llvmpipe)"
    exit 1
fi
if [ "$mesamajor" -ge 22 ] && [ "$osmesadriver" = 4 ]; then
    # the swr driver was removed in Mesa 22.0, use llvmpipe (which also includes softpipe)
    osmesadriver=3
fi

# tell curl to continue downloads and follow redirects
# -f: fail on HTTP errors (e.g. 404) instead of saving the error page, so that download tries the
# next URL; --connect-timeout: a server that doesn't answer costs 30 s, not 2 minutes. No --retry:
# with it, curl 8.14 (macOS's) exits with 0 on an HTTP error, so download would stop at a 404.
curlopts="-f -L -C - --connect-timeout 30"
# download FILE URL...: download FILE from the first URL that works, through FILE.part, so that an
# interrupted download leaves no truncated FILE for the next run to use (that run resumes FILE.part).
# A failed try deletes FILE.part (a server that can't resume would fail on it again); if every URL
# fails, they are all tried once more a minute later, for a server that is briefly unreachable.
download() {
    local file="$1" pass url
    shift
    for pass in 1 2; do
        [ "$pass" = 1 ] || { echo "* trying again in 60 s..."; sleep 60; }
        for url in "$@"; do
            if curl $curlopts -o "$file.part" "$url"; then
                mv "$file.part" "$file"
                return 0
            fi
            rm -f "$file.part"
        done
    done
    echo "Error: could not download $file"
    return 1
}
srcdir="$scriptdir"
# the build directory: where the script is run. Each stage cds to it first instead of relying on
# where the previous stage left the shell, since stages can be turned off with BUILD_*
builddir=$(pwd)

echo "Mesa build options:"
if [ "$debug" = 1 ]; then
    echo "- debug"
else
    echo "- release, non-debug"
fi
if [ "$mangled" = 1 ]; then
    echo "- mangled (all function names start with mgl instead of gl)"
else
    echo "- non-mangled"
fi

if [ "$osmesadriver" = 1 ]; then
    echo "- classic osmesa software renderer"
elif [ "$osmesadriver" = 2 ]; then
    echo "- softpipe Gallium renderer"
elif [ "$osmesadriver" = 3 ]; then
    echo "- llvmpipe Gallium renderer"
    if [ "$buildllvm" = 1 ]; then
        echo "- also build and install LLVM $llvmversion in $llvmprefix"
    fi
elif [ "$osmesadriver" = 4 ]; then
    echo "- swr Gallium renderer"
    if [ "$buildllvm" = 1 ]; then
        echo "- also build and install LLVM $llvmversion in $llvmprefix"
    fi
else
    echo "Error: osmesadriver must be 1, 2, 3 or 4"
    exit 1
fi
# only the stages that run have a source tree to clean
if [ "$clean" = 1 ] && { [ "$buildosmesa" = 1 ] || [ "$buildglu" = 1 ] || [ "$buildosdemo" = 1 ] || [ "$buildllvm" != 0 ]; }; then
    echo "- clean sources"
fi

if [ -n "${MACOSX_DEPLOYMENT_TARGET+x}" ]; then
    echo "- compile for deployment on macOS $MACOSX_DEPLOYMENT_TARGET (mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET)"
fi
if [ -n "${SDKROOT+x}" ]; then
    echo "- OSX SDK root is $SDKROOT"
fi
# tool versions, useful when reading a build log
echo "- CC: $CC ($($CC --version 2>/dev/null | head -n 1 || true))"
echo "- CXX: $CXX ($($CXX --version 2>/dev/null | head -n 1 || true))"
for tool in cmake autoconf automake python scons; do
    if [ -n "$(type -P $tool)" ]; then
        echo "- $tool: $($tool --version 2>&1 | head -n 1 || true)"
    fi
done

if [ "$interactive" = 1 ]; then
    read -r -p "Continue with these options? [Y/n] " answer || answer=n
    case "$answer" in
        n*|N*)
            echo "Exiting."
            exit 0
            ;;
    esac
fi

# elapsed time per stage (SECONDS is the number of seconds since the script started)
function print_elapsed() {
    local seconds=$((SECONDS - $2))
    echo "* $1 took $((seconds / 60))min $((seconds % 60))s"
}

# see https://stackoverflow.com/a/24067243
sort=sort
if [ "$osname" = Darwin ] && [ "$osver" -le 10 ]; then
    sort=gsort
fi
function version_gt() {
    # Mesa's main branch (OSMESA_VERSION=main) is newer than every release
    if [ "$2" = main ]; then return 1; fi
    if [ "$1" = main ]; then return 0; fi
    test "$(printf '%s\n' "$@" | $sort -V | head -n 1)" != "$1";
}

# On MacPorts, building Mesa requires the following packages:
# sudo port install xorg-glproto xorg-libXext xorg-libXdamage xorg-libXfixes xorg-libxcb

# On macOS, Mesa's configure is run with SED=gsed (GNU sed), check for it early (before building LLVM)
if [ "$osname" = Darwin ] && [ "$buildosmesa" = 1 ] && [ "$mesonbuild" = 0 ] && [ -z "$(type -P gsed)" ]; then
    echo "Error: GNU sed (gsed) is required to build Mesa on macOS."
    echo "Install it with \"sudo port install gsed\" (MacPorts) or \"brew install gnu-sed\" (Homebrew)."
    exit 1
fi

# Meson builds (Mesa 19 and later) need meson, ninja, and python3 with the mako, yaml and packaging modules
pythonbin="${PYTHON:-$(type -P python3 || true)}"
if [ "$buildosmesa" = 1 ] && [ "$mesonbuild" = 1 ]; then
    case "$osname" in
        Msys*|MSYS*|MINGW*)
            if [ "$shared" = 1 ]; then
                echo "Error: SHARED=1 is not supported yet with Mesa $mesaversion on Windows (use the static library)"
                exit 1
            fi
            if [ "$wgl" = 1 ] && [ "$mangled" = 1 ]; then
                echo "Error: WGL=1 needs MANGLED=0 (a mangled opengl32.dll exports mgl* names)"
                exit 1
            fi
            ;;
        *)
            if [ "$wgl" = 1 ]; then
                echo "Error: WGL=1 is only for MSYS2 builds (Mesa's WGL opengl32.dll)"
                exit 1
            fi
            ;;
    esac
    for tool in meson ninja; do
        if [ -z "$(type -P $tool)" ]; then
            echo "Error: $tool is required to build Mesa $mesaversion (e.g. \"sudo port install meson ninja\" or \"brew install meson ninja\")"
            exit 1
        fi
    done
    # Mesa 25.1 and later need meson 1.5.0 or later
    if version_gt "$mesaversion" 25.0.99 && version_gt 1.5.0 "$(meson --version)"; then
        echo "Error: Mesa $mesaversion needs meson 1.5.0 or later (found meson $(meson --version))"
        exit 1
    fi
    if [ -z "$pythonbin" ] || ! "$pythonbin" -c "import mako, yaml, packaging" 2>/dev/null; then
        echo "Error: python3 with the mako, yaml and packaging modules is required to build Mesa $mesaversion."
        echo "Install them (e.g. \"python3 -m pip install mako pyyaml packaging\"), or set PYTHON to a python3 that has them."
        exit 1
    fi
fi

# nativepath PATH: on MSYS2, convert an MSYS path (/mingw64/..., /home/...) to a Windows path
# (C:/msys64/...) for native Windows programs like meson; elsewhere, print PATH unchanged.
function nativepath() {
    if [ -n "$(type -P cygpath)" ]; then
        cygpath -m "$1"
    else
        echo "$1"
    fi
}

# cxx_runtime: print the linker flag of the C++ runtime that the static libraries need: libc++ on
# macOS and with MSYS2's clang (CLANG* systems, e.g. CLANGARM64), as in release/package.sh;
# libstdc++ elsewhere.
function cxx_runtime() {
    case "$osname:${MSYSTEM:-}" in
        Darwin:*|*:CLANG*) echo "-lc++";;
        *) echo "-lstdc++";;
    esac
}

# llvm_problems LLVM_CONFIG: print why this LLVM can't be used to build this Mesa version, and return 1,
# or return 0 if it can be used.
function llvm_problems() {
    local cfg="$1"
    local v
    if [ ! -x "$cfg" ]; then
        echo "$cfg does not exist"
        return 1
    fi
    v=$("$cfg" --version)
    if [ "$mesonbuild" = 1 ]; then
        if version_gt 15.0.0 "$v"; then
            echo "LLVM $v is too old for Mesa $mesaversion (LLVM 15 or later is required)"
            return 1
        fi
    elif version_gt "$v" 14.99; then
        echo "LLVM $v is too new for Mesa $mesaversion (LLVM 15 and later don't work with Mesa 18 and earlier)"
        return 1
    fi
    if "$cfg" --help 2>&1 | grep -q has-rtti && [ "$("$cfg" --has-rtti)" != YES ]; then
        echo "LLVM $v in $("$cfg" --prefix) was built without RTTI"
        return 1
    fi
    if "$cfg" --help 2>&1 | grep -q link-static && ! "$cfg" --link-static --libs core >/dev/null 2>&1; then
        echo "LLVM $v in $("$cfg" --prefix) has no static libraries"
        return 1
    fi
    return 0
}

# find_system_llvm: print the llvm-config of the newest suitable LLVM installed by MacPorts, Homebrew or
# the system, and return 1 if there is none.
function find_system_llvm() {
    local cfg best= bestversion= minos
    for cfg in /opt/local/libexec/llvm-*/bin/llvm-config /opt/homebrew/opt/llvm*/bin/llvm-config \
               /usr/local/opt/llvm*/bin/llvm-config /usr/lib/llvm-*/bin/llvm-config \
               $(type -P llvm-config || true); do
        [ -x "$cfg" ] || continue
        llvm_problems "$cfg" >/dev/null || continue
        if [ "$osname" = Darwin ] && [ -n "${MACOSX_DEPLOYMENT_TARGET:-}" ]; then
            # skip LLVMs built for a newer macOS than the deployment target
            minos=$(otool -l "$("$cfg" --libdir)/libLLVMSupport.a" 2>/dev/null | awk '/minos/ {print $2; exit}')
            if [ -n "$minos" ] && version_gt "$minos" "$MACOSX_DEPLOYMENT_TARGET"; then
                continue
            fi
        fi
        if [ -z "$best" ] || version_gt "$("$cfg" --version)" "$bestversion"; then
            best="$cfg"
            bestversion=$("$cfg" --version)
        fi
    done
    [ -n "$best" ] || return 1
    echo "$best"
}

# Linker flags to find the dependencies of the LLVM libraries (e.g. libzstd from MacPorts or Homebrew)
llvmdepldflags=
# llvm_dep_ldflags LLVM_PREFIX: for the LLVM of MacPorts or Homebrew, the -L of the directory of its
# dependencies (libzstd, libxml2), which llvm-config --system-libs lists without it
function llvm_dep_ldflags() {
    case "$1" in
        /opt/local/libexec/llvm-*) echo "-L/opt/local/lib";;
        /opt/homebrew/opt/llvm*|/opt/homebrew/Cellar/llvm*) echo "-L/opt/homebrew/lib";;
        /usr/local/opt/llvm*|/usr/local/Cellar/llvm*) echo "-L/usr/local/lib";;
    esac
}

llvmlibs=
if [ ! -d "$osmesaprefix" ] || [ ! -w "$osmesaprefix" ]; then
    echo "Error: $osmesaprefix does not exist or is not user-writable, please create $osmesaprefix and make it user-writable"
    exit 1
fi
if [ "$osmesadriver" = 3 ] || [ "$osmesadriver" = 4 ]; then
    # see also https://wiki.qt.io/Cross_compiling_Mesa_for_Windows
    if [ "$buildllvm" = auto ]; then
        case "$osname" in
            Msys*|MSYS*|MINGW*) llvmconfigbinary="$llvmprefix/bin/llvm-config.exe";;
            *) llvmconfigbinary="$llvmprefix/bin/llvm-config";;
        esac
        if llvmproblem=$(llvm_problems "$llvmconfigbinary"); then
            if [ -n "${LLVM_VERSION:-}" ] && [ "$("$llvmconfigbinary" --version)" != "$LLVM_VERSION" ]; then
                echo "* LLVM $("$llvmconfigbinary" --version) in $llvmprefix is not the requested version $LLVM_VERSION: building LLVM $llvmversion"
                buildllvm=1
            else
                echo "* using LLVM $("$llvmconfigbinary" --version) from $llvmprefix"
                buildllvm=0
            fi
        elif [ "${LLVM_SYSTEM:-0}" = 1 ] && systemllvm=$(find_system_llvm); then
            llvmconfigbinary="$systemllvm"
            llvmprefix=$("$llvmconfigbinary" --prefix)
            buildllvm=0
            case "$llvmprefix" in
                /opt/local/*) llvmdepldflags="-L/opt/local/lib";;
                /opt/homebrew/*) llvmdepldflags="-L/opt/homebrew/lib";;
                /usr/local/*) llvmdepldflags="-L/usr/local/lib";;
            esac
            echo "* using the installed LLVM $("$llvmconfigbinary" --version) from $llvmprefix (LLVM_SYSTEM=1)"
            echo "  Warning: the result also depends on: $("$llvmconfigbinary" --link-static --system-libs)"
            echo "  It is not suitable for redistribution (use a LLVM built by this script for that)."
        elif [ -e "$llvmconfigbinary" ]; then
            # never overwrite an unsuitable LLVM installation automatically (it may be used by other
            # builds; a suitable one of another version than LLVM_VERSION is rebuilt above)
            echo "Error: $llvmproblem."
            echo "Give the prefix of another LLVM with LLVM_PREFIX, or a new prefix where LLVM $llvmversion will be built"
            echo "(e.g. env LLVM_PREFIX=/opt/llvm-$llvmversion ...), or use LLVM_BUILD=1 to replace the LLVM in $llvmprefix."
            exit 1
        else
            echo "* no LLVM in $llvmprefix: building LLVM $llvmversion there"
            buildllvm=1
        fi
    fi
    # an existing LLVM given with LLVM_PREFIX (LLVM_SYSTEM=1 sets llvmdepldflags above)
    if [ "$buildllvm" = 0 ] && [ -z "$llvmdepldflags" ]; then
        llvmdepldflags=$(llvm_dep_ldflags "$llvmprefix")
    fi
    if [ "$buildllvm" = 1 ]; then
        if [ ! -d "$llvmprefix" ] || [ ! -w "$llvmprefix" ]; then
            echo "Error: $llvmprefix does not exist or is not user-writable, please create $llvmprefix and make it user-writable"
            exit 1
        fi
        # LLVM must be compiled with RTTI, see https://bugs.freedesktop.org/show_bug.cgi?id=90032
        llvmtopdir=$(pwd)
        # LLVM 15 and later can't be built from the llvm-X.src tarball alone (it needs the separate
        # cmake modules): use the llvm-project tarball.
        llvmproject=0
        if version_gt "$llvmversion" 14.99; then
            llvmproject=1
        fi
        if [ "$clean" = 1 ]; then
            rm -rf llvm-${llvmversion}.src llvm-project-${llvmversion}.src
        fi

        archsuffix=xz
        xzcat=xzcat
        if [ $llvmversion = 3.4.2 ]; then
            archsuffix=gz
            xzcat="gzip -dc"
        fi
        # From Yosemite (14) gunzip can decompress xz files - but only if containing a tar archive.
        #if [ "$osname" = Darwin ] && [ "$osver" -ge 14 ]; then
        #    xzcat="gzip -dc"
        #fi
        if [ "$llvmproject" = 1 ]; then
            if [ ! -f llvm-project-${llvmversion}.src.tar.xz ]; then
                echo "* downloading LLVM ${llvmversion}..."
                download llvm-project-${llvmversion}.src.tar.xz "https://github.com/llvm/llvm-project/releases/download/llvmorg-${llvmversion}/llvm-project-${llvmversion}.src.tar.xz"
            fi
        elif [ ! -f llvm-${llvmversion}.src.tar.$archsuffix ]; then
            echo "* downloading LLVM ${llvmversion}..."
            if version_gt "${llvmversion}" 7.0.0; then
                download llvm-${llvmversion}.src.tar.$archsuffix "https://github.com/llvm/llvm-project/releases/download/llvmorg-${llvmversion}/llvm-${llvmversion}.src.tar.$archsuffix"
            else
                # the llvm.org web server doesn't allow continuing partial downloads
                download llvm-${llvmversion}.src.tar.$archsuffix "http://www.llvm.org/releases/${llvmversion}/llvm-${llvmversion}.src.tar.$archsuffix"
            fi
        fi
        if [ "$llvmproject" = 1 ]; then
            # only extract what is needed to build the LLVM libraries (the other projects are large,
            # and contain symbolic links that tar can't create on Windows)
            $xzcat llvm-project-${llvmversion}.src.tar.xz | tar xf - \
                llvm-project-${llvmversion}.src/llvm llvm-project-${llvmversion}.src/cmake \
                llvm-project-${llvmversion}.src/third-party llvm-project-${llvmversion}.src/LICENSE.TXT
            cd llvm-project-${llvmversion}.src/llvm
        else
            $xzcat llvm-${llvmversion}.src.tar.$archsuffix | tar xf -
            cd llvm-${llvmversion}.src
        fi
        echo "* building LLVM..."
        llvmstart=$SECONDS
        cmake_archflags=
        if [ $llvmversion = 3.4.2 ] && [ "$osname" = Darwin ] && [ "$osver" = 10 ]; then
            if [ "$debug" = 1 ]; then
                debugopts="--disable-optimized --enable-debug-symbols --enable-debug-runtime --enable-assertions"
            else
                debugopts="--enable-optimized --disable-debug-symbols --disable-debug-runtime --disable-assertions"
            fi
            # On Snow Leopard, build universal
            # and use configure (as macports does)
            # workaround a bug in Apple's shipped gcc driver-driver
            if [ "$CXX" = "g++" ]; then
                echo "static int ___ignoreme;" > tools/llvm-shlib/ignore.c
            fi
            env CC="$CC" CXX="$CXX" REQUIRES_RTTI=1 UNIVERSAL=1 UNIVERSAL_ARCH="i386 x86_64" ./configure --prefix="$llvmprefix" \
                --enable-bindings=none --disable-libffi --disable-shared --enable-static --enable-jit --enable-pic \
                --enable-targets=host --disable-profiling \
                --disable-backtraces \
                --disable-terminfo \
                --disable-zlib \
                $debugopts
            env REQUIRES_RTTI=1 UNIVERSAL=1 UNIVERSAL_ARCH="i386 x86_64" make -j"${mkjobs}" install
            echo "* installing LLVM..."
            env REQUIRES_RTTI=1 UNIVERSAL=1 UNIVERSAL_ARCH="i386 x86_64" make install
        else
            cmakegen="Unix Makefiles" # can be "MSYS Makefiles" on MSYS
            cmake_archflags=""
	    # llvm 4.0.1 patches from:
	    # https://github.com/macports/macports-ports/tree/edc0cff9e8a3b28964a48ae2a4ceddb5e617d906/lang/llvm-4.0
	    # llvm 5.0.2 patches from:
	    # https://github.com/macports/macports-ports/tree/b34bfd6652fad3994effcb1f14486c8ab5431a3b/lang/llvm-5.0
	    # ORC patch to fix building with GCC 8.x, see:
	    # https://bugzilla.redhat.com/show_bug.cgi?id=1540620
        # llvm 6.0.1 patches from:
        # https://github.com/macports/macports-ports/tree/b3959e9bbcef4d6b7adffe779ec116dd832972a9/lang/llvm-6.0
        # + update config.guess to guess aarch64 on M1 Macs
        # llvm 9.0.1 patches from:
        # https://github.com/macports/macports-ports/tree/b3959e9bbcef4d6b7adffe779ec116dd832972a9/lang/llvm-9.0
            llvm_patches="\
	    0001-Fix-return-type-in-ORC-readMem-client-interface.patch \
	    0001-Set-the-Mach-O-CPU-Subtype-to-ppc7400-when-targeting.patch \
	    0002-Define-EXC_MASK_CRASH-and-MACH_EXCEPTION_CODES-if-th.patch \
	    0003-MacPorts-Only-Don-t-embed-the-deployment-target-in-t.patch \
	    0004-Fix-build-issues-pre-Lion-due-to-missing-a-strnlen-d.patch \
	    0005-Dont-build-LibFuzzer-pre-Lion-due-to-missing-__threa.patch \
	    0005-Threading-Only-call-pthread_setname_np-on-SnowLeopar.patch \
        0006-Only-call-setpriority-PRIO_DARWIN_THREAD-0-PRIO_DARW.patch \
        config-guess.patch \
        regex_impl-include-guard.patch \
        sancov-explicit-string.patch \
	    "
            if [ "$osname" = Darwin ] && [ "$osver" = 10 ]; then
                # On Snow Leopard, build universal
                cmake_archflags="$cmake_archflags -DCMAKE_OSX_ARCHITECTURES=i386;x86_64"
                # Proxy for eliminating the dependency on native TLS
                # http://trac.macports.org/ticket/46887
                #cmake_archflags="$cmake_archflags -DLLVM_ENABLE_BACKTRACES=OFF" # flag was added to the common flags below, we don't need backtraces anyway

                # https://llvm.org/bugs/show_bug.cgi?id=25680
                #configure.cxxflags-append -U__STRICT_ANSI__
            fi

            if [ "$osname" = Darwin ]; then
                # Redundant - provided for older compilers that do not pass this option to the linker
                # Address xcode/cmake error: compiler appears to require libatomic, but cannot find it.
                cmake_archflags="$cmake_archflags -DLLVM_ENABLE_LIBCXX=ON"
                if [ "$osver" -ge 12 ]; then
                    # From Mountain Lion onward. We are only building 64bit arch.
                    cmake_archflags="$cmake_archflags -DCMAKE_OSX_ARCHITECTURES=$(uname -m)"
                fi
                # https://cmake.org/cmake/help/v3.0/variable/CMAKE_OSX_DEPLOYMENT_TARGET.html
                if [ -n "${MACOSX_DEPLOYMENT_TARGET+x}" ]; then
                    cmake_archflags="$cmake_archflags -DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET"
                fi
                # https://cmake.org/cmake/help/v3.0/variable/CMAKE_OSX_SYSROOT.html
                if [ -n "${SDKROOT+x}" ]; then
                    cmake_archflags="$cmake_archflags -DCMAKE_OSX_SYSROOT=$SDKROOT"
                fi
            fi

            case "$osname" in
                 Msys*|MSYS*|MINGW*)
                     cmakegen="MSYS Makefiles"
                     #cmake_archflags="-DLLVM_ENABLE_CXX1Y=ON" # is that really what we want???????
                     cmake_archflags="-DLLVM_USE_CRT_DEBUG=MTd -DLLVM_USE_CRT_RELEASE=MT"
                     # With "MSYS Makefiles", LLVM's host triple comes from config.guess, run by
                     # MSYS2's shell, which is x86_64 (emulated) on Windows ARM64: LLVM would then
                     # only have the X86 target, and llvmpipe would JIT x86 code and crash
                     if [ "${MSYSTEM_CARCH:-}" = aarch64 ]; then
                         cmake_archflags="$cmake_archflags -DLLVM_HOST_TRIPLE=aarch64-w64-windows-gnu"
                     fi
                     llvm_patches="msys2_add_pi.patch"
                     ;;
            esac

            for i in $llvm_patches; do
                if [ -f "$srcdir"/patches/llvm-$llvmversion/$i ]; then
                    echo "* applying patch $i"
                    patch -p1 -d . < "$srcdir"/patches/llvm-$llvmversion/$i
                fi
            done
            llvm_new_cmake_flags=
            if [ "$llvmproject" = 1 ]; then
                # only build the libraries (and llvm-config), without optional dependencies,
                # so that programs linking LLVM statically only depend on system libraries
                llvm_new_cmake_flags="-DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_BUILD_TOOLS=OFF"
            fi
            mkdir build
            cd build
            if [ "$debug" = 1 ]; then
                debugopts="-DCMAKE_BUILD_TYPE=Debug -DLLVM_ENABLE_ASSERTIONS=ON -DLLVM_INCLUDE_TESTS=ON -DLLVM_INCLUDE_EXAMPLES=ON"
            else
                debugopts="-DCMAKE_BUILD_TYPE=Release -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF"
            fi

            env CC="$CC" CXX="$CXX" REQUIRES_RTTI=1 cmake -G "$cmakegen" .. -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_INSTALL_PREFIX="$(nativepath "${llvmprefix}")" \
                -DLLVM_TARGETS_TO_BUILD="host" \
                -DLLVM_ENABLE_RTTI=ON \
                -DLLVM_REQUIRES_RTTI=ON \
                -DBUILD_SHARED_LIBS=OFF \
                -DBUILD_STATIC_LIBS=ON \
                -DLLVM_ENABLE_FFI=OFF \
                -DLLVM_BINDINGS_LIST=none \
                -DLLVM_ENABLE_PEDANTIC=OFF \
                -DLLVM_INCLUDE_TESTS=OFF \
                -DLLVM_ENABLE_BACKTRACES=OFF \
                -DLLVM_ENABLE_TERMINFO=OFF \
                -DLLVM_ENABLE_ZLIB=OFF \
                $llvm_new_cmake_flags \
                $debugopts $cmake_archflags
            env REQUIRES_RTTI=1 make -j"${mkjobs}"
            echo "* installing LLVM..."
            env REQUIRES_RTTI=1 make install
            if [ "$llvmproject" = 1 ]; then
                # tools are not built (LLVM_BUILD_TOOLS=OFF), except llvm-config, which Mesa needs
                env REQUIRES_RTTI=1 make -j"${mkjobs}" llvm-config
                mkdir -p "$llvmprefix/bin"
                cp bin/llvm-config* "$llvmprefix/bin/" # llvm-config.exe on Windows
            fi
            cd ..
        fi
        cd "$llvmtopdir"
        print_elapsed "LLVM build" $llvmstart
    fi
    llvmconfigbinary=
    case "$osname" in
        Msys*|MSYS*|MINGW*)
            llvmconfigbinary="$llvmprefix/bin/llvm-config.exe"
            ;;
        *)
            llvmconfigbinary="$llvmprefix/bin/llvm-config"
            ;;
    esac
    # Check if llvm installed
    if [ ! -x "$llvmconfigbinary" ]; then
        # could not find installation.
        if [ "$buildllvm" = 0 ]; then
            # advise user to turn on automatic download, build and install option
            echo "Error: $llvmconfigbinary does not exist, set environment variable LLVM_BUILD to 1 to automatically download and install llvm, as in:"
            echo "  env LLVM_BUILD=1 $0"
            echo "Or alternatively give the path to an existing LLVM installation as in:"
            echo "  env LLVM_PREFIX=/opt/local/libexec/llvm-6.0 $0"
        else
            echo "Error: $llvmconfigbinary does not exist, please install LLVM with RTTI support in $llvmprefix"
            echo " download the LLVM sources from llvm.org, and configure it with:"
            echo " env CC=$CC CXX=$CXX cmake .. -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$llvmprefix -DBUILD_SHARED_LIBS=OFF -DLLVM_ENABLE_RTTI=1 -DLLVM_REQUIRES_RTTI=1 -DLLVM_ENABLE_PEDANTIC=0 $cmake_archflags"
            echo " env REQUIRES_RTTI=1 make -j${mkjobs}"
        fi
        exit 1
    elif [ "$mesonbuild" = 1 ]; then
        if ! llvmproblem=$(llvm_problems "$llvmconfigbinary"); then
            echo "Error: $llvmproblem"
            echo "Build a suitable LLVM with LLVM_BUILD=1 (LLVM $llvmversion), or give another LLVM_PREFIX."
            exit 1
        fi
        if version_gt "$("$llvmconfigbinary" --version)" 23.1.4; then
            echo "Warning: LLVM $("$llvmconfigbinary" --version) is newer than the versions tested with Mesa $mesaversion (15.0.7 to 23.1.4)."
        fi
    else
	if version_gt $("$llvmconfigbinary" --version) 6.0.1; then
	    echo "Warning: LLVM version is $($llvmconfigbinary --version), but this script was only tested with versions 3.3 to 6.0.1"
	    echo "LLVM 4.0.1 is the best option for Mesa 17.x."
        echo "LLVM 6.0.1 works with Mesa 18.x."
        echo "LLVM 9.0.1 hangs on osdemo16, at least up to Mesa 18.2.8, but may work with Mesa 18.3.6 and later."
        echo "LLVM 15 and greater will NOT work, because of:"
        echo " - https://discourse.llvm.org/t/rfc-remove-most-constant-expressions/63179/11 (LLVM 15)"
        echo " - https://llvm.org/docs/OpaquePointers.html#frontends (LLVM 16)"
	    echo "Please modify this script and file a github issue if it works with this version."
        if version_gt $("$llvmconfigbinary" --version) 14.99; then
            exit 1
        fi
	    echo "Continuing anyway after 10s."
	    sleep 10
	fi
    fi
    llvmcomponents="engine mcjit"
    case "$(uname -m)" in
    i386*|x86*)
        llvmcomponents="$llvmcomponents x86codegen x86disassembler"
        ;;
    arm64*|aarch64*)
        llvmcomponents="$llvmcomponents aarch64codegen aarch64disassembler"
        ;;
    ppc*|powerpc*)
        llvmcomponents="$llvmcomponents powerpccodegen powerpcdisassembler"
        ;;
    esac
    if [ "$debug" = 1 ]; then
        llvmcomponents="$llvmcomponents mcdisassembler"
    fi
    if [ "$mesonbuild" = 1 ]; then
        # the LLVM components used by Mesa's llvmpipe (see llvm_modules in Mesa's meson.build)
        llvmcomponents="bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes"
        if version_gt "$mesaversion" 25.0.99; then
            # Mesa 26.3.1 adds lto, and all-targets on macOS (lp_build_create_jit_compiler_for_module()
            # initializes every target of LLVM there)
            llvmcomponents="$llvmcomponents lto"
            if [ "$osname" = Darwin ]; then
                llvmcomponents="$llvmcomponents all-targets"
            fi
        fi
        llvmlibs=$("${llvmconfigbinary}" --link-static --ldflags --libs $llvmcomponents)
        llvmlibsadd="$llvmdepldflags $("${llvmconfigbinary}" --link-static --system-libs)"
    else
    llvmlibs=$("${llvmconfigbinary}" --ldflags --libs $llvmcomponents)
    if "${llvmconfigbinary}" --help 2>&1 | grep -q system-libs; then
        llvmlibsadd=$("${llvmconfigbinary}" --system-libs)
    else
        # on old llvm, system libs are in the ldflags
        llvmlibsadd=$("${llvmconfigbinary}" --ldflags)
    fi
    fi
    llvmlibs="$llvmlibs $llvmlibsadd"
fi

# Mesa/LLVM compatibility checks (llvmconfigbinary is only set for the llvmpipe/swr drivers)
if [ -n "${llvmconfigbinary:-}" ]; then
if version_gt $("$llvmconfigbinary" --version) 4.0.1 && version_gt 18.0.0 "$mesaversion"; then
    echo "Building for an unsupported combination of Mesa/LLVM."
    echo "LLVM 4.0.1 is the best option for Mesa 17.x."
    echo "Continuing anyway after 10s."
    sleep 10
fi

if version_gt $("$llvmconfigbinary" --version) 6.0.1 && version_gt 19.0.0 "$mesaversion"; then
    echo "Building for an unsupported combination of Mesa/LLVM."
    echo "LLVM 6.0.1 is the best option for Mesa 18.x."
    echo "LLVM 9.0.1 and later hang when running osdemo16 with Mesa up to 18.2.8."
    echo "LLVM 15 and greater will NOT work, because of:"
    echo " - https://discourse.llvm.org/t/rfc-remove-most-constant-expressions/63179/11 (LLVM 15)"
    echo " - https://llvm.org/docs/OpaquePointers.html#frontends (LLVM 16)"
    echo "Please modify this script and file a github issue if it works with this version."
    if version_gt $("$llvmconfigbinary" --version) 14.99; then
        exit 1
    fi
    echo "Continuing anyway after 10s."
    sleep 10
fi
fi # llvmconfigbinary

cd "$builddir"
# remove the source trees of the stages that run (the others are left as they are)
if [ "$clean" = 1 ]; then
    if [ "$buildosmesa" = 1 ]; then rm -rf "mesa-$mesaversion"; fi
    if [ "$buildglu" = 1 ]; then rm -rf "glu-$gluversion"; fi
    if [ "$buildosdemo" = 1 ]; then rm -rf "mesa-demos-$demoversion"; fi
fi

if [ "$buildosmesa" = 1 ]; then
osmesastart=$SECONDS

archsuffix=xz
xzcat=xzcat
if [ "$mesaversion" = main ]; then
    # a new snapshot at every run (GitLab's archive of the branch, whose pax header has the commit)
    archsuffix=gz
    xzcat="gzip -dc"
    echo "* downloading Mesa main..."
    rm -f "mesa-main.tar.gz" "mesa-main.tar.gz.part"
    download "mesa-main.tar.gz" "https://gitlab.freedesktop.org/mesa/mesa/-/archive/main/mesa-main.tar.gz"
elif [ ! -f "mesa-${mesaversion}.tar.${archsuffix}" ]; then
    echo "* downloading Mesa ${mesaversion}..."
    # ftp.freedesktop.org refuses connections (as of 2026): try archive.mesa3d.org (HTTPS) first,
    # where releases are at the root (23.x and later), in older-versions/X.x/ (14.x to 22.x),
    # or in older-versions/X.x/X.Y.Z/ (13.x and earlier)
    mesaurlroot="https://archive.mesa3d.org/mesa-${mesaversion}.tar.${archsuffix}"
    mesaurlolder="https://archive.mesa3d.org/older-versions/${mesaversion/.*/.x}/mesa-${mesaversion}.tar.${archsuffix}"
    if [ "${mesaversion%%.*}" -ge 23 ]; then
        mesaurl1="$mesaurlroot"
        mesaurl2="$mesaurlolder"
    else
        mesaurl1="$mesaurlolder"
        mesaurl2="$mesaurlroot"
    fi
    download "mesa-${mesaversion}.tar.${archsuffix}" "$mesaurl1" "$mesaurl2" \
        "https://archive.mesa3d.org/older-versions/${mesaversion/.*/.x}/${mesaversion}/mesa-${mesaversion}.tar.${archsuffix}" \
        "ftp://ftp.freedesktop.org/pub/mesa/mesa-${mesaversion}.tar.${archsuffix}" \
        "ftp://ftp.freedesktop.org/pub/mesa/older-versions/${mesaversion/.*/.x}/mesa-${mesaversion}.tar.${archsuffix}" \
        "ftp://ftp.freedesktop.org/pub/mesa/older-versions/${mesaversion/.*/.x}/${mesaversion}/mesa-${mesaversion}.tar.${archsuffix}"
fi
$xzcat "mesa-${mesaversion}.tar.${archsuffix}" | tar xf -
# the version in Mesa's osmesa.pc: for main, Mesa's VERSION file (e.g. 27.0.0-devel)
mesapcversion=$mesaversion
if [ "$mesaversion" = main ]; then
    mesapcversion=$(cat mesa-main/VERSION)
    mesamaincommit=unknown
    if [ -n "$(type -P git)" ]; then
        mesamaincommit=$(gzip -dc mesa-main.tar.gz | git get-tar-commit-id || true)
    fi
    mesamaincommit=${mesamaincommit:-unknown}
    echo "* Mesa main: commit $mesamaincommit, version $mesapcversion, with the patches of Mesa $mesamainbase (and patches/mesa-main)"
fi

# apply patches from MacPorts

echo "* applying patches..."

#add_pi.patch for Mesa 11.1.4 to 18.3.6 (not 12.0.6)
#gallium-once-flag.patch only for Mesa < 12.0.1
#gallium-osmesa-threadsafe.patch for Mesa 11.1.4 to 18.3.6
#glapi-current-threadsafe.patch only for Mesa 18.3.6 (glapi without TLS: each thread always looks up its own current context and dispatch table; the first thread could leave its context in the shared global; Mesa 25.0.7 only has TLS)
#glsl-types-hash-race.patch only for Mesa 18.3.6 (glsl: the array, struct, interface and subroutine type caches read the type before unlocking; another thread's insertion could free the entry; Mesa 25 reads it under the lock)
#llvmpipe-atomic-counters.patch only for Mesa 18.3.6 (llvmpipe: the shader, setup variant, fence and resource counters made atomic, as llvmpipe-atomic-shader-counters.patch and llvmpipe-atomic-resource-id.patch do for 25.0.7)
#gallivm-init-once.patch only for Mesa 18.3.6 (gallivm: lp_build_init() runs once under call_once; each context's screen called it, possibly from several threads at once)
#null-sw-winsys-not-static.patch only for Mesa 18.3.6 (null winsys: each screen gets its own; two contexts created at once could share one and free it twice)
#install-GL-headers.patch for Mesa 12.0.6 to 18.3.6
#lp_scene-safe.patch for Mesa 11.1.4 to 18.3.6
#mesa-glversion-override.patch only for Mesa 11.1.4 (OSMesaCreateContextAttribs' profile and version attributes)
#osmesa-gallium-driver.patch for Mesa 11.2.2 to 18.3.6 and 25.0.7 (Mesa 26.3.1: in its OSMesa frontend, patches/mesa-26.3.1/osmesa)
#llvmpipe-pack-saturate.patch only for Mesa 25.0.7 and 26.3.1 (llvmpipe: saturating packs on every architecture)
#hidden-internals.patch only for Mesa 25.0.7 and 26.3.1 (glapi's internal globals and Gallium's debug wrappers hidden: never exported by what links OSMesa)
#osmesa-meson.patch only for Mesa 26.3.1 (build the OSMesa frontend again, removed in Mesa 25.1, see below)
#tls-no-initial-exec.patch only for Mesa 26.3.1 (glapi's TLS without the initial-exec model: a plug-in linking the static library can be dlopen'ed)
#llvmpipe-guardband-viewport.patch only for Mesa 25.0.7 (llvmpipe: viewport clipping without the linear rasterizer, from Mesa 26.3)
#llvmpipe-lerp-round.patch only for Mesa 25.0.7 (gallivm: round unsigned normalized lerps on every architecture, as x86's SSSE3/AVX2 paths do)
#gallivm-image-ms-bool.patch only for Mesa 25.0.7 (gallivm: a bool, not a pointer, for lp_build_image_function_type(); an error with MSVC, fixed in Mesa 25.2)
#mesa-resource-name-overread.patch only for Mesa 25.0.7 (mesa: don't read past the name when matching a resource without its [0], from Mesa 26.3)
#llvmpipe-atomic-shader-counters.patch only for Mesa 25.0.7 (llvmpipe: shader and setup variant counters made atomic, from Mesa 26.3)
#mesa-texture-matrix-enabled.patch only for Mesa 25.0.7 (mesa: texture matrices that didn't change stay enabled, from Mesa 26.0)
#mesa-memory-info-zero.patch only for Mesa 25.0.7 (mesa: GL_NVX_gpu_memory_info and GL_ATI_meminfo return 0, not garbage, for what the driver doesn't report, from Mesa 26.3)
#gallivm-llvm22-feature-iterator.patch only for Mesa 25.0.7 (gallivm: the host CPU feature loop compiles with LLVM 22, from Mesa 26.2; needed by the next one)
#gallivm-aarch64-host-features.patch only for Mesa 25.0.7 (gallivm: LLVM gets the host CPU features on AArch64 too, from Mesa 26.3)
#st-draw-base-nir-cache.patch only for Mesa 25.0.7 (mesa/st: the shader cache keeps the base NIR for the draw module, from Mesa 25.3)
#st-feedback-ubo-null.patch only for Mesa 25.0.7 (mesa/st: feedback draws skip uniform blocks without a buffer instead of crashing, from Mesa 25.3)
#st-feedback-flat-color.patch only for Mesa 25.0.7 (mesa/st: flat-shaded feedback reports the provoking vertex's colour, from Mesa 26.2)
#mesa-scissor-bitmap-flush.patch only for Mesa 25.0.7 (mesa: the glBitmap cache is flushed when the scissor box changes, from Mesa 26.2)
#mesa-texstore-transfer-skips.patch only for Mesa 25.0.7 (mesa: texture uploads with pixel transfer apply the unpack skips, from Mesa 25.2)
#mesa-clip-blit-order.patch only for Mesa 25.0.7 (mesa: glBlitFramebuffer clips the source before the destination, from Mesa 26.2)
#gallivm-image-format-qualifier.patch only for Mesa 25.0.7 (gallivm: image texels reinterpreted with the shader's format qualifier, from Mesa 26.3)
#llvmpipe-snorm-blend-alpha.patch only for Mesa 25.0.7 (llvmpipe: snorm alpha blended separately when only one factor is inverse, from Mesa 26.3)
#llvmpipe-scissor-planes.patch only for Mesa 25.0.7 (llvmpipe: scissor planes on exact pixel edges with MSAA, from Mesa 25.3)
#st-vs-input-bases.patch only for Mesa 25.0.7 (mesa/st: vertex shader input bases recomputed after linking, from Mesa 26.3)
#llvmpipe-frontfacing-bool.patch only for Mesa 25.0.7 and 26.3.1 (llvmpipe: the face of points and lines stored as a bool, not a float, in a 1-bit field; not fixed upstream)
#clang-cl.patch only for Mesa 25.0.7 (util, meson: builds with clang-cl, for release/windows-msvc-build.sh with MSVC_CC=clang-cl; Mesa 26.x skips the version-script check on all of Windows, the rest is not fixed upstream)
#gallivm-apx-ppx-off.patch only for Mesa 25.0.7 (gallivm: x86 APX's PPX feature turned off with LLVM 18 or later, from Mesa 26.3.1)
#mesa-uniform-shared-contexts.patch only for Mesa 25.0.7 (mesa: uniforms set from several contexts always mark the constants as changed, from Mesa 26.0)
#mesa-arb-program-delete.patch only for Mesa 25.0.7 (mesa: deleting an ARB assembly program doesn't release GLSL program data, from Mesa 26.0)
#nir-loop-guess-induction.patch only for Mesa 25.0.7 (nir: the guessed loop trip count uses the induction variable that indexes the array, from Mesa 26.2)
#nir-copy-prop-stale-source.patch only for Mesa 25.0.7 (nir: a write forgets the copies whose source it may overwrite, from Mesa 26.2)
#llvmpipe-atomic-resource-id.patch only for Mesa 25.0.7 and 26.3.1 (llvmpipe: resource numbers and texture-write timestamp made atomic; not fixed upstream)
#draw-stage-flush.patch only for Mesa 25.0.7 and 26.3.1 (draw: the aaline, aapoint and pstipple stages draw the queued primitives before binding their state; softpipe crashed; not fixed upstream)
#half-float-denormals.patch only for Mesa 25.0.7 and 26.3.1 (util: half-float denormals converted without denormal floats, which became 0 with denormals-are-zero; seen with MSVC on x86_64; not fixed upstream)
#osmesa-flush-in-begin-end.patch only for Mesa 25.0.7 and 26.3.1 (mesa: on Windows, glFlush between glBegin and glEnd is an error, as elsewhere; the no-op was for opengl32.dll, which OSMesa isn't loaded through; not with WGL=1, which ships that opengl32.dll)
#redefinition-of-typedef-nirshader.patch only for Mesa 12.0.x
#scons25.patch only for Mesa < 12.0.1
#scons-llvm-3-9-libs.patch for Mesa 13.0.6 to 18.3.6
#swr-sched.patch for Mesa 17.0.7 to 18.3.6
#swrast-makecurrentnull.patch for Mesa 11.2.2 and 12.0.6 (Mesa 13.0 has the fix)
#disable_shader_cache.patch for Mesa 17.1.10 to 18.3.6, on Mavericks and earlier (https://trac.macports.org/ticket/54638#comment:8)
#gallium_llvm.patch, gallivm_math_h.patch, scons-swr-cc-arch.patch for Mesa 17.1.10 to 18.3.6
#msys2_scons_fix.patch for Mesa 13.0.6 to 18.3.6
#osmesa-gl-DispatchTSD.patch for Mesa 17.1.10
#osmesa-configure-ac.patch for Mesa 17.1.10

PATCHES="\
add_pi.patch \
gallium-once-flag.patch \
gallium-osmesa-threadsafe.patch \
glapi-current-threadsafe.patch \
glsl-types-hash-race.patch \
llvmpipe-atomic-counters.patch \
gallivm-init-once.patch \
null-sw-winsys-not-static.patch \
install-GL-headers.patch \
lp_scene-safe.patch \
mesa-glversion-override.patch \
osmesa-gallium-driver.patch \
hidden-internals.patch \
redefinition-of-typedef-nirshader.patch \
scons25.patch \
swrast-makecurrentnull.patch \
scons-llvm-3-9-libs.patch \
swr-sched.patch \
scons-swr-cc-arch.patch \
msys2_scons_fix.patch \
osmesa-gl-DispatchTSD.patch \
osmesa-configure-ac.patch \
gallivm_math_h.patch \
gallium_llvm.patch \
llvmpipe-pack-saturate.patch \
tls-no-initial-exec.patch \
llvmpipe-guardband-viewport.patch \
llvmpipe-lerp-round.patch \
gallivm-image-ms-bool.patch \
mesa-resource-name-overread.patch \
llvmpipe-atomic-shader-counters.patch \
mesa-texture-matrix-enabled.patch \
mesa-memory-info-zero.patch \
gallivm-llvm22-feature-iterator.patch \
gallivm-aarch64-host-features.patch \
st-draw-base-nir-cache.patch \
st-feedback-ubo-null.patch \
st-feedback-flat-color.patch \
mesa-scissor-bitmap-flush.patch \
mesa-texstore-transfer-skips.patch \
mesa-clip-blit-order.patch \
gallivm-image-format-qualifier.patch \
llvmpipe-snorm-blend-alpha.patch \
llvmpipe-scissor-planes.patch \
st-vs-input-bases.patch \
llvmpipe-frontfacing-bool.patch \
clang-cl.patch \
gallivm-apx-ppx-off.patch \
mesa-uniform-shared-contexts.patch \
mesa-arb-program-delete.patch \
nir-loop-guess-induction.patch \
nir-copy-prop-stale-source.patch \
llvmpipe-atomic-resource-id.patch \
draw-stage-flush.patch \
half-float-denormals.patch \
osmesa-flush-in-begin-end.patch \
"

if [ "$osname" = Darwin ] && [ "$osver" -lt 14 ]; then
    # See https://trac.macports.org/ticket/54638
    # See https://trac.macports.org/ticket/54643
    PATCHES="$PATCHES disable_shader_cache.patch"
fi

# Mesa 25.1 removed OSMesa: for later Mesa versions, the OSMesa frontend (Mesa 25.0.7's, adapted) is
# copied from patches/mesa-$mesaversion/osmesa into the source tree, and osmesa-meson.patch builds it
if version_gt "$mesaversion" 25.0.99; then
    PATCHES="$PATCHES osmesa-meson.patch"
fi

#if mangled, add mgl_export (for mingw), and mgl-namespace (put back mangling support, for Mesa >= 19.2.2;
#rewritten for the glapi of Mesa 26.3.1)
if [ "$mangled" = 1 ]; then
    PATCHES="$PATCHES mgl_export.patch mgl-namespace.patch"
fi

#WGL=1 ships Mesa's opengl32.dll: keep Mesa's glFlush no-op between glBegin and glEnd there
if [ "$wgl" = 1 ]; then
    PATCHES=${PATCHES/osmesa-flush-in-begin-end.patch/}
fi

# mingw-specific patches (for maintainability, prefer putting everything in the main patch list)
mingw=0
case "$osname" in
    Msys*|MSYS*|MINGW*)
    mingw=1
    ;;
esac
if [ "$mingw" = 1 ]; then
    PATCHES="$PATCHES scons31-python39-001.patch scons31-python39-002.patch"
fi

if [ "$osname" = Darwin ]; then
    # patches for Mesa 12.0.1 from
    # https://github.com/macports/macports-ports/tree/master/x11/mesa/files
    PATCHES="$PATCHES \
    0001-mesa-Deal-with-size-differences-between-GLuint-and-G.patch \
    0002-applegl-Provide-requirements-of-_SET_DrawBuffers.patch \
    0002-Hack-to-address-build-failure-when-using-newer-macOS.patch \
    0003-glext.h-Add-missing-include-of-stddef.h-for-ptrdiff_.patch \
    5002-darwin-Suppress-type-conversion-warnings-for-GLhandl.patch \
    static-strndup.patch \
    no-missing-prototypes-error.patch \
    o-cloexec.patch \
    missing_clock_gettime.patch \
    "
    if [ "$mesonbuild" = 0 ]; then
        # Mesa's configure needs GNU sed (only for the autoconf build, GLU works with BSD sed)
        SED=gsed
        export SED
    fi
fi

# the directories in patches/ with this Mesa's patches, in order of precedence (mesapatchdirs), and
# with its OSMesa frontend, copied in this order (osmesadirs): for main, those of Mesa $mesamainbase,
# and patches/mesa-main for the files that differ
mesapatchdirs="mesa-$mesaversion"
osmesadirs="mesa-$mesaversion"
if [ "$mesaversion" = main ]; then
    mesapatchdirs="mesa-main mesa-$mesamainbase"
    osmesadirs="mesa-$mesamainbase mesa-main"
fi
# mesa_patch_file NAME: print the path of patch file NAME for this Mesa, or return 1 if it has none
function mesa_patch_file() {
    local d
    for d in $mesapatchdirs; do
        if [ -f "$srcdir/patches/$d/$1" ]; then
            echo "$srcdir/patches/$d/$1"
            return 0
        fi
    done
    return 1
}
for d in $osmesadirs; do
    if [ -d "$srcdir/patches/$d/osmesa" ]; then
        echo "* adding the OSMesa frontend from patches/$d/osmesa"
        cp -R "$srcdir/patches/$d/osmesa/." "mesa-${mesaversion}/"
    fi
done
for i in $PATCHES; do
    if p=$(mesa_patch_file "$i"); then
        echo "* applying patch ${p#$srcdir/patches/}"
        if ! patch -p1 -d "mesa-${mesaversion}" < "$p"; then
            echo "Error: patches/${p#$srcdir/patches/} does not apply to Mesa $mesaversion${mesamaincommit:+ (commit $mesamaincommit)}"
            exit 1
        fi
    fi
done

cd "mesa-${mesaversion}"

if [ -f include/GL/gl_mangle.h ]; then
echo "* fixing gl_mangle.h..."
# edit include/GL/gl_mangle.h, add ../GLES*/gl[0-9]*.h to the "files" variable and change GLAPI in the grep line to GL_API
gles=
for h in GLES/gl.h GLES2/gl2.h GLES3/gl3.h GLES3/gl31.h GLES3/gl32.h; do
    if [ -f include/$h ]; then
        gles="$gles ../$h"
    fi
done
(cd include/GL; sed -e 's@gl.h glext.h@gl.h glext.h '"$gles"'@' -e 's@\^GLAPI@^GL_\\?API@' -i.orig gl_mangle.h)
(cd include/GL; sh ./gl_mangle.h > gl_mangle.h.new && mv gl_mangle.h.new gl_mangle.h)
elif [ "$mangled" = 1 ]; then
    # Mesa >= 19.2.2 doesn't have gl_mangle.h anymore: generate it from the GL and GLES headers
    if ! glmanglein=$(mesa_patch_file gl_mangle.h.in); then
        echo "Error: mangled GL is not supported with Mesa $mesaversion (no gl_mangle.h.in in patches/{$(echo $mesapatchdirs | tr ' ' ,)})"
        exit 1
    fi
    echo "* generating gl_mangle.h..."
    (cd include/GL; sh "$glmanglein" > gl_mangle.h)
    case "$osname" in
        Msys*|MSYS*|MINGW*)
            # the DLLs export the GL functions by name: export the mangled names
            # (as mgl_export.patch does for the SCons build)
            for def in src/gallium/targets/osmesa/osmesa.def.in src/gallium/targets/libgl-gdi/opengl32.def.in; do
                if [ -f "$def" ]; then
                    echo "* mangling the exports in $def..."
                    sed -e 's/^gl/mgl/' "$def" > "$def.new" && mv "$def.new" "$def"
                fi
            done
            ;;
    esac
fi

# (Mesa 25.1 and later have no glapi_getproc.c)
if [ -f src/mapi/glapi/glapi_getproc.c ]; then
    echo "* fixing src/mapi/glapi/glapi_getproc.c..."
    # functions in the dispatch table are not stored with the mgl prefix
    sed -i.bak -e 's/MANGLE/MANGLE_disabled/' src/mapi/glapi/glapi_getproc.c
fi

echo "* building Mesa..."
use_scons=0
use_autoconf=0
use_meson=0

case "$osname" in
    Msys*|MSYS*|MINGW*)
        if [ "$mesonbuild" = 1 ]; then
            use_meson=1
        else
            use_scons=1
            if [ "$mangled" = 1 ] && version_gt "$mesaversion" 19.2.1; then
                echo "Error: mangled GL support was dropped with Mesa 19.2.2"
                exit 1
            fi
        fi
        ;;
    *)
        if version_gt 19.0.0 "$mesaversion"; then
            use_autoconf=1
        else
            use_meson=1
        fi
        ;;
esac

if [ "$use_scons" = 1 ]; then
    ####################################################################
    # Windows build uses scons
    case "$osname" in
        MINGW64_NT-*)
            scons_machine="x86_64"
            ;;
        *)
            scons_machine="x86"
            ;;
    esac
    scons_cflags="$CFLAGS"
    scons_cxxflags="$CXXFLAGS -std=c++11"
    scons_ldflags="-s"
    if [ "$shared" = 0 ]; then
        scons_ldflags="-static $scons_ldflags"
    fi
    if [ "$mangled" = 1 ]; then
        scons_cflags="-DUSE_MGL_NAMESPACE"
    fi
    if [ "$debug" = 1 ]; then
        scons_build="debug"
    else
        scons_build="release"
    fi
    if [ "$osmesadriver" = 3 ] || [ "$osmesadriver" = 4 ]; then
        scons_llvm=yes
    else
        scons_llvm=no
    fi
    if [ "$osmesadriver" = 4 ]; then
        scons_swr=1
    else
        scons_swr=0
    fi
    mkdir -p "$osmesaprefix/include" "$osmesaprefix/lib/pkgconfig"
    env LLVM_CONFIG="$llvmconfigbinary" LLVM="$llvmprefix" CFLAGS="$scons_cflags" CXXFLAGS="$scons_cxxflags" LDFLAGS="$scons_ldflags" scons build="$scons_build" platform=windows toolchain=mingw machine="$scons_machine" texture_float=yes llvm="$scons_llvm" swr="$scons_swr" verbose=yes osmesa
    cp "build/windows-$scons_machine/gallium/targets/osmesa/osmesa.dll" "$osmesaprefix/lib/osmesa.dll"
    cp "build/windows-$scons_machine/gallium/targets/osmesa/libosmesa.a" "$osmesaprefix/lib/libMangledOSMesa32.a"
    cp -a "include/GL" "$osmesaprefix/include/" || exit 1
    cat <<EOF > "$osmesaprefix/lib/pkgconfig/osmesa.pc"
prefix=${osmesaprefix}
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: osmesa
Description: Mesa Off-screen Rendering library
Requires:
Version: $mesapcversion
Libs: -L\${libdir} -lMangledOSMesa32
Cflags: -I\${includedir}
EOF
    cp $osmesaprefix/lib/pkgconfig/osmesa.pc $osmesaprefix/lib/pkgconfig/gl.pc

    # end of SCons build
    ####################################################################
elif [ "$use_autoconf" = 1 ]; then
    ####################################################################
    # Unix builds for version up to 18 use configure

    # Mesa's configure (Mesa <= 18) uses $PYTHON if set. It works with Python 2, but rejects recent
    # Python 3 versions ("Python interpreter is too old" with Python 3.13). PYTHON is meant for the
    # meson build of newer Mesa versions, so ignore it here if it is not Python 2.
    if [ -n "${PYTHON:-}" ] && ! "$PYTHON" -c 'import sys; sys.exit(sys.version_info[0] != 2)' 2>/dev/null; then
        echo "* ignoring PYTHON=$PYTHON, which is not Python 2, for Mesa's configure"
        unset PYTHON
    fi

    test -f Makefile && make -j"${mkjobs}" distclean # if in an existing build

    autoupdate
    autoreconf -fi

    platformsopt="--with-platforms="
    llvmopt="llvm"
    omx="omx-bellagio"
    if version_gt 17.1.0 "$mesaversion"; then
        # configure: WARNING: --with-egl-platforms is deprecated. Use --with-platforms instead.
        platformsopt="--with-egl-platforms="
        # configure: WARNING: The --enable-gallium-llvm option has been deprecated. Use --enable-llvm instead.
        llvmopt="gallium-llvm"
    fi
    if version_gt 17.3.0 "$mesaversion"; then
        omx="omx"
    fi
    confopts="\
        --disable-dependency-tracking \
        --enable-texture-float \
        --disable-gles1 \
        --disable-gles2 \
        --disable-dri \
        --disable-dri3 \
        --disable-glx \
        --disable-glx-tls \
        --disable-egl \
        --disable-gbm \
        --disable-xvmc \
        --disable-vdpau \
        --disable-$omx \
        --disable-va \
        --disable-opencl \
        --disable-shared-glapi \
        --disable-driglx-direct \
        --with-dri-drivers= \
        --with-osmesa-bits=32 \
        $platformsopt \
        --prefix=$osmesaprefix \
        "
    if [ "$shared" = 1 ]; then
        confopts="$confopts --enable-shared --disable-static"
    else
        confopts="$confopts --disable-shared --enable-static"
    fi

    if [ "$osmesadriver" = 1 ]; then
        # pure osmesa (swrast) OpenGL 2.1, GLSL 1.20
        confopts="${confopts} \
                --enable-osmesa \
                --disable-gallium-osmesa \
                --disable-$llvmopt \
                --with-gallium-drivers= \
        "
    elif [ "$osmesadriver" = 2 ]; then
        # gallium osmesa (softpipe) OpenGL 3.0, GLSL 1.30
        confopts="${confopts} \
                --disable-osmesa \
                --enable-gallium-osmesa \
                --disable-$llvmopt \
                --with-gallium-drivers=swrast \
        "
    elif [ "$osmesadriver" = 3 ]; then
        # gallium osmesa (llvmpipe) OpenGL 3.0, GLSL 1.30
        confopts="${confopts} \
                --disable-osmesa \
                --enable-gallium-osmesa \
                --enable-$llvmopt=yes \
                --with-llvm-prefix=$llvmprefix \
                --disable-llvm-shared-libs \
                --with-gallium-drivers=swrast \
        "
    else
        # gallium osmesa (swr) OpenGL 3.0, GLSL 1.30
        confopts="${confopts} \
                --disable-osmesa \
                --enable-gallium-osmesa \
                --enable-$llvmopt=yes \
                --with-llvm-prefix=$llvmprefix \
                --disable-llvm-shared-libs \
                --with-gallium-drivers=swrast,swr \
        "
    fi

    if [ "$debug" = 1 ]; then
        confopts="${confopts} \
                --enable-debug"
    fi

    if [ "$mangled" = 1 ]; then
        confopts="${confopts} \
                --enable-mangling"
        #sed -i.bak -e 's/"gl"/"mgl"/' src/mapi/glapi/gen/remap_helper.py
        #rm src/mesa/main/remap_helper.h
    fi

    if [ "$osname" = Darwin ]; then
        osxflags=""
        if [ "$osver" -ge 12 ]; then
            # From Mountain Lion onward so we are only building 64bit arch.
            osxflags="$osxflags -arch $(uname -m)"
        fi
        if [ -n "${MACOSX_DEPLOYMENT_TARGET+x}" ]; then
            osxflags="$osxflags -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        fi
        if [ -n "${SDKROOT+x}" ]; then
            osxflags="$osxflags -isysroot $SDKROOT"
        fi
        # clang >= 15 started treating int <-> ptr conversions as errors
        # (test the compiler itself: CC may be "gcc", which is clang with only the Command Line Tools)
        if $CC --version 2>/dev/null | grep -q clang; then
            osxflags="$osxflags -Wno-int-conversion"
        fi

        if [ -n "$osxflags" ]; then
            CFLAGS="$CFLAGS $osxflags"
            CXXFLAGS="$CXXFLAGS $osxflags"
        fi
    fi

    env CC="$CC" CXX="$CXX" PTHREADSTUBS_CFLAGS=" " PTHREADSTUBS_LIBS=" " ./configure ${confopts} CC="$CC" CFLAGS="$CFLAGS" CXX="$CXX" CXXFLAGS="$CXXFLAGS"

    make -j"${mkjobs}"

    echo "* installing Mesa..."
    make install

    if [ "$osname" = Darwin ] && [ "$shared" = 0 ]; then
        # fix the following error:
        #Undefined symbols for architecture x86_64:
        #  "_lp_dummy_tile", referenced from:
        #      _lp_rast_create in libMangledOSMesa32.a(lp_rast.o)
        #      _lp_setup_set_fragment_sampler_views in libMangledOSMesa32.a(lp_setup.o)
        #ld: symbol(s) not found for architecture x86_64
        #clang: error: linker command failed with exit code 1 (use -v to see invocation)
        for f in "$osmesaprefix/lib/"lib*.a; do
                ranlib -c "$f"
        done
    fi

    # End of configure-based build
    ####################################################################

elif [ "$use_meson" = 1 ]; then
    ####################################################################
    # Mesa 19 and later use meson
    if [ "$mangled" = 1 ]; then
        osmesalib=MangledOSMesa32
    else
        osmesalib=OSMesa32
    fi
    # no window system platforms, except windows on Windows: in Mesa 25.0.7, it also sets the
    # Windows-specific glapi defines (_GLAPI_NO_EXPORTS, ...) needed to link Mesa's static libraries
    # into the OSMesa DLL; Mesa 26.3.1 has none of them, and builds its glapi as for its WGL target
    # (-D_GDI32_), where the dispatch goes through _mesa_glapi_get_dispatch()
    mesonplatforms=
    case "$osname" in
        Msys*|MSYS*|MINGW*) mesonplatforms=windows;;
    esac
    mesonopts="\
        --prefix=$(nativepath "$osmesaprefix") \
        -Dlibdir=lib \
        -Dosmesa=true \
        -Dplatforms=$mesonplatforms \
        -Dglx=disabled \
        -Degl=disabled \
        -Dgbm=disabled \
        -Dgles1=disabled \
        -Dgles2=disabled \
        -Dshared-glapi=disabled \
        -Dvulkan-drivers= \
        -Dvalgrind=disabled \
        -Dlibunwind=disabled \
        -Dlmsensors=disabled \
        -Dzstd=disabled \
        -Dxmlconfig=disabled \
        -Dexpat=disabled"
    # (deprecated in Mesa 25.1, where it does nothing)
    if version_gt "$mesaversion" 25.0.99; then mesonopts=${mesonopts/-Dshared-glapi=disabled/}; fi
    # the on-disk shader cache is compiled in but off by default: a program using OSMesa opts in at
    # run time (MESA_SHADER_CACHE_DISABLE=false, MESA_SHADER_CACHE_DIR), see USING.md. It needs
    # zlib. Mesa (25.0.7 and 26.3.1) refuses the shader cache on Windows: no cache and no zlib
    # there.
    if [ "$shadercache" = 1 ]; then
        mesonopts="$mesonopts -Dzlib=enabled -Dshader-cache=enabled -Dshader-cache-default=false"
    else
        mesonopts="$mesonopts -Dzlib=disabled -Dshader-cache=disabled"
    fi
    if [ "$debug" = 1 ]; then
        mesonopts="$mesonopts -Dbuildtype=debug"
    else
        mesonopts="$mesonopts -Dbuildtype=release"
    fi
    # the native file gives the python and llvm-config to use
    echo "[binaries]" > meson-native.ini
    echo "python = '$(nativepath "$pythonbin")'" >> meson-native.ini
    # Mesa looks for python3 first (find_program('python3', 'python')); from meson 1.13, a python3
    # in PATH wins over the native file's python: name python3 here too
    echo "python3 = '$(nativepath "$pythonbin")'" >> meson-native.ini
    if [ "$osmesadriver" = 2 ]; then
        mesonopts="$mesonopts -Dgallium-drivers=softpipe -Dllvm=disabled"
    else
        # llvmpipe (also includes softpipe, which can be selected at run-time)
        mesonopts="$mesonopts -Dgallium-drivers=llvmpipe,softpipe -Dllvm=enabled -Dshared-llvm=disabled"
        echo "llvm-config = '$(nativepath "$llvmconfigbinary")'" >> meson-native.ini
        case "$osname" in
            Msys*|MSYS*|MINGW*)
                # On Windows, Mesa looks LLVM up with method "auto", whose CMake lookup comes
                # first and ignores llvm-config: on GitHub's Windows ARM runner it found the
                # MSVC-built LLVM of Visual Studio (libcmt, DIA SDK...) instead of ours. Without
                # CMake for meson, LLVM is found with our llvm-config, as on Linux and macOS.
                echo "cmake = 'false'" >> meson-native.ini
                ;;
        esac
    fi
    mesonflags=
    if [ "$mangled" = 1 ]; then
        mesonflags="-DUSE_MGL_NAMESPACE"
    fi
    if [ "$osname" = Darwin ]; then
        # architecture (from uname -m, so that running the script under "arch -x86_64" on Apple
        # Silicon builds for x86_64), minimum macOS version and SDK: also for GLU and the osdemos
        darwinflags="-arch $(uname -m)"
        if [ -n "${MACOSX_DEPLOYMENT_TARGET+x}" ]; then
            darwinflags="$darwinflags -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        fi
        if [ -n "${SDKROOT+x}" ]; then
            darwinflags="$darwinflags -isysroot $SDKROOT"
        fi
        CFLAGS="$CFLAGS $darwinflags"
        CXXFLAGS="$CXXFLAGS $darwinflags"
        LDFLAGS="${LDFLAGS:-} $darwinflags"
    fi
    # the shader cache's zlib is the system's; on macOS, the SDK's: a zlib.pc for it comes first, so
    # that meson doesn't pick the headers of MacPorts' or Homebrew's zlib
    mesonpkgconfigpath="${PKG_CONFIG_PATH:-}"
    if [ "$shadercache" = 1 ] && [ "$osname" = Darwin ]; then
        zlibheader="${SDKROOT:-}/usr/include/zlib.h"
        if [ -f "$zlibheader" ]; then
            zlibversion=$(sed -n 's/^#define ZLIB_VERSION "\([0-9.]*\).*/\1/p' "$zlibheader")
            mkdir -p meson-pkgconfig
            printf '%s\n' "Name: zlib" "Description: zlib from the macOS SDK" "Version: $zlibversion" \
                "Libs: -lz" "Cflags:" > meson-pkgconfig/zlib.pc
            mesonpkgconfigpath="$(pwd)/meson-pkgconfig${mesonpkgconfigpath:+:$mesonpkgconfigpath}"
        else
            echo "* no zlib.h in the SDK ($zlibheader): meson looks for zlib itself"
        fi
    fi
    wglldflags=
    if [ "$wgl" = 1 ]; then
        # Mesa links MSYS2's regex library (libsystre-0.dll) if it finds one, only for driconf's
        # application matching (src/util/xmlconfig.c), which Windows doesn't use: build without it
        # (NO_REGEX, as with MSVC), so that the WGL DLLs only need Windows system DLLs
        if grep -q "find_library('regex', required : false)" meson.build; then
            sed -e "s/meson.get_compiler('c').find_library('regex', required : false)/dependency('', required : false)/" \
                -i.bak meson.build
            rm -f meson.build.bak
        else
            echo "Warning: WGL=1: no regex lookup to disable in meson.build"
        fi
        # the DLLs are shipped: without their symbol tables (-s: a third of the size, the same code),
        # except in a DEBUG=1 build
        [ "$debug" = 1 ] || wglldflags=-s
        # with gcc (UCRT64, MINGW64), Mesa links libgcc and libstdc++ statically
        # (-static-libgcc -static-libstdc++), but libstdc++ also needs winpthreads, which would then
        # come from libwinpthread-1.dll: link everything statically (clang's libc++ uses Win32 threads;
        # release/wgl-package.sh ships winpthreads' licence on the same MSYSTEM test)
        case "${MSYSTEM:-}" in
            CLANG*) ;;
            *) wglldflags="$wglldflags -static";;
        esac
    fi
    rm -rf build-meson
    env CC="$CC" CXX="$CXX" CFLAGS="$CFLAGS $mesonflags" CXXFLAGS="$CXXFLAGS $mesonflags" LDFLAGS="${LDFLAGS:-} $llvmdepldflags $wglldflags" \
        PKG_CONFIG_PATH="$mesonpkgconfigpath" \
        meson setup build-meson $mesonopts --native-file meson-native.ini
    ninja -C build-meson -j"${mkjobs}"
    echo "* installing Mesa..."
    ninja -C build-meson install
    case "$osname" in
        Msys*|MSYS*|MINGW*)
            # On Windows, Mesa doesn't install the GL headers (it expects the system's), but OSMesa
            # users need Mesa's (a recent gl.h, glext.h, and gl_mangle.h for the mangled build).
            mkdir -p "$osmesaprefix/include/GL" "$osmesaprefix/include/KHR"
            for h in GL/gl.h GL/glext.h GL/glcorearb.h GL/gl_mangle.h KHR/khrplatform.h; do
                if [ -f "include/$h" ]; then
                    cp "include/$h" "$osmesaprefix/include/$h"
                fi
            done
            ;;
    esac

    # Mesa only builds OSMesa as a shared library, which links all of Mesa's internal static libraries.
    osmesatarget=$(ninja -C build-meson -t targets all | grep -E '^src/gallium/targets/osmesa/(libOSMesa|osmesa)[^:/]*\.(dylib|so[.0-9]*|dll): .*LINKER' | cut -d: -f1 | head -n 1)
    if [ -z "$osmesatarget" ]; then
        echo "Error: cannot find the OSMesa library target in build-meson"
        exit 1
    fi
    if [ "$shared" = 1 ]; then
        # the library is installed as libOSMesa: also make it available as lib$osmesalib
        for f in "$osmesaprefix/lib/"libOSMesa.*; do
            ln -sf "$(basename "$f")" "$osmesaprefix/lib/lib$osmesalib${f#$osmesaprefix/lib/libOSMesa}"
        done
    else
        # Build the static library lib$osmesalib.a from the objects and static libraries that are linked
        # into the shared library, and remove the shared library.
        echo "* creating static library lib$osmesalib.a..."
        osmesaobjs=
        # the inputs of the link (explicit and implicit), from ninja (the link command itself may use
        # a response file on Windows)
        for w in $(ninja -C build-meson -t query "$osmesatarget" | awk '/^  input:/ {f=1; next} /^  outputs:/ {f=0} f' | sed -e 's/^ *| *//' -e 's/^ *//'); do
            case "$w" in
                /*|?:/*) ;; # external libraries (LLVM, system)
                *.a|*.o|*.obj)
                    if [ -f "build-meson/$w" ]; then
                        osmesaobjs="$osmesaobjs build-meson/$w"
                    fi
                    ;;
            esac
        done
        rm -f "$osmesaprefix/lib/lib$osmesalib.a"
        if [ "$osname" = Darwin ]; then
            # -c: include common symbols in the table of contents
            libtool -static -c -no_warning_for_no_symbols -o "$osmesaprefix/lib/lib$osmesalib.a" $osmesaobjs
        else
            {
                echo "create $(nativepath "$osmesaprefix/lib/lib$osmesalib.a")"
                for f in $osmesaobjs; do
                    case "$f" in
                        *.a) echo "addlib $f";;
                        *) echo "addmod $f";;
                    esac
                done
                echo "save"
                echo "end"
            } | ar -M
            ranlib "$osmesaprefix/lib/lib$osmesalib.a"
        fi
        rm -f "$osmesaprefix/lib/"libOSMesa.*dylib "$osmesaprefix/lib/"libOSMesa.so* \
            "$osmesaprefix/bin/"osmesa*.dll "$osmesaprefix/lib/"libosmesa*.dll.a
        # Mesa's WGL target (MSYS2): only kept with WGL=1
        if [ "$wgl" = 1 ]; then
            for f in opengl32.dll libgallium_wgl.dll; do
                [ -f "$osmesaprefix/bin/$f" ] || { echo "Error: WGL=1, but Mesa installed no $f"; exit 1; }
            done
        else
            rm -f "$osmesaprefix/bin/"opengl32.dll "$osmesaprefix/lib/"libopengl32*.dll.a \
                "$osmesaprefix/bin/"libgallium_wgl.dll "$osmesaprefix/lib/"libgallium_wgl*.dll.a
        fi
        # pkg-config file for the static library
        osmesalibsprivate="-lpthread -lm"
        if [ "$shadercache" = 1 ]; then
            # zlib: the on-disk shader cache
            osmesalibsprivate="-lz $osmesalibsprivate"
        fi
        if [ "$osmesadriver" != 2 ]; then
            osmesalibsprivate="$llvmlibs $osmesalibsprivate"
        fi
        case "$osname" in
            Msys*|MSYS*|MINGW*)
                # Windows system libraries used by Mesa (futex: WaitOnAddress, ...)
                osmesalibsprivate="$osmesalibsprivate -lsynchronization -lws2_32"
                ;;
        esac
        osmesalibsprivate="$osmesalibsprivate $(cxx_runtime)"
        # (on Windows, a native path: pkg-config's output is passed as is to the native compiler)
        cat > "$osmesaprefix/lib/pkgconfig/osmesa.pc" <<EOF
prefix=$(nativepath "$osmesaprefix")
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: osmesa
Description: Mesa Off-screen Rendering Library (static)
Version: $mesapcversion
Libs: -L\${libdir} -l$osmesalib
Libs.private: $(echo $osmesalibsprivate)
Cflags: -I\${includedir}
EOF
    fi
    # End of meson-based build
    ####################################################################
else
    echo "Error: cannot figure out build system"
    exit 1
fi

# mangled build: osmesa.pc also gives -DUSE_MGL_NAMESPACE, so that GL/gl.h includes GL/gl_mangle.h,
# which renames gl* to mgl* (as the release archives' osmesa.pc and CMake config do)
pcfile="$osmesaprefix/lib/pkgconfig/osmesa.pc"
if [ "$mangled" = 1 ] && [ -f "$pcfile" ] && ! grep -q '^Cflags:.*USE_MGL_NAMESPACE' "$pcfile"; then
    sed -e 's/^Cflags:.*/& -DUSE_MGL_NAMESPACE/' -i.bak "$pcfile"
    rm -f "$pcfile.bak"
fi

cd ..

print_elapsed "Mesa build" $osmesastart
fi # if [ "$buildosmesa" = 1 ];

if [ "$buildglu" = 1 ]; then
glustart=$SECONDS
cd "$builddir"

if [ ! -f glu-${gluversion}.tar.gz ]; then
    echo "* downloading GLU ${gluversion}..."
    download glu-${gluversion}.tar.gz "https://archive.mesa3d.org/glu/glu-${gluversion}.tar.gz" \
        "ftp://ftp.freedesktop.org/pub/mesa/glu/glu-${gluversion}.tar.gz"
fi
tar zxf glu-${gluversion}.tar.gz
cd glu-${gluversion}
if [ "$mangled" = 1 ] && ! grep -q gluDeleteNurbsTessellatorEXT include/GL/glu_mangle.h; then
    # glu_mangle.h misses gluDeleteNurbsTessellatorEXT, which would be exported unmangled
    sed -e '/#define gluNurbsCallbackDataEXT/a\
#define gluDeleteNurbsTessellatorEXT mgluDeleteNurbsTessellatorEXT
' include/GL/glu_mangle.h > include/GL/glu_mangle.h.new && mv include/GL/glu_mangle.h.new include/GL/glu_mangle.h
fi
case "$osname" in
    Msys*|MSYS*|MINGW*)
        if [ "$shared" = 0 ]; then
            # glu.h declares the GLU functions (and, by redefining GLAPI, the OSMesa functions declared
            # after it) __declspec(dllimport) whenever _DLL is defined, which MinGW does: with the static
            # libraries, programs then fail to link (undefined __imp_mgluNewQuadric, __imp_OSMesa...).
            # Only use dllimport if GLU_DLL is defined.
            sed -e 's/defined(__MINGW32__)) && defined(_DLL)/defined(__MINGW32__)) \&\& defined(GLU_DLL)/' include/GL/glu.h > include/GL/glu.h.new && mv include/GL/glu.h.new include/GL/glu.h
        fi
        ;;
esac
echo "* building GLU..."
confopts="\
    --disable-dependency-tracking \
    --enable-osmesa \
    --prefix=$osmesaprefix"
if [ "$shared" = 1 ]; then
    confopts="${confopts} --disable-static --enable-shared"
else
    confopts="${confopts} --enable-static --disable-shared"
    case "$osname" in
        Darwin|Msys*|MSYS*|MINGW*) ;;
        *)
            # libtool compiles a static-only library without -fPIC: make GLU position-independent, as
            # Mesa's and LLVM's static libraries are, so that it can go into a plug-in (a shared
            # object) on Linux and the other ELF systems. macOS code is always PIC, and on MinGW
            # libtool's PIC flag adds -DDLL_EXPORT.
            confopts="${confopts} --with-pic"
            ;;
    esac
fi
if [ "$mangled" = 1 ]; then
    confopts="${confopts} \
     CPPFLAGS=-DUSE_MGL_NAMESPACE"
fi

# GLU's C++ uses "register", an error with C++17, the default of recent clang (e.g. MSYS2
# CLANGARM64): accept it where the compiler knows -Wno-register (older ones don't need it;
# -Werror, because clang only warns about an unknown warning option)
glucxxflags="$CXXFLAGS"
if echo 'int main() { return 0; }' | $CXX -Werror -Wno-register -x c++ -c -o /dev/null - >/dev/null 2>&1; then
    glucxxflags="$glucxxflags -Wno-register"
fi
env PKG_CONFIG_PATH="${osmesaprefix}/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}" ./configure ${confopts} CFLAGS="$CFLAGS" CXXFLAGS="$glucxxflags"
make -j"${mkjobs}"

echo "* installing GLU..."
make install
if [ "$shared" = 0 ]; then
    # GLU's static library has C++ code (libnurbs), but upstream's glu.pc only lists -lm: add the
    # C++ runtime to its Libs.private, so that a static link of GLU alone works
    if grep -q '^Libs.private:' "$osmesaprefix/lib/pkgconfig/glu.pc"; then
        sed -e "s/^Libs.private:.*/& $(cxx_runtime)/" -i.bak "$osmesaprefix/lib/pkgconfig/glu.pc"
    else
        echo "Libs.private: $(cxx_runtime)" >> "$osmesaprefix/lib/pkgconfig/glu.pc"
    fi
fi

if [ "$mangled" = 1 ]; then
    if [ "$shared" = 0 ]; then
        mv "$osmesaprefix/lib/libGLU.a" "$osmesaprefix/lib/libMangledGLU.a"
        mv "$osmesaprefix/lib/libGLU.la" "$osmesaprefix/lib/libMangledGLU.la"
        sed -e s/libGLU/libMangledGLU/g -i.bak "$osmesaprefix/lib/libMangledGLU.la"
        sed -e s/-lGLU/-lMangledGLU/g -i.bak "$osmesaprefix/lib/pkgconfig/glu.pc"
    else
        # as for OSMesa: the shared library is installed as libGLU, also make it available as
        # libMangledGLU (what the osdemos link)
        for f in "$osmesaprefix/lib/"libGLU.*; do
            case "$f" in *.la) continue;; esac
            ln -sf "$(basename "$f")" "$osmesaprefix/lib/libMangledGLU${f#$osmesaprefix/lib/libGLU}"
        done
    fi
fi
# the backups of the seds above (BSD sed needs -i with a suffix)
rm -f "$osmesaprefix/lib/pkgconfig/glu.pc.bak" "$osmesaprefix/lib/libMangledGLU.la.bak"

print_elapsed "GLU build" $glustart
fi # if [ "$buildglu" = 1 ];

if [ "$buildosdemo" = 1 ]; then
osdemostart=$SECONDS
# build the demo
cd "$builddir"
if [ ! -f mesa-demos-${demoversion}.tar.bz2 ]; then
    echo "* downloading Mesa Demos ${demoversion}..."
    download mesa-demos-${demoversion}.tar.bz2 "https://archive.mesa3d.org/demos/${demoversion}/mesa-demos-${demoversion}.tar.bz2" \
        "ftp://ftp.freedesktop.org/pub/mesa/demos/${demoversion}/mesa-demos-${demoversion}.tar.bz2" \
        "ftp://ftp.freedesktop.org/pub/mesa/demos/mesa-demos-${demoversion}.tar.bz2"
fi
tar jxf mesa-demos-${demoversion}.tar.bz2

cd mesa-demos-${demoversion}/src/osdemos
echo "* building Mesa Demo..."
# We need to include gl_mangle.h and glu_mangle.h, because osdemo32.c doesn't include them
# Fix a wrong declaration (mesa-demos 8.4.0)
sed -i.bak -e 's/void \*buffer/GLubyte *buffer/' -e 's/buffer = malloc/buffer = (GLubyte *)malloc/' osdemo.c
INCLUDES="-include $osmesaprefix/include/GL/gl.h -include $osmesaprefix/include/GL/glu.h"
if [ "$mangled" = 1 ]; then
    INCLUDES="-include $osmesaprefix/include/GL/gl_mangle.h -include $osmesaprefix/include/GL/glu_mangle.h $INCLUDES"
    LIBS32="-lMangledOSMesa32 -lMangledGLU"
else
    LIBS32="-lOSMesa32 -lGLU"
fi
if [ -z "${OSDEMO_LD:-}" ]; then
    OSDEMO_LD="$CXX"
fi
# osdemo_build COMPILER PROGRAM SOURCE LIBS [FLAG...]: compile a demo with COMPILER (with -I and
# the extra flags), and link it with $OSDEMO_LD, a C++ driver, since the static LLVM libraries need
# the C++ runtime; LIBS are the extra libraries of this program ("" for none).
# (Inside "osdemo_build ... || $allowfail", set -e doesn't apply, hence the &&.)
osdemo_build() {
    local _cc=$1 _prog=$2 _src=$3 _libs=$4
    shift 4
    $_cc $CFLAGS -I$osmesaprefix/include "$@" -c -o "$_prog.o" "$_src" &&
        $OSDEMO_LD $CFLAGS -o "$_prog" "$_prog.o" -L$osmesaprefix/lib $LIBS32 $llvmlibs $_libs
}
if { [ "$mesonbuild" = 0 ] && { [ "$osname" = Darwin ] || [ "$osname" = Linux ]; }; } || [ "$shadercache" = 1 ]; then
    # Mesa uses zlib: missing symbols would be _deflate, _deflateEnd, _deflateInit_, _inflate,
    # _inflateEnd and _inflateInit (Mesa >= 19: only with the on-disk shader cache)
    LIBS32="$LIBS32 -lz"
fi
if [ "$mesonbuild" = 1 ]; then
    case "$osname" in
        Msys*|MSYS*|MINGW*)
            # Windows system libraries used by Mesa (futex: WaitOnAddress, ...), and link statically
            # (libstdc++, zlib, winpthreads), as plug-ins do: only Windows system DLLs are needed
            LIBS32="$LIBS32 -lsynchronization -lws2_32 -static"
            ;;
    esac
fi
if [ "$shared" = 1 ] && [ "$osname" = Linux ]; then
    # the shared libraries are not in the loader's path: the osdemos find them through their rpath
    LIBS32="$LIBS32 -Wl,-rpath,$osmesaprefix/lib"
fi
if [ "$osname" = Darwin ] || [ "$osname" = Linux ] || [ "$mesonbuild" = 1 ]; then
    # (on Windows, Mesa >= 19 is built as a static library, so the problem below doesn't happen)
    allowfail=false
else
    # build on windows may fail because osmesa is a dll but glu is not, thus:
    #G:\msys64\tmp\mingw32\cclAYXEC.o:osdemo32.c:(.text.startup+0x11f): undefined reference to `_imp__mgluNewQuadric@0'
    #G:\msys64\tmp\mingw32\cclAYXEC.o:osdemo32.c:(.text.startup+0x480): undefined reference to `_imp__mgluCylinder@36'
    #G:\msys64\tmp\mingw32\cclAYXEC.o:osdemo32.c:(.text.startup+0x4f8): undefined reference to `_imp__mgluSphere@20'
    #G:\msys64\tmp\mingw32\cclAYXEC.o:osdemo32.c:(.text.startup+0x513): undefined reference to `_imp__mgluDeleteQuadric@4'
    #collect2.exe: error: ld returned 1 exit status
    allowfail=true
fi
set -x
osdemo_build "$CC" osdemo32 osdemo32.c "" -I../../src/util $INCLUDES || $allowfail
./osdemo32 image32.tga || $allowfail
osdemo_build "$CC" osdemo osdemo.c "" -I../../src/util $INCLUDES || $allowfail
./osdemo image.tga || $allowfail
# osdemo16 hangs and runs forever on 17.3.9
osdemo_build "$CC" osdemo16 osdemo16.c "" -I../../src/util $INCLUDES || $allowfail
./osdemo16 image16.tga || $allowfail
# results are in image32.tga image16.tga image.tga
if [ "$shadercache" = 1 ]; then
    # the shader cache is opt-in: nothing is written without it, and the given directory is used
    # (only llvmpipe has a disk cache; the builder's own cache and driver variables are ignored)
    cachetest=$(mktemp -d "${TMPDIR:-/tmp}/osmesa-cachetest.XXXXXX")
    mkdir "$cachetest/home" "$cachetest/cache"
    (
        unset MESA_SHADER_CACHE_DISABLE MESA_SHADER_CACHE_DIR MESA_SHADER_CACHE_MAX_SIZE \
              MESA_GLSL_CACHE_DISABLE MESA_GLSL_CACHE_DIR GALLIUM_DRIVER
        env HOME="$cachetest/home" XDG_CACHE_HOME="$cachetest/home/.cache" ./osdemo32 "$cachetest/off.tga"
        test -z "$(ls -A "$cachetest/home")" || { echo "Error: the shader cache wrote files without the opt-in"; exit 1; }
        if [ "$osmesadriver" = 3 ] || [ "$osmesadriver" = 4 ]; then
            env GALLIUM_DRIVER=llvmpipe MESA_SHADER_CACHE_DISABLE=false MESA_SHADER_CACHE_DIR="$cachetest/cache" \
                ./osdemo32 "$cachetest/on.tga"
            test -n "$(ls -A "$cachetest/cache")" || { echo "Error: the opt-in shader cache wrote nothing"; exit 1; }
        fi
    )
    rm -rf "$cachetest"
fi
# multithreaded test: each thread renders with its own context into its own buffer
mtdriver=-1
if [ "$osmesadriver" = 3 ] || [ "$osmesadriver" = 4 ]; then
    mtdriver=2 # alternate softpipe and llvmpipe between threads (needs OSMESA_GALLIUM_DRIVER)
fi
mtflags=
if [ "$mangled" = 1 ]; then
    mtflags="-DMANGLED"
fi
# compiled as C++ (it is written in the common subset of C and C++), so that the installed headers
# it includes (gl.h, osmesa.h and, when mangled, gl_mangle.h) are also checked as C++, as the
# plug-ins use them; with $OSDEMO_LD, as the link (e.g. -stdlib=libc++ before macOS 10.12)
osdemo_build "$OSDEMO_LD -x c++" osmesa_mt_test "$srcdir/osdemo/osmesa_mt_test.c" -lpthread $mtflags || $allowfail
if [ "$mesonbuild" = 1 ] || [ "$mesaversion" = 18.3.6 ]; then
    ./osmesa_mt_test 8 50 $mtdriver || $allowfail
else
    # older Mesa versions don't get 18.3.6's thread-safety patches (glsl-types-hash-race.patch and
    # the others, PATCHES.md), so their multithreaded test may crash
    if ! ./osmesa_mt_test 8 50 $mtdriver; then
        echo "Warning: the multithreaded test failed (Mesa $mesaversion has no thread-safety fixes for it)"
    fi
fi
# plug-in test (Linux): osdemo linked into a shared object against the static library, as plug-ins
# link it, and loaded with dlopen, as hosts load plug-ins (glibc keeps little static TLS for the
# objects loaded later, so initial-exec TLS in OSMesa can make dlopen fail)
if [ "$osname" = Linux ] && [ "$shared" = 0 ] && [ "$mesonbuild" = 1 ]; then
    $CC $CFLAGS -fPIC -I$osmesaprefix/include -I../../src/util $INCLUDES -Dmain=osdemo_main -c -o osdemo_plugin.o osdemo.c
    $OSDEMO_LD $CFLAGS -shared -o libosdemo_plugin.so osdemo_plugin.o -L$osmesaprefix/lib $LIBS32 $llvmlibs
    $CC $CFLAGS -o dlopen_test "$srcdir/osdemo/dlopen_test.c" -ldl
    ./dlopen_test ./libosdemo_plugin.so osdemo_main image_plugin.tga
    # the whole static GLU linked into a shared object: fails if GLU isn't position-independent code
    # (the plug-in above only uses GLU's quadrics, which link either way)
    if [ "$mangled" = 1 ]; then glulib=libMangledGLU.a; else glulib=libGLU.a; fi
    # (only if the static GLU is in the prefix: with BUILD_GLU=0 and MANGLED=0, -lGLU can be the system's)
    if [ -f "$osmesaprefix/lib/$glulib" ] &&
        ! $CC $CFLAGS -shared -o libglu_pic_test.so -Wl,--whole-archive "$osmesaprefix/lib/$glulib" -Wl,--no-whole-archive; then
        echo "Error: $osmesaprefix/lib/$glulib can't be linked into a shared object: it is not position-independent code"
        exit 1
    fi
fi
set +x
print_elapsed "osdemo build and run" $osdemostart
fi # buildosdemo == 1

print_elapsed "Total" 0
exit

# Useful information:
# Configuring osmesa 9.2.2:
# http://www.paraview.org/Wiki/ParaView/ParaView_And_Mesa_3D#OSMesa.2C_Mesa_without_graphics_hardware

# MESA_GL_VERSION_OVERRIDE with OSMesa should not be used before Mesa 11.2,
# + patch for earlier versions:
# https://cmake.org/pipermail/paraview/2015-December/035804.html
# patch: http://public.kitware.com/pipermail/paraview/attachments/20151217/4854b0ad/attachment.bin

# llvmpipe vs swrast benchmarks:
# https://cmake.org/pipermail/paraview/2015-December/035807.html

#env MESA_GL_VERSION_OVERRIDE=3.2 MESA_GLSL_VERSION_OVERRIDE=150 ./osdemo32

# Local Variables:
# indent-tabs-mode: nil
# sh-basic-offset: 4
# sh-indentation: 4
