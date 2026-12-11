#!/bin/sh
set -eu

# All build products go in the caller's scratch directory.
out=${1:?usage: sh build.sh scratch-directory}
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
signer=${M0_MEDIA_SIGN_IDENTITY:--}
prefix=${M0_MEDIA_BUNDLE_PREFIX:-org.example.annotate-m0-media}
case "$prefix" in ''|*[!A-Za-z0-9.-]*) exit 2 ;; esac
mkdir -p "$out"
export MACOSX_DEPLOYMENT_TARGET=14.0

xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc -Wall -Wextra -Werror \
    -framework Foundation -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework VideoToolbox -framework Metal -framework MetalPerformanceShaders "$src/Codec.m" -o "$out/codec"
xcrun --sdk macosx swiftc -target arm64-apple-macosx14.0 -swift-version 6 -parse-as-library -O -warnings-as-errors \
    -module-cache-path "$out/swift-modules" "$src/ScreenProbe.swift" -o "$out/screen"
codesign --force --sign "$signer" --timestamp=none "$out/codec"

for role in ScreenProbe Card CodecProbe; do
    app="$out/$role.app"
    mkdir -p "$app/Contents/MacOS"
    case "$role" in CodecProbe) executable=codec ;; *) executable=screen ;; esac
    cp "$out/$executable" "$app/Contents/MacOS/$executable"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$executable</string>
  <key>CFBundleIdentifier</key><string>$prefix.$role</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>M0 $role</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>M0Role</key><string>$role</string>
</dict></plist>
PLIST
    if [ "$role" = ScreenProbe ]; then
        info="$app/Contents/Info.plist"
        plutil -replace CFBundleName -string ScreenProbe "$info"
        plutil -replace CFBundleVersion -string 2 "$info"
        plutil -insert CFBundleDisplayName -string 'Annotate Screen Probe' "$info"
        plutil -insert M0CardBundleIdentifier -string "$prefix.Card" "$info"
        plutil -insert NSPrincipalClass -string NSApplication "$info"
        plutil -insert NSScreenCaptureUsageDescription -string 'Compare pixels inside the color card on the display you choose to check annotation capture.' "$info"
    else
        plutil -insert LSUIElement -bool true "$app/Contents/Info.plist"
    fi
    codesign --force --sign "$signer" --timestamp=none --options runtime --entitlements "$src/Sandbox.entitlements" "$app"
    codesign --verify --strict "$app"
done
