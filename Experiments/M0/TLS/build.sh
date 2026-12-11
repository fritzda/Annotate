#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    echo "Usage: sh build.sh SCRATCH_DIRECTORY" >&2
    exit 2
fi
src=$(CDPATH='' cd "$(dirname "$0")" && pwd)
out=$1
mkdir -p "$out"
openssl_dir=${OPENSSL_PREFIX:-$(brew --prefix openssl@3)}

xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macos14.0 \
    -module-cache-path "$out/modules-macos" -o "$out/LoopbackProbe" \
    "$src/Device/FixtureTLS.swift" "$src/Device/Challenge.swift" \
    "$src/FixtureIdentity.swift" "$src/HostInterface.swift" "$src/DeviceHost.swift" "$src/Run.swift"
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror \
    -I"$openssl_dir/include" "$src/OpenSSLPeer.c" -L"$openssl_dir/lib" -lssl -lcrypto -o "$out/OpenSSLPeer"
