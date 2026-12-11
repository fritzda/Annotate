# M0 Mac media probe

This standalone arm64 fixture targets macOS 14.0. The codec generates a 640 × 360 image with red, green, blue and yellow quadrants in top-left, top-right, bottom-left and bottom-right order. Both VideoToolbox sessions require hardware. The executable checks the running sessions, compares the decoded BGRA pixels with the generated colors, then checks the pixels again after a Metal Performance Shaders downscale to 320 × 180. The four sample locations are the centers of the quadrants. The acceptance limit is 32 intensity levels per channel out of 255. [Apple encoder property](https://developer.apple.com/documentation/videotoolbox/kvtcompressionpropertykey_usinghardwareacceleratedvideoencoder) · [Apple decoder property](https://developer.apple.com/documentation/videotoolbox/kvtdecompressionpropertykey_usinghardwareacceleratedvideodecoder)

## Reproduce on a physical Mac

From the repository root, use a fresh scratch directory. Set `M0_MEDIA_SIGN_IDENTITY` to the intended local signing identity and `M0_MEDIA_BUNDLE_PREFIX` to the owner's development prefix for an Apple-signed rerun. The defaults select ad-hoc signing and an example prefix. The three app bundles use the hardened runtime and the App Sandbox as their sole entitlement. The standalone `codec` executable can export its generated movie to the supplied path.

```sh
work=$(mktemp -d)
sh Experiments/M0/MacMedia/build.sh "$work"
xcrun vtool -show-build "$work/CodecProbe.app/Contents/MacOS/codec"
xcrun vtool -show-build "$work/ScreenProbe.app/Contents/MacOS/screen"
codesign --verify --strict "$work/CodecProbe.app"
codesign --verify --strict "$work/ScreenProbe.app"
open -n -g -W --stdout "$work/codec.txt" "$work/CodecProbe.app"
cat "$work/codec.txt"
"$work/codec" --write-card "$work/corners.mov"
open -n -g -W --stdout "$work/preflight.txt" "$work/ScreenProbe.app" --args --preflight
cat "$work/preflight.txt"
```

The optional movie contains one second of the exact H.264 sample that the Mac decoded. Before publishing a new file the writer reads it back, checks the compressed bytes, duration, sample count and Rec.709 primaries, transfer function and matrix. The iPad experiment bundles the verified synthetic movie. [iPad fixture](../iPad/README.md)

## Selected-display capture

Preflight reads Screen Recording, Accessibility, event-posting and Bluetooth authorization. Keep the signed `ScreenProbe.app` and `Card.app` together in a stable directory, such as an Annotate Feasibility folder inside the user's Applications folder. Open `ScreenProbe.app` normally to see its current permission. Click **Request Screen Recording** to ask macOS for access. The foreground window stays open and performs no capture. **Show in Finder** reveals the exact bundle if it needs to be selected in System Settings. After granting permission, quit and reopen the probe and confirm the result. The app's display name is **Annotate Screen Probe**. [Apple ScreenCaptureKit overview](https://developer.apple.com/documentation/screencapturekit) · [Apple macOS sample and restart instructions](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)

The explicit command-line request remains available for unattended observation of the system response. The Boolean describes access at the time of the call. The following commands use the directory containing the installed pair.

```sh
open -n -W --stdout "$work/request.txt" "$work/ScreenProbe.app" --args --request-screen-permission
cat "$work/request.txt"
open -n -g -W --stdout "$work/recheck.txt" "$work/ScreenProbe.app" --args --preflight
cat "$work/recheck.txt"
```

For the physical exclusion run, open the card and choose the display on which to place it. Keep the card visible. The capture command uses the one display that fully contains that card.

```sh
open "$work/Card.app"
open -n -W --stdout "$work/capture.txt" "$work/ScreenProbe.app" --args --capture-visible-card
cat "$work/capture.txt"
```

The signed probe reads its companion identifier from its own Info.plist, checks the running app’s location and finds its fixed window. The card sits above ordinary floating windows. An independent opaque window covering the sample stops the run. A small probe window outside the card makes the capturing process visible to ScreenCaptureKit before it builds the exclusion filter. It then opens a small magenta host panel over the white center of the card. A positive control includes the two fixture windows. The second sample uses the existing host-excluding filter. Both samples crop inside the card, suppress the cursor, omit audio and stay in memory. The probe verifies the card and covering windows around each sample. A passing result reports all four colors, a magenta center in the positive control and the white center in the excluded result. Close the card after the check. [Apple display filter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init%28display%3Aexcludingapplications%3Aexceptingwindows%3A%29) · [Apple source rectangle](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/sourcerect)

## M4 observations, 11 December 2026

The physical Mac reported Apple M4 and macOS 26.7.3. The two Mach-O executables reported arm64, platform macOS, minimum 14.0 and SDK 27.2. The initial run used ad-hoc signing. After Xcode provisioned an Apple Development identity, fresh copies passed strict signature verification against an Apple trust anchor. Each signed app's hardened runtime and sole App Sandbox entitlement were also verified.

| Execution on M4 | H.264 encode and decode | Corner order and maximum channel error | Permission or export observation |
| --- | --- | --- | --- |
| Ad-hoc, sandboxed codec app | Both active sessions reported hardware | Correct at 640 × 360 decoded and 320 × 180 GPU-scaled, 2/255 at each stage | Standalone generator verified the encoded sample in its movie |
| Apple Development, sandboxed codec app | Both active sessions reported hardware | Correct at 640 × 360 decoded and 320 × 180 GPU-scaled, 2/255 at each stage | Separately signed standalone generator also verified a new 1,089-byte Rec.709 movie |
| Ad-hoc, sandboxed capture app | — | — | Screen Recording, Accessibility and event posting false. Bluetooth undetermined. Capture stopped at preflight |
| Apple Development, initial capture app | — | — | Screen Recording, Accessibility and event posting false. Bluetooth undetermined. The capture entry point stopped before source selection |
| Apple Development, installed capture app | — | Four corners matched. Magenta marker present in the positive control and absent from the excluded sample | Fresh Screen Recording preflight true. Accessibility and event posting false. Bluetooth undetermined |

The first signed package ran as a background agent and exited after a preflight when opened from Finder. Its explicit permission request returned false, and the helper was absent from the Screen Recording list after manual selection from the build folder. The revised bundle retains the same signing identity, adds a purpose string and opens a foreground permission window. The installed foreground app and a new command-line launch both reported Screen Recording allowed. [Core Graphics permission request](https://developer.apple.com/documentation/coregraphics/cgrequestscreencaptureaccess())

The first export had unspecified color metadata. The raw Mac decoder measured a maximum channel error of 22/255. A separate AVFoundation read into sRGB measured 67/255. Explicit Rec.709 metadata reduced both errors to 2/255. The tagged 1,089-byte movie in the iPad probe has SHA-256 `6f092ea11c4eb7ca402738d0d92f394a577f4d7be1a6bab29d4513ed3d13bc65`.

With three displays active, the Apple Development-signed probe measured the card on the operator’s chosen display. All four corners passed the fixture tolerance. The magenta marker created after the filter appeared in the positive control and disappeared with host-app exclusion. The excluded sample showed the original white center. Two cropped samples stayed in memory. Picker-only consent, menu edges and display detach during capture remain open. The GPU check exercised an offscreen texture. Tablet presentation and a Sonoma device run have separate physical evidence requirements. Authorization reads alone leave input actions and Bluetooth transport untested.
