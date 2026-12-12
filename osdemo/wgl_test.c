/* WGL smoke test for Mesa's opengl32.dll (osmesa-install.sh WGL=1): creates an OpenGL context on a
 * hidden window through the opengl32.dll next to this program, prints the DLL that was loaded and
 * GL_RENDERER, draws a red quad on a blue background, and checks two pixels.
 * Usage: wgl_test [RENDERER]
 * Exit status 0 if GL_RENDERER contains RENDERER (llvmpipe by default) and the pixels are right.
 */
#include <windows.h>
#include <GL/gl.h>
#include <stdio.h>
#include <string.h>

#define SIZE 64

static int check_pixel(int x, int y, const GLubyte expected[3])
{
   GLubyte p[4] = { 0, 0, 0, 0 };
   glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, p);
   if (p[0] != expected[0] || p[1] != expected[1] || p[2] != expected[2]) {
      fprintf(stderr, "wgl_test: pixel (%d, %d) is %d %d %d, not %d %d %d\n", x, y,
              p[0], p[1], p[2], expected[0], expected[1], expected[2]);
      return 0;
   }
   return 1;
}

int main(int argc, char **argv)
{
   const char *want = argc > 1 ? argv[1] : "llvmpipe";
   static const GLubyte red[3] = { 255, 0, 0 }, blue[3] = { 0, 0, 255 };
   PIXELFORMATDESCRIPTOR pfd;
   WNDCLASSA wc;
   HWND win;
   RECT rect;
   HDC dc;
   HGLRC ctx;
   HMODULE gl;
   char path[MAX_PATH];
   const char *renderer;
   int pf, ok;

   memset(&wc, 0, sizeof(wc));
   wc.style = CS_OWNDC;
   wc.lpfnWndProc = DefWindowProcA;
   wc.hInstance = GetModuleHandleA(NULL);
   wc.lpszClassName = "wgl_test";
   if (!RegisterClassA(&wc)) {
      fprintf(stderr, "wgl_test: RegisterClass failed (%lu)\n", GetLastError());
      return 1;
   }
   /* a popup window: no frame, so the client area (the framebuffer) is SIZE x SIZE */
   win = CreateWindowA("wgl_test", "wgl_test", WS_POPUP, 0, 0, SIZE, SIZE,
                       NULL, NULL, wc.hInstance, NULL);
   if (!win) {
      fprintf(stderr, "wgl_test: CreateWindow failed (%lu)\n", GetLastError());
      return 1;
   }
   GetClientRect(win, &rect);
   if (rect.right - rect.left < SIZE || rect.bottom - rect.top < SIZE) {
      fprintf(stderr, "wgl_test: the client area is %ldx%ld, not %dx%d\n",
              rect.right - rect.left, rect.bottom - rect.top, SIZE, SIZE);
      return 1;
   }
   dc = GetDC(win);
   memset(&pfd, 0, sizeof(pfd));
   pfd.nSize = sizeof(pfd);
   pfd.nVersion = 1;
   pfd.dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER;
   pfd.iPixelType = PFD_TYPE_RGBA;
   pfd.cColorBits = 32;
   pfd.cDepthBits = 24;
   pf = ChoosePixelFormat(dc, &pfd);
   if (!pf || !SetPixelFormat(dc, pf, &pfd)) {
      fprintf(stderr, "wgl_test: no pixel format (%lu)\n", GetLastError());
      return 1;
   }
   ctx = wglCreateContext(dc);
   if (!ctx || !wglMakeCurrent(dc, ctx)) {
      fprintf(stderr, "wgl_test: no OpenGL context (%lu)\n", GetLastError());
      return 1;
   }
   gl = GetModuleHandleA("opengl32.dll");
   if (gl && GetModuleFileNameA(gl, path, sizeof(path)))
      printf("opengl32.dll: %s\n", path);
   renderer = (const char *) glGetString(GL_RENDERER);
   printf("GL_RENDERER: %s\nGL_VERSION: %s\n", renderer ? renderer : "(null)",
          (const char *) glGetString(GL_VERSION));

   glViewport(0, 0, SIZE, SIZE);
   glClearColor(0, 0, 1, 1);
   glClear(GL_COLOR_BUFFER_BIT);
   glColor3f(1, 0, 0);
   glBegin(GL_QUADS);
   glVertex2f(-0.5f, -0.5f);
   glVertex2f(0.5f, -0.5f);
   glVertex2f(0.5f, 0.5f);
   glVertex2f(-0.5f, 0.5f);
   glEnd();
   glFinish();
   glReadBuffer(GL_BACK);
   ok = check_pixel(SIZE / 2, SIZE / 2, red) & check_pixel(2, 2, blue);

   if (!renderer || !strstr(renderer, want)) {
      fprintf(stderr, "wgl_test: GL_RENDERER is not %s\n", want);
      ok = 0;
   }
   wglMakeCurrent(NULL, NULL);
   wglDeleteContext(ctx);
   ReleaseDC(win, dc);
   DestroyWindow(win);
   if (ok)
      printf("wgl_test: OK\n");
   return ok ? 0 : 1;
}
