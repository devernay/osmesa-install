# Why OSMesa, and what the patches do

This document explains why this script exists, and what each change it makes to Mesa is for. The patch descriptions below refer to the patch set for Mesa 18.3.6 (`patches/mesa-18.3.6/`), the newest autoconf version; older versions use the same patches, with small adaptations. Mesa 25.0.7, the default, has its own section ([6. Mesa 25.0.7, the default](#6-mesa-2507-the-default)).

## What OSMesa is for

[OSMesa](https://docs.mesa3d.org/osmesa.html) ("off-screen Mesa") is Mesa's software OpenGL implementation that renders into a memory buffer supplied by the application. It needs no window system, no display connection and no GPU.

Applications such as [Natron](https://natrongithub.github.io/) and its OpenFX plugins use it to run OpenGL-based image processing on machines without a usable GPU, for example render farms, headless servers, virtual machines and CI. They also use it as a CPU fallback when the GPU's OpenGL is missing or broken.

Using OSMesa in such an application has two requirements that stock Mesa did not meet. Almost all the non-build-related patches exist because of them:

1. **Thread safety.** The application renders from many threads at once, each with its own OSMesa context.
2. **Living in the same process as the system OpenGL.** The same application also uses the GPU's OpenGL (for its user interface and for GPU rendering). Both libraries export the same `gl*` functions, so OSMesa's functions must have different names.

The script also adds a third, smaller feature: choosing the Gallium driver (softpipe or llvmpipe) for each context.

## 1. Thread safety

**Patch:** `gallium-osmesa-threadsafe.patch`. Upstream bug: [mesa#880](https://gitlab.freedesktop.org/mesa/mesa/-/issues/880), originally [fdo#95035](https://bugs.freedesktop.org/show_bug.cgi?id=95035).

The Gallium OSMesa front-end (`src/gallium/state_trackers/osmesa/osmesa.c`) kept its state in three unprotected global variables:

| Global | Problem |
|---|---|
| `stapi`, created on first use in `get_st_api()` | Two threads calling `OSMesaCreateContext()` at the same time could both create it, or use it half-initialized. |
| `stmgr`, created on first use in `get_st_manager()`, holding the single `pipe_screen` | Same race. Also, every context shared one screen, so all contexts had to use the same driver. |
| `BufferList`, a global linked list of `osmesa_buffer` | `OSMesaMakeCurrent()` reused any buffer in the list with the same formats and size. Two threads rendering to two different images of the same size therefore got **the same buffer**, so they drew into each other's memory and also raced on the list itself. |

What the patch changes:

- **Per-context state.** `struct osmesa_context` gets its own `api` and `manager`, and therefore its own `pipe_screen`, created in `OSMesaCreateContext()`. Every place that used `get_st_api()` or `get_st_manager()` now uses the context's own copy. If creation fails, everything created so far is cleaned up.
- **No global buffer list.** Each context owns exactly one buffer, `current_buffer`. `OSMesaMakeCurrent()` reuses it only if the formats and size match. Otherwise it destroys it and creates a new one. `OSMesaDestroyContext()` frees it, so buffers no longer leak. Before the patch, `osmesa_destroy_buffer()` was never called.
- **Stale framebuffer pointers.** The state tracker decides whether it can reuse a framebuffer by comparing *pointers* (`st_framebuffer_reuse_or_create()`). A buffer freed and immediately reallocated can get the same address, so Mesa would keep using the freed framebuffer. After creating a new buffer, the patch clears `ctx->WinSysDrawBuffer` and `ctx->WinSysReadBuffer` to force a fresh lookup.
- **Releasing the current context.** `OSMesaMakeCurrent(NULL, ...)` now calls `_mesa_make_current(NULL, NULL, NULL)`, so the thread no longer references a context that may be destroyed afterwards. `OSMesaMakeCurrent(ctx, NULL, ...)` unbinds the context's buffer and frees it.
- **`OSMesaGetCurrentContext()`** reads the thread's current GL context (`_mesa_get_current_context()`), instead of asking the global `stapi`.
- **Defensive checks:** `assert`s and `NULL` checks on the color resource in `osmesa_read_buffer()` and `OSMesaGetDepthBuffer()`.

The same kind of fix for the other drivers:

- `lp_scene-safe.patch`: llvmpipe's `lp_scene_end_rasterization()` returns early when `scene` is `NULL`, which can happen when a context is unbound or destroyed while no scene is active.
- `swrast-makecurrentnull.patch`: the classic (non-Gallium) OSMesa driver `src/mesa/drivers/osmesa/osmesa.c` gets the same `OSMesaMakeCurrent(NULL, ...)` behavior: release the current context instead of only returning `GL_FALSE`.

## 2. Living in the same process as the system OpenGL ("mangling")

When an application links both the system OpenGL (OpenGL.framework, `libGL`, `opengl32.dll`) and OSMesa, both define `glBegin`, `glDrawArrays`, and so on. With static libraries, or a flat namespace, only one of them can win, and calls go to the wrong implementation.

Mesa used to support a *mangled* build, where every OpenGL function is renamed `mgl*` (`mglBegin`, `mglDrawArrays`, ...). An application then calls the system OpenGL through `gl*` and OSMesa through `mgl*`, in the same process. In practice, the application includes `GL/gl_mangle.h` (which `#define`s every `glFoo` to `mglFoo`) in the code that renders with OSMesa. Natron's OpenFX plugins do exactly that.

How the script builds a mangled OSMesa (`MANGLED=1`, the default):

- **Mesa:** configure with `--enable-mangling`, which defines `USE_MGL_NAMESPACE`. Mesa's headers (`gl.h`, `glx.h`, `glapi.h`) and its generated dispatch code (`mapi_abi.py`: `GLAPI_PREFIX(func)` becomes `mgl##func`) then produce `mgl*` entry points. `OSMesaGetProcAddress("mglFoo")` and `("glFoo")` both work, because `mapi_glapi.c` skips the leading `m`. On Windows (SCons build), `-DUSE_MGL_NAMESPACE` is passed directly, and `mgl_export.patch` renames all exported `gl*` symbols in `osmesa.def` and `osmesa.mingw.def` to `mgl*`.
- **`gl_mangle.h` is regenerated** from the actual headers. Upstream's copy only listed functions from `gl.h` and `glext.h` declared with `GLAPI`. The script adds the GLES headers (`GLES/gl.h`, `GLES2/gl2.h`, `GLES3/gl3*.h`) and also matches `GL_API`, so that the ES entry points are mangled too ([fdo#91724](https://bugs.freedesktop.org/show_bug.cgi?id=91724)).
- **GLU** is built with `CPPFLAGS=-DUSE_MGL_NAMESPACE` against the mangled Mesa, and installed as `libMangledGLU`, so that `mgluSphere()` and friends call `mgl*` functions. GLU 9.0.1 is used because 9.0.2 dropped mangling support.
- **Library names:** the libraries are installed as `libMangledOSMesa32` and `libMangledGLU`, and the `.la` and `.pc` files are adjusted. That way they can't be confused with an unmangled `libOSMesa` or the system `libGLU`.
- `glapi_getproc.c`: the script replaces `MANGLE` with `MANGLE_disabled` there, so that the dispatch table is looked up by unmangled names. This was needed before Mesa 11.2.2, together with `glapi-getproc-mangled.patch`. Since then the file contains no `MANGLE` and the substitution does nothing.

The libraries are static by default (`SHARED=0`). The application embeds its own OSMesa and doesn't depend on whatever `libOSMesa` the system may have.

## 3. Choosing the Gallium driver per context

**Patch:** `osmesa-gallium-driver.patch`.

Stock OSMesa picks softpipe or llvmpipe once, for the whole process, from the `GALLIUM_DRIVER` environment variable. The patch adds a context attribute, `OSMESA_GALLIUM_DRIVER` (`0x38`), to `OSMesaCreateContextAttribs()`: `0` = softpipe, `1` = llvmpipe, `2` = swr. It also passes the driver name down to `osmesa_create_screen()` and `sw_screen_create_named()`, which the patch makes non-`static` for that purpose.

This only works because, after the thread-safety patch, each context has its own `pipe_screen`. The classic driver accepts the attribute and ignores it.

## 4. Build fixes

These patches don't change behavior. They make Mesa build with compilers, SDKs and LLVM versions newer (or older) than the ones Mesa 18.3.6 was released with. Most come from [MacPorts](https://github.com/macports/macports-ports/tree/master/x11/mesa/files) or MSYS2.

| Patch | Applied on | Why |
|---|---|---|
| `gallium_llvm.patch` | all | Build gallivm (llvmpipe's LLVM code generator) with LLVM 5 to 12+: API changes in `lp_bld_init.c` and `lp_bld_misc.cpp`, for example `deregisterEHFrames()` and removed or renamed passes. |
| `gallivm_math_h.patch` | all | Missing `#include <math.h>` in `lp_bld_format_srgb.c`. |
| `install-GL-headers.patch` | all | Install the GL headers and `gl.pc` even though GLX is disabled (`--disable-glx`). Applications need `GL/gl.h`, `GL/osmesa.h` and `GL/gl_mangle.h` from the OSMesa prefix. |
| `swr-sched.patch` | all (swr) | Include `<sched.h>` for `sched_yield()` in the swr driver on non-Windows systems. |
| `add_pi.patch` | all | Define `M_PI`, `M_PI_2` and `M_PI_4` when `<math.h>` doesn't (MinGW in strict mode). |
| `scons-llvm-3-9-libs.patch`, `scons-swr-cc-arch.patch`, `msys2_scons_fix.patch` | Windows (SCons) | Link `ole32` and `uuid`, which LLVM ≥ 3.9 needs. Don't pass MSVC-only flags when the compiler is gcc. Run the code generators with `python2.exe` on MSYS2. |
| `5002-darwin-Suppress-type-conversion-warnings-for-GLhandl.patch` | macOS | On macOS `GLhandleARB` is a `void *`, not an integer: add casts in `shader_query.cpp`. |
| `0002-applegl-Provide-requirements-of-_SET_DrawBuffers.patch` | macOS | MacPorts fix for the Apple GLX backend's link dependencies. GLX is disabled here, so it is harmless. |
| `0002-Hack-to-address-build-failure-when-using-newer-macOS.patch` | macOS | Newer macOS SDKs provide `timespec_get()`, which clashes with Mesa's C11 threads emulation (`include/c11/threads_posix.h`). |
| `missing_clock_gettime.patch` | macOS < 10.12 | `clock_gettime()` only exists since macOS 10.12: use `gettimeofday()` before that. |
| `static-strndup.patch` | macOS < 10.7 | `strndup()` is missing on old macOS: use a private copy in `xmlconfig.c`. |
| `o-cloexec.patch` | macOS 10.6 | `O_CLOEXEC` is missing: fall back to `fcntl(FD_CLOEXEC)` in `disk_cache.c`. |
| `no-missing-prototypes-error.patch` | macOS | Don't turn missing-prototype warnings into errors (`-Werror=missing-prototypes`), which breaks the build with Apple's toolchain. |
| `disable_shader_cache.patch` | macOS < 10.10 | Disable the on-disk shader cache, which doesn't build or work there ([MacPorts #54638](https://trac.macports.org/ticket/54638)). |

On top of these patches, the script passes `-Wno-int-conversion` to clang ≥ 15, which turned int/pointer conversions into errors. It also works around the gl_mangle.h issue described in section 2.

## 5. Status in current Mesa

| | Mesa 18.3.6 + these patches | Current upstream |
|---|---|---|
| OSMesa | yes | **Removed in Mesa 25.1.** The last release with OSMesa is 25.0.7. Upstream's replacement is EGL with the surfaceless platform (`EGL_MESA_platform_surfaceless`) and pbuffers. |
| Thread safety | `gallium-osmesa-threadsafe.patch` | **Fixed upstream** (mesa#880 was closed in Dec 2020). In 25.0.7, each context owns its buffer (no global list), the shared screen is created with `call_once()`, framebuffers are matched by a unique `drawable_ID` instead of by pointer, and `OSMesaMakeCurrent(NULL, NULL, ...)` releases the context. All contexts still share one `pipe_screen`. |
| Per-context driver choice (`OSMESA_GALLIUM_DRIVER`) | `osmesa-gallium-driver.patch` | Not upstream. Only the process-wide `GALLIUM_DRIVER` environment variable. |
| Mangled `mgl*` symbols | `--enable-mangling` | **Removed in Mesa 19.2.2** ([commit](https://gitlab.freedesktop.org/mesa/mesa/-/commit/a0829cf23b307ca44ab8c4505974fb7c8d71a35a)). |
| Build system | autoconf | autoconf was removed in 19.0 and SCons in 21.1. Only meson remains. |
| Classic `swrast` driver | yes | Removed in 21.0. |

## 6. Mesa 25.0.7, the default

Mesa 25.0.7 is the last release with OSMesa. It was first tested on macOS 27 (Xcode 27.2) and macOS 15.7.7 (Xcode 16.4), both arm64; CI now builds and tests it on every release platform. It covers both requirements:

- **Thread safety without patches.** `osdemo/osmesa_mt_test.c` runs N threads. Each creates its own context and renders its own color into its own same-size buffer, which is the case that shared buffers before the fix. It then checks every pixel. Stock 25.0.7 passed every run (up to 64 threads, with llvmpipe and softpipe). The patched 18.3.6 crashed in about 1 run out of 15 with 8 threads.
- **Mangling with a small patch.** `patches/mesa-25.0.7/mgl-namespace.patch` puts back the `USE_MGL_NAMESPACE` hooks that Mesa 19.2.2 removed. They are about 50 lines in `gl.h`, `glx.h`, `glapi.h`, `glapi_dispatch.c`, `glapi_getproc.c`, the dispatch generators and `include/meson.build`. `gl_mangle.h` is generated from the actual headers by running `patches/mesa-25.0.7/gl_mangle.h.in` with `sh` in `include/GL`. That template is the 18.3.6 generator with the GLES fix, extended to `GLES/glext.h` and `GLES2/gl2ext.h`, because some dispatch functions are declared only there. Built with `-DUSE_MGL_NAMESPACE`, `libOSMesa` exports no `gl*` symbols, only 1296 `mgl*` and 13 `OSMesa*`. A program linked with both OpenGL.framework and this OSMesa gets `glGetString` from Apple's `libGL.dylib` and `mglGetString` from OSMesa. The multithreaded test passes in that configuration too.

- **Per-context driver choice.** `patches/mesa-25.0.7/osmesa-gallium-driver.patch` ports `OSMESA_GALLIUM_DRIVER` (`0x38`): `0` = softpipe, `1` = llvmpipe. `2` (swr) falls back to llvmpipe, because swr was removed from Mesa (22.0). Instead of one screen per context (the 18.3.6 approach), there is one shared screen per driver (default, softpipe, llvmpipe), created on demand under a mutex. Each context and its buffers use their driver's screen. Contexts sharing objects must use the same driver. At exit, the screens are destroyed only if no context is left. Otherwise a program that calls `exit()` with a live context could hang: destroying llvmpipe's screen while that context's rendering is queued leaves some rasterizer threads waiting forever (found with piglit, [#26](https://github.com/devernay/osmesa-install/issues/26); Mesa's own OSMesa has the same race with its single screen). This also keeps the screens valid for exit handlers or static destructors that destroy contexts later. `OSMESA_MAJOR_VERSION.OSMESA_MINOR_VERSION` is still 11.2, so code testing `>= 1102` (like openfx-misc's Shadertoy) keeps working. Tested with every thread on softpipe, every thread on llvmpipe, and alternating threads.
- **llvmpipe on AArch64: saturating packs.** `patches/mesa-25.0.7/llvmpipe-pack-saturate.patch` makes gallivm's `lp_build_pack2()` saturate signed sources on every architecture, as x86's `packss`/`packus` instructions do. Some callers rely on that saturation although the function's comment said they must clamp first (the patch updates it): Mesa's own `lp_bld_blend.c` says the snorm blend path "will break on everything not implementing clamping pack intrinsics (i.e. everything but sse2 and altivec)". Elsewhere it used a plain shuffle, so out-of-range values wrapped around: e.g. blending into an snorm format gave −0.165 instead of 1.0 on AArch64 (piglit's `fbo-blending-snorm`, [#29](https://github.com/devernay/osmesa-install/issues/29)). On x86, only the cases without a pack instruction change (vectors under 128 bits, 64→32 bits, 32→16 bits unsigned without SSE4.1), and they now saturate too. Unsigned sources still truncate. Mesa's llvmpipe CI expectations are made on x86_64, and Mesa 26.3 has the same code.
- **llvmpipe on AArch64: viewport clipping.** `patches/mesa-25.0.7/llvmpipe-guardband-viewport.patch` backports Mesa 26.3's fix (9acc3e3aceb6, MR 44529). llvmpipe asks its draw module to clip at the guard band (twice the viewport) whenever a draw could use its linear rasterizer, and relies on that rasterizer's setup to clip to the viewport; but the linear rasterizer only exists on x86 with SSE2. Elsewhere (e.g. AArch64), whenever llvmpipe would permit its linear rasterizer (one single-sampled 2D 8-bit RGBA/BGRA colour buffer, no depth/stencil buffer, a single viewport), triangles were drawn up to twice the viewport size (piglit's `triangle-guardband-viewport`, [#55](https://github.com/devernay/osmesa-install/issues/55)). x86 with SSE2 is unchanged.
- **llvmpipe on AArch64: rounded lerps.** `patches/mesa-25.0.7/llvmpipe-lerp-round.patch` makes gallivm's `lp_build_lerp_simple()` round unsigned normalized lerps in its generic branch, as x86's `pmulhrsw` paths (SSSE3, AVX2; 8-bit) do. The generic branch truncated: it is used on every other CPU (e.g. AArch64), for 16-bit unorm lerps on every CPU, and for 8-bit lerps on x86 with AVX but no AVX2. Bilinear filtering (three lerps) came out up to 2 steps too dark, up to 3 steps off piglit's GLSL reference in scaled `GL_LINEAR` blits (piglit's `fbo-blit-scaled-linear`, [#55](https://github.com/devernay/osmesa-install/issues/55)), and 8-bit blending with complementary factors (e.g. `SRC_ALPHA`/`ONE_MINUS_SRC_ALPHA`) changes too: by 0 or +1 step per blend, now matching x86_64. The SSSE3/AVX2 paths are unchanged, so x86_64 8-bit output still matches Mesa 25.0.7's x86 CI expectations. Mesa fixed it differently in 26.0 (c200b18e8764, MR 37986): round-half-even in every lerp, which also changes x86 results at ties.
- **MSVC: a bool argument.** `patches/mesa-25.0.7/gallivm-image-ms-bool.patch` changes one call in gallivm's `lp_bld_jit_sample.c`, which passes `params->ms_index` (an `LLVMValueRef`, a pointer) for the `bool ms` argument of `lp_build_image_function_type()`, to `params->ms_index != NULL`. That is what C's conversion to `bool` already did, so gcc and clang builds are unchanged; but MSVC warns (C4024), and Mesa's meson build makes that warning an error with `cl`, so llvmpipe didn't build with MSVC. Upstream fixed it in Mesa 25.2.0 (c05e42eaea94, "llvmpipe: Implement 64-bit image operations"), which passes `flags & LP_IMAGE_OP_MS` instead.
- **Program resource names without `[0]`.** `patches/mesa-25.0.7/mesa-resource-name-overread.patch` backports Mesa 26.3's fix (02f13375231b, MR 45557). `glGetProgramResourceIndex()` and friends also accept a resource's name without its trailing `[0]`, but for anything other than an interface block Mesa then read three bytes past the end of the caller's name, so the answer depended on the memory after it. With GCC on AArch64, which aligns string literals to 8 bytes so that the gap after a short one is zeros, `"vs_input2"` matched the `vs_input2[0]` input of `in vec4 vs_input2[2][2]` (index 0 instead of `GL_INVALID_INDEX`; piglit's `arb_program_interface_query-getprogramresourceindex`, [#56](https://github.com/devernay/osmesa-install/issues/56)). In our x86_64 and macOS builds the byte happened to be another string's, which gave the right answer. The fix makes the result independent of that memory everywhere: a transform feedback varying `arr[0]` is always found by `"arr"`, and an element `u[0]` of an array of arrays never is.
- **Shader counters without a data race.** `patches/mesa-25.0.7/llvmpipe-atomic-shader-counters.patch` backports Mesa 26.3's ceee300aa5a (MR 38554): llvmpipe numbers its shaders and setup variants from process-wide counters that every context incremented without a lock, a data race (undefined behaviour, reported by ThreadSanitizer) when several threads create shaders at once, as our users do. They are now atomic. With MCJIT, the visible effect was at most two shaders with the same number.
- **Fixed-function texture matrices.** `patches/mesa-25.0.7/mesa-texture-matrix-enabled.patch` backports Mesa 26.0's b0047be0c25 (MR 38473, Mesa issue 14286): when the texture matrices were updated, only the ones that had just changed kept their "non-identity" flag, so e.g. after `glPushMatrix(); glLoadIdentity(); glPopMatrix()` on `GL_TEXTURE` the restored matrix was ignored and the fixed-function pipeline drew with the identity.
- **Memory info queries.** `patches/mesa-25.0.7/mesa-memory-info-zero.patch` backports Mesa 26.3's fix (e2ab6687d5ad, MR 45556): llvmpipe and softpipe don't fill in the device memory fields, so `GL_NVX_gpu_memory_info` and `GL_ATI_meminfo` queries returned uninitialised stack memory, possibly gigabytes of "video memory". They now return 0 there.
- **Feedback, selection and raster position with the shader cache.** `patches/mesa-25.0.7/st-draw-base-nir-cache.patch` backports Mesa 25.3's 0e3ec9e82ca (MR 36411): a shader loaded from the on-disk shader cache lacked the base NIR that Mesa's draw module uses for `GL_FEEDBACK`, `GL_SELECT` and `glRasterPos`, which then got the driver-optimised NIR and could fail. The cache now stores both. This only matters with the shader cache turned on, and changes the layout of the cache entries (a rebuilt library doesn't read older ones).
- **Flat-shaded feedback colours.** `patches/mesa-25.0.7/st-feedback-flat-color.patch` backports Mesa 26.2's 04b23a9251d (MR 41441): in `GL_FEEDBACK` mode with flat shading, the vertices that clipping creates had no colour, so feedback returned uninitialised memory for them. It now reports the provoking vertex's colour. Its companion a989ca8c8f3 (same upstream work item) needs code that isn't in 25.0.7.
- **glBitmap and the scissor box.** `patches/mesa-25.0.7/mesa-scissor-bitmap-flush.patch` backports Mesa 26.2's 26280cbc234 (MR 41825): bitmaps queued in Mesa's `glBitmap` cache were drawn with the scissor box set after them, because a change of the box didn't flush the cache.
- **Texture uploads with pixel transfer.** `patches/mesa-25.0.7/mesa-texstore-transfer-skips.patch` backports Mesa 25.2's 1f2568ae318 (MR 35481, Mesa issue 10314): `glTexImage*` with pixel-transfer operations (`glPixelTransfer` scale and bias, colour maps) ignored `GL_UNPACK_SKIP_PIXELS`, `_ROWS` and `_IMAGES`, and uploaded the wrong texels.
- **glBlitFramebuffer clipping.** `patches/mesa-25.0.7/mesa-clip-blit-order.patch` backports Mesa 26.2's cf8a61a0711 (MR 41718): blit rectangles were clipped against the destination (and scissor) before the source bounds, which can copy the wrong region when the source rectangle is partly outside the read buffer.
- **Image format qualifiers.** `patches/mesa-25.0.7/gallivm-image-format-qualifier.patch` backports Mesa 26.3's 006ac533562 (MR 44530): an image unit whose format qualifier differs from the texture's format in being pure integer (e.g. an `r8ui` image on a `GL_R8` texture) was accessed with the texture's format, so loads and stores gave wrong values (an assertion in debug builds). The texels are now reinterpreted as the qualifier's type, as GL requires.
- **snorm blending with mixed factors.** `patches/mesa-25.0.7/llvmpipe-snorm-blend-alpha.patch` backports Mesa 26.3's c26c6876337 (MR 44123): llvmpipe blends RGB and alpha in one vector when they use the same blend function, and with an snorm colour buffer the inverse factors (`ONE_MINUS_*`) are unpacked as unsigned, the others as signed. When only the RGB or only the alpha factor was an inverse one, some lanes were unpacked with the wrong signedness. Alpha is now blended in its own pass then. It composes with `llvmpipe-pack-saturate.patch`, which changes how the blended values are packed.
- **MSAA scissor.** `patches/mesa-25.0.7/llvmpipe-scissor-planes.patch` backports Mesa 25.3's 92550b106c70 (MR 37181): with multisampling, llvmpipe's scissor planes were up to half a pixel too wide at their left and bottom edges, so samples outside the scissor box were drawn. Mesa 25.0.7's CI expectations list four of piglit's `clip-and-scissor-blit` msaa/upsample tests as failing; upstream, three of them pass with the fix (`2 msaa`, `4 msaa`, `4 upsample`). Our piglit comparison reports such passes but doesn't fail on them, since Mesa's lists can't be edited here. Without multisampling nothing changes.
- **Vertex shader input bases.** `patches/mesa-25.0.7/st-vs-input-bases.patch` backports Mesa 26.3's 2c3d428ccef (MR 44185, Mesa issue 14363): late optimisations can remove a vertex shader input after the inputs' bases were computed, so that they no longer match the inputs Mesa binds; drivers that don't recompute them read attributes from the wrong slots (misrendering in Portal 2). The bases are now recomputed when the inputs are final.
- **Static library.** Shadertoy (openfx-misc) links `-lMangledOSMesa32` statically into its plugin bundle, with `-fvisibility=hidden` and an `-exported_symbols_list`. All OSMesa and LLVM symbols then stay hidden inside the plugin, and no dylib needs to ship with it. Mesa only builds `libOSMesa` as a shared library, but its link line lists every internal static archive and object (17 of them). Merging those with `libtool -static` (or `ar` on Linux) gives a complete `libMangledOSMesa32.a`: no `gl*` symbols, 2224 `mgl*` and 13 `OSMesa*`. A program linked statically against it, as Shadertoy links (`-lMangledOSMesa32 -lz` plus the LLVM static libraries), passes the multithreaded test.
- **Shader cache (opt-in).** On macOS and Linux, Mesa is built with `-Dzlib=enabled -Dshader-cache=enabled -Dshader-cache-default=false`: the on-disk shader cache is compiled in but off unless the program sets `MESA_SHADER_CACHE_DISABLE=false` (see the README, [#57](https://github.com/devernay/osmesa-install/issues/57)). It needs the system's zlib (`-lz`; on macOS, the SDK's headers through a generated `zlib.pc`). Building it in also makes Mesa report one program binary format (`GL_NUM_PROGRAM_BINARY_FORMATS` goes from 0 to 1, even with the cache off), so piglit's `arb_get_program_binary` tests run instead of skipping. Mesa 25.0.7 refuses the shader cache on Windows ("Shader Cache does not currently work on Windows"), so the Windows builds keep `-Dzlib=disabled -Dshader-cache=disabled`.

### LLVM version

| LLVM | Result with Mesa 25.0.7 |
|---|---|
| 6.0.1 | Doesn't compile: gallivm uses `LLVMBuildIntCast2` (LLVM ≥ 8) and atomic `FAdd` (LLVM ≥ 10) unconditionally. Meson's `>= 5.0.0` check is misleading. |
| 15.0.7 | Works. Built from the `llvm-project` tarball (LLVM ≥ 15 can't be built from the standalone `llvm-X.src` tarball, which needs the separate `cmake` modules), static, RTTI, host target only, without zlib, zstd and libxml2. The resulting program only depends on system libraries. Homebrew's `llvm@15` works too. |
| 19.1.7 | Works. **This is the default the script builds**, because LLVM 19 is the version Mesa 25.0's CI used (x86_64 and arm64). Built by the script in 10 min on 8 cores, with system library dependencies only. |
| 22.1.8 (MacPorts), 23.1.4 (Homebrew) | Work. As with any MacPorts or Homebrew LLVM, a program linked statically against them depends on their dylibs (`libzstd`, and `libz3` or `libunwind`), and they target the macOS version they were built on (27.0 here). |

**Minimum: LLVM 15**; 15.0.7 to 23.1.4 were tested. Versions 10 to 14 may work, but are untested: many of gallivm's code paths are only for LLVM ≥ 15. Linking needs these LLVM components: `bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes`. That's more than the `engine mcjit mcdisassembler` that Natron's build scripts pass today. For the host-only LLVM the script builds, those components are 52 of LLVM's 77 libraries (79 of 90 MB), because `passes` pulls in all the optimization passes. Building only those components would save little.

**Redistribution:** LLVM is always linked statically (`-Dshared-llvm=disabled`, `llvm-config --link-static`), and plugins like Shadertoy hide all its symbols. A dynamic `libLLVM` or exported LLVM symbols would clash with the host's or other plugins' LLVM: either a different version gets used, or LLVM aborts with `CommandLine Error: Option ... registered more than once`. For redistributed binaries, use the LLVM built by the script, which has no dependencies besides the system libraries and follows `MACOSX_DEPLOYMENT_TARGET`. `LLVM_SYSTEM=1` uses an installed LLVM, which is fine for local builds.

### C++20 (VFX Reference Platform CY2027)

Mesa 25.0.7 is C++17 by default (`cpp_std=c++17` in its `meson.build`). It also builds as C++20 (`-Dcpp_std=c++20`). This was tested with Apple clang 21 (Xcode 27.2), mangled, llvmpipe, with LLVM 19.1.7. There are no errors, only 16 extra warnings: bitwise operations between different enum types in `src/mesa/main/formats.h`, which C++20 deprecates (`-Wdeprecated-enum-enum-conversion`; C++26 would make them errors). The resulting library passes the multithreaded test, compiled as C++20.

Code that uses OSMesa can be C++20 either way. The installed headers (`GL/gl_mangle.h`, `GL/osmesa.h`, `GL/gl.h`, `GL/glext.h`) compile cleanly with `-std=c++20 -Wall -Wextra -Wpedantic`. A C++20 plugin can also link the default C++17 `libMangledOSMesa32.a` and LLVM, because OSMesa's API is C and both use the same C++ standard library. So the default build is fine for CY2027.

Not tested: gcc in C++20 mode, and LLVM itself built as C++20 (it is C++17 by default, which doesn't matter for code using it).

### Windows (MSYS2: MINGW64, UCRT64, CLANGARM64)

Mesa 25.0.7 builds with meson, with MinGW gcc (MINGW64, UCRT64) or clang (CLANGARM64, Windows on ARM). The script works around these Windows-specific problems (the SCons build of Mesa 18.3.6 needs Python 2, which MSYS2 no longer has):

- **Windows platform:** meson is run with `-Dplatforms=windows`. Only then does Mesa define `_GLAPI_NO_EXPORTS` for libmesa, without which `osmesa.dll` fails to link (`__imp__mesa_glapi_get_context`, ...).
- **DLL exports:** `osmesa.def.in` and libgl-gdi's `opengl32.def.in` list the `gl*` functions, which don't exist in a mangled build (`cannot export glAccum`). They are renamed to `mgl*`, as `mgl_export.patch` does for SCons.
- **GL headers:** Mesa doesn't install `GL/gl.h`, `glext.h`, ... on Windows, because it expects the system's. Without them, GLU builds against MinGW's GL 1.1 `gl.h`, and there is no `gl_mangle.h`. The script copies Mesa's headers (and `KHR/khrplatform.h`) to the prefix.
- **dllimport:** GLU's `glu.h` declares `GLAPI __declspec(dllimport)` whenever `_DLL` is defined, which MinGW does. That also applies to the OSMesa functions declared after it, and breaks linking with the static libraries (`__imp_mgluNewQuadric`, `__imp_OSMesaMakeCurrent`). For static builds, dllimport is only used if `GLU_DLL` is defined.
- **System libraries:** programs linking the static library also need `-lsynchronization` (`WaitOnAddress`, used by Mesa's futex code) and `-lws2_32`. They are listed in `osmesa.pc`, with the C++ runtime: libstdc++ with gcc, libc++ with clang (CLANG* systems); a static GLU's `glu.pc` lists the same C++ runtime.
- **LLVM found by meson:** on Windows, Mesa looks LLVM up with meson's method `auto`, whose CMake lookup comes first and ignores `llvm-config`. On GitHub's Windows ARM runner it found the MSVC-built LLVM of Visual Studio (link errors on `libcmt`, `libcpmt`, `oldnames`). The script disables meson's CMake (`cmake = 'false'` in its native file) on every MSYS2 build, so LLVM is found with our `llvm-config`, as on Linux and macOS.
- **LLVM host on Windows on ARM:** with the "MSYS Makefiles" generator, LLVM's host triple comes from `config.guess`, run by MSYS2's shell, which is x86_64 (emulated) on ARM64. LLVM then only has the X86 target, and llvmpipe JIT-compiles x86 code and crashes. The script passes `-DLLVM_HOST_TRIPLE=aarch64-w64-windows-gnu` when `MSYSTEM_CARCH` is `aarch64`.
- **GLU and C++17:** GLU's C++ uses `register`, an error in C++17, recent clang's default. The script adds `-Wno-register` where the compiler accepts it.

Paths given to native Windows programs (meson, ar, and `osmesa.pc`, whose output goes to the native compiler) are converted with `cygpath -m`. The OSMesa library's link inputs are read with `ninja -t query`, because on Windows the link command uses a response file. build.yml uses MSYS2's static LLVM (UCRT64, `LLVM_PREFIX=$MSYSTEM_PREFIX`); the release archives use LLVM 19.1.7 built by the script (UCRT64 and CLANGARM64).

### Windows (MSVC)

The `windows-msvc-*` release archives are built with Microsoft's `cl` (x64), by `release/windows-msvc-build.sh`: `osmesa-install.sh` only drives gcc and clang. It applies the same patches as `osmesa-install.sh` (its `PATCHES` list, then `mgl-namespace.patch`), with the same meson options as the MSYS2 build plus `-Db_vscrt=mt` or `md`, and LLVM with the same options plus `CMAKE_MSVC_RUNTIME_LIBRARY`. Only one patch is MSVC-specific, `gallivm-image-ms-bool.patch` (see above), and it doesn't change the other builds. The other differences:

- **Tools:** meson, ninja, mako, PyYAML and packaging from pip, and `win_flex`/`win_bison` (winflexbison). As on MSYS2, meson's CMake is disabled (`cmake = 'false'`), so that LLVM is found with our `llvm-config` rather than Visual Studio's LLVM.
- **Static library:** `MangledOSMesa32.lib` is merged with `lib.exe` from the OSMesa DLL's link inputs (`ninja -t query`), as with `ar` elsewhere.
- **GLU:** its build is autoconf, which can't drive `cl`, so the sources listed in its `Makefile.am` are compiled with `cl` directly (`-DUSE_MGL_NAMESPACE`, and the `glu_mangle.h` and `glu.h` fixes of the MSYS2 build: with `/MD`, `_DLL` is defined, which would make the GLU and OSMesa declarations `dllimport`).
- **Linking:** `link-flags.txt` and `OSMesaConfig.cmake` list the LLVM libraries by name, from `llvm-config --libnames` with the components above, never by globbing `LLVM*.lib`: that also matches `LLVM-C.lib`, the import library of `LLVM-C.dll`, and a program linked with it needs that DLL.
- **clang-cl** doesn't build Mesa 25.0.7: its MSVC atomics (`simple_mtx.h`) use `_interlockedexchange64`, which clang-cl doesn't declare.

### Remaining work

- **Exported symbols of the shared library:** on macOS, the dylib also exports all internal LLVM and Mesa symbols. The `osmesa.sym` version script is only used with GNU ld, so macOS needs an `-exported_symbols_list`. This only matters if `SHARED=1`.


## 7. Piglit on OSMesa (release gate)

Piglit creates its GL contexts through its "framework" layer (`tests/util/piglit-framework-gl/`), over Waffle (GLX, EGL, WGL, CGL) or GLUT. None of them can create an OSMesa context, and our builds have no GLX or EGL. `patches/piglit-<commit>/` (currently `patches/piglit-6865856/`, piglit at the commit used by Mesa 25.0's CI) has:

- `osmesa-framework.patch`: adds `piglit_osmesa_framework.c`, selected with `-DPIGLIT_USE_OSMESA=ON` (which turns Waffle, GLUT, X11, GBM, Wayland, EGL, GLX, the GLES and Vulkan tests off), and the `osmesa` platform for `piglit run -p osmesa`. The test's "window" is an RGBA buffer in memory (`OSMesaCreateContextAttribs` and `OSMesaMakeCurrent`), with a core profile context if the test supports one, else a compatibility one, of the version it asks for. Swapping buffers only flushes, and `-fbo` renders to an FBO as Waffle's FBO framework does. OSMesa can't make debug, forward-compatible or multisample contexts, so those tests are skipped. `piglit-dispatch` gets every GL function from `OSMesaGetProcAddress`, which accepts the `gl*` names in a mangled build too (`patches/mesa-25.0.7/mgl-namespace.patch` makes `glapi_getproc.c` skip the leading `m`), so piglit itself needs no mangling. Every test links `OSMesa_LIBRARIES` in place of the GL library: `release/piglit.sh` makes `libOSMesaPiglit.so` from the archive's static OSMesa and LLVM, so that LLVM isn't linked into each of the ~1600 test programs.
- `disable-vs_in.patch`: Mesa's CI patch for piglit, which drops the generated `arb_vertex_attrib_64bit` vs_in tests, so that the test list is the one Mesa's expectations were made with.
- `numpy2-reshape.patch`: numpy 2.5 removed `reshape()`'s `newshape` keyword, which piglit's test generators use at this commit.
- `htobe32-fallback.patch` and `sample-mask-simple-percent.patch`: two piglit test bugs that made tests fail only on macOS, although Mesa renders them right ([#30](https://github.com/devernay/osmesa-install/issues/30); upstream: [#42](https://github.com/devernay/osmesa-install/issues/42)). piglit's own `htobe32()`, used where the system has none, swaps bytes wrongly (`nv_copy_depth_to_color`); and Apple's libc consumes an unescaped `%` in an `asprintf()` format, so a shader doesn't compile (`builtin-gl-sample-mask-simple`).
- `program-binary-formats-skip.patch`: `restore-sso-program` calls `glGetProgramBinary()` even when the implementation supports no program binary format (allowed by the spec, and the case without Mesa's shader cache: our Windows builds, and softpipe), so it failed instead of skipping; it now checks `GL_NUM_PROGRAM_BINARY_FORMATS` like the other `arb_get_program_binary` tests ([#54](https://github.com/devernay/osmesa-install/issues/54); upstream: [#58](https://github.com/devernay/osmesa-install/issues/58)).
- `osmesa-fails*.txt`: our expected failures, on top of Mesa's: in general (single front buffer), per platform (Linux aarch64, [#56](https://github.com/devernay/osmesa-install/issues/56)), and without `spirv-as`. One of them that no longer fails as listed (the test passes, skips, or fails as Mesa expects) fails the comparison, so that they don't go stale. `osmesa-passes.txt`: the minimum number of passing tests per profile and platform, which catches tests that skip instead of passing.
