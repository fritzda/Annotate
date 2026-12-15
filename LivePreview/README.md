# Annotate Live device preview

The Mac shares one selected display with a paired iPad over local Wi-Fi. Draw directly on the iPad with Apple Pencil. The iPad renders ink locally and sends the drawing to a click-through overlay on that Mac display. ScreenCaptureKit excludes the host and its overlay so the video under the Pencil stays clean. Use **Stop Sharing** on the Mac to end the session.

## Pair and reconnect

Open Annotate Live on both devices. On the Mac, click **Pair an iPad**, or on the iPad tap **Connect** and choose the Mac. Enter the Mac’s six digits on the iPad. When the iPad displays the matching number, click **Approve iPad** on the Mac. Allow Local Network access for Wi-Fi discovery. The cable-capable Mac build can also pair through a USB data cable.

On the Mac, choose the display and connection, then click **Share with iPad**. A remembered iPad connects automatically while Annotate is open, including after the iPad app restarts or spends more than a minute in the background. Tapping the paired Mac under **Connect** on the iPad can also ask its owner to share. Locking the Mac, quitting the host, closing its sharing window, revoking capture access, or clicking **Stop Sharing** ends display authorization. After restarting the host, choose a display and click **Share with iPad** again.

**Stop** on the iPad suppresses automatic return to that share. A new Mac share or an explicit **Connect** can start another connection. **Forget iPad** on the Mac immediately revokes trust and stops sharing. On the iPad, open **Connect**, choose **Forget**, and confirm. Each device remembers one peer. To enroll again after forgetting, remove the old pairing on the other device as well.

The setup service advertises a name, a pairing-request flag, and a per-launch discovery tag. During enrollment, both devices commit to fresh X25519 public keys, independent random nonces and device names before revealing them. The matching number is derived from this exchange. Each side allows three enrollment attempts per minute. After local approval, the Mac generates a random 256-bit peer key and both devices save it to Keychain. The iPad uses the unlocked, device-only protection class. The standalone Mac host stores ciphertext wrapped with an unlocked, device-bound Secure Enclave key in its login Keychain. This requires a Mac with an available Secure Enclave. [Apple’s Keychain implementations](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)

On each return, fresh nonces bind the authenticated, encrypted request and response. Only the current local sharing session can issue a new certificate-pinned TLS invitation. The six digits and private invitations never enter the discovery record. A staged Keychain entry lets the iPad recover if its final enrollment acknowledgement was interrupted.

## Switch displays and connections

The Mac display picker stays available during a share. Choosing a different monitor switches the preview and restores that monitor’s drawing. The iPad initially sees only the selected monitor. On the Mac, turn on **Allow iPad to switch among these displays** to approve the currently connected monitors. New monitors need another Mac selection or approval. Disconnecting the selected monitor covers the iPad preview until an approved display is selected. If an attached monitor changes resolution or rotation, selecting it again on the Mac restores its drawing in the new geometry.

The Mac connection picker can move an active share between **Local Wi-Fi** and **Nearby Wi-Fi**. The direct cable build also offers **USB-C Cable**. The iPad receives the new invitation over its existing authenticated connection and authenticates again before video resumes. A remembered iPad can request the current route after the old connection has gone away.

## Control the Mac cursor

Use the directly distributed Mac host for cursor control. Build it with `LIVE_MAC_PROFILE=direct-cable` for either Wi-Fi or USB. Apple lists cross-app assistive Accessibility among the App Sandbox restrictions. [Apple’s App Sandbox guidance](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox)

After video appears, tap **Mac cursor** on the iPad. In Annotate Live on the Mac, choose **Allow on This Display**. If asked, enable Annotate Live under **System Settings → Privacy & Security → Accessibility** and return to the app you want to control. The host completes the approved request while that display session stays connected. Its sharing window moves out of the way on the controlled display. The Annotate Live menu bar icon can show the window again, stop cursor control, or enable it manually using **Allow iPad Cursor on Shared Display**. Touch or hover with a compatible Pencil to position the pointer directly on that display. Tap to click, double-tap to double-click, or hold briefly and slide to drag. Lifting drops the item. The display grant lets you click between ordinary Mac app windows. The local host and system privacy controls are excluded.

For a single document, bring a Safari, Preview, Finder or TextEdit window forward and choose **Allow iPad Cursor in Frontmost Window** in the status menu. This grant follows that document and ends when focus changes. Either grant ends when video freezes, the iPad disconnects, the display switches or the Mac loses permission. Drawing still works on a frozen picture. After a fresh picture appears, approve cursor control again or enable it in the Mac status menu. A held drag renews every 100 ms and releases after 500 ms without a valid move or hold.

Choose **Settings → Trackpad gestures → Always On** to use gestures while drawing. **Cursor Only** is the default. Single-finger and Pencil drawing keep their normal ink behavior with a drawing tool selected.

| iPad gesture | Mac action |
| --- | --- |
| Two-finger slide | Native horizontal and vertical wheel scrolling with the display grant. The window grant moves the accessible scroll bar under the gesture when it exposes a writable value. |
| Two-finger tap | Optional native secondary click. A compatible Pencil can also use its barrel double-tap at the recent cursor position. |
| Pinch or spread | Step the foreground Safari or Preview document's Zoom Out or Zoom In command. |
| Two-finger double-tap | Optional Smart Zoom alternative. Toggle one app zoom step in Safari or Preview. |
| Two-finger twist | Optional Preview Rotate Left or Rotate Right command, one quarter-turn per gesture. |
| Three-finger horizontal swipe | Safari or Finder Back/Forward, or Preview Previous/Next Page, when the OS delivers the gesture to the canvas. |

Zoom, rotation and navigation use enabled English-language app menu commands in the foreground window under the gesture. Native trackpad magnification, content-aware Smart Zoom, continuous rotation, Mission Control, Spaces and other OS-reserved gestures are unavailable. The fixture drives UIKit touch samples through the cursor tool and sends its control records through an authenticated loopback connection to a private AppKit document. It checks native cursor positions and scroll offsets. Physical gesture effects in third-party windows require a separate user-operated check. [Safari gesture and shortcut reference](https://support.apple.com/guide/safari/keyboard-shortcuts-and-gestures-cpsh003/mac) · [Preview shortcut reference](https://support.apple.com/guide/preview/keyboard-shortcuts-cpprvw0003/mac)

Run the input fixtures from the repository root in a logged-in Mac session.

```sh
sh LivePreview/Tests/check-trackpad.sh /tmp/annotate-trackpad-checks
```

## Signed-device result

On December 11, 2026, an M4 Mac running macOS 26.7.3 streamed its selected display to an A16 iPad running iPadOS 26.6.1 over **Local Wi-Fi**. The iPad presented changing video at 1440 × 936. The tester drew a circle and a star with a finger and used Apple Pencil to annotate bullet points. The iPad counted four Pencil contacts and two finger contacts. The Mac received 49 drawing updates, and both devices reported six strokes. The tester then erased the drawing. Both devices returned to zero strokes while video continued.

A second signed run tested switching iPad apps with one Pencil stroke on the canvas. The iPad spent 15 seconds in another app. After both endpoints reported paused, the Mac’s frame count held at 70 and its stroke count held at one. The same iPad app returned to the foreground without a relaunch or another USB invitation. A fresh displayed frame and the original stroke were verified within 2.2 seconds of returning. The tester continued drawing and both devices reached five strokes. The 2.2 seconds includes device-status polling.

## Start a device test

1. Build the Mac host with `sh LivePreview/build-mac.sh <scratch-directory>`. Use `LIVE_SIGN_IDENTITY` to select your Apple Development signer. Install the signed host in a stable location and grant it Screen Recording access.
2. Build **LivePencil** from `LivePreview/LivePencil.xcodeproj` with your development team and an available bundle identifier. Install it on the iPad, open both apps and pair using the controls above.
3. For a development run using the original single-use invitation, attach the iPad by USB, choose the display on the Mac and click **Share with iPad**. Run the command below with the signed iPad build. Use `--host /path/to/ScreenProbe.app` if the Mac build is installed elsewhere.

```sh
python3 LivePreview/connect-ipad.py "/path/to/LivePencil.app"
```

The cable delivers a single-use private invitation to the signed iPad app. Before sending frames, the peers verify the Mac certificate pin and prove possession of the invitation secret on that TLS 1.3 connection. Media, ink and the credential for returning to an active session stay in memory. The endpoints write aggregate activity counters for verifying a device run.

When you switch iPad apps, the Mac pauses video and keeps the drawing visible. The iPad hides the preview in the app switcher and shows a fresh frame after reconnecting. The in-memory resume ticket expires after 60 seconds. A remembered iPad can authenticate again while the Mac’s local display grant is active. A device using only a development invitation needs a new share after that deadline. [UIKit background behavior](https://developer.apple.com/documentation/uikit/preparing-your-ui-to-run-in-the-background)

**Nearby Wi-Fi** advertises a new Bonjour service for each session. The cable invitation identifies the service to resolve, and Network.framework can select a nearby peer-to-peer link. Local tests verified service registration, resolution and authenticated delivery. The signed-device result above used the direct LAN route. [Apple’s networking technote](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)

## Interaction and video

**Bluetooth** uses public CoreBluetooth LE connection-oriented L2CAP. Select **Bluetooth** on the Mac, then open **Connect → Find Macs over Bluetooth** on the iPad. Allow Bluetooth on both devices and approve the system pairing prompt if it appears. The Mac publishes an encrypted channel for the normal pairing protocol and a separate encrypted channel for the display session. Wi-Fi discovery, USB pairing and Bluetooth pairing can run independently. The display channel carries the existing pinned TLS 1.3 session, including video, ink and authorized controls. Both Mac build profiles support this route.

Bluetooth capture targets two frames per second, a 512-pixel longest edge and 160 kbit/s H.264. Actual performance depends on the radio. Each endpoint's aggregate `bluetoothControl.fromRadio` and `toRadio` counters measure bytes on the display channel, independently of setup traffic. The local fixture tests partial reads and writes through both production stream bridges. A physical run must show increasing counters and changing rendered frames before reporting device performance. [Apple L2CAP channels](https://developer.apple.com/documentation/corebluetooth/cbl2capchannel)

The USB transport uses one iPad application port and two local-only TCP endpoints. The Mac selects an attached USB device from its system multiplexer, connects to the foreground iPad app, and forwards the iPad's TLS connection to the Mac's loopback-only listener. Both peers still check the TLS certificate and invitation before sharing. Cable discovery can fail when the Mac app's sandbox denies access to the system multiplexer. The system socket protocol used by this transport is undocumented by Apple. [USB multiplexing protocol implementation](https://github.com/libimobiledevice/libusbmuxd)

To build the cable-capable Mac variant, set `LIVE_MAC_PROFILE=direct-cable` and `LIVE_SIGN_IDENTITY` when invoking `build-mac.sh`. This produces a hardened, directly distributed Mac host. The default `sandbox` profile offers Wi-Fi. On the M4, the same inventory probe saw one USB device as an ordinary Mac executable and failed with the shipping App Sandbox entitlements. Both variants still require local Screen Recording approval. The iPad app uses its normal sandbox for both routes. A public direct release also needs Developer ID signing and notarization.

Before a display share exists, open the locally authorized pairing service with `LiveMacCableTransport.startPairing(sessionID:port:)`. The iPad calls `LivePadCableTransport.startDiscovery()`, selects the offered session with `selectCandidate(_:)`, then connects its own authenticated client to the candidate's loopback endpoint. Call `stop()` when setup ends. An offer carries a routing identifier. A pairing service must supply its own endpoint authentication. The live display path uses `LiveListener(cableID:identity:pin:)` and `LiveLink.connect(invitation:onReady:onError:)` for the same operation.

Sidecar provides a reference for drawing against the visible Mac image. Continuity Markup provides a reference for seeing edits on both devices. This build puts a transparent native PencilKit canvas over an aspect-fitted GPU video surface. ScreenCaptureKit and VideoToolbox produce H.264 pictures on the Mac. Independent pictures and bounded, latest-frame delivery let the receiver skip old video while the iPad continues drawing. [Apple’s Sidecar guide](https://support.apple.com/en-us/102597) · [Apple’s Continuity Markup guide](https://support.apple.com/guide/mac-help/mchl9aebdc99/mac) · [PencilKit](https://developer.apple.com/documentation/pencilkit)

The wire format for this signed test carries H.264 frames to the iPad and bounded, normalized drawing snapshots to the Mac. The Mac overlay renders centerlines with color and width. The iPad retains PencilKit’s brush rendering. End-to-end latency and the availability of a cable-only media path need separate measurements.

## Run the transport checks on a Mac

From the repository root, compile and run the localhost fixture. It exercises Bonjour registration and resolution, certificate and invitation checks, two-way delivery, frame size limits, idle heartbeats, reconnection and revocation.

The pairing fixture runs both production protocol roles, the USB setup relays, actual Keychain storage, a second process, and the pinned TLS display listener. The full-minute option exercises the normal resume deadline.

```sh
build_dir=$(mktemp -d)
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    LivePreview/Shared/LivePair*.swift LivePreview/Shared/LiveCableTransport.swift LivePreview/Shared/LiveLink.swift \
    LivePreview/Shared/LiveBluetoothTransport.swift LivePreview/Mac/LiveMacBluetoothTransport.swift \
    LivePreview/Mac/LiveMacCableTransport.swift LivePreview/Mac/LiveListener.swift LivePreview/iPad/LivePadCableTransport.swift \
    Experiments/M0/TLS/Device/Challenge.swift Experiments/M0/TLS/Device/FixtureTLS.swift Experiments/M0/TLS/FixtureIdentity.swift \
    LivePreview/Tests/PairingChecks.swift -o "$build_dir/PairingChecks"
"$build_dir/PairingChecks" Experiments/M0/TLS/fixture.cnf --full-minute
```

```sh
build_dir=$(mktemp -d)
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    LivePreview/Tests/LinkLoopback.swift LivePreview/Shared/LiveLink.swift \
    LivePreview/Shared/LiveBluetoothTransport.swift LivePreview/Mac/LiveMacBluetoothTransport.swift \
    LivePreview/Mac/LiveListener.swift LivePreview/Mac/LiveMacCableTransport.swift \
    LivePreview/Shared/LiveCableTransport.swift Experiments/M0/TLS/FixtureIdentity.swift \
    Experiments/M0/TLS/Device/Challenge.swift Experiments/M0/TLS/Device/FixtureTLS.swift \
    -o "$build_dir/LinkLoopback"
"$build_dir/LinkLoopback" Experiments/M0/TLS/fixture.cnf
"$build_dir/LinkLoopback" Experiments/M0/TLS/fixture.cnf --expiry
```

The cable fixture uses both production relays and a loopback substitute for the physical USB hop. On the M4 it verified the pinned TLS 1.3 exporter and delivered 1,100,013 synthetic picture bytes and 401,007 returning ink bytes. A separate read-only query to the real Mac service reported one attached USB device. The signed result below records the separate physical iPad run.

```sh
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    LivePreview/Tests/CableTransportChecks.swift LivePreview/iPad/LivePadCableTransport.swift \
    LivePreview/Shared/LiveBluetoothTransport.swift LivePreview/Mac/LiveMacBluetoothTransport.swift \
    LivePreview/Shared/LiveCableTransport.swift LivePreview/Mac/LiveMacCableTransport.swift \
    LivePreview/Mac/LiveListener.swift LivePreview/Shared/LiveLink.swift \
    Experiments/M0/TLS/FixtureIdentity.swift Experiments/M0/TLS/Device/Challenge.swift \
    Experiments/M0/TLS/Device/FixtureTLS.swift -o "$build_dir/CableTransportChecks"
"$build_dir/CableTransportChecks" Experiments/M0/TLS/fixture.cnf
"$build_dir/CableTransportChecks" --inventory
```

The Bluetooth fixture passes pinned TLS and checks 163,871 picture bytes and 82,459 returning ink bytes through bounded Foundation streams.

```sh
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    LivePreview/Tests/BluetoothTransportChecks.swift LivePreview/Shared/LiveBluetoothTransport.swift \
    LivePreview/Mac/LiveMacBluetoothTransport.swift LivePreview/Shared/LiveCableTransport.swift \
    LivePreview/Mac/LiveMacCableTransport.swift LivePreview/Mac/LiveListener.swift LivePreview/Shared/LiveLink.swift \
    Experiments/M0/TLS/FixtureIdentity.swift Experiments/M0/TLS/Device/Challenge.swift \
    Experiments/M0/TLS/Device/FixtureTLS.swift -o "$build_dir/BluetoothTransportChecks"
"$build_dir/BluetoothTransportChecks" Experiments/M0/TLS/fixture.cnf
```

The direct-pairing fixture feeds the Mac the Bonjour denial observed on the signed device. It uses a loopback substitute for the physical cable, a temporary Keychain account, and the real enrollment UI and protocol.

```sh
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    LivePreview/Shared/LivePair*.swift LivePreview/Shared/LiveBluetoothTransport.swift \
    LivePreview/Shared/LiveCableTransport.swift LivePreview/Mac/LiveMacBluetoothTransport.swift \
    LivePreview/Mac/LiveMacPairing.swift Experiments/M0/TLS/Device/Challenge.swift \
    Experiments/M0/TLS/Device/FixtureTLS.swift LivePreview/Tests/DirectPairingChecks.swift \
    -o "$build_dir/DirectPairingChecks"
"$build_dir/DirectPairingChecks"
```

## Signed USB result

On December 11, 2026, the signed direct-cable host on the M4 (macOS 26.7.3) and signed A16 app (iPadOS 26.6.1) exchanged the selected display and real Pencil ink. The iPad presented 202 frames at 1440 × 936 before the tester drew. After the Pencil mark, it reported 580 presented frames and one stroke. The Mac reported 15 ink updates and one stroke for the same run. The dedicated cable route connected the USB-multiplexed app port to loopback-only TLS endpoints. The Mac reported neither Wi-Fi nor Ethernet on the authenticated connection. Xcode transferred the initial test invitation separately.
