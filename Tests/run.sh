#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d "${TMPDIR:-/tmp}/MacDiary-tests.XXXXXX")"
trap 'rm -f "$out/Hardware.o" "$out/Checks"; rmdir "$out"' EXIT
xcrun clang -mmacosx-version-min=12.0 -c MacDiary/Hardware.c -o "$out/Hardware.o"
xcrun swiftc -D DIARY_TEST -target "$(uname -m)-apple-macosx12.0" -import-objc-header MacDiary/Hardware.h \
    MacDiary/*.swift Tests/Checks.swift "$out/Hardware.o" -framework IOKit -o "$out/Checks"
"$out/Checks" "$@"
