#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tls="$base/../Experiments/M0/TLS"
app="$out/ScreenProbe.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/swift-modules"
cp "$base/Mac/Info.plist" "$app/Contents/Info.plist"
cp "$tls/fixture.cnf" "$app/Contents/Resources/fixture.cnf"
xcrun --sdk macosx swiftc -target arm64-apple-macosx14.0 -swift-version 6 -O -parse-as-library \
    -module-cache-path "$out/swift-modules" "$base"/Mac/*.swift "$base"/Shared/*.swift \
    "$tls/Device/Challenge.swift" "$tls/Device/FixtureTLS.swift" "$tls/FixtureIdentity.swift" \
    "$tls/HostInterface.swift" -o "$app/Contents/MacOS/screen"
codesign --force --timestamp=none --options runtime --sign "${LIVE_SIGN_IDENTITY:--}" \
    --entitlements "$base/Mac/LiveMac.entitlements" "$app"
codesign --verify --strict "$app"
