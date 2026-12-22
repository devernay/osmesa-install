# osmesa-install

Script and patches to build and install variations of [OSMesa](https://gitlab.freedesktop.org/mesa/mesa/-/blob/mesa-25.0.7/docs/osmesa.rst), Mesa's off-screen rendering interface:
- "mangled" or not (in mangled OSMesa, all functions start with `mgl` instead of `gl`)
- debug or not
- choice of osmesa driver: `swrast`, `softpipe`, `llvmpipe` or `swr` (`swrast` and `swr` only with Mesa 18.3.6, and `swr` not on macOS; Mesa 25.0.7 and later have `llvmpipe` and `softpipe`)
- possibility to also compile and install LLVM for the `llvmpipe` driver: 19.1.7 for Mesa 25.0.7 and later, 6.0.1 (or 4.0.1, 3.4.2) for Mesa 18.3.6
- Mesa 25.0.7 (default), the last Mesa release with OSMesa (meson, see below), or Mesa 18.3.6 (`OSMESA_VERSION=18.3.6`, autoconf; the default on macOS before 10.12, where Mesa 25 was never tested)
- Mesa 26.3.1 (`OSMESA_VERSION=26.3.1`, opt-in): OSMesa, removed in Mesa 25.1, is put back by the script (see [PATCHES.md](PATCHES.md#6b-mesa-2631-opt-in)). It needs meson 1.5.0 or later. The weekly workflow builds and tests it on macOS arm64, Linux x86_64 and aarch64, and Windows x86_64 (MSYS2 UCRT64, and MSVC with `/MD`), without the piglit gate; nothing built from it is published
- Mesa main (`OSMESA_VERSION=main`, unsupported, for tracking only): a snapshot of Mesa's main branch, downloaded again at every run, built with the patches and the OSMesa frontend of 26.3.1 (see [PATCHES.md](PATCHES.md#6c-mesa-main-tracking)). The weekly workflow builds it on Linux x86_64 to show what the next Mesa release will need; it is expected to break as Mesa moves on, and nothing built from it is published

## Prerequisites (macOS)

Xcode or the Command Line Tools, plus the following, e.g. from MacPorts:
```
sudo port install cmake pkgconfig xz meson ninja bison flex py313-mako py313-yaml py313-packaging
```
and pass that Python with `PYTHON` (e.g. `PYTHON=/opt/local/bin/python3.13`): Mesa 25.0.7's meson build needs Python 3 with the `mako`, `yaml` (PyYAML) and `packaging` modules (or `python3 -m pip install mako pyyaml packaging`).

For Mesa 18.3.6 (`OSMESA_VERSION=18.3.6`, autoconf build; the default before macOS 10.12), instead of meson, ninja and the Python 3 modules:
```
sudo port install python27 autoconf automake libtool gsed
sudo port select --set python python27
```
- GNU sed (`gsed`; `brew install gnu-sed` on Homebrew) is required for Mesa 18.3.6 and earlier: Mesa's configure is run with `SED=gsed` on macOS. It is not needed for Mesa 25.0.7.
- `xz` provides `xzcat`, used to unpack the Mesa and LLVM tarballs (macOS doesn't ship it).
- On macOS older than 10.12, the script also needs MacPorts `clang-9.0`, and on 10.6 and older, `coreutils` (for `gsort`).

## Prerequisites (Linux)

On Debian/Ubuntu: `sudo apt-get install build-essential cmake pkg-config xz-utils zlib1g-dev meson ninja-build python3-mako python3-yaml python3-packaging bison flex freeglut3-dev` (`freeglut3-dev` provides `GL/glut.h`, needed to compile the osdemo tests). Mesa 18.3.6 (`OSMESA_VERSION=18.3.6`) needs autoconf, automake, libtool and Python 2 instead of meson, ninja and the Python 3 modules (current Debian/Ubuntu releases no longer package Python 2, and CI only builds 18.3.6 on macOS).

## Prerequisites (Windows)

Mesa 25.0.7 and the opt-in 26.3.1 build on current MSYS2 (with meson). Mesa 18.3.6 doesn't: it uses SCons with Python 2, which MSYS2 no longer has.

In an MSYS2 UCRT64 shell (the one CI builds with): `pacman -S make patch diffutils tar xz curl bison flex autoconf automake libtool mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils mingw-w64-ucrt-x86_64-pkgconf mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-meson mingw-w64-ucrt-x86_64-ninja mingw-w64-ucrt-x86_64-python mingw-w64-ucrt-x86_64-python-mako mingw-w64-ucrt-x86_64-python-yaml mingw-w64-ucrt-x86_64-python-packaging mingw-w64-ucrt-x86_64-zlib mingw-w64-ucrt-x86_64-llvm mingw-w64-ucrt-x86_64-freeglut`, then e.g. `env OSMESA_VERSION=25.0.7 LLVM_PREFIX=/ucrt64 PYTHON=/ucrt64/bin/python3 bash ../osmesa-install.sh` (MSYS2's static LLVM libraries need zlib, and make the programs depend on MSYS2's `libzstd.dll`; nothing tests them. CI and the release builds use LLVM 19.1.7 built by the script, e.g. `LLVM_PREFIX=$HOME/llvm-19.1.7 LLVM_VERSION=19.1.7`, which takes 1.5-2 h on Windows.) Only the static library is supported on Windows (no `SHARED=1`). Programs linking it also need `-lsynchronization -lws2_32` (see `pkg-config --static --libs osmesa`). With `WGL=1 MANGLED=0`, the script also keeps Mesa's WGL `opengl32.dll` and `libgallium_wgl.dll` in `$OSMESA_PREFIX/bin`: a software OpenGL (llvmpipe) that a program uses instead of the system's when both DLLs are next to it. On Windows on ARM, use an MSYS2 CLANGARM64 shell (the release builds use it), the `mingw-w64-clang-aarch64-*` packages instead of `mingw-w64-ucrt-x86_64-*` (`clang` and `lld` instead of `gcc` and `binutils`), `CC=clang CXX=clang++`, and `/clangarm64` instead of `/ucrt64`; the release builds use the LLVM the script builds there, not MSYS2's, which nothing tests on ARM64. A MINGW64 shell (`mingw-w64-x86_64-*`, `/mingw64`) should work the same way, but nothing tests it.

## Usage

- configure it with environment variables, which the script's header lists with their defaults: `OSMESA_PREFIX`, `OSMESA_VERSION`, `OSMESA_DRIVER`,
  `LLVM_PREFIX`, `LLVM_BUILD`, `LLVM_VERSION`, `MANGLED`, `SHARED`, `WGL`, `DEBUG`, `MKJOBS`, `PYTHON`, `CC`, `CXX`, ...
- compile and install:
```
mkdir build
cd build
bash ../osmesa-install.sh
```
  (the script needs bash: `sh` is not bash on e.g. Debian/Ubuntu)
- there is a test program on the `osdemo` directory, with a few checks, and a multithreaded test (`osdemo/osmesa_mt_test.c`), which the script runs at the end; on Linux, with the static library of Mesa 25.0.7 or later, it also builds the osdemo as a plug-in (a shared object) and loads it with `dlopen` (`osdemo/dlopen_test.c`)
- An older macOS than the one building: set `MACOSX_DEPLOYMENT_TARGET` (e.g. `14.0`), and optionally `SDKROOT`. The script passes it to LLVM (`CMAKE_OSX_DEPLOYMENT_TARGET`), Mesa, GLU and the osdemos (`-mmacosx-version-min`). The osdemo test runs on the build machine, so the target can't be newer than it.
- LLVM (for the `llvmpipe` driver): by default (`LLVM_BUILD=auto`), the script uses the LLVM in `LLVM_PREFIX` (`/opt/llvm`) if it is suitable for the Mesa version (version, RTTI, static libraries), and downloads and builds it there if `LLVM_PREFIX` contains no LLVM. An existing, unsuitable LLVM is never replaced automatically: the script stops, and you can give another `LLVM_PREFIX` (e.g. `/opt/llvm-15.0.7` for Mesa 25.0.7), or use `LLVM_BUILD=1` to rebuild it in place. `LLVM_BUILD=0` never builds LLVM. If `LLVM_VERSION` is set and the suitable LLVM in `LLVM_PREFIX` has another version, the script builds `LLVM_VERSION` into `LLVM_PREFIX`, replacing that LLVM: don't set `LLVM_VERSION` with the prefix of an LLVM you want to keep. With `LLVM_SYSTEM=1`, if `LLVM_PREFIX` has no suitable LLVM, the newest suitable LLVM installed by MacPorts, Homebrew or the system is used instead (skipping those built for a newer macOS than `MACOSX_DEPLOYMENT_TARGET`). LLVM is still linked statically, but the result then depends on that LLVM's own dependencies (e.g. `libzstd`, `libxml2` from MacPorts or Homebrew) and minimum macOS version: use it for local builds, not for redistributed plugins. The same goes for a MacPorts or Homebrew LLVM given with `LLVM_PREFIX` (e.g. `/opt/local/libexec/llvm-22`): the script then also links with `-L/opt/local/lib` (or Homebrew's `lib`; meson builds, Mesa 25 and later), where those dependencies are, and the programs also take `libz` from there.

## Prebuilt binaries (GitHub releases)

The [releases](https://github.com/devernay/osmesa-install/releases) named `osmesa-mesa-<Mesa version>-llvm-<LLVM version>[-r<N>]` have prebuilt, static, mangled OSMesa (llvmpipe and softpipe) with GLU and the static LLVM libraries it needs, so that plug-ins can link OSMesa without building Mesa and LLVM:

| Archive suffix | Platform |
|---|---|
| `macos14-arm64`, `macos14-x86_64` | macOS 14.0 and later (`MACOSX_DEPLOYMENT_TARGET=14.0`, the VFX Reference Platform's), built on GitHub's macOS 15 runners |
| `macos15-arm64`, `macos15-x86_64` | macOS 15.0 and later (`MACOSX_DEPLOYMENT_TARGET=15.0`), built on the same runners |
| `windows-ucrt64-x86_64` | Windows 10 and later, MSYS2 UCRT64 (MinGW-w64 gcc); only Windows system DLLs are needed |
| `windows-clangarm64-aarch64` | Windows 11 on ARM, MSYS2 CLANGARM64 (clang, libc++); only Windows system DLLs are needed |
| `windows-msvc-mt-x86_64` | Windows 10 and later, MSVC (`cl`), static CRT (`/MT`); only Windows system DLLs are needed |
| `windows-msvc-md-x86_64` | Windows 10 and later, MSVC (`cl`), DLL CRT (`/MD`); needs the Visual C++ runtime DLLs |
| `windows-msvc-mt-aarch64` | Windows 11 on ARM, MSVC (`cl`, ARM64), static CRT (`/MT`); only Windows system DLLs are needed |
| `windows-msvc-md-aarch64` | Windows 11 on ARM, MSVC (`cl`, ARM64), DLL CRT (`/MD`); needs the Visual C++ runtime DLLs |
| `linux-x86_64`, `linux-aarch64` | Linux with glibc 2.34 or later (Rocky/RHEL 9, gcc-toolset-14; link with gcc-toolset-14 or newer); no libdrm |

The archives are named `osmesa-install-<tag>-<platform>.tar.xz`. The first release, `osmesa-mesa-25.0.7-llvm-19.1.7`, has no Windows ARM64 or MSVC archive, and its macOS archives are named `macos-arm64` and `macos-x86_64` (target 14.0); it stays as it is (a pre-release), so pins of it keep working. From `osmesa-mesa-25.0.7-llvm-19.1.7-r2` on, the macOS archives are `macos14-*` and `macos15-*`. The MSVC archives are in the releases from `osmesa-mesa-25.0.7-llvm-19.1.7-r4` on (x86_64) and from `-r5` on (ARM64); from `-r5` on, they pass the piglit gate before they are published. Each archive has one top-level directory with `osmesa/include/`, `osmesa/lib/` (`libMangledOSMesa32.a`, `libMangledGLU.a`), `osmesa/lib/pkgconfig/osmesa.pc` (relocatable, for `pkg-config --static --libs osmesa`; `Libs.private` lists the LLVM and system libraries), `osmesa/lib/cmake/OSMesa/` (for CMake's `find_package(OSMesa CONFIG)`, see [USING.md](USING.md#linking)), `llvm/bin/llvm-config` with `llvm/lib/libLLVM*.a` and `llvm/include/`, `link-flags.txt` (the libraries to link, in order), `licenses/`, and a `README.txt` with the versions and build flags (the MSVC archives differ: see [USING.md](USING.md#msvc-archives)). Each archive has its checksum in `<archive>.sha256`, and `SHA256SUMS` lists them all (`sha256sum -c`, or `shasum -a 256 -c` on macOS).

From `osmesa-mesa-25.0.7-llvm-19.1.7-r6` on, a release also has `mesa-wgl-<tag>-windows-clangarm64-aarch64.zip`, Mesa's software OpenGL for Windows 11 on ARM, and from `-r8` on also `mesa-wgl-<tag>-windows-ucrt64-x86_64.zip`, the same for Windows 10 and later on x86_64: `opengl32.dll` and `libgallium_wgl.dll` (llvmpipe, unmangled, built with `WGL=1 MANGLED=0`), which only need Windows system DLLs. Put both next to a program to use them instead of the system's `opengl32.dll`. Before it is published, a test creates a WGL context with it, checks that the renderer is llvmpipe, and draws.

[USING.md](USING.md) explains how to link these archives, or the libraries the script installs, into a program or a plug-in: link flags, CMake, the MSVC archives and their C runtime, plug-ins, the shader cache. [release/README.md](release/README.md) explains how releases are made and tested.

## Mesa 25.0.7

Mesa 25.0.7 is the last Mesa release with OSMesa (it was removed in 25.1), and the default. It is thread-safe without patches, and the script adds back mangling support and per-context driver selection (see [PATCHES.md](PATCHES.md)). Mesa 18.3.6 is still available with `env OSMESA_VERSION=18.3.6 bash ../osmesa-install.sh`. If `/opt/llvm` has the LLVM 6.0.1 built for Mesa 18.3.6 by an older version of this script, the script stops rather than replace it: use another `LLVM_PREFIX` (e.g. `/opt/llvm-19.1.7`), or keep `OSMESA_VERSION=18.3.6`. Likewise, use another `OSMESA_PREFIX` to keep an existing 18.3.6 installation.

Mesa 25.0.7 needs meson, ninja, and Python 3 with the `mako`, `yaml` (PyYAML) and `packaging` modules (see the prerequisites above; the script checks for them), and:
- LLVM 15 or later for `llvmpipe` (15.0.7, 19.1.7, 22.1.8 and 23.1.4 were tested). LLVM 19.1.7, the version used by Mesa 25.0's CI, is built by default if `LLVM_PREFIX` has no LLVM. The LLVM built by the script has no dependencies besides the system libraries, so it is the one to use for redistributed binaries.

## Why these patches?

OSMesa is used here by applications that render with OpenGL from many threads, without a GPU, in the same process as the system's OpenGL. Stock Mesa supports neither. See [PATCHES.md](PATCHES.md) for why OSMesa is used, what each patch does, and which of these fixes are now upstream.

## Notes and caveats

Mesa 18.3.6 is the last Mesa that builds with autoconf (removed in 19.0). Mesa 19.2.2 removed GL symbol mangling, which `patches/mesa-25.0.7/mgl-namespace.patch` puts back. See [PATCHES.md](PATCHES.md#5-status-in-current-mesa) (status in current Mesa) and [Mesa 25.0.7, the default](PATCHES.md#6-mesa-2507-the-default).

For Mesa 18.3.6 and older, pick the right LLVM version:
- Mesa 17.1.10 - 17.3.9 were tested with LLVM 4.0.1.
- Mesa 18.0.4 - 18.3.6 were tested with LLVM 6.0.1.
- LLVM 9 and LLVM 13 hang in osdemo16 for Mesa versions up to 18.2.8 (Mesa 18.3.6 seems to run OK).

For mangled OSMesa, the script also adds to `GL/gl_mangle.h` the functions declared only in the GLES headers, which Mesa's generator misses (see [PATCHES.md](PATCHES.md)).
