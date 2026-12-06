OSMESA_PATH=/opt/osmesa
LLVM_PATH=/opt/llvm

CFLAGS=-g -pthread
# osdemo.c needs gl_wrap.h from mesa-demos: add -I<mesa-demos>/src/util to CPPFLAGS
CPPFLAGS=-I$(OSMESA_PATH)/include -USAVE_TARGA
LDFLAGS=-L$(OSMESA_PATH)/lib

# zlib: Mesa's shader cache, in the static libraries on macOS and Linux (Mesa has none on Windows)
ifeq ($(OS),Windows_NT)
LIBADD=-lm
else
LIBADD=-lz -lm
endif

# the demos are C; they are linked with $(CXX) because the static LLVM libraries need the C++ runtime

# the LLVM components that Mesa 25's llvmpipe uses (as in osmesa-install.sh and release/package.sh);
# older LLVMs, such as 3.4.2 on macOS 10.6, lack --link-static, coroutines and passes: use
# `llvm-config --libs engine`
LLVM_LIBS=`$(LLVM_PATH)/bin/llvm-config --link-static --ldflags --libs --system-libs bitwriter engine mcdisassembler mcjit core executionengine scalaropts transformutils instcombine coroutines native passes`

LIBS=-lGLU -lOSMesa32 $(LLVM_LIBS) $(LIBADD)

CPPFLAGS_MANGLED=$(CPPFLAGS) -include $(OSMESA_PATH)/include/GL/gl_mangle.h -include $(OSMESA_PATH)/include/GL/glu_mangle.h

LIBS_MANGLED=-lMangledGLU -lMangledOSMesa32 $(LLVM_LIBS) $(LIBADD)

BINARIES_MANGLED=osdemo-mangled osdemo16-mangled osdemo32-mangled
BINARIES_NONMANGLED=osdemo osdemo16 osdemo32
BINARIES=$(BINARIES_MANGLED) $(BINARIES_NONMANGLED)

.PHONY: all mangled nonmangled clean

all: mangled nonmangled

mangled: $(BINARIES_MANGLED)

nonmangled: $(BINARIES_NONMANGLED)

osdemo-mangled: osdemo.c
	$(CC) $(CPPFLAGS_MANGLED) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS_MANGLED)

osdemo: osdemo.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS)

osdemo16-mangled: osdemo16.c
	$(CC) $(CPPFLAGS_MANGLED) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS_MANGLED)

osdemo16: osdemo16.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS)

osdemo32-mangled: osdemo32.c
	$(CC) $(CPPFLAGS_MANGLED) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS_MANGLED)

osdemo32: osdemo32.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@.o
	$(CXX) $(CFLAGS) $@.o -o $@ $(LDFLAGS) $(LIBS)

clean:
	-rm -rf $(BINARIES) $(BINARIES:=.dSYM) *.o *~ \#*\#
