#!/bin/sh
# Build the same shared client used on iOS, without installing or signing an app.
set -eu
cd "$(dirname "$0")/../../../.."
mkdir -p "${1:?usage: build-phone.sh scratch-dir}"
scratch=$(cd "$1" && pwd)
build="$scratch/mac-build"
swift build --package-path apps/mac --target ProsperoKit -c release -Xswiftc -DPROSPERO_RELAY_BENCH --disable-sandbox --scratch-path "$build" \
  --cache-path "$scratch/cache" --config-path "$scratch/swift-config" --security-path "$scratch/swift-security"
# Xcode's Swift Build and SwiftPM's native build system lay out objects differently.
if [ -f "$build/out/Products/Release/ProsperoKit.o" ]; then
  products="$build/out/Products/Release"
  module="$build/out/Intermediates.noindex/GeneratedModuleMaps/NaClC.modulemap"
  set -- "$products/NaClC.o" "$products/ProsperoKit.o"
else
  products="$build/release/Modules"
  module="$build/release/NaClC.build/module.modulemap"
  set -- "$build"/release/NaClC.build/*.o "$build"/release/ProsperoKit.build/*.o
fi
swiftc -O -swift-version 6 -parse-as-library -I "$products" -Xcc "-fmodule-map-file=$module" \
  apps/relay/bench/round3/Phone.swift "$@" -o "$scratch/phone"
if [ -f "$products/NaClC.o" ]; then
  set -- "$products/NaClC.o"
else
  set -- "$build"/release/NaClC.build/*.o
fi
swiftc -O -swift-version 6 -parse-as-library -Xcc "-fmodule-map-file=$module" \
  apps/mac/Sources/ProsperoKit/RemoteCrypto.swift apps/relay/bench/round3/Framing.swift \
  "$@" -o "$scratch/framing"
