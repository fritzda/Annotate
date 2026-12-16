#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
shift
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
app="$out/SlideNavigationLayoutChecks.app/Contents"
mkdir -p "$out/modules" "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.annotate.tests.slide-navigation</string>
<key>CFBundleExecutable</key><string>SlideNavigationLayoutChecks</string>
<key>CFBundleName</key><string>Slide Navigation Layout Checks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -whole-module-optimization -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-macabi" \
    -module-cache-path "$out/modules" -Fsystem "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib" \
    "$base"/Shared/*.swift "$base"/iPad/*.swift "$base/../Experiments/M0/TLS/Device/Challenge.swift" \
    "$base/../Experiments/M0/TLS/Device/FixtureTLS.swift" "$base/Tests/SlideNavigationLayoutChecks.swift" -o "$app/MacOS/SlideNavigationLayoutChecks"
"$app/MacOS/SlideNavigationLayoutChecks" "$@"
