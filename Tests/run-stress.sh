#!/bin/bash
# Run after the Release build documented in docs/DEVELOPMENT.md.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="$PWD/.build/DerivedData"
products="${PRODUCTS_DIR:-$derived/Build/Products/Release}"
out="$PWD/.build/checks"
mkdir -p "$out" .build/ModuleCache
xcrun clang -O2 -framework CoreAudio Tests/MixerIOChecks.c -o "$out/mixer-io"
"$out/mixer-io"
xcrun clang -mmacosx-version-min=14 -O2 -c MacCore/MixerIO.c -o "$out/MixerIO.o"
sources=()
for source in MacCore/*.swift; do
    if [[ "$source" != MacCore/AppDelegate.swift ]]; then sources+=("$source"); fi
done
xcrun swiftc -target arm64-apple-macos14.0 -parse-as-library -O -whole-module-optimization \
    -assert-config Debug -module-cache-path .build/ModuleCache -import-objc-header MacCore/MixerIO.h \
    -F "$products/PackageFrameworks" -framework MediaRemoteAdapter -framework Sparkle -F "$products" -I "$products" \
    -Xcc "-fmodule-map-file=$derived/Build/Intermediates.noindex/GeneratedModuleMaps/CIMediaRemote.modulemap" \
    -Xlinker -rpath -Xlinker "$products/PackageFrameworks" -Xlinker -rpath -Xlinker "$products" \
    "${sources[@]}" Tests/StressChecks.swift "$out/MixerIO.o" -o "$out/stress-checks"
"$out/stress-checks"
