#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tls="$base/../Experiments/M0/TLS"
app="$out/ScreenProbe.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/swift-modules"
cp "$base/Mac/Info.plist" "$app/Contents/Info.plist"
cp "$tls/fixture.cnf" "$app/Contents/Resources/fixture.cnf"
artwork="$base/Shared/Assets.xcassets/AppIcon.appiconset/AnnotateLive.png"
xcrun --sdk macosx swift -module-cache-path "$out/swift-modules" "$base/make-mac-icon.swift" "$artwork" "$out/AnnotateLive.iconset"
iconutil --convert icns "$out/AnnotateLive.iconset" --output "$app/Contents/Resources/AnnotateLive.icns"
case "${LIVE_MAC_PROFILE:-sandbox}" in
    sandbox) set -- ;;
    direct-cable)
        set -- -D LIVE_DIRECT_CABLE_HOST
        /usr/libexec/PlistBuddy -c 'Add :AnnotateDirectCableHost bool true' "$app/Contents/Info.plist"
        ;;
    *) echo "Use LIVE_MAC_PROFILE=sandbox or direct-cable." >&2; exit 2 ;;
esac
if [ "${LIVE_DEVELOPMENT_INVITATIONS:-0}" = 1 ]; then
    set -- "$@" -D ANNOTATE_DEVELOPMENT_INVITATIONS
    /usr/libexec/PlistBuddy -c 'Add :AnnotateDevelopmentInvitations bool true' "$app/Contents/Info.plist"
fi
xcrun --sdk macosx swiftc -target arm64-apple-macosx14.0 -swift-version 6 -O -parse-as-library \
    "$@" -module-cache-path "$out/swift-modules" "$base"/Mac/*.swift "$base"/Shared/*.swift \
    "$tls/Device/Challenge.swift" "$tls/Device/FixtureTLS.swift" "$tls/FixtureIdentity.swift" \
    "$tls/HostInterface.swift" -o "$app/Contents/MacOS/screen"
set --
if [ "${LIVE_MAC_PROFILE:-sandbox}" = sandbox ]; then
    set -- --entitlements "$base/Mac/LiveMac.entitlements"
else
    set -- --entitlements "$base/Mac/LiveMacDirect.entitlements"
fi
codesign --force --timestamp=none --options runtime --sign "${LIVE_SIGN_IDENTITY:--}" "$@" "$app"
codesign --verify --strict "$app"
