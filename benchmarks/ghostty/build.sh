#!/bin/sh
# Run from the repository root on macOS.
set -eu
out="$PWD/.work/ghostty"
archive=ghostty-vt-1.1.0.xcframework.zip
sha=b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a
slice=ghostty-vt.xcframework/macos-arm64_x86_64
mkdir -p "$out"
export TMPDIR="$out"
(
    cd "$out"
    if [ ! -f "$archive" ]; then
        curl -fSL --retry 2 -o "$archive.part" \
            "https://release.files.ghostty.org/libghostty-vt/1.1.0/$archive"
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
    unzip -qo "$archive" "$slice/*"
)
clang -std=c11 -O3 -Wall -Wextra -Werror -I"$out/$slice/Headers" \
    benchmarks/ghostty/main.c "$out/$slice/libghostty-vt.a" -lc++ \
    -o "$out/ichor-ghostty.new"
"$out/ichor-ghostty.new" --version | grep -Fx 'libghostty-vt 1.1.0 ReleaseFast=1 SIMD=1'
mv "$out/ichor-ghostty.new" "$out/ichor-ghostty"
