#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
app="$out/TrackpadTouchChecks.app/Contents"
mkdir -p "$out/modules" "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.annotate.tests.cursor-touch</string>
<key>CFBundleExecutable</key><string>Touch</string>
<key>CFBundleName</key><string>Trackpad Touch Checks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
arch=$(uname -m)
xcrun swiftc -swift-version 6 -parse-as-library -sdk "$sdk" -target "$arch-apple-ios17.0-macabi" \
    -module-cache-path "$out/modules" -Fsystem "$support/System/Library/Frameworks" \
    -I "$support/usr/include" -L "$support/usr/lib" "$base/Shared/LiveTrackpad.swift" \
    "$base/Shared/LiveInk.swift" "$base/Shared/LiveStudioCommand.swift" "$base/Shared/LiveVideoPlayback.swift" "$base/iPad/StudioPreference.swift" \
    "$base/iPad/LiveStudioTool.swift" "$base/iPad/StudioTrackpad.swift" "$base/iPad/StudioTrackpadRecognizer.swift" \
    "$base/Tests/TrackpadTouchChecks.swift" -o "$app/MacOS/Touch"
"$app/MacOS/Touch" "$out/gesture.json"

set -- -swift-version 6 -parse-as-library -module-cache-path "$out/modules" \
    "$base/Shared/LiveTrackpad.swift" "$base/Mac/TrackpadWindow.swift" "$base/Mac/TrackpadDisplay.swift"
xcrun swiftc "$@" "$base/Tests/TrackpadChecks.swift" -o "$out/TrackpadChecks"
"$out/TrackpadChecks"
xcrun swiftc "$@" "$base/Shared/LiveInk.swift" "$base/Shared/LiveStudioCommand.swift" \
    "$base/Mac/StudioMacTrackpad.swift" "$base/Tests/TrackpadFreezeChecks.swift" -o "$out/TrackpadFreezeChecks"
"$out/TrackpadFreezeChecks"
tls="$base/../Experiments/M0/TLS"
xcrun swiftc "$@" "$base/Shared/LiveInk.swift" "$base/Shared/LiveStudioCommand.swift" \
    "$base/Shared/LiveLink.swift" "$base/Shared/LiveBluetoothTransport.swift" "$base/Shared/LiveCableTransport.swift" \
    "$base/Mac/LiveMacBluetoothTransport.swift" "$base/Mac/LiveMacCableTransport.swift" "$base/Mac/LiveListener.swift" \
    "$tls/FixtureIdentity.swift" "$tls/Device/Challenge.swift" "$tls/Device/FixtureTLS.swift" \
    "$base/Tests/TrackpadDeliveryChecks.swift" -o "$out/TrackpadDeliveryChecks"
"$out/TrackpadDeliveryChecks" "$out/gesture.json" "$tls/fixture.cnf"
