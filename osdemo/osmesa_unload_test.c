/* Windows plug-in unload test: a host loads a DLL that statically links OSMesa, the DLL renders and
 * destroys its contexts, and the host unloads the DLL, in a loop, under a watchdog that ends the
 * process with exit status 2 if a stage of an iteration takes too long (60 s by default).
 *
 * 1. softpipe only: FreeLibrary must unload the DLL, which runs OSMesa's atexit handler inside
 *    FreeLibrary, under the loader lock, with no context left: it destroys the softpipe screen.
 * 2. softpipe and llvmpipe: llvmpipe's threads are created with _beginthreadex, which keeps a
 *    reference to the DLL for as long as each thread runs, and they run until the process exits:
 *    FreeLibrary then leaves the DLL loaded (and OSMesa's atexit handler does not run), and the
 *    next LoadLibrary gets the same instance. The test reports which it was. At exit, the handler
 *    runs after the system has ended those threads, and leaves the screens to the system.
 *
 * Plug-in: compile with -DMANGLED -DOSMESA_UNLOAD_PLUGIN into a DLL linked with OSMesa.
 * Host:    compile without them (it only needs kernel32).
 * Usage:   osmesa_unload_test PLUGIN.dll [iterations] [timeout in seconds]
 */
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

#ifdef OSMESA_UNLOAD_PLUGIN

#ifdef MANGLED
#include <GL/gl_mangle.h>
#endif
#include <GL/osmesa.h>
#include <GL/gl.h>

#define W 64
#define H 64

/* render a red frame with a context of this driver (0: softpipe, 1: llvmpipe); 0 if it worked */
static int render(int driver)
{
    int attribs[] = { OSMESA_FORMAT, OSMESA_RGBA, OSMESA_DEPTH_BITS, 24, OSMESA_PROFILE, OSMESA_COMPAT_PROFILE,
                      OSMESA_GALLIUM_DRIVER, driver, 0 };
    unsigned char *buf = (unsigned char *)malloc(W * H * 4);
    OSMesaContext ctx = OSMesaCreateContextAttribs(attribs, NULL);
    int bad = !ctx || !buf;

    if (!bad && OSMesaMakeCurrent(ctx, buf, GL_UNSIGNED_BYTE, W, H)) {
        glViewport(0, 0, W, H);
        glClearColor(1.f, 0.f, 0.f, 1.f);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
        glFinish();
        bad = buf[0] != 255 || buf[1] != 0 || buf[2] != 0 || buf[4 * (W * H - 1)] != 255;
        OSMesaMakeCurrent(NULL, NULL, 0, 0, 0);
    } else {
        bad = 1;
    }
    if (ctx)
        OSMesaDestroyContext(ctx);
    free(buf);
    if (bad)
        fprintf(stderr, "plug-in: rendering with driver %d failed\n", driver);
    return bad;
}

/* driver: 0: softpipe, 1: llvmpipe, 2: both */
__declspec(dllexport) int plugin_render(int driver)
{
    return driver == 2 ? render(0) | render(1) : render(driver);
}

#else /* the host */

static volatile LONG stage = 0; /* 1: loading, 2: rendering, 3: unloading */
static volatile LONG iteration = 0;
static DWORD timeout_ms = 60000;

static DWORD WINAPI watchdog(LPVOID arg)
{
    static const char *names[] = { "", "LoadLibrary", "rendering", "FreeLibrary" };
    (void)arg;
    for (;;) {
        LONG it = iteration, st = stage;
        Sleep(timeout_ms);
        if (it == iteration && st == stage) {
            fprintf(stderr, "osmesa_unload_test: iteration %ld hangs in %s\n", it, names[st & 3]);
            fflush(stderr);
            /* not ExitProcess, which needs the loader lock */
            TerminateProcess(GetCurrentProcess(), 2);
        }
    }
}

/* n iterations of: load, render with driver, unload; the number of times the DLL stayed loaded, or
 * -1 on error */
static int run(const char *path, int n, int driver)
{
    int i, stayed = 0;

    for (i = 1; i <= n; i++) {
        HMODULE dll;
        int (*plugin_render)(int);

        InterlockedIncrement(&iteration);
        InterlockedExchange(&stage, 1);
        dll = LoadLibraryA(path);
        if (!dll) {
            fprintf(stderr, "LoadLibrary(%s) failed: error %lu\n", path, GetLastError());
            return -1;
        }
        plugin_render = (int (*)(int))(void (*)(void))GetProcAddress(dll, "plugin_render");
        if (!plugin_render) {
            fprintf(stderr, "plugin_render not found in %s\n", path);
            return -1;
        }
        InterlockedExchange(&stage, 2);
        if (plugin_render(driver) != 0)
            return -1;
        InterlockedExchange(&stage, 3);
        if (!FreeLibrary(dll)) {
            fprintf(stderr, "FreeLibrary failed: error %lu\n", GetLastError());
            return -1;
        }
        if (GetModuleHandleA(path))
            stayed++;
    }
    return stayed;
}

int main(int argc, char **argv)
{
    int n = argc > 2 ? atoi(argv[2]) : 20;
    int stayed;
    HANDLE wd;

    if (argc < 2) {
        fprintf(stderr, "usage: %s PLUGIN.dll [iterations] [timeout in seconds]\n", argv[0]);
        return 1;
    }
    if (argc > 3)
        timeout_ms = (DWORD)atoi(argv[3]) * 1000;
    wd = CreateThread(NULL, 0, watchdog, NULL, 0, NULL);
    if (!wd) {
        fprintf(stderr, "osmesa_unload_test: cannot start the watchdog: error %lu\n", GetLastError());
        return 1;
    }
    CloseHandle(wd);
    stayed = run(argv[1], n, 0);
    if (stayed < 0)
        return 1;
    if (stayed > 0) {
        fprintf(stderr, "osmesa_unload_test: with softpipe, %s stayed loaded after %d of %d FreeLibrary calls\n",
                argv[1], stayed, n);
        return 1;
    }
    printf("osmesa_unload_test: %d x (load, render with softpipe, destroy, unload): OK\n", n);
    fflush(stdout); /* in the log even if the watchdog ends the process */
    stayed = run(argv[1], n, 2);
    if (stayed < 0)
        return 1;
    printf("osmesa_unload_test: %d x (load, render with softpipe and llvmpipe, destroy, FreeLibrary): OK, "
           "the DLL %s\n", n, stayed == n ? "stayed loaded (llvmpipe's threads keep it)" :
           stayed == 0 ? "was unloaded every time" : "was unloaded some of the time");
    return 0;
}

#endif
