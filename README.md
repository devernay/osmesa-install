# osmesa-install

Script and patches to build and install variations of OSMesa http://www.mesa3d.org/osmesa.html:
- "mangled" or not (in mangled OSMesa, all functions start with `mgl` instead of `gl`)
- debug or not
- choice of osmesa driver: `swrast`, `softpipe`, `llvmpipe` or `swr` (`swrast` and `swr` only with Mesa 18.3.6, and `swr` not on macOS; Mesa 25.0.7 has `llvmpipe` and `softpipe`)
- possibility to also compile and install LLVM for the `llvmpipe` driver: 19.1.7 for Mesa 25.0.7, 6.0.1 (or 4.0.1, 3.4.2) for Mesa 18.3.6
- Mesa 25.0.7 (default), the last Mesa release with OSMesa (meson, see below), or Mesa 18.3.6 (`OSMESA_VERSION=18.3.6`, autoconf; the default on macOS before 10.12, where Mesa 25 was never tested)
- Mesa 26.3.1 (`OSMESA_VERSION=26.3.1`, opt-in): OSMesa, removed in Mesa 25.1, is put back by the script (see [PATCHES.md](PATCHES.md#6b-mesa-2631-opt-in)). It needs meson 1.5.0 or later. It is tested on macOS arm64 and Linux aarch64; Linux x86_64 and Windows are built and tested by the weekly workflow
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

Only Mesa 25.0.7 can be built on current MSYS2: Mesa 18.3.6 uses SCons with Python 2, which MSYS2 no longer has.

In an MSYS2 UCRT64 shell (the one CI builds with): `pacman -S make patch diffutils tar xz curl bison flex autoconf automake libtool mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-binutils mingw-w64-ucrt-x86_64-pkgconf mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-meson mingw-w64-ucrt-x86_64-ninja mingw-w64-ucrt-x86_64-python mingw-w64-ucrt-x86_64-python-mako mingw-w64-ucrt-x86_64-python-yaml mingw-w64-ucrt-x86_64-python-packaging mingw-w64-ucrt-x86_64-zlib mingw-w64-ucrt-x86_64-llvm mingw-w64-ucrt-x86_64-freeglut`, then e.g. `env OSMESA_VERSION=25.0.7 LLVM_PREFIX=/ucrt64 PYTHON=/ucrt64/bin/python3 bash ../osmesa-install.sh` (MSYS2's static LLVM libraries need zlib, and make the programs depend on MSYS2's `libzstd.dll`; nothing tests them. CI and the release builds use LLVM 19.1.7 built by the script, e.g. `LLVM_PREFIX=$HOME/llvm-19.1.7 LLVM_VERSION=19.1.7`, which takes 1.5-2 h on Windows.) Only the static library is supported on Windows (no `SHARED=1`). Programs linking it also need `-lsynchronization -lws2_32` (see `pkg-config --static --libs osmesa`). On Windows on ARM, use an MSYS2 CLANGARM64 shell (the release builds use it), the `mingw-w64-clang-aarch64-*` packages instead of `mingw-w64-ucrt-x86_64-*` (`clang` and `lld` instead of `gcc` and `binutils`), `CC=clang CXX=clang++`, and `/clangarm64` instead of `/ucrt64`; the release builds use the LLVM the script builds there, not MSYS2's, which nothing tests on ARM64. A MINGW64 shell (`mingw-w64-x86_64-*`, `/mingw64`) should work the same way, but nothing tests it.

## Usage

- configure it with environment variables (`OSMESA_PREFIX`, `OSMESA_VERSION`, `LLVM_PREFIX`, `LLVM_BUILD`,
  ...): the script's header describes the main ones
- compile and install:
```
mkdir build
cd build
bash ../osmesa-install.sh
```
  (the script needs bash: `sh` is not bash on e.g. Debian/Ubuntu)
- there is a test program on the `osdemo` directory, with a few checks, and a multithreaded test (`osdemo/osmesa_mt_test.c`), which the script runs at the end; on Linux, with the static library of Mesa 25.0.7 or later, it also builds the osdemo as a plug-in (a shared object) and loads it with `dlopen` (`osdemo/dlopen_test.c`)
- An older macOS than the one building: set `MACOSX_DEPLOYMENT_TARGET` (e.g. `14.0`), and optionally `SDKROOT`. The script passes it to LLVM (`CMAKE_OSX_DEPLOYMENT_TARGET`), Mesa, GLU and the osdemos (`-mmacosx-version-min`). The osdemo test runs on the build machine, so the target can't be newer than it.
- LLVM (for the `llvmpipe` driver): by default (`LLVM_BUILD=auto`), the script uses the LLVM in `LLVM_PREFIX` (`/opt/llvm`) if it is suitable for the Mesa version (version, RTTI, static libraries), and downloads and builds it there if `LLVM_PREFIX` contains no LLVM. An existing, unsuitable LLVM is never replaced automatically: the script stops, and you can give another `LLVM_PREFIX` (e.g. `/opt/llvm-15.0.7` for Mesa 25.0.7), or use `LLVM_BUILD=1` to rebuild it in place. `LLVM_BUILD=0` never builds LLVM. With `LLVM_SYSTEM=1`, if `LLVM_PREFIX` has no suitable LLVM, the newest suitable LLVM installed by MacPorts, Homebrew or the system is used instead (skipping those built for a newer macOS than `MACOSX_DEPLOYMENT_TARGET`). LLVM is still linked statically, but the result then depends on that LLVM's own dependencies (e.g. `libzstd`, `libxml2` from MacPorts or Homebrew) and minimum macOS version: use it for local builds, not for redistributed plugins. The same goes for a MacPorts or Homebrew LLVM given with `LLVM_PREFIX` (e.g. `/opt/local/libexec/llvm-22`): the script then also links with `-L/opt/local/lib` (or Homebrew's `lib`; meson builds, Mesa 25 and later), where those dependencies are, and the programs also take `libz` from there.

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

The archives are named `osmesa-install-<tag>-<platform>.tar.xz`. The first release, `osmesa-mesa-25.0.7-llvm-19.1.7`, has no Windows ARM64 archive, and its macOS archives are named `macos-arm64` and `macos-x86_64` (target 14.0); it stays as it is, so pins of it keep working. From `osmesa-mesa-25.0.7-llvm-19.1.7-r2` on, the macOS archives are `macos14-*` and `macos15-*`. The MSVC ARM64 archives (`windows-msvc-*-aarch64`) are in the releases after `osmesa-mesa-25.0.7-llvm-19.1.7-r4`. Each archive has one top-level directory with `osmesa/include/`, `osmesa/lib/` (`libMangledOSMesa32.a`, `libMangledGLU.a`), `osmesa/lib/pkgconfig/osmesa.pc` (relocatable, for `pkg-config --static --libs osmesa`; `Libs.private` lists the LLVM and system libraries), `llvm/bin/llvm-config` with `llvm/lib/libLLVM*.a` and `llvm/include/`, `link-flags.txt` (the libraries to link, in order), `licenses/`, and a `README.txt` with the versions and build flags (the MSVC archives differ: see below). Each archive has its checksum in `<archive>.sha256`, and `SHA256SUMS` lists them all (`sha256sum -c`, or `shasum -a 256 -c` on macOS).

### MSVC archives

The `windows-msvc-*` archives are for programs and plug-ins built with Microsoft's compiler (`cl`, x64 or ARM64), which can't link the MinGW archives. The ARM64 ones are native ARM64, not Arm64EC: an Arm64X binary can link them into its ARM64 half only. They have the same layout, with `MangledOSMesa32.lib`, `MangledGLU.lib` and only the `LLVM*.lib` that OSMesa needs, no pkg-config file, and a `link-flags.txt` with library names for `link.exe`. They are built by [`release/windows-msvc-build.sh`](release/windows-msvc-build.sh), not by `osmesa-install.sh` (gcc and clang only), with the same patches and Mesa options, and the same LLVM options.

Pick the archive with the CRT the rest of your program uses, and compile everything that links it with that CRT, also in Debug builds (not `/MTd` or `/MDd`). With another CRT, the link either fails (LNK2038, RuntimeLibrary mismatch, when your code uses the C++ standard library) or only warns (LNK4098) and gives a program with two C runtimes, which can crash: treat LNK4098 as an error. The archives are built with the MSVC toolset of GitHub's `windows-2025` runners for x64, and of its `windows-11-arm` runners (native ARM64 toolset) for ARM64 (its version is under "Built with" in their `README.txt`): link them with that toolset or a newer one, and with `/MD`, the Visual C++ runtime installed must be at least as new.
- `windows-msvc-mt-x86_64` and `windows-msvc-mt-aarch64`, static CRT (`/MT`, CMake's `MultiThreaded`): the program or plug-in contains the CRT and only needs Windows system DLLs. This is what openfx-misc's MSVC plug-ins use, and the usual choice for a self-contained plug-in.
- `windows-msvc-md-x86_64` and `windows-msvc-md-aarch64`, DLL CRT (`/MD`, CMake's `MultiThreadedDLL`, its default): the program needs the Visual C++ runtime DLLs (`VCRUNTIME140.dll`, `MSVCP140.dll`, from the Visual C++ Redistributable, which the host application usually ships) and the UCRT (part of Windows 10 and later).

With CMake, `find_package(OSMesa CONFIG)` (set `OSMesa_DIR` to `<dir>/osmesa/lib/cmake/OSMesa`) defines `OSMesa::OSMesa` and `OSMesa::GLU`, and `OSMesa_MSVC_RUNTIME_LIBRARY` (`MultiThreaded` or `MultiThreadedDLL`) to use as `CMAKE_MSVC_RUNTIME_LIBRARY` (which needs policy CMP0091: `cmake_minimum_required(VERSION 3.15)` or later; with an older minimum, CMake ignores it and compiles with `/MD`). Without CMake:
```
cl /MT /I<dir>\osmesa\include /DUSE_MGL_NAMESPACE myplugin.cpp /link /LIBPATH:<dir>\osmesa\lib /LIBPATH:<dir>\llvm\lib <the contents of link-flags.txt>
```
(`/MD` with the `md` archive). The release workflow builds each with `cl` from Visual Studio on GitHub's `windows-2025` (x64) or `windows-11-arm` (ARM64) runners, and links and runs the multithreaded test and `osdemo` against each unpacked archive, with CMake and with `link-flags.txt`.

### Making a release

The releases are built by [`.github/workflows/release.yml`](.github/workflows/release.yml), on GitHub's runners. If GitHub's macOS or Linux runners are unavailable (it happens for open-source projects), those archives can instead be built locally: macOS by [`release/macos-vm.sh`](release/macos-vm.sh) in macOS 14 [tart](https://tart.run) VMs (step 5), Linux by [`release/linux-local.sh`](release/linux-local.sh) in containers (step 6). The binaries are never committed to git: they are attached to the GitHub release as assets.

1. **Set the versions** in `release.yml`: `CI_MESA_VERSION` (and the `patches/mesa-<version>/**` path that makes pull requests run the workflow), `CI_LLVM_VERSION`, and the default tag in the `NAME` of each archive (used by runs that aren't on a tag). The tag must be `osmesa-mesa-<CI_MESA_VERSION>-llvm-<CI_LLVM_VERSION>`, optionally with a revision `-r<N>` (see below); the publish jobs check this.
2. **Merge** the change to `master`. Pull requests that change `release.yml`, `release/`, `.github/macports-mesa25.yaml`, the released Mesa's patches (`patches/mesa-25.0.7/`) or `patches/piglit-*/` build and check every platform, including the piglit gate, but upload nothing. For an `osmesa-install.sh` change that affects the build, run the workflow by hand on the branch (`gh workflow run release.yml --ref <branch>`).
3. **Run the workflow by hand on `master`**: `gh workflow run release.yml --ref master` (or Actions, release, Run workflow). A tag's run can only use the LLVM caches of `master` (those of pull requests and other branches are out of its reach), so this builds LLVM once per platform where the tag can use it. It also keeps the archives as workflow artifacts for a few days, to inspect them before publishing. Without a recent run on `master` (caches unused for 7 days are evicted), the tag's run builds LLVM itself, up to 2 hours longer.
4. **Push the tag**: `git tag <tag> && git push origin <tag>`, with `<tag>` = `osmesa-mesa-<mesa>-llvm-<llvm>`, or `osmesa-mesa-<mesa>-llvm-<llvm>-r<N>` with the next unused `N` for a later release of the same versions (see below). The workflow then runs three stages:
   - **LLVM**, one job per platform: restores LLVM from the cache, or builds it with `osmesa-install.sh` and caches it.
   - **OSMesa**, one job per platform, after its LLVM: builds and tests OSMesa, GLU and the osdemos; checks the mangling, the macOS architecture and minimum version, that only system libraries are needed, and that there's no libdrm on Linux; packages `osmesa-install-<tag>-<platform>.tar.xz`; links a test program against the unpacked archive with its documented flags (CMake and pkg-config on Linux; `link-flags.txt` on macOS and on Windows with MSYS2, with the C and the C++ driver; CMake and `link-flags.txt` with `cl` for the MSVC archives, which also check the CRT) and runs it; and, on Linux and for the MSVC archives, runs the [piglit gate](#testing-with-piglit-release-gate) on it.
   - **Publish**, one job per platform (Windows: MSYS2 and MSVC together), as soon as its OSMesa jobs finish: adds the platform's archives to the GitHub release, with an `<archive>.sha256` next to each, and checks that their anonymous download matches it. An archive already in the release is never replaced: the job leaves out the platforms whose archive and `.sha256` are already there (in a re-run, the artifacts of earlier attempts), and an archive already there without its `.sha256` is skipped if identical and makes the job fail if different. The first platform to finish creates the release, as a **pre-release**, so that no binary is lost if another platform fails or is slow. If one macOS or Linux architecture fails (even in its LLVM job), the other one is still published. Cancelling the run stops publishing.
   - **Release**, at the end: downloads every archive anonymously, checks it against its `.sha256`, writes `SHA256SUMS`, and makes the release a full release if every platform's archive is there (and the latest release, unless a newer `osmesa-mesa-*` release exists). Otherwise it stays a pre-release and the job fails, listing the missing platforms (except when only archives built locally are missing: the macOS ones with `CI_MACOS_ON_VM=1`, the Linux ones with `CI_LINUX_LOCAL=1`).

   If a platform fails for a transient reason (runner, network, cache): re-run the failed jobs (Actions, the run, Re-run failed jobs, or `gh run rerun <run> --failed`). A re-run builds the same tagged commit, but only the platforms missing from the release: on a tag, each LLVM and OSMesa job first checks whether its platform's archive and its `.sha256` are already in the release and, if so, skips its other steps. So the archives already published are not rebuilt (they are not bit-for-bit reproducible), even though GitHub also re-runs every job that depends on a failed one, and a re-run that adds the missing platforms ends green. If an upload broke off, the job says which asset to delete (`gh release delete-asset <tag> <file>`) before re-running. If an OSMesa job finds no cached LLVM (e.g. the cache save failed), it builds LLVM itself. If the failure needs a fix in the repository: merge the fix and push a new tag with a revision (see below); the failed pre-release stays as it is.
5. **Only if GitHub's macOS runners are unavailable** (the macOS jobs stay queued or fail): set the repository variable `CI_MACOS_ON_VM` to `1` (Settings, Secrets and variables, Actions, Variables) before pushing the tag; the macOS jobs are then skipped on tags, and the release stays a pre-release with the Windows and Linux archives. If the tag was already pushed, don't cancel the run (that would also stop Windows and Linux): the other platforms are still published, and a macOS job that runs later can't replace archives already in the release. Then, on a Mac with Apple Silicon and [tart](https://tart.run), run `release/macos-vm.sh --upload <tag>`. It builds each architecture from `git archive <tag>` in a throwaway macOS 14 VM without network (x86_64 under Rosetta), runs the workflow's checks, adds the archives to the release with `release/publish.sh`, and runs `release/finalize.sh`. Its VM runs macOS 14, so it only builds the `macos14` archives (the `macos15` ones, target 15.0, need macOS 15 or later to run the osdemo test), and the release stays a pre-release: once GitHub's macOS runners are back, delete the variable and run the workflow on the tag (`gh workflow run release.yml --ref <tag>`). That run builds only the platforms missing from the release, here the `macos15` archives, adds them and makes the release a full release; the jobs of the platforms already published skip their build. `macos-vm.sh` takes about 1h15. Don't run `macos-vm.sh` while the workflow's release job is running (if they overlapped, re-run `release/finalize.sh <tag>`). Without `--upload`, `macos-vm.sh` only builds the archives (from HEAD if the tag doesn't exist yet), to test the build; its header lists the requirements and settings.
6. **Only if GitHub's Linux build runners are unavailable**: the same, with the repository variable `CI_LINUX_LOCAL` set to `1` (it skips only the Linux build jobs on tags: the publish and release jobs still need GitHub's `ubuntu-24.04` runners) and `release/linux-local.sh --upload <tag>`, on any machine with [podman](https://podman.io) (or `CONTAINER=docker`) and network access. It runs [`release/linux-build.sh`](release/linux-build.sh), the same steps as the workflow's Linux jobs, in a throwaway `rockylinux:9` container per architecture, then adds the archives to the release like `macos-vm.sh`; on Apple Silicon aarch64 takes about 25 min, and x86_64 runs under emulation (hours with qemu, much less with Rosetta), where only piglit's `sanity` profile runs, a weaker gate than the full `llvmpipe_gl` profile. Its header lists the requirements and settings (CPUs, memory, disk, `MAX_LOAD`); delete the variable afterwards.

The release is then at `https://github.com/devernay/osmesa-install/releases/tag/<tag>`, and its files at `https://github.com/devernay/osmesa-install/releases/download/<tag>/<file>`. Archives in a release are never replaced (`release/publish.sh` refuses), and a published release is never modified: other projects pin its archives by SHA-256. To release the same versions again (e.g. after a fix in the script, or with new platforms), push a new tag with a revision, `osmesa-mesa-<mesa>-llvm-<llvm>-r2` (then `-r3`, …); its archives are named after it, and once complete it becomes the latest release, unless a newer `osmesa-mesa-*` release exists. Bump the LLVM cache version (`CI_LLVM_CACHE_VERSION`) if the LLVM build changed.

## Mesa 25.0.7

Mesa 25.0.7 is the last Mesa release with OSMesa (it was removed in 25.1), and the default. It is thread-safe without patches, and the script adds back mangling support and per-context driver selection (see [PATCHES.md](PATCHES.md)). Mesa 18.3.6 is still available with `env OSMESA_VERSION=18.3.6 bash ../osmesa-install.sh`. If `/opt/llvm` has the LLVM 6.0.1 built for Mesa 18.3.6 by an older version of this script, the script stops rather than replace it: use another `LLVM_PREFIX` (e.g. `/opt/llvm-19.1.7`), or keep `OSMESA_VERSION=18.3.6`. Likewise, use another `OSMESA_PREFIX` to keep an existing 18.3.6 installation.

Mesa 25.0.7 needs meson, ninja, and Python 3 with the `mako`, `yaml` (PyYAML) and `packaging` modules (see the prerequisites above; the script checks for them), and:
- LLVM 15 or later for `llvmpipe` (15.0.7, 19.1.7, 22.1.8 and 23.1.4 were tested). LLVM 19.1.7, the version used by Mesa 25.0's CI, is built by default if `LLVM_PREFIX` has no LLVM. The LLVM built by the script has no dependencies besides the system libraries, so it is the one to use for redistributed binaries.

The static library (`libMangledOSMesa32.a`, the default) needs more LLVM components than with Mesa 18. Link with:
```
-lMangledOSMesa32 -lz `llvm-config --link-static --ldflags --libs bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes --system-libs`
```
(or use `pkg-config --static --libs osmesa`).

On Linux, a plug-in that links OSMesa statically should destroy every OSMesa context before it is unloaded, at the latest in its unload action: a context left alive keeps llvmpipe's threads in the host, idle, after the plug-in is unloaded, so a host that reloads the plug-in many times accumulates them. On macOS such a plug-in is never unloaded (dyld keeps images that have thread-local variables, and Mesa and LLVM have some). On Windows, `FreeLibrary` unloads it if it only used softpipe (OSMesa then releases its resources inside `FreeLibrary`); once it has created an llvmpipe context, llvmpipe's threads keep it loaded, because the C runtime's `_beginthreadex` holds a reference to the DLL of each thread it starts until the thread ends, and they only end when the host exits: `FreeLibrary` returns but leaves the plug-in and its idle threads in the host, and loading it again gives the same instance. Neither case hangs; the release workflow checks both, 20 load-render-unload cycles each (with llvmpipe, only the first loads the DLL), with every Windows archive.

A shared library (a plug-in) that links the static libraries should export only its own entry points, with an export list: a version script with `local: *;` on Linux, `-exported_symbols_list` on macOS (as openfx's `add_ofx_plugin()` does for OFX plug-ins). Without one it exports, besides the `mgl*` and `OSMesa*` functions, the symbols of the LLVM libraries it links (tens of thousands), which can clash with another LLVM in the same process. On Windows, a DLL exports only what it marks for export (with Mesa 25.0.7, glapi's functions and globals also stay exported, which is harmless there).

C++20 (VFX Reference Platform CY2027): code using OSMesa can be compiled as C++20 and linked with the default (C++17) static library. Mesa 25.0.7 itself also builds as C++20. See [PATCHES.md](PATCHES.md#c20-vfx-reference-platform-cy2027).

### Shader cache (opt-in)

On macOS and Linux, Mesa 25.0.7's on-disk shader cache is compiled in but off by default: nothing is written to disk unless the program using OSMesa turns it on. With it on, llvmpipe keeps its compiled shaders on disk, so later runs of the same program skip the compilation. In a benchmark compiling 20 shaders, warm runs were about 12 times faster, the first (cold) run about 10% slower, and the cache took about 2 MB. This helps most when many short processes compile the same shaders, e.g. one process per rendered frame. Mesa 25.0.7 has no shader cache on Windows.

To turn it on, set these environment variables:
- `MESA_SHADER_CACHE_DISABLE=false` turns the cache on;
- `MESA_SHADER_CACHE_DIR`: always give a directory of your own, e.g. a cache directory of the host or of the plug-in. Without it, Mesa uses `$XDG_CACHE_HOME/mesa_shader_cache_db` (or `~/.cache/…`), the user's cache shared with every other Mesa, and also deletes its old `mesa_shader_cache` directory there when unused for a week;
- optionally `MESA_SHADER_CACHE_MAX_SIZE` (default 1G).

Set each one only if it isn't already set (`setenv(name, value, 0)`), so that a user's own choice, e.g. `MESA_SHADER_CACHE_DISABLE=true`, wins. Set them before the first `OSMesaCreateContext()`, on the main thread, before any other thread uses OSMesa, e.g. in the plug-in's load action: Mesa reads them once, and `setenv` isn't thread-safe. They apply to the whole process, and to its child processes, so they also affect any other Mesa used there.

The cache needs zlib: on macOS and Linux, link with `-lz`, the system's zlib (it's in `link-flags.txt` and `osmesa.pc`). With the cache compiled in, Mesa also reports one program binary format (`GL_NUM_PROGRAM_BINARY_FORMATS` is 1, whether the cache is on or off), so `glGetProgramBinary()` works; on Windows it stays 0.

### Testing with piglit (release gate)

[`release/piglit.sh`](release/piglit.sh) runs [piglit](https://gitlab.freedesktop.org/mesa/piglit), Mesa's OpenGL test suite, on a release archive. It compares the results with Mesa 25.0.7's CI expectations for llvmpipe and with our own, so that only regressions count. The release workflow runs it on each Linux and Windows MSVC archive before publishing it, and `release/linux-local.sh` on each Linux archive: a regression blocks that archive. It runs on Linux, natively on macOS with MacPorts' cmake, libpng and a Python 3 with mako and numpy, or on Windows for the MSVC archives, in Git Bash with the Visual Studio tools, CMake, Ninja and a Python 3 in `PATH`. For example, on any machine with podman: `release/piglit.sh local osmesa-install-osmesa-mesa-25.0.7-llvm-19.1.7-linux-aarch64.tar.xz sanity llvmpipe_gl`.

[PATCHES.md](PATCHES.md#7-piglit-on-osmesa-release-gate) explains how piglit is patched for OSMesa and what the expectation files hold. Our expected failures are the same on every platform. PATCHES.md also lists the piglit test bugs we patch.

## Why these patches?

OSMesa is used here by applications that render with OpenGL from many threads, without a GPU, in the same process as the system's OpenGL. Stock Mesa supports neither. See [PATCHES.md](PATCHES.md) for why OSMesa is used, what each patch does, and which of these fixes are now upstream.

## Notes and caveats

Mesa 18.3.6 is the last Mesa that builds with autoconf (removed in 19.0). Mesa 19.2.2 removed GL symbol mangling, which `patches/mesa-25.0.7/mgl-namespace.patch` puts back. See [PATCHES.md](PATCHES.md#5-status-in-current-mesa) (status in current Mesa) and [Mesa 25.0.7, the default](PATCHES.md#6-mesa-2507-the-default).

For Mesa 18.3.6 and older, pick the right LLVM version:
- Mesa 17.1.10 - 17.3.9 were tested with LLVM 4.0.1.
- Mesa 18.0.4 - 18.3.6 were tested with LLVM 6.0.1.
- LLVM 9 and LLVM 13 hang in osdemo16 for Mesa versions up to 18.2.8 (Mesa 18.3.6 seems to run OK).

For mangled OSMesa, the script also adds to `GL/gl_mangle.h` the functions declared only in the GLES headers, which Mesa's generator misses (see [PATCHES.md](PATCHES.md)).
