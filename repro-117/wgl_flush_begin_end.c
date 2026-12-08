/* glFlush between glBegin and glEnd must record GL_INVALID_OPERATION.
 * Build: cl wgl_flush_begin_end.c opengl32.lib gdi32.lib user32.lib
 * Run with Mesa's opengl32.dll (and libgallium_wgl.dll) next to the program. */
#include <windows.h>
#include <GL/gl.h>
#include <stdio.h>

int main(void)
{
    WNDCLASSA wc = {0};
    PIXELFORMATDESCRIPTOR pfd = {sizeof pfd, 1, PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL, PFD_TYPE_RGBA, 32};
    HWND win;
    HDC dc;
    HGLRC rc;
    GLenum err;

    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "wgl_flush_begin_end";
    RegisterClassA(&wc);
    win = CreateWindowA(wc.lpszClassName, "", WS_OVERLAPPEDWINDOW, 0, 0, 64, 64, NULL, NULL, wc.hInstance, NULL);
    dc = GetDC(win);
    if (!SetPixelFormat(dc, ChoosePixelFormat(dc, &pfd), &pfd) || !(rc = wglCreateContext(dc)) ||
        !wglMakeCurrent(dc, rc)) {
        fprintf(stderr, "no WGL context\n");
        return 2;
    }
    printf("GL_RENDERER = %s, GL_VERSION = %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));
    while (glGetError() != GL_NO_ERROR)
        ;
    glBegin(GL_POINTS);
    glFlush();
    glEnd();
    err = glGetError();
    printf("glFlush between glBegin and glEnd: error 0x%04x (expected GL_INVALID_OPERATION, 0x0502)\n", err);
    return err == GL_INVALID_OPERATION ? 0 : 1;
}
