#!/bin/bash
# Build oMLX's native kernels without Xcode (run via `pixi run kernels` from the repository root).
#  1. build/metalc: compiles one Metal translation unit to a .metallib with the
#     macOS runtime Metal compiler.
#  2. upstream `make kernels`, with bin/xcrun standing in for `xcrun metal`: it runs
#     metalc per unit and links the units with metallib.py, so the extensions get
#     ordinary .metallib files.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

mkdir -p "$here/build"
clang -O2 -fobjc-arc -Wall -mmacosx-version-min=15.0 -framework Foundation -framework Metal \
    "$here/metalc.m" -o "$here/build/metalc"

PATH="$here/bin:$PATH" make -C "$repo" kernels PYTHON=python
