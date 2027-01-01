#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d "${TMPDIR:-/tmp}/MacDiary-tests.XXXXXX")"
trap 'rm -f "$out/Hardware.o" "$out/Checks"; rmdir "$out"' EXIT
flags=(-Onone)
cflags=(-O0)
if [[ " $* " == *" --performance "* || " $* " == *" --sampling "* || " $* " == *" --keyboard-load "* ]]; then
    flags=(-O -whole-module-optimization)
    cflags=(-O2)
fi
xcrun clang "${cflags[@]}" -mmacosx-version-min=12.0 -c MacDiary/Hardware.c -o "$out/Hardware.o"
xcrun swiftc "${flags[@]}" -D DIARY_TEST -target "$(uname -m)-apple-macosx12.0" -import-objc-header MacDiary/Hardware.h \
    MacDiary/*.swift MacDiary/Keyboard/*.swift Tests/*.swift "$out/Hardware.o" -framework IOKit -o "$out/Checks"
if [[ "$*" == "--sampling" ]]; then
    for level in low standard high standard high low high low standard; do
        "$out/Checks" --sampling "$level"
    done
else
    "$out/Checks" "$@"
fi
