#!/bin/sh
set -eu
# Blood grants host I/O to main only. Substitute the benchmark main in a
# disposable package, keeping all timing hooks out of the shipping executable.
compiler=$(command -v "$1")
case "$compiler" in /*) ;; *) compiler="$PWD/$compiler" ;; esac
out="$PWD/$2"
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
for file in *.blood; do
    case "$file" in main.blood|*_tests.blood|session.blood) continue ;; esac
    cp "$file" "$src"
done
cp benchmarks/feed.blood.in "$src/main.blood"
(cd "$src" && "$compiler" build --release -o "$out")
