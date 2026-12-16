#!/bin/sh
set -eu
out=${1:?pass a scratch directory for the fixture and screenshots}
base=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tls="$base/../Experiments/M0/TLS/Device"
mkdir -p "$out/modules"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -warnings-as-errors -module-cache-path "$out/modules" \
    "$base/Shared/StudioChrome.swift" "$base"/Shared/LivePair*.swift "$base/Shared/LiveBluetoothTransport.swift" \
    "$base/Shared/LiveCableTransport.swift" "$base/Mac/LiveMacBluetoothTransport.swift" "$base/Mac/LiveMacCableTransport.swift" \
    "$base/Mac/LiveMacPairing.swift" "$base/Mac/PairedControlSettings.swift" "$base/Mac/HostSharingLayout.swift" "$tls/Challenge.swift" "$tls/FixtureTLS.swift" \
    "$base/Tests/SharingWindowLayoutChecks.swift" -o "$out/SharingWindowLayoutChecks"
"$out/SharingWindowLayoutChecks" "$out"
