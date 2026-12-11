# M0 TLS exporter probe

On the M4 running macOS 26.7.3 (25G342), two Apple Network.framework peers negotiated TLS 1.3 and produced the same 32-byte RFC 9266 exporter on each connection. Reconnecting to the same listener with the same certificate produced a different exporter. Changing one bit of the pinned SHA-256 digest rejected the handshake. Network reported TLS error −9808 in a waiting state and the fixture canceled that connection.

Apple's four-argument `sec_protocol_metadata_create_secret` matched OpenSSL 3.6.2 on a separate pinned TLS 1.3 connection. OpenSSL supplied the explicit zero-length context, the exact ASCII label and a 32-byte output buffer. The peers compared SHA-256 digests in memory. The six-argument Apple API returned `nil` at both Apple peers with a non-null context pointer and a context byte count of zero. TLS 1.3 defines an absent context and an empty context as equivalent. The probe checks the negotiated version before using the four-argument API. [Apple label-only exporter](https://developer.apple.com/documentation/security/sec_protocol_metadata_create_secret%28_%3A_%3A_%3A_%3A%29) · [Apple explicit-context exporter](https://developer.apple.com/documentation/security/sec_protocol_metadata_create_secret_with_context%28_%3A_%3A_%3A_%3A_%3A_%3A%29) · [RFC 8446 §7.5](https://www.rfc-editor.org/rfc/rfc8446.html#section-7.5) · [RFC 9266 §2](https://www.rfc-editor.org/rfc/rfc9266.html#section-2)

Changing one ASCII character in the OpenSSL reference label made the independent comparison fail. The M4 also ran the iPad companion's challenge code locally. Both peers verified the token and exporter and acknowledged each other's proof. A one-bit token change failed. A fresh private invitation file round-tripped at mode 0600.

Xcode 27.2 (27B52) linked the Mac CLI for arm64 macOS 14.0 and built the iPad app for arm64 iOS 17.0, device family 2. The initial local loopback CLI used linker ad-hoc signing. A fresh copy passed strict Apple-anchored signature verification with an Apple Development identity and repeated the private-file, challenge and wrong-token checks successfully. The generic iPad build used `CODE_SIGNING_ALLOWED=NO`. The A16 identified for the physical test runs iPadOS 26.6.1. Deployment-floor runtime evidence and a Mac app run under the product's planned sandbox entitlements are open.

On the physical pair, the first signed run timed out before the iPad confirmed the pin. Its cause was undetermined. The next fresh invitation passed on the same signed executables, with matching run evidence, an exact pin and mutual exporter proofs. That success preceded the addition of connection diagnostics. A subsequent run with the diagnostic build passed with a fresh invitation. Both endpoints reported a satisfied Wi-Fi path through completion, and the iPad reported that the exact pin was accepted. One launch attempt while the iPad was locked produced no handshake.

## Repeat the M4 checks

Run from the repository root with Xcode and Homebrew OpenSSL 3 installed. `OPENSSL_PREFIX` can select an existing OpenSSL 3 installation. The two commands after the build use loopback only.

```sh
tls_build=$(mktemp -d "${TMPDIR:-/tmp}/annotate-m0-tls.XXXXXX")
sh Experiments/M0/TLS/build.sh "$tls_build"
"$tls_build/LoopbackProbe" Experiments/M0/TLS/fixture.cnf "$tls_build/OpenSSLPeer"
"$tls_build/LoopbackProbe" --check-device-protocol Experiments/M0/TLS/fixture.cnf
```

The Mac generates a fresh P-256 key and a one-day self-signed server leaf for each run. The issuer reads the key over an anonymous pipe. The clients pin the exact DER leaf and evaluate only that anchor for this handshake. The fixture disables tickets and resumption, checks that early data was not accepted, and applies a five-second connection deadline. The OpenSSL reference peer is a developer test executable.

## Run the M4 and A16 together

1. Open `Experiments/M0/TLS/TLSProbe.xcodeproj` in Xcode. Select a development team and the paired A16 iPad, then run **TLSProbe**. The operator needs a working development identity and provisioning profile for the iPad app. For a build-only check, use the command below.
2. Put the A16 on the same local Wi-Fi network as the M4. Identify the Mac's Wi-Fi or Ethernet BSD interface with `networksetup -listallhardwareports`. On the Mac, run the command below with the intended interface in place of `en0`. This is the only mode that opens a LAN listener. It binds one private or link-local IPv4 address on that interface and accepts one connection for a three-minute invitation.
3. The Mac prints the path of a private, mode-0600 file. Transfer its **contents** privately to the A16, paste into **Mac invitation**, and tap **Test TLS connection**, or use the Xcode device handoff below. Allow Local Network access if the OS requests it. The iPad's overall deadline is 60 seconds, with at most five seconds for proofs once TLS is ready. A timed-out or failed attempt needs a fresh host run. Control-C closes the host and removes the invitation file.
4. Record a device pass only when the Mac and the iPad both report **PASS**. Record their OS versions and signing status. The invitation token, certificate pin, exporter, and proofs stay out of the evidence log.

```sh
xcodebuild -project Experiments/M0/TLS/TLSProbe.xcodeproj -scheme TLSProbe \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$tls_build/ipad" CODE_SIGNING_ALLOWED=NO build

"$tls_build/LoopbackProbe" --pair-interface en0 Experiments/M0/TLS/fixture.cnf
```

The private invitation carries the chosen address, ephemeral port, certificate pin and a random 32-byte test token. After pinned TLS, the Mac sends a new 32-byte nonce. Both peers authenticate the nonce and their local exporter using the token and distinct HMAC-SHA256 labels for each proof and acknowledgment. Traffic consists of these fixed 32-byte test records. An invalid proof or timeout ends the single-use window.

### Xcode device handoff

For a paired iPad with the signed app installed, give the host a fresh output path using `--invitation-file "$tls_build/device-invitation.txt"`. Set `a16` to the A16's CoreDevice identifier. While the host waits, transfer the private file into the app's temporary directory and launch the companion with a fresh public run UUID. The app unlinks the invitation before any evidence write, reads the open file once, and writes a sanitized, run-specific result to its Documents directory.

```sh
tls_bundle=local.annotate.m0.TLSProbe
tls_run=$(uuidgen)
xcrun devicectl device copy to --device "$a16" \
  --domain-type appDataContainer --domain-identifier "$tls_bundle" \
  --source "$tls_build/device-invitation.txt" --destination tmp/m0-invitation.txt
xcrun devicectl device process launch --device "$a16" --terminate-existing \
  "$tls_bundle" -- -M0UseImportedInvitation -M0RunID "$tls_run"
xcrun devicectl device copy from --device "$a16" \
  --domain-type appDataContainer --domain-identifier "$tls_bundle" \
  --source Documents/m0-tls-result.json --destination "$tls_build/device-result.json"
```

Wait for a result whose `runID` matches `tls_run`, and repeat the final copy if it says `connecting`. A passing record has `status="pass"`, `negotiatedTLS="TLS 1.3"`, and true values for `exactPinVerified`, `exporter32Bytes` and `mutualExporterConfirmed`. The Mac must independently report success for the same run.

For a failed attempt, read `diagnostic.stage`, `failure`, `networkState`, `pathStatus`, `unsatisfiedReason`, `usesWiFi`, `pinCheck`, and the most recent error domain and numeric code. `notReached` means the iPad had not entered its certificate callback. `mismatchedPin` means it received a different certificate. Apple identifies a waiting connection with `localNetworkDenied` as the per-connection signal for local-network permission. The Mac records elapsed time, receipt of an incoming candidate and its own TLS/proof state. The host restricts the listener to peers on the local link. [Apple local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) · [Apple listener link restriction](https://developer.apple.com/documentation/network/nwparameters/acceptlocalonly)
