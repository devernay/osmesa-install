# shellcheck shell=bash
# The Windows system DLLs that the programs of the Windows archives, and the WGL DLLs, may depend
# on: an extended regular expression of names without .dll, for grep. Sourced by check-install.sh
# and wgl-package.sh (MSYS2), which add the C runtimes they link, and windows-msvc-build.sh (MSVC),
# which allows the Visual C++ runtime DLLs and the UCRT only with /MD.
# shellcheck disable=SC2034 # used by the scripts that source this file
windows_system_dlls='kernel32|user32|gdi32|advapi32|shell32|ole32|oleaut32|uuid|ws2_32|psapi|dbghelp|ntdll|bcrypt|synchronization|api-ms-win-core-.*'
# the C runtimes of the MSYS2 builds: msvcrt (MINGW64), the UCRT (UCRT64, CLANGARM64)
# shellcheck disable=SC2034
mingw_crt_dlls='msvcrt|ucrtbase|api-ms-win-crt-.*'
