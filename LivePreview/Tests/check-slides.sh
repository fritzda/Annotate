#!/bin/sh
set -eu
out=${1:?pass a scratch output directory}
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
support="$sdk/System/iOSSupport"
app="$out/SlidePadChecks.app/Contents"
mkdir -p "$out/modules" "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.example.annotate.tests.slide-controls</string>
<key>CFBundleExecutable</key><string>SlidePadChecks</string>
<key>CFBundleName</key><string>Slide Controls Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
set -- -swift-version 6 -parse-as-library -module-cache-path "$out/modules" "$base/Shared/LiveSlideControl.swift"
xcrun swiftc "$@" -sdk "$sdk" -target "$(uname -m)-apple-ios17.0-macabi" -Fsystem "$support/System/Library/Frameworks" \
    -I "$support/usr/include" -L "$support/usr/lib" "$base/Shared/LiveInk.swift" "$base/Shared/LiveStudioCommand.swift" \
    "$base/Shared/LiveToolbarEdge.swift" "$base/iPad/LiveStudioTool.swift" "$base/Shared/StudioChrome.swift" "$base/iPad/StudioRailStyle.swift" \
    "$base/iPad/StudioPresentation.swift" "$base/Tests/SlidePadChecks.swift" -o "$app/MacOS/SlidePadChecks"
"$app/MacOS/SlidePadChecks"
sh "$base/Tests/check-slide-navigation.sh" "$out"
xcrun swiftc "$@" "$base/Mac/NativeSlideShow.swift" "$base/Mac/SlidePlayer.swift" "$base/Tests/SlideControlChecks.swift" -o "$out/SlideControlChecks"
"$out/SlideControlChecks"
xcrun swiftc "$@" "$base/Shared/LiveInk.swift" "$base/Shared/LiveStudioCommand.swift" "$base/Shared/LiveTrackpad.swift" \
    "$base/Mac/TrackpadWindow.swift" "$base/Mac/NativeSlideShow.swift" "$base/Mac/SlidePlayer.swift" "$base/Mac/SlideWindowBinding.swift" "$base/Mac/SlideWindow.swift" \
    "$base/Mac/SlideInkMonitor.swift" "$base/Mac/StudioMacSlides.swift" "$base/Tests/SlideWindowTransitionChecks.swift" "$base/Tests/PairedSlideGrantChecks.swift" \
    "$base/Tests/SlideGrantChecks.swift" -o "$out/SlideGrantChecks"
"$out/SlideGrantChecks"
sh "$base/Tests/check-slide-ink.sh" "$out/ink"
