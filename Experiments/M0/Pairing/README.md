# Physical SPAKE2+ known-answer exchange

The Mac runs the prover and the iPad runs the verifier from BoringSSL commit `e870401764117a53e6a33f28dfb3b69490347f17`. They exchange the first P-256, SHA-256, HKDF-SHA-256, HMAC-SHA-256 example in RFC 9383 Appendix C. CoreDevice carries the public messages between their filesystems over the connected device. [RFC 9383 Appendix C](https://www.rfc-editor.org/rfc/rfc9383.html#appendix-C)

## Measured result

**Passed on 11 December 2026 at 15:57 UTC.** The Apple Development-signed prover ran on an M4 Mac with macOS 26.7.3. The separately Apple Development-signed verifier ran on the attached A16 iPad (`iPad15,7`) with iPadOS 26.6.1. The Mac verified the iPad's confirmation and the iPad verified the Mac's confirmation. Each independently derived the 32-byte shared key published in Appendix C. All four files carried the fresh Mac run UUID, and the final three carried the same fresh iPad receipt UUID.

| File | Author | Contents |
| --- | --- | --- |
| `offer.json` | Mac | Fresh run UUID and computed prover share |
| `reply.json` | iPad | Run UUID, fresh device receipt UUID, computed verifier share and confirmation |
| `confirmation.json` | Mac | Both UUIDs, computed prover confirmation, local verification results |
| `result.json` | iPad | Both UUIDs, timestamp and local verification results |

Each role computes the key from its own inputs and checks it against the RFC. Only the match result crosses devices. The published scalars let a role reconstruct its state across CLI invocations or app launches. The UUIDs distinguish this run's files. Cryptographic replay protection and fresh ephemeral key generation are outside the scope of this fixed-vector experiment.

## Build

Run these commands from this directory. Set `src` to a clean local BoringSSL checkout and `work` to an empty scratch directory. Xcode with its iPhoneOS SDK and CMake are required. All build products stay under `work`.

```sh
test "$(git -C "$src" rev-parse HEAD)" = e870401764117a53e6a33f28dfb3b69490347f17 || exit 1
git -C "$src" diff --quiet HEAD -- || exit 1
cmake -S "$src" -B "$work/mac" -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
cmake --build "$work/mac" --target crypto --parallel 6
xcrun --sdk macosx clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=14.0 -Wall -Wextra -Werror \
  -isystem "$src" -isystem "$src/include" Mac.mm "$work/mac/libcrypto.a" \
  -framework Foundation -o "$work/PairingHost"
cmake -S "$src" -B "$work/ipad" -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
cmake --build "$work/ipad" --target crypto --parallel 6
```

Set `identity` to the SHA-1 fingerprint of the Apple Development signing certificate and `team` to its team. Set `bundle` to a development bundle identifier, `udid` to the iPad's Xcode destination ID and `device` to its CoreDevice identifier. A paired, unlocked iPad with Developer Mode enabled can run the development build.

```sh
codesign --force --timestamp=none --identifier local.annotate.m0.PairingHost \
  --sign "$identity" "$work/PairingHost"
codesign --verify --strict "-R=anchor apple generic and certificate leaf = H\"$identity\"" "$work/PairingHost"
xcodebuild -project PairingProbe.xcodeproj -scheme PairingProbe -configuration Debug \
  -destination "platform=iOS,id=$udid" -derivedDataPath "$work/xcode" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" \
  BORINGSSL_ROOT="$src" BORINGSSL_IPADOS_LIB="$work/ipad/libcrypto.a" build
app="$work/xcode/Build/Products/Debug-iphoneos/PairingProbe.app"
xcrun devicectl device install app --device "$device" "$app"
```

## Run and inspect

```sh
python3 run-device.py "$device" "$app" "$work/PairingHost" "$work/run-01"
"$work/PairingHost" check "$work/run-01"
python3 -m json.tool "$work/run-01/result.json"
```

The runner creates a new directory, sends the Mac's offer, and launches the iPad app with the run UUID. It waits for that UUID in the iPad's reply, runs the Mac confirmation, sends it, and relaunches the iPad for verification. The final Mac check requires matching run and device UUIDs in the corresponding messages, both computed confirmations, and both peers' successful key checks. Use a new directory for each run. A definitive result requires the terminal's `PASS` and the matching iPad `result.json`.

## Dependency boundary

The probe includes BoringSSL's internal SPAKE2+ C++ header. Upstream explicitly disclaims API and ABI stability. Shipping a library would require a supported dependency decision, ownership of security updates and independent review of the actual enrollment protocol. The pinned tree has an Apache 2.0 license and separate support-code notices. Review the sources included in a release and their notice requirements before selecting a dependency. [Internal SPAKE2+ header](https://boringssl.googlesource.com/boringssl/+/e870401764117a53e6a33f28dfb3b69490347f17/crypto/spake2plus/internal.h) · [Upstream README](https://boringssl.googlesource.com/boringssl/+/e870401764117a53e6a33f28dfb3b69490347f17/README.md) · [Pinned license](https://boringssl.googlesource.com/boringssl/+/e870401764117a53e6a33f28dfb3b69490347f17/LICENSE)
