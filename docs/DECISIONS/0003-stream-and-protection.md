# ADR 3 — Separate ordinary live ink from desktop video

**Proposed.** Capture the active, granted Mac display with ScreenCaptureKit. In normal live mode exclude the Mac app from that capture. Transmit a bounded, real-time hardware H.264 stream on a second authenticated connection. Show confirmed vectors and transient local prediction above it. No extra Mac process, audio, cloud signalling or relay is required. [Filter in upstream](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/ScreenSampler.swift#L213-L261) · [Apple ScreenCaptureKit sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)

| Alternative | Decision / revisit trigger |
| --- | --- |
| Video including the physical overlay everywhere | Simple observation mode. Unsynchronized Pencil prediction creates a duplicate image and darker marks on the iPad. Use an explicit compositor and revisioned frames for bounded cases that need exact Mac compositing. |
| Excluded overlay with remote-confirmed vectors only | Correct structural reference for replay tests; round-trip time would delay first local ink. |
| PNG/still screenshots | Useful for pixel tests. Continuous encoding, pacing, backpressure and low-copy presentation need a media pipeline. |
| HEVC, WebRTC or QUIC | H.264 and two TLS/TCP connections offer a small offline baseline. Measure radio contention and TCP head-of-line stalls. Trial a low-latency transport or codec only if the controlled degraded-link test fails after adaptive quality. |

The selected projection has explicit modes. Early builds send a neutral slate for protected or unsupported scenes. A fully opaque board can be generated on the Mac without sampling the hidden desktop. At parity complex scenes may use **safe composited video**: bake authorized committed content on the Mac, mark the exact revision in each frame, exclude in-progress drafts, and retire local provisional ink in the same presentation update as the first frame incorporating its commit. Withhold covered vectors, free text, redaction samples, previous history and stale frame references. A previously authorized observer may already have seen earlier frames. The date of a new protection decision defines when the host must stop releasing content. Redaction transitions that cannot enforce this boundary remain on the privacy slate. [Protection and benchmarks](../research/D-streaming.md) · [Security](../SECURITY.md)

Mac viewers and full-display shares still see the physical overlay. A third party’s app-window source has its own capture policy. Require receiver-side video and measured physical Pencil latency before claiming compatibility or speed. [Sharing experiments](../TEST_PLAN.md)
