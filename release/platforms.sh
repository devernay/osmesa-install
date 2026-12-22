# shellcheck shell=bash
# The release platforms: the archive suffix (osmesa-install-<tag>-<platform>.tar.xz) and its
# description for the release notes, one per line. Sourced by common.sh, finalize.sh, notes.sh and
# published.sh.
# A new platform also needs its job (and NAME) in .github/workflows/release.yml. Keep in step
# with it: the archive table in README.md ("Prebuilt binaries"). The release job's ALLOW_MISSING
# is built from this list (macos*, linux-*).
platform_table='macos14-arm64|macOS 14.0 and later (VFX Reference Platform CY2026-2027), arm64
macos14-x86_64|macOS 14.0 and later (VFX Reference Platform CY2026-2027), x86_64
macos15-arm64|macOS 15.0 and later, arm64
macos15-x86_64|macOS 15.0 and later, x86_64
windows-ucrt64-x86_64|Windows 10 and later, x86_64, MSYS2 UCRT64 (MinGW-w64 gcc), only Windows system DLLs
windows-clangarm64-aarch64|Windows 11 on ARM, ARM64, MSYS2 CLANGARM64 (clang, libc++), only Windows system DLLs
windows-msvc-mt-x86_64|Windows 10 and later, x86_64, MSVC (cl), static CRT (/MT), only Windows system DLLs
windows-msvc-md-x86_64|Windows 10 and later, x86_64, MSVC (cl), DLL CRT (/MD), needs the Visual C++ runtime DLLs
windows-msvc-mt-aarch64|Windows 11 on ARM, ARM64, MSVC (cl), static CRT (/MT), only Windows system DLLs
windows-msvc-md-aarch64|Windows 11 on ARM, ARM64, MSVC (cl), DLL CRT (/MD), needs the Visual C++ runtime DLLs
linux-x86_64|Linux x86_64, glibc 2.34+ (Rocky/RHEL 9, gcc-toolset-14), no libdrm
linux-aarch64|Linux aarch64, glibc 2.34+ (Rocky/RHEL 9, gcc-toolset-14), no libdrm'
# the platform names, space-separated
release_platforms=$(echo "$platform_table" | cut -d'|' -f1 | tr '\n' ' ')
release_platforms=${release_platforms% }
# the platforms whose job also publishes Mesa's WGL DLLs, as mesa-wgl-<tag>-<platform>.zip: the
# matrix entries with wgl: true in .github/workflows/release.yml (notes.sh describes each zip by
# its architecture)
# shellcheck disable=SC2034 # used by published.sh, publish-new.sh's checks, finalize.sh and notes.sh
wgl_platforms="windows-ucrt64-x86_64 windows-clangarm64-aarch64"
