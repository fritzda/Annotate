# Annotate Live device preview

The Mac shares the selected display with a paired iPad over local Wi-Fi, nearby Wi-Fi, USB or Bluetooth. USB requires the directly distributed Mac host. Draw on the live image with Apple Pencil or a finger. The iPad renders ink locally and sends the drawing to the Mac overlay. ScreenCaptureKit excludes the host and its overlay from the video. Use **Stop Sharing** on the Mac to end the session.

## Draw, customize and export

The iPad’s Studio rail starts on the left and remembers the edge you choose. Drag its handle to an edge, or tap the handle and choose a position. In a small window, **More tools and actions** keeps every tool available, including the filled and outline shapes and both arrows. Tap the ink swatches to change color or open the palette to edit them.

Tap a tool to select it. Double-tap or hold it to open a picker beside the rail. The pen, highlighter, outline shapes, line and arrows each offer five stroke widths. Outline and filled rectangles have rounded corners. Arrows have open, filled or double-ended tips. For precise width, opacity or hover diameter, open **Settings → General → Detailed Tool Controls**.

The graphite toolbar uses mint to mark the active tool. On a 1169 × 806 pt window its left rail measures 38 × 482 pt, and larger accessibility text restores 44 pt targets. The native previews use the same sample map. [Current workspace](../docs/design/update-3/studio-workspace.png) · [Previous Studio rail](../docs/design/update-2/studio-workspace.png)

Drag a temporary arrow and lift to dismiss it. The eye hides the drawing on both devices. Trash asks whether to clear the current display or all shared displays. On the Mac, choose **Annotation Toolbar…** and enable **Draw on Mac** to add marks to the same drawing.

Select **Laser pointer** on the iPad, then touch and hold the canvas with a finger or Apple Pencil. The dot uses the selected toolbar color on both the iPad and the shared Mac display and disappears when you lift. Double-tap or hold the Laser tool to choose a swatch from the current palette or edit its selected color. The drawing tools share that selection. You can point with annotations hidden or video frozen.

**Canvas** switches between the live image and blank paper and offers a grid, dots or ruled lines. **Settings** controls appearance, hover, tool styles, paper and toolbar colors. Under **Save and share**, Save Drawing and Restore Drawing open the same named library. The drawing’s menu offers rename, replace and delete. **Save screenshot** opens the Files picker. **Current Overlay and Canvas** exports the currently shown background and visible ink. **Colored Canvas Only** uses the selected paper color beneath the visible ink. Both include active guides.

## Pair and reconnect

Open Annotate Live on both devices. On the Mac, click **Pair an iPad**, or on the iPad tap **Connect** and choose the Mac. Enter the Mac’s six digits on the iPad. When the iPad displays the matching number, click **Approve iPad** on the Mac. Allow Local Network access for Wi-Fi discovery. The cable-capable Mac build can also pair through a USB data cable.

On the Mac, choose the display and connection, then click **Share with iPad**. A remembered iPad connects automatically while Annotate is open, including after the iPad app restarts or spends more than a minute in the background. Tapping the paired Mac under **Connect** on the iPad can also ask its owner to share. Locking the Mac, quitting the host, closing its sharing window, revoking capture access, or clicking **Stop Sharing** ends display authorization. After restarting the host, choose a display and click **Share with iPad** again.

**Stop** on the iPad suppresses automatic return to that share. A new Mac share or an explicit **Connect** can start another connection. **Forget iPad** on the Mac immediately revokes trust and stops sharing. On the iPad, open **Connect**, choose **Forget**, and confirm. Each device remembers one peer. To enroll again after forgetting, remove the old pairing on the other device as well.

The setup service advertises a name, a pairing-request flag, and a per-launch discovery tag. During enrollment, both devices commit to fresh X25519 public keys, independent random nonces and device names before revealing them. The matching number is derived from this exchange. Each side allows three enrollment attempts per minute. After local approval, the Mac generates a random 256-bit peer key and both devices save it to Keychain. The iPad uses the unlocked, device-only protection class. The standalone Mac host stores ciphertext wrapped with an unlocked, device-bound Secure Enclave key in its login Keychain. This requires a Mac with an available Secure Enclave. [Apple’s Keychain implementations](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)

On each return, fresh nonces bind the authenticated, encrypted request and response. Only the current local sharing session can issue a new certificate-pinned TLS invitation. The six digits and private invitations never enter the discovery record. A staged Keychain entry lets the iPad recover if its final enrollment acknowledgement was interrupted.

**Allow cursor** and **Allow slide control** start enabled for the paired iPad, including an iPad paired before this update. The Mac remembers each setting separately. Uncheck either box next to the paired iPad in the Mac sharing window to stop that control and keep it off on later connections. Input begins when you select the corresponding tool on the iPad during a live share.

## Switch displays and connections

The Mac display picker stays available during a share. Choosing a different monitor switches the preview and restores that monitor’s drawing. The iPad initially sees only the selected monitor. On the Mac, turn on **Allow iPad to switch among these displays** to approve the currently connected monitors. New monitors need another Mac selection or approval. Disconnecting the selected monitor covers the iPad preview until an approved display is selected. If an attached monitor changes resolution or rotation, selecting it again on the Mac restores its drawing in the new geometry.

The Mac connection picker can move an active share between **Local Wi-Fi** and **Nearby Wi-Fi**. The direct cable build also offers **USB-C Cable**. The iPad receives the new invitation over its existing authenticated connection and authenticates again before video resumes. A remembered iPad can request the current route after the old connection has gone away.

## Control a slideshow

Bring your running PowerPoint, Keynote or Google Slides audience window to the front on the shared Mac display. On the paired iPad, tap **Presentation mode** in the Studio rail or **More tools and actions**. Annotate Live binds the arrows to that show. If you enter Presentation mode before the show is ready, bring it forward and use **Retry** on the iPad. You can also choose a slideshow by name with **Allow iPad Slide Control…** in the Mac sharing window.

On first use, macOS may ask for Accessibility access and for permission to control Keynote or PowerPoint. Grant the requested permission on the Mac, then return to the show. Subsequent presentations can start from the iPad with those permissions in place. [Mac Accessibility permissions](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac) · [Mac Automation permissions](https://support.apple.com/guide/mac-help/allow-apps-to-automate-and-control-other-apps-mchl108e1718/mac)

Tap the left or right arrow in the strip below the canvas to take one step. A tap that lands in the space around the arrows leaves the drawing untouched. Keynote receives its document’s **Show Next** or **Show Previous** command. PowerPoint receives **Go to Next Slide** or **Go to Previous Slide** on the approved presentation’s slide show view. Google Slides uses the previous and next controls belonging to the active slideshow. If a minimal browser player hides those controls, open its regular slideshow or reveal the controls in the lower-left corner. [Keynote playback shortcuts](https://support.apple.com/guide/keynote/keyboard-shortcuts-tanfde4a3e6d/15.4/mac/1.0) · [PowerPoint slide show controls](https://learn.microsoft.com/en-us/office/vba/api/powerpoint.presentation.slideshowwindow) · [Google Slides presentation controls](https://support.google.com/docs/answer/1696787?hl=en)

Presentation mode starts each slide with a clean canvas on both devices, including when you go back. The Mac checks the slide shown on the shared display after an iPad arrow and while the show is in front. An animation on the same slide or a step that stays at the first slide keeps the marks. If the player accepts an arrow but cannot identify the displayed slide, use **Clear marks** or **Keep marks** in the iPad navigation strip. Other displays and named saves keep their drawings.

With both apps updated, tapping an iPad arrow pauses drawing until the Mac has checked that step. If you advance using the Mac keyboard or another remote, let the previous marks disappear before drawing again. The player can display the new slide a fraction of a second before Annotate detects the change.

Switching to another app or focusing a text field pauses the arrows. Return to the same audience window on the shared display and the arrows resume once macOS finishes switching Spaces. If PowerPoint returns to its editor, start the show again and retry on the iPad. **Stop iPad Slide Control** on the Mac or **End presentation mode** on the iPad ends the active grant. A new connection, display or playback target needs a fresh grant.

Run the isolated slide control fixtures from a logged-in Mac desktop session.

```sh
sh LivePreview/Tests/check-slides.sh /tmp/annotate-slide-checks
```

## Control the Mac cursor

Use the directly distributed Mac host for cursor control. Build it with `LIVE_MAC_PROFILE=direct-cable` for either Wi-Fi or USB. Apple lists cross-app assistive Accessibility among the App Sandbox restrictions. [Apple’s App Sandbox guidance](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox)

After video appears, tap **Mac cursor** on the paired iPad. The Mac grants control of the shared display while its paired **Allow cursor** setting is on. If macOS asks, enable Annotate Live under **System Settings → Privacy & Security → Accessibility**. The pending request can finish while that display stays live. Tap the selected cursor tool again to retry. To reach content behind the sharing window from the iPad, move or minimize the window on the Mac. Click the Dock icon or **Show Annotate Live** in the menu bar to bring it back. Tap to click, double-tap to double-click, or hold briefly and slide to drag. A compatible Pencil can also hover to position the pointer. The local host and system privacy controls are excluded from remote input.

For a single document, bring a Safari, Preview, Finder or TextEdit window forward and choose **Allow iPad Cursor in Frontmost Window** in the status menu. This grant follows that document and ends when focus changes. Either grant ends when video freezes, the iPad disconnects, the display switches or the Mac loses permission. Drawing still works on a frozen picture. After a fresh picture appears, the paired iPad can request control again. A held drag renews every 100 ms and releases after 500 ms without a valid move or hold.

Select **Pen**, **Highlighter** or a shape to draw again. The Mac’s cursor approval stays available when you change tools. With the default **Cursor Only** setting, drawing tools use single-finger and Pencil input. Choose **Settings → Trackpad gestures → Always On** to scroll with two fingers while drawing with the Pencil.

| iPad gesture | Mac action |
| --- | --- |
| Two-finger slide | Native horizontal and vertical scrolling in the view where the gesture begins. Both slow and fast slides work with the display grant. The window grant moves the accessible scroll bar under the gesture when it exposes a writable value. |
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

**Bluetooth** uses public Core Bluetooth LE L2CAP. Select **Bluetooth** on the Mac, then open **Connect → Find Macs over Bluetooth** on the iPad. Allow Bluetooth on both devices. The Mac publishes separate setup and display channels. The numeric comparison and local approval establish app trust. The display channel uses a certificate-pinned TLS 1.3 session for video, ink and authorized controls, including when the devices have no system Bluetooth bond. Both Mac build profiles implement this route. [Apple L2CAP channels](https://developer.apple.com/documentation/corebluetooth/cbl2capchannel)

Bluetooth capture targets a 1024-pixel longest edge, up to six changed pictures per second and a 480 kbit/s H.264 encoding target. Actual delivery depends on the screen content and radio. Unchanged pictures cost no further video bandwidth. Updated peers acknowledge pictures and ink previews so a slow radio can send the current state without replaying a queue of old previews. Final ink is compressed and delivered in order. The Mac status reports frame receipt round-trip time and both endpoints report bytes crossing the Bluetooth display channel.

The USB transport uses one iPad application port and two local-only TCP endpoints. The Mac selects an attached USB device from its system multiplexer, connects to the foreground iPad app, and forwards the iPad's TLS connection to the Mac's loopback-only listener. Both peers still check the TLS certificate and invitation before sharing. Cable discovery can fail when the Mac app's sandbox denies access to the system multiplexer. The system socket protocol used by this transport is undocumented by Apple. [USB multiplexing protocol implementation](https://github.com/libimobiledevice/libusbmuxd)

To build the cable-capable Mac variant, set `LIVE_MAC_PROFILE=direct-cable` and `LIVE_SIGN_IDENTITY` when invoking `build-mac.sh`. This produces a hardened, directly distributed Mac host. The default `sandbox` profile offers Wi-Fi and Bluetooth. On the M4, the same inventory probe saw one USB device as an ordinary Mac executable and failed with the shipping App Sandbox entitlements. Both variants still require local Screen Recording approval. The iPad app uses its normal sandbox for all routes. A public direct release also needs Developer ID signing and notarization.

Before a display share exists, open the locally authorized pairing service with `LiveMacCableTransport.startPairing(sessionID:port:)`. The iPad calls `LivePadCableTransport.startDiscovery()`, selects the offered session with `selectCandidate(_:)`, then connects its own authenticated client to the candidate's loopback endpoint. Call `stop()` when setup ends. An offer carries a routing identifier. A pairing service must supply its own endpoint authentication. The live display path uses `LiveListener(cableID:identity:pin:)` and `LiveLink.connect(invitation:onReady:onError:)` for the same operation.

Sidecar provides a reference for drawing against the visible Mac image. Continuity Markup provides a reference for seeing edits on both devices. This build puts a transparent native PencilKit canvas over an aspect-fitted GPU video surface. ScreenCaptureKit and VideoToolbox produce H.264 pictures on the Mac. Independent pictures and bounded, latest-frame delivery let the receiver skip old video while the iPad continues drawing. [Apple’s Sidecar guide](https://support.apple.com/en-us/102597) · [Apple’s Continuity Markup guide](https://support.apple.com/guide/mac-help/mchl9aebdc99/mac) · [PencilKit](https://developer.apple.com/documentation/pencilkit)

The display protocol carries H.264 frames and normalized drawing updates scoped to the approved display and its current session. The Mac renderer draws centerlines and vector shapes. The iPad retains PencilKit’s brush rendering. Physical Pencil-to-overlay latency remains unmeasured.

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

The cable fixture uses both production relays and a loopback substitute for the physical USB hop. On the M4 it verified the pinned TLS 1.3 exporter and delivered 1,100,013 synthetic picture bytes and 401,007 returning ink bytes. A separate read-only query to the real Mac service reported one attached USB device. See the signed USB result below for the separate physical iPad run.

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
    LivePreview/Shared/StudioChrome.swift LivePreview/Mac/PairedControlSettings.swift LivePreview/Mac/LiveMacPairing.swift \
    Experiments/M0/TLS/Device/Challenge.swift \
    Experiments/M0/TLS/Device/FixtureTLS.swift LivePreview/Tests/DirectPairingChecks.swift \
    -o "$build_dir/DirectPairingChecks"
"$build_dir/DirectPairingChecks"
```

## Signed USB result

On December 11, 2026, the signed direct-cable host on the M4 (macOS 26.7.3) and signed A16 app (iPadOS 26.6.1) exchanged the selected display and real Pencil ink. The iPad presented 202 frames at 1440 × 936 before the tester drew. After the Pencil mark, it reported 580 presented frames and one stroke. The Mac reported 15 ink updates and one stroke for the same run. The dedicated cable route connected the USB-multiplexed app port to loopback-only TLS endpoints. The Mac reported neither Wi-Fi nor Ethernet on the authenticated connection. Xcode transferred the initial test invitation separately.

In a second USB run the tester drew a green filled rectangle with the Pencil and saw it on both devices. After approving two displays, the tester switched from the iPad to an empty display and back to the original rectangle. Later tests verified an iPad tap on a Mac button, a Mac-drawn line on the iPad, and saving, renaming, restoring and deleting a named drawing on the iPad.

## Signed Bluetooth result

On the same M4 and A16, the initial radio test returned two committed strokes to the Mac at 512 × 332. The tester reported a soft display and delayed ink. The revised build presented a changing test tile at 1024 × 666 over the authenticated Bluetooth display channel. The cable remained attached for Xcode device diagnostics. Each app counted traffic on its own L2CAP stream.

On December 15, the iPad presented its first received picture at 1024 × 666 on a fresh Bluetooth connection. The renderer can retry a skipped Metal drawable locally while the Mac screen stays still. During a 21-second test with a changing tile on the selected display, the tablet received, decoded and presented all 71 new frames. Twenty sampled Mac-to-iPad picture receipts had a median round trip of 328 ms (269–388 ms). Each round trip starts when the host submits the encoded picture and ends when its receipt returns from the iPad.

In the same Bluetooth session, one physical Pencil stroke appeared in both drawing counts. The iPad measured 482 ms from sending its latest stroke preview to receiving the Mac’s acknowledgment. This single sample measures a round trip through the Mac’s overlay update. The tester erased the stroke, then the session resumed over USB at 1440 × 936 with an empty canvas.

## Switching iPad apps

On December 15, the signed A16 app switched to another app and returned on each transport. The Mac stopped sending pictures while the iPad was away. Both devices authenticated again automatically and the iPad presented a fresh picture. From returning to Annotate Live, verification took 2.7 seconds over USB and 5.7 seconds over Bluetooth, including device-status polling. The canvas was empty for these two runs.

The transport tests separately exercised a nonempty drawing when the iPad switched away. With the production relays and TLS, the Mac received a complete 51,347-byte final drawing over simulated Bluetooth and a 490,027-byte final ink update over simulated USB before accepting the pause. The iPad releases an unresponsive relay after a bounded wait.
