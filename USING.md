# Using the OSMesa libraries

How to link the libraries that `osmesa-install.sh` installs, or those of a prebuilt archive (see [Prebuilt binaries](README.md#prebuilt-binaries-github-releases) in the README), into a program or a plug-in.

## Linking

The static library (`libMangledOSMesa32.a`, the default) needs more LLVM components than with Mesa 18. Link with:
```
-lMangledOSMesa32 -lz `llvm-config --link-static --ldflags --libs bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes --system-libs`
```
(or use `pkg-config --static --libs osmesa`). Mesa 26.3.1 also needs `lto`, and `all-targets` on macOS.

Compile with `-DUSE_MGL_NAMESPACE` (mangled builds, the default), so that `GL/gl.h` uses the `mgl*` names: the archives' `osmesa.pc` and CMake config add it, the `osmesa.pc` that the script installs doesn't. With an archive (`<dir>` is its top-level directory), use one of:
- `PKG_CONFIG_PATH=<dir>/osmesa/lib/pkgconfig pkg-config --static --cflags --libs osmesa`;
- `-I<dir>/osmesa/include -DUSE_MGL_NAMESPACE -L<dir>/osmesa/lib -L<dir>/llvm/lib` followed by the contents of `link-flags.txt`;
- CMake: `find_package(OSMesa CONFIG)` with `OSMesa_DIR` set to `<dir>/osmesa/lib/cmake/OSMesa`, which defines the imported targets `OSMesa::OSMesa` and `OSMesa::GLU`.

On Windows with MinGW, programs also link `-lsynchronization -lws2_32` (`osmesa.pc` and `link-flags.txt` have them).

## Plug-ins

On Linux, a plug-in that links OSMesa statically should destroy every OSMesa context before it is unloaded, at the latest in its unload action: a context left alive keeps llvmpipe's threads in the host, idle, after the plug-in is unloaded, so a host that reloads the plug-in many times accumulates them. On macOS such a plug-in is never unloaded (dyld keeps images that have thread-local variables, and Mesa and LLVM have some). On Windows, `FreeLibrary` unloads it if it only used softpipe (OSMesa then releases its resources inside `FreeLibrary`); once it has created an llvmpipe context, llvmpipe's threads keep it loaded, because the C runtime's `_beginthreadex` holds a reference to the DLL of each thread it starts until the thread ends, and they only end when the host exits: `FreeLibrary` returns but leaves the plug-in and its idle threads in the host, and loading it again gives the same instance. Neither case hangs; the release workflow checks both, 20 load-render-unload cycles each (with llvmpipe, only the first loads the DLL), with every Windows archive.

A shared library (a plug-in) that links the static libraries should export only its own entry points, with an export list: a version script with `local: *;` on Linux, `-exported_symbols_list` on macOS (as openfx's `add_ofx_plugin()` does for OFX plug-ins). Without one it exports, besides the `mgl*` and `OSMesa*` functions, the symbols of the LLVM libraries it links (tens of thousands), which can clash with another LLVM in the same process. On Windows, a DLL exports only what it marks for export (with Mesa 25.0.7, glapi's functions and globals also stay exported, which is harmless there).

## C++20

C++20 (VFX Reference Platform CY2027): code using OSMesa can be compiled as C++20 and linked with the default (C++17) static library. Mesa 25.0.7 itself also builds as C++20. See [PATCHES.md](PATCHES.md#c20-vfx-reference-platform-cy2027).

## MSVC archives

The `windows-msvc-*` archives are for programs and plug-ins built with Microsoft's compiler (`cl`, x64 or ARM64), which can't link the MinGW archives. The ARM64 ones are native ARM64, not Arm64EC: an Arm64X binary can link them into its ARM64 half only. They have the layout of the other archives ([README](README.md#prebuilt-binaries-github-releases)), with `MangledOSMesa32.lib`, `MangledGLU.lib` and only the `LLVM*.lib` that OSMesa needs, no pkg-config file, and a `link-flags.txt` with library names for `link.exe`. They are built by [`release/windows-msvc-build.sh`](release/windows-msvc-build.sh), not by `osmesa-install.sh` (gcc and clang only), with the same patches and Mesa options, and the same LLVM options.

Pick the archive with the CRT the rest of your program uses, and compile everything that links it with that CRT, also in Debug builds (not `/MTd` or `/MDd`). With another CRT, the link either fails (LNK2038, RuntimeLibrary mismatch, when your code uses the C++ standard library) or only warns (LNK4098) and gives a program with two C runtimes, which can crash: treat LNK4098 as an error. The archives are built with the MSVC toolset of GitHub's `windows-2025` runners for x64, and of its `windows-11-arm` runners (native ARM64 toolset) for ARM64 (its version is under "Built with" in their `README.txt`): link them with that toolset or a newer one, and with `/MD`, the Visual C++ runtime installed must be at least as new.
- `windows-msvc-mt-x86_64` and `windows-msvc-mt-aarch64`, static CRT (`/MT`, CMake's `MultiThreaded`): the program or plug-in contains the CRT and only needs Windows system DLLs. This is what openfx-misc's MSVC plug-ins use, and the usual choice for a self-contained plug-in.
- `windows-msvc-md-x86_64` and `windows-msvc-md-aarch64`, DLL CRT (`/MD`, CMake's `MultiThreadedDLL`, its default): the program needs the Visual C++ runtime DLLs (`VCRUNTIME140.dll`, `MSVCP140.dll`, from the Visual C++ Redistributable, which the host application usually ships) and the UCRT (part of Windows 10 and later).

With CMake, `find_package(OSMesa CONFIG)` (set `OSMesa_DIR` to `<dir>/osmesa/lib/cmake/OSMesa`) defines `OSMesa::OSMesa` and `OSMesa::GLU`, and `OSMesa_MSVC_RUNTIME_LIBRARY` (`MultiThreaded` or `MultiThreadedDLL`) to use as `CMAKE_MSVC_RUNTIME_LIBRARY` (which needs policy CMP0091: `cmake_minimum_required(VERSION 3.15)` or later; with an older minimum, CMake ignores it and compiles with `/MD`). Without CMake:
```
cl /MT /I<dir>\osmesa\include /DUSE_MGL_NAMESPACE myplugin.cpp /link /LIBPATH:<dir>\osmesa\lib /LIBPATH:<dir>\llvm\lib <the contents of link-flags.txt>
```
(`/MD` with the `md` archive). The release workflow builds each with `cl` from Visual Studio on GitHub's `windows-2025` (x64) or `windows-11-arm` (ARM64) runners, and links and runs the multithreaded test and `osdemo` against each unpacked archive, with CMake and with `link-flags.txt`.

## Shader cache (opt-in)

On macOS and Linux, Mesa 25.0.7's on-disk shader cache is compiled in but off by default: nothing is written to disk unless the program using OSMesa turns it on. With it on, llvmpipe keeps its compiled shaders on disk, so later runs of the same program skip the compilation. In a benchmark compiling 20 shaders, warm runs were about 12 times faster, the first (cold) run about 10% slower, and the cache took about 2 MB. This helps most when many short processes compile the same shaders, e.g. one process per rendered frame. Mesa 25.0.7 has no shader cache on Windows.

To turn it on, set these environment variables:
- `MESA_SHADER_CACHE_DISABLE=false` turns the cache on;
- `MESA_SHADER_CACHE_DIR`: always give a directory of your own, e.g. a cache directory of the host or of the plug-in. Without it, Mesa uses `$XDG_CACHE_HOME/mesa_shader_cache_db` (or `~/.cache/…`), the user's cache shared with every other Mesa, and also deletes its old `mesa_shader_cache` directory there when unused for a week;
- optionally `MESA_SHADER_CACHE_MAX_SIZE` (default 1G).

Set each one only if it isn't already set (`setenv(name, value, 0)`), so that a user's own choice, e.g. `MESA_SHADER_CACHE_DISABLE=true`, wins. Set them before the first `OSMesaCreateContext()`, on the main thread, before any other thread uses OSMesa, e.g. in the plug-in's load action: Mesa reads them once, and `setenv` isn't thread-safe. They apply to the whole process, and to its child processes, so they also affect any other Mesa used there.

The cache needs zlib: on macOS and Linux, link with `-lz`, the system's zlib (it's in `link-flags.txt` and `osmesa.pc`). With the cache compiled in, Mesa also reports one program binary format (`GL_NUM_PROGRAM_BINARY_FORMATS` is 1, whether the cache is on or off), so `glGetProgramBinary()` works; on Windows it stays 0.
