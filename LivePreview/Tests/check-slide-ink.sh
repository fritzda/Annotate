#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
app="$out/NativeHistoryChecks.app/Contents"
mkdir -p "$out/modules" "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.annotate.tests.slide-ink</string>
<key>CFBundleExecutable</key><string>NativeHistoryChecks</string>
<key>CFBundleName</key><string>Slide Ink Checks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
set -- -swift-version 6 -warnings-as-errors -module-cache-path "$out/modules"
xcrun swiftc "$@" "$base/Shared/LiveInk.swift" "$base/Shared/LiveDisplaySession.swift" "$base/Shared/LiveStudioCommand.swift" \
    "$base/Mac/HostDisplaySession.swift" "$base/Tests/EditHistoryChecks.swift" -o "$out/EditHistoryChecks"
"$out/EditHistoryChecks"
xcrun swiftc "$@" -whole-module-optimization -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-macabi" \
    -Fsystem "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib" \
    "$base"/Shared/*.swift "$base"/iPad/*.swift "$base/../Experiments/M0/TLS/Device/Challenge.swift" \
    "$base/../Experiments/M0/TLS/Device/FixtureTLS.swift" "$base/Tests/NativeHistoryChecks.swift" -o "$app/MacOS/NativeHistoryChecks"
"$app/MacOS/NativeHistoryChecks"
