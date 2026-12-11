# PencilKit and local H.264 probe

PencilProbe is an iPad-only Xcode target for M0.2. The reference pair is an M4 Mac on macOS 26.7.3 and an A16 iPad reported by CoreDevice as iPadOS 26.6.1. The app selects a custom PencilKit picker on that OS. On iPadOS 17 it selects the default system picker. Both register the same first-responder `PKCanvasView` with `.anyInput`.

The opening card has four labeled markers and an upward-pointing center cross. **Show movie** puts a bundled, one-second H.264 movie behind the same ink. The M4 generated its single 640 × 360 frame from four solid colors. The preview uses an `AVPlayerLayer` and reports its actual first-frame readiness. The movie view covers the card with black while loading or on failure. Both backdrops share one aspect-fitted 16:9 coordinate space.

## Build and check on a Mac

Run from this directory with Xcode 16 or later and the iOS 18 or later SDK. Xcode 27.2 was used for the recorded build. The Xcode project is included. Build output and check binaries go into a temporary directory.

```sh
probe_tmp=$(mktemp -d)
xcodebuild -project PencilProbe.xcodeproj -scheme PencilProbe -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$probe_tmp/dd" \
  CODE_SIGNING_ALLOWED=NO build
app="$probe_tmp/dd/Build/Products/Debug-iphoneos/PencilProbe.app"
xcrun lipo -archs "$app/PencilProbe"
xcrun vtool -show-build "$app/PencilProbe"
plutil -extract MinimumOSVersion raw -o - "$app/Info.plist"
plutil -extract UIDeviceFamily json -o - "$app/Info.plist"
cmp Resources/corners.mov "$app/corners.mov"

xcrun swiftc Sources/CalibrationGeometry.swift Sources/ProbeObservation.swift Sources/RouteReport.swift Checks/main.swift \
  -o "$probe_tmp/check-geometry"
"$probe_tmp/check-geometry"
xcrun swiftc -parse-as-library Checks/CheckMovie.swift -o "$probe_tmp/check-movie"
"$probe_tmp/check-movie" "$app/corners.mov"
```

The first check exercises the production geometry and observation state. The movie check opens the built app's copy with AVFoundation, checks H.264, duration and frame dimensions, and samples the displayed orientation in sRGB. It requires local video-decoder service access. To generate another movie on the M4, run `sh ../MacMedia/build.sh "$probe_tmp/media"` followed by `"$probe_tmp/media/codec" --write-card "$probe_tmp/rebuilt.mov"` with a new output path. [Generator](../MacMedia/Codec.m) · [Build script](../MacMedia/build.sh)

## Physical iPad

1. Open `PencilProbe.xcodeproj` in Xcode. Use the existing Apple Development team and a distinct bundle identifier owned by that team in **Signing & Capabilities**. Select **PencilProbe** and the intended iPad, then Run. The project leaves the team unset and supplies a placeholder bundle identifier for generic builds.
2. On the A16 running 26.6.1, look for **Custom picker (18+)** and **visible**. Select the pen. Draw one stroke from the center of the red TL marker with Apple Pencil. The status should show **Pencil down** near `(0.10, 0.10)` and one stroke. Select the marker, then draw with one finger starting at the yellow BR marker. Look for **Finger down** near `(0.90, 0.90)`, two strokes and visibly different ink. The reported position is the contact start, with the origin at top left.
3. Rotate the iPad with the strokes in place. The labeled card should stay upright and both strokes should remain registered to their starting markers. Touch a letterbox margin and check that the stroke count stays unchanged.
4. Tap **Show movie**. Wait for **Movie frame ready** and check the actual quadrants clockwise from the upper left, red, green, yellow and blue. The two existing marks should remain over the same respective colors. Add a third stroke with the movie visible. Tap **Show card**, choose the eraser and erase one stroke. Return from the app switcher and verify the picker and drawing still respond. **Show tools** reapplies the picker to the canvas.
5. On iPadOS 17, repeat the same drawing and color checks with **Default picker (17)**. On a newer OS, the Xcode launch argument `-M0LegacyPicker` also exercises `PKToolPicker()` and labels it **Default picker (forced)**. A 17 runtime is needed to validate the floor.

### Optional physical observation file

Starting the app with `-M0ObserveMovie` opens the movie immediately. Each opted-in launch starts a fresh `Documents/m0-observation.json` in the app data container. While running, the probe replaces this file atomically when a measured value changes. Use **Show card** for the labeled-marker portion of the manual check.

| JSON fields | Meaning |
| --- | --- |
| `schemaVersion`, `startedAt` | Schema 1 and the UTC start time for this run. |
| `pickerBranch` | `custom18` on the A16, `default17` on the floor, or `forcedDefault` when testing the fallback on a newer OS. |
| `pickerVisible`, `pickerEverVisible` | Current and cumulative values from PencilKit's actual visibility property. |
| `movieReadyForDisplay`, `movieEverReadyForDisplay` | Current and cumulative readiness of the visible movie layer, using `AVPlayerLayer.isReadyForDisplay`. A human viewing the iPad can verify the four displayed colors. |
| `inputKindsObserved`, `maximumStrokeCount` | Distinct `pencil` and `finger` contacts observed on the canvas, and the highest observed count of actual PencilKit strokes. Touch-down categories and committed stroke count are independent measurements. |

The canvas has a passive gesture observer. Its delegate records each direct or Pencil contact offered by UIKit and declines the touch immediately. Input type remains observable at a canvas edge. Normalized positions are shown only in the on-screen status.

### Passive cable-path observation

Launch the signed app with `-M0ObserveRoutes` and keep it in the foreground for five seconds. This opens a separate route screen. The Pencil observation file from the earlier run stays available. The app runs three public `NWPathMonitor` instances, one for the default path, one requiring Wi-Fi and one requiring wired Ethernet. The probe opens no connection and makes no interface or network-setting changes.

Read `Documents/m0-routes.json` from the app data container. The file is replaced atomically at the start and end. A fresh `runID`, `complete: true` and `sampleWindowSeconds: 5` identify a finished run. Under `monitors`, each of `default`, `wifi` and `wiredEthernet` reports its callback count and whether it ever reported a satisfied path. Its `last` summary provides the most recent status, Wi-Fi/wired use flags, IPv4/IPv6 support flags, and counts of available Wi-Fi/wired interfaces. Zero callbacks leaves `last` absent. The file contains aggregate values only.

USB-only ink and peer-specific link-local reachability remain unproven for every combination of these path statuses. A satisfied wired path also requires attribution to the attached Mac. The transport gate needs an app-level exchange with that Mac on a verified cable-only route. [Device feasibility results](../../../docs/research/M0-device-feasibility.md)

## Recorded evidence, 11 December 2026

| Check | Observation |
| --- | --- |
| Deployment floor | Generic iPhoneOS build exited 0. The iPad-only bundle declares device family 2 and all four orientations. The arm64 executable reports platform IOS, minimum 17.0 and SDK 27.2. The iPadOS 18 inking and eraser item classes are weak imports. |
| Signing | The generic build used `CODE_SIGNING_ALLOWED=NO`. `codesign -d` reported an unsigned bundle. The bundle contained no embedded provisioning profile. |
| Geometry | The Mac check passed three aspect fits, 75 normalized positions, 12 off-card positions and two empty-frame checks. |
| Observation schema | The host check passed cumulative picker and movie readiness, distinct contact types, maximum stroke count, duplicate suppression, the default-off guard and the nine-field JSON schema. |
| Packaged movie | The 1,089-byte file in the built app matched the M4 export byte-for-byte. On the M4, AVFoundation decoded 640 × 360 H.264 at time zero with red TL, green TR, blue BL and yellow BR. Worst sRGB channel error was 2/255 after explicit Rec.709 tags, down from 67/255 in the first export. Packaged SHA-256 is `6f092ea11c4eb7ca402738d0d92f394a577f4d7be1a6bab29d4513ed3d13bc65`. |
| Reference iPad | The signed run on A16 iPadOS 26.6.1 recorded the modern picker visible, the movie layer ready, both finger and Pencil input, and two committed strokes at peak. The operator drew with a finger and circled with the Pencil. [Device feasibility results](../../../docs/research/M0-device-feasibility.md) |
| Passive route schema | The host check passed fresh run identifiers, per-monitor callback counts, distinct missing-callback state and the fixed aggregate JSON fields. Physical path observations are recorded in the device feasibility results. |
| Deployment-floor runtime | The local simulator runtime inventory was empty. The iPadOS 17 result is compile-only. |

The earlier donor build failed when its deployment target was lowered to 17 because it used the newer picker items unconditionally. The inspected donor revision is `3f2c0eff7fc3ed1cc58ff554774039f8740646ae`. This probe contains its own UIKit app and uses the checked-in local movie as its only media input. [Donor baseline](../../../docs/research/BASELINE.md)
