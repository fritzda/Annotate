#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
app="$out/LaserPickerChecks.app"
mkdir -p "$out/modules" "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.annotate.tests.laser-picker</string>
<key>CFBundleExecutable</key><string>LaserPickerChecks</string>
<key>CFBundleName</key><string>Laser Color Picker Checks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
</dict></plist>
PLIST
set -- "$base"/Shared/*.swift "$base/../Experiments/M0/TLS/Device/Challenge.swift" "$base/../Experiments/M0/TLS/Device/FixtureTLS.swift"
for source in "$base"/iPad/*.swift; do
    case "$source" in */LivePadPairing.swift) continue ;; esac
    set -- "$@" "$source"
done
xcrun swiftc -swift-version 6 -whole-module-optimization -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-macabi" \
    -module-cache-path "$out/modules" -Fsystem "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib" \
    "$@" "$base/Tests/LaserPickerChecks.swift" -o "$app/Contents/MacOS/LaserPickerChecks"
codesign --force --sign - "$app"
"$app/Contents/MacOS/LaserPickerChecks"
