#!/bin/bash
# run-with-hang-dump.sh SECONDS PROGRAM [ARGS...]: on Windows (Git Bash or MSYS2), runs a native
# program, and if it is still running after SECONDS:
# - prints the wait reason of each of its threads (PowerShell);
# - with cdb, from the Windows SDK's Debugging Tools (windows-2025 and windows-11-arm have them):
#   prints every thread's stack, and writes a minidump into $HANG_DUMP_DIR (by default hang-dumps
#   at the top of the checkout, which the workflows upload when the step fails), with the program
#   and the DLLs and PDBs next to it (not with HANG_DUMP_COPY=0). To read it in WinDbg, one
#   command per line (.sympath and .exepath take the rest of the line as paths):
#     .symfix
#     .sympath+ DIR
#     .exepath+ DIR
#     .reload
#     ~*k
#   or: windbg -z FILE -y "srv*;DIR" -i DIR -c ".reload; ~*k"
# then kills it and exits 124, as timeout does. Otherwise it exits with the program's status.
# coreutils' timeout isn't enough there: its signal didn't end a program that hung in its exit.
set -u

secs=$1
shift
here=$(cd "$(dirname "$0")" && pwd)
dumpdir=${HANG_DUMP_DIR:-$(dirname "$here")/hang-dumps}
"$@" &
pid=$!
start=$SECONDS
while kill -0 "$pid" 2>/dev/null; do
    if [ $((SECONDS - start)) -ge "$secs" ]; then
        winpid=$(cat "/proc/$pid/winpid" 2>/dev/null || true)
        name=$(basename "$1")
        if [ -n "$winpid" ]; then
            echo "$name is still running after $secs s: its threads follow"
            # absolute paths (taskkill's call below also turns MSYS's argument conversion off)
            sys=$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32
            ps="$sys/WindowsPowerShell/v1.0/powershell.exe"
            /usr/bin/timeout -k 10 60 "$ps" -NoProfile -Command \
                "(Get-Process -Id $winpid).Threads | Format-Table -AutoSize Id,ThreadState,WaitReason,TotalProcessorTime" \
                </dev/null || true
            # the debugger of the program's architecture (its PE header's Machine field), which
            # isn't always the shell's: Git Bash is x64, emulated, on Windows on ARM
            pe=$(od -An -tu4 -j60 -N4 "$1" | tr -d ' ')
            case $(od -An -tx2 -j$((pe + 4)) -N2 "$1" | tr -d ' ') in
            aa64) dbgarch=arm64 ;;
            014c) dbgarch=x86 ;;
            *) dbgarch=x64 ;;
            esac
            cdb="/c/Program Files (x86)/Windows Kits/10/Debuggers/$dbgarch/cdb.exe"
            if [ -x "$cdb" ]; then
                mkdir -p "$dumpdir"
                # with the program, and the DLLs and PDBs next to it, to read the dump with
                if [ "${HANG_DUMP_COPY:-1}" = 1 ]; then
                    cp "$1" "$(dirname "$1")"/*.dll "$(dirname "$1")"/*.pdb "$dumpdir"/ 2>/dev/null || true
                fi
                # noninvasive (-pv): an invasive attach needs a new thread, which a process in its
                # exit doesn't start. Microsoft's symbols for the system DLLs; the test programs'
                # PDBs name the public functions of Mesa and LLVM (built without debug information:
                # a static function shows as the public one before it, plus an offset). The dump:
                # handles, thread times, indirectly referenced memory, unloaded modules.
                # Two sessions: the dump first (it needs no symbols, which can take long to
                # download), then the stacks, which a failed .dump doesn't skip. No MSYS argument
                # conversion of the commands (/mhtiu, /o, a Windows path).
                MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' /usr/bin/timeout -k 10 60 "$cdb" -pv -p "$winpid" \
                    -c ".dump /mhtiu /o \"$(cygpath -w "$dumpdir")\\$name.$winpid.dmp\"; q" </dev/null || true
                MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' /usr/bin/timeout -k 10 180 "$cdb" -pv -p "$winpid" \
                    -c ".symfix; .reload; ~*kb; q" </dev/null || true
            else
                echo "(no $cdb: no stacks and no dump)"
            fi
            # (without MSYS's argument conversion, which would turn /F into a path)
            MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$sys/taskkill.exe" /F /PID "$winpid" || true
        else
            echo "$name is still running after $secs s (no Windows process id: no dump)"
        fi
        kill -9 "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        exit 124
    fi
    sleep 1
done
wait "$pid"
