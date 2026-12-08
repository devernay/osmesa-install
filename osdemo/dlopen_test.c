/* Plug-in host test: loads a shared object with dlopen, as an OFX host loads a plug-in, and runs
 * one of its functions, int FUNCTION(int argc, char **argv), with argv = { FUNCTION, ARGS... }.
 * osmesa-install.sh links osdemo.c (main renamed osdemo_main) against the static OSMesa into a
 * shared object, and runs it with this program.
 * Usage: dlopen_test LIBRARY FUNCTION [ARGS...]
 */
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv)
{
   void *lib;
   int (*func)(int, char **);

   if (argc < 3) {
      fprintf(stderr, "Usage: %s LIBRARY FUNCTION [ARGS...]\n", argv[0]);
      return 2;
   }
   lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
   if (!lib) {
      fprintf(stderr, "Error: dlopen: %s\n", dlerror());
      return 1;
   }
   *(void **)&func = dlsym(lib, argv[2]);
   if (!func) {
      fprintf(stderr, "Error: dlsym: %s\n", dlerror());
      return 1;
   }
   return func(argc - 2, argv + 2);
}
