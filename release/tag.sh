# shellcheck shell=bash
# Sourced: parse_tag TAG sets mesaversion, llvmversion and revision (empty, or N) from a release tag
# osmesa-mesa-<mesa version>-llvm-<llvm version>[-r<N>], or returns 1 if TAG has another form.
# A revision -r<N> (N >= 1) is a later release of the same versions: archives in a release are
# never replaced, so a release that must change after others pinned it gets a new tag. The revision
# can only follow the LLVM version, which contains no '-'; the Mesa version may (e.g. 25.1.0-rc1).
parse_tag() {
    local t=$1
    case "$t" in osmesa-mesa-?*-llvm-?*) ;; *) return 1;; esac
    mesaversion=${t#osmesa-mesa-}; mesaversion=${mesaversion%-llvm-*}
    llvmversion=${t##*-llvm-}
    revision=
    case "$llvmversion" in
        *-*) revision=${llvmversion#*-}; llvmversion=${llvmversion%%-*}
             case "$revision" in r[1-9]|r[1-9]*[0-9]) ;; *) return 1;; esac
             revision=${revision#r}
             case "$revision" in *[!0-9]*) return 1;; esac;;
    esac
    [ -n "$mesaversion" ] && [ -n "$llvmversion" ]
}
