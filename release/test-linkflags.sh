#!/bin/bash
# Link a C test program (osdemo/osmesa_mt_test.c) against an unpacked release archive as a user of
# the archive would: only its link-flags.txt, plus -lpthread, which the test program itself uses.
# The C driver adds no C++ runtime or unwinder, so this catches one missing from link-flags.txt
# (-lc++, -lstdc++, -lunwind). Then link it again with the C++ driver, like a C++ plug-in, and run
# both (8 threads, llvmpipe and softpipe). On Windows, also link them into a plug-in DLL that a host
# loads, renders with and unloads, 20 times with softpipe, then 20 times with both drivers
# (osdemo/osmesa_unload_test.c).
#
# Usage: release/test-linkflags.sh ARCHIVE CC CXX [LDFLAG...]
#   ARCHIVE: out/NAME.tar.xz (gcc/clang builds; MSVC has its own test). LDFLAG: e.g. -static
#   (Windows, as the plug-ins link). Run from the repository's root.

set -eu
set -o pipefail

[ $# -ge 3 ] || { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 1; }
archive=$1 cc=$2 cxx=$3; shift 3
t=$(mktemp -d)
trap 'rm -rf "$t" || true' EXIT
tar xJf "$archive" -C "$t"
name=$(basename "$archive" .tar.xz)
a=$t/$name
flags=$(cat "$a/link-flags.txt")
"$cc" -DMANGLED -c osdemo/osmesa_mt_test.c -o "$t/linktest.o" -I"$a/osmesa/include"
for driver in "$cc" "$cxx"; do
    exe=$t/linktest-$(basename "$driver").exe
    # shellcheck disable=SC2086 # the flags are words
    if ! "$driver" "$t/linktest.o" -o "$exe" "$@" -L"$a/osmesa/lib" -L"$a/llvm/lib" $flags -lpthread; then
        echo "::error::linking with $driver and the archive's link-flags.txt failed (system libraries: $(tr ' ' '\n' < "$a/link-flags.txt" | grep -v -- -lLLVM | tr '\n' ' '))"
        exit 1
    fi
    "$exe" 8 20 2
done
case "$(uname)" in
Darwin|Linux) ;;
*) # Windows (MSYS2)
    "$cc" -DMANGLED -DOSMESA_UNLOAD_PLUGIN -c osdemo/osmesa_unload_test.c -o "$t/plugin.o" -I"$a/osmesa/include"
    # shellcheck disable=SC2086
    "$cxx" -shared "$t/plugin.o" -o "$t/plugin.dll" "$@" -L"$a/osmesa/lib" -L"$a/llvm/lib" $flags
    "$cc" osdemo/osmesa_unload_test.c -o "$t/unload-host.exe" "$@"
    # (its watchdog doesn't cover the process's exit: run-with-hang-dump.sh does, and prints its
    # threads' stacks if it hangs)
    bash "$(dirname "$0")/run-with-hang-dump.sh" 600 "$t/unload-host.exe" "$(cygpath -w "$t/plugin.dll")" 20 60
    ;;
esac
echo "test-linkflags: $name links and runs with $cc and $cxx"
