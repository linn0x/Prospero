#!/bin/zsh
# Builds the development app. It has its own bundle id, so it never shares
# preferences or single-instance state with the installed Prospero.
set -e
cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
CONFIG=${CONFIG:-release}
# BENCH=1 builds a copy that measures itself, for perf/chat-bench.py.
FLAGS=(); [[ -n $BENCH ]] && FLAGS=(-Xswiftc -DBENCH --scratch-path .build/bench)
swift build -c $CONFIG $FLAGS --product Prospero
APP=.build/${BENCH:+bench/}ProsperoDev.app
rm -rf $APP
mkdir -p $APP/Contents/{MacOS,Resources}
cp "$(swift build -c $CONFIG $FLAGS --show-bin-path)/Prospero" $APP/Contents/MacOS/Prospero
# SwiftPM records the oldest system as the SDK too, and macOS would then draw
# the app as an old one, without Liquid Glass.
vtool -set-build-version macos 14.0 "$(xcrun --show-sdk-version)" -replace -output $APP/Contents/MacOS/Prospero $APP/Contents/MacOS/Prospero 2>/dev/null
cp Ghostty/config $APP/Contents/Resources/terminal.conf
cp -R .ghostty/resources $APP/Contents/Resources/ghostty
cp -R Resources/mathFonts.bundle $APP/Contents/Resources/
cp Sources/SwiftMath/LICENSE $APP/Contents/Resources/SWIFTMATH-LICENSE
cp .ghostty/GHOSTTY-LICENSE Ghostty/LUCIDE-LICENSE $APP/Contents/Resources/
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Prospero</string>
<key>CFBundleIdentifier</key><string>ai.prospero.desktop.dev</string>
<key>CFBundleName</key><string>Prospero Dev</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Prospero connects to other computers that you have paired with it. 用于连接你已配对的其他电脑。</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
</dict></plist>
P
codesign --force --sign "${SIGN_IDENTITY:--}" $APP
echo "$PWD/$APP"
