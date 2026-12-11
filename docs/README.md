# Native iPad annotation for Mac

**Planning report · December 11, 2026 · M0 feasibility authorized**

Build a native iPad surface that shows the selected Mac display live and lets the presenter draw directly on it. The product should match Padmote’s drawing, toolbar, guides, presentation, cursor and connection workflows. The decisive demonstration is a presenter marking a newly revealed detail while looking only at the iPad, as a meeting participant sees a single matching mark on the Mac share. [Product specification](PRODUCT_SPEC.md) · [Reference features and acceptance tests](PADMOTE_PARITY.md)

## Recommendation

Use the supplied Annotate fork for the Mac host. It already owns multi-display AppKit panels, direct drawing methods, object identities and a substantial regression suite. Adapt the native iPad Overlay Pencil input and its selected UI helpers. Put shared geometry and wire contracts in one Swift package. Both local and remote edits feed one Mac-owned document per display. Preserve upstream licence notices and use the fork’s own identity for distribution. [Architecture](ARCHITECTURE.md) · [Upstream integration and licences](UPSTREAM_INTEGRATION.md)

Start with a reversible, in-memory bridge. The first usable milestone adds authenticated local networking, display selection, a low-latency Mac-to-iPad stream and ink that does not take focus from Mac apps. Use hardware H.264 for ordinary desktop video; render confirmed annotations and immediate local Pencil feedback separately. Scope the stream, its contents and any cursor/slide control on the Mac. A neutral slate is the fallback when a board or redaction could reveal private content. [Integration alternatives](DECISIONS/0001-integration-host.md) · [Media and privacy decision](DECISIONS/0003-stream-and-protection.md) · [Protocol](PROTOCOL_SPEC.md)

## Evidence and feasibility

The fork and Annotate upstream were identical at `0210809`. Native iPad Overlay was inspected at `3f2c0ef`. On an Apple M4, **all three native upstream targets built** and **all 1,320 Annotate XCTest tests passed**. The iPad donor has no native test target. Compiling it with iPadOS 17 as the floor failed on iPadOS 18-only PencilKit APIs. A 17-compatible picker/toolbar path is required to match Padmote’s stated platform coverage. Subsequent signed M4 and A16 runs verified selected-display capture and host exclusion, hardware H.264, finger and Pencil input, pinned Wi-Fi and the published pairing vector. The signed preview then displayed the chosen Mac desktop on the A16 at 1440 × 936. Pencil and finger drawing reached the Mac, and erasing cleared both displays. Device latency, meeting visibility and cable-only app transport still need physical tests. [Live preview run](../LivePreview/README.md#signed-device-result) · [Signed-device results](research/M0-device-feasibility.md) · [Build evidence](research/BASELINE.md) · [Padmote platform requirements](https://padmote.com/support)

| Milestone | Observable result |
| --- | --- |
| M0 | Signed-device evidence for capture, placement, pairing primitives and difficult parity capabilities. |
| M1 | Mac and replayed Pencil samples edit one document with one undo step per gesture. |
| M2 | A paired iPad annotates the chosen display over an encrypted local connection. |
| M3 | The iPad shows the actual selected Mac desktop with aligned ink. A remote receiver confirms full-display visibility. |
| M4 | Reference palettes, wheel, shapes, backgrounds, guides and local drawing restoration work on both devices. |
| M5 | Scoped cursor/slide control, six-digit pairing, cable, pointer assist and robust recovery meet their scorecard tests. |
| M6 | Physical matrix, performance, signing and licence evidence support the release claim. |

The critical path to the live preview runs from the drawing baseline, identity and capture checks through M1/M2 to M3. Cable, Bluetooth and restricted controls have their own feasibility track into M5. The first exchange of annotation data depends on verified admission, display consent and sender-side filtering. M4 and M5 converge at release validation. [Implementation plan and dependency graph](IMPLEMENTATION_PLAN.md)

## Validation and open decisions

The installed Padmote Mac helper is version 1.0.5 (build 65). Its native networking, Bluetooth and cursor-control imports support the parity investigation. Its USB indicators narrow the cable experiment. Neither executable slice directly links the common screen-capture/video frameworks checked. [Installed helper findings](research/PADMOTE_HOST.md)

On the reference LAN, target P95 of 25 ms from Pencil to local ink, 50 ms to Mac ink and 100 ms from Mac display change to iPad video. The test plan separates those measurements, state recovery, energy and physical accuracy from participant-visible sharing. The highest release risks are protected pixels/vectors reaching the iPad, a wrong-app control event, unsupported cable-only networking, differing receiver capture modes and the older iPadOS floor. [Test plan](TEST_PLAN.md) · [Risk owners, experiments and unresolved questions](RISKS_AND_OPEN_QUESTIONS.md)

The independent architecture and plan review is complete. It led to concrete corrections for cross-display undo, protected output, static slide updates and the order of the first networked milestone. The owner authorized the M0 feasibility experiments and selected the M4 Mac and A16 iPad for this run. CoreDevice reports iPadOS 26.6.1 on the attached tablet. The deployment-floor checks remain separately identified. [M0 device results](research/M0-device-feasibility.md) The proposed distribution path starts with personal signed installs. Physical validation of USB, gesture support, six-digit enrollment, power and sharing remains part of that plan. [Security and distribution](SECURITY.md) · [Mac and iPad wireframes](UX_SPEC.md) · [Independent technical review](research/I-independent-review.md)

## Research index

| Specialist | Report |
| --- | --- |
| A · Annotate architecture | [Mac lifecycle, drawing, undo and integration points](research/A-annotate.md) |
| B · iPad Overlay architecture | [Native Pencil input, network, rendering and synchronization](research/B-ipad-overlay.md) |
| C · Integration architecture | [Five competing strategies](research/C-integration.md) |
| D · Streaming and performance | [Codecs, transport, latency, energy and reconciliation](research/D-streaming.md) |
| E · Annotation state | [Transforms, ordering, history and pressure geometry](research/E-annotation-state.md) |
| F · Overlay and sharing | [Spaces, monitors, capture sources and receivers](research/F-overlay-sharing.md) |
| G · Security and distribution | [Platform permissions, trust and installation](research/G-security-distribution.md) |
| H · Interaction design | [Native input, reference features and usability evidence](research/H-ux.md) |
| I · Independent review | [Architecture challenges and plan disposition](research/I-independent-review.md) |
