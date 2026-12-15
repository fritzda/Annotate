# Frozen video and host performance

Tap **LIVE** beside the iPad display selector to hold the last displayed picture. Ink remains interactive on both devices. The Mac desktop and its other screen-sharing or webcam apps continue normally. Annotate stops its ScreenCaptureKit stream and hardware encoder, and the iPad releases its decoder. The Mac continues checking the original capture grant every 400 ms. Tap **Frozen** to start a new capture. The iPad keeps the held picture until the first fresh frame is ready. Switching displays, changing peers, entering the background or losing the grant clears the held picture. Older peers use the existing live-video protocol.

While Frozen, an automatic connection upgrade waits. If the connection drops, the same paired iPad can reconnect to that share and draw on the restored annotations. Its canvas starts with the old screen pixels cleared. Capture stays off until the user taps **Frozen** to resume.

## Signed Mac and iPad run

An Apple silicon M4 Mac streamed its selected display to a paired A16 iPad over USB at 1440 × 936. The iPad user tapped **LIVE**, held the picture, and tapped **Frozen** to resume. Both devices reported the same session throughout. On resumption the iPad presented more than 700 fresh pictures after the freeze checkpoint.

On December 15, 2026, the signed apps built from `f647a17` repeated the connection checks through the Mac’s normal Share button using their existing pairing. Automatic selected USB at 1440 × 936. Selecting Bluetooth moved that share to the radio at 1024 × 666. The Mac counted 20 Bluetooth picture acknowledgements at the checkpoint, and the iPad’s presented-frame count continued advancing. Selecting Automatic returned the share to USB and the iPad displayed 18 more fresh pictures between two readings. Both endpoints reported the same active transport at each checkpoint. The test left the selected display live over USB. The USB cable remained attached for Xcode diagnostics throughout.

The Mac showed a moving test window while a separate hardware H.264 encoder processed generated 1280 × 720 frames at a target of 30 fps. CPU here is the Annotate host process's cumulative CPU time divided by wall time, with 100% equal to one core.

| Annotate mode | Seconds sampled | Host CPU | Pictures offered |
| --- | ---: | ---: | ---: |
| Previous build, live | 18.25 | 8.77% | 417 |
| Revised build, live | 19.55 | 7.57% | 328 |
| Revised build, frozen | 18.40 | 0.33% | 0 |

Each row is one desktop sample. The live runs delivered different picture counts and the desktop workload varied. The second encoder exercised competition for hardware encoding. Measuring a conferencing app, camera capture, whole-system power or Pencil latency requires a separate workload. Ordinary iPad presentation also skips the diagnostic CPU readback of decoded GPU surfaces. A Debug build can opt in with `--measure-decoded-pixels`.

## Synthetic measurements

On December 15, 2026, the M4 Mac running macOS 26.7.3 compiled the encoder with Swift 6 and optimization enabled. Each workload submitted 120 generated NV12 surfaces as quickly as the encoder could process them. The stationary workload alternated two surfaces with identical pixels. The changing workload moved a small cursor across a patterned synthetic page. The table reports medians of five runs per revision, alternating the measurement order, against baseline `4e1f9d3`. Process CPU includes user and system time for the test executable. Elapsed time includes the hardware encoding wait.

| Capture profile and workload | H.264 pictures, baseline → revised | Encoded bytes, baseline → revised | Process CPU in ms, baseline → revised | Elapsed ms, baseline → revised |
| --- | ---: | ---: | ---: | ---: |
| USB/Wi-Fi, 1440 × 936, stationary | 120 → 1 | 3,647,408 → 28,618 | 100.7 → 19.1 | 1153.2 → 231.0 |
| USB/Wi-Fi, 1440 × 936, changing | 120 → 120 | 3,651,488 → 3,651,488 | 104.5 → 105.6 | 1019.2 → 952.4 |
| Bluetooth, 1024 × 666, stationary | 1 → 1 | 9,629 → 9,629 | 22.4 → 9.5 | 107.7 → 36.3 |
| Bluetooth, 1024 × 666, changing | 120 → 120 | 1,158,480 → 1,158,480 | 118.9 → 89.7 | 807.5 → 620.0 |

The two route profiles retain their 1440- and 1024-pixel longest-edge limits, with maximum frame rates of 24 and 6. Both use independent hardware H.264 keyframes so either receiver can skip an older picture. The encoder compares visible NV12 planes in place and reads contiguous compressed buffers directly. With a slow receiver, the capture queue retains one newest raw sample until the previous network write or Bluetooth receipt finishes. A separate fixture offered 101 distinct synthetic inputs while holding the first write. The first and last pictures were the only ones encoded and decoded. The codec measurements cover generated pixels on this Mac. End-to-end latency and total system load in a running webcam call require a separate measurement.

## Reproduce on a Mac

From the repository root, build and run the codec and capture-flow checks. They use generated pixels, the system hardware codec and a synthetic grant.

```sh
scratch=$(mktemp -d)
git show 4e1f9d3:LivePreview/Mac/CaptureEncoder.swift > "$scratch/BaselineEncoder.swift"
xcrun swiftc -swift-version 6 -O -parse-as-library "$scratch/BaselineEncoder.swift" \
    LivePreview/Tests/VideoLoadChecks.swift -o "$scratch/baseline"
xcrun swiftc -swift-version 6 -O -parse-as-library LivePreview/Mac/CaptureEncoder.swift \
    LivePreview/Tests/VideoLoadChecks.swift -o "$scratch/revised"
"$scratch/baseline" --measure
"$scratch/revised"

xcrun swiftc -swift-version 6 -O -parse-as-library LivePreview/Mac/CaptureEncoder.swift \
    LivePreview/Mac/DisplayCapture.swift LivePreview/iPad/LiveVideoDecoder.swift \
    LivePreview/Tests/VideoFlowChecks.swift -o "$scratch/flow"
"$scratch/flow"
xcrun swiftc -swift-version 6 -parse-as-library LivePreview/Shared/LiveVideoPlayback.swift \
    LivePreview/Tests/VideoPlaybackChecks.swift -o "$scratch/playback"
"$scratch/playback"
```
