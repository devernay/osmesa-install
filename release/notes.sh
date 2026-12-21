#!/bin/bash
# Release notes for TAG (osmesa-mesa-<mesa version>-llvm-<llvm version>[-r<N>]), on stdout.
# Usage: release/notes.sh TAG
set -eu
tag=$1
repo=${GITHUB_REPOSITORY:-devernay/osmesa-install}
. "$(dirname "$0")/tag.sh"
. "$(dirname "$0")/platforms.sh"
parse_tag "$tag" || { echo "Error: TAG must be osmesa-mesa-<mesa version>-llvm-<llvm version>[-r<N>]" >&2; exit 1; }
commit=${GITHUB_SHA:-$(git -C "$(dirname "$0")" rev-parse "$tag^{commit}" 2>/dev/null || echo "$tag")}
base=${tag%-r$revision}
revnote=
if [ -n "$revision" ]; then
    revnote="

Revision $revision of [$base](https://github.com/$repo/releases/tag/$base): the same Mesa and LLVM versions, rebuilt; it supersedes $base, so pin this one in new projects. Releases that others pin are never modified."
fi
cat <<NOTES
Prebuilt OSMesa: Mesa $mesaversion, static, mangled (mgl*), llvmpipe and softpipe, with GLU 9.0.1 and the static LLVM $llvmversion libraries it needs. Built by [release.yml](https://github.com/$repo/blob/$commit/.github/workflows/release.yml) from $commit.$revnote

| Archive | Platform |
|---|---|
NOTES
echo "$platform_table" | while IFS='|' read -r p desc; do
    echo "| \`osmesa-install-$tag-$p.tar.xz\` | $desc |"
done
for p in $wgl_platforms; do
    case "$p" in *-aarch64) os="Windows 11 on ARM";; *) os="Windows 10 and later, x86_64";; esac
    echo "| \`mesa-wgl-$tag-$p.zip\` | $os: Mesa's software OpenGL, \`opengl32.dll\` and \`libgallium_wgl.dll\` (WGL, llvmpipe, unmangled), only Windows system DLLs; put both next to a program |"
done
cat <<NOTES

Each \`osmesa-install-*\` archive has one top-level directory with \`osmesa/include/\`, \`osmesa/lib/\` (\`libMangledOSMesa32.a\`, \`libMangledGLU.a\`), \`osmesa/lib/pkgconfig/osmesa.pc\` (relocatable; \`Libs.private\` lists the LLVM and system libraries), \`osmesa/lib/cmake/OSMesa/\` (\`find_package(OSMesa CONFIG)\`), \`llvm/bin/llvm-config\`, \`llvm/lib/libLLVM*.a\`, \`link-flags.txt\`, \`licenses/\` and a \`README.txt\` with the build flags. The MSVC archives (\`windows-msvc-*\`) have \`MangledOSMesa32.lib\`, \`MangledGLU.lib\` and the \`LLVM*.lib\` OSMesa needs instead, with \`link-flags.txt\` for \`link.exe\` and no pkg-config file: use them with the same CRT as their name (\`/MT\` or \`/MD\`). Verify downloads with \`<archive>.sha256\` or \`SHA256SUMS\` (\`sha256sum -c\`, or \`shasum -a 256 -c\` on macOS).

Each archive is added as soon as its platform is built and checked; the release is a pre-release until every platform is there.
NOTES
