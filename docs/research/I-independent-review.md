# Independent architecture and implementation plan review

**December 11, 2026.** I reviewed the proposed architecture before reviewing the revised implementation plan. The two passes covered the A–H reports, the pinned source, the publisher’s feature descriptions, the scorecard for the supplied demo and the product’s additional live-display requirement. I recommend submitting the revised plan to the owner for approval. Device, release and independent milestone acceptance remain open. [Architecture](../ARCHITECTURE.md) · [Implementation plan](../IMPLEMENTATION_PLAN.md) · [Recorded build evidence](BASELINE.md)

## Where did the original architecture break at a display or privacy boundary?

### Takeaway

The Annotate fork is a reasonable host for two input sources and one history. Several proposed actions crossed its real display, rendering or authorization boundaries. The revisions below make those boundaries testable. [Host alternatives](../DECISIONS/0001-integration-host.md) · [Document decision](../DECISIONS/0002-document-and-input.md)

### Cited findings

- **History and board changes can reach another monitor.** I read the linked-clear inverse, which calls Undo or Redo on other eligible views. The native board setter writes shared state and updates every overlay. Merely granting the tablet one display would leave these indirect effects reachable if the remote adapter reused either path unchanged. [LinkedClear.swift](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/LinkedClear.swift#L21-L47) · [Mac board setter](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/AppDelegate.swift#L780-L791) · [Board observers](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/BoardView.swift#L47-L86)
- **Physical paint and exported data have different visibility.** Annotate paints objects in type bands between chronological covers. Its capture filter deliberately excludes its own application, including its board. A hidden label can therefore leak through either clean video or a semantic snapshot. Projecting all object bounds so the tablet can select shapes also discloses covered geometry. [Paint order](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/OverlayDocument.swift#L3-L17) · [Pinned capture filter](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/ScreenSampler.swift#L229-L258) · [Disclosure threat model](../SECURITY.md)
- **A static slide can starve the compositor.** An idle ScreenCaptureKit status means there is no new frame. If composition wakes only on a new desktop sample, a Mac-side edit, erasure or fading mark can miss the iPad indefinitely. Waiting for a video keyframe also prevents a deliberately capture-free opaque board from ever becoming ready. [Apple’s idle frame status](https://developer.apple.com/documentation/screencapturekit/scframestatus/idle.md) · [Media contract](../PROTOCOL_SPEC.md)

### Inferences

1. **Verified revision to history and privacy.** The host rejects a remote inverse at a linked clear with `requiresLocalHistory`. It maintains the editable display canvas separately from Mac-owned masks and the global board. The grant check covers direct edits and their inverses. The A/B fixture checks both documents, both history heads and the absence of private metadata after a refused operation. [Architecture](../ARCHITECTURE.md) · [Authorization and privacy fixtures](../TEST_PLAN.md)
2. **Verified revision to flattened editing.** The Mac privately hit-tests the actual permitted picture and returns short-lived editing handles for wholly exposable objects. Stale frames, covered objects and opaque occlusion receive a bounded refusal. The test compares a covered probe with empty space and checks hidden IDs, labels and bounds across snapshots, edits and reconnect. Restore provisional ink only as allowed by the frame’s baked revision. [Wire rules](../PROTOCOL_SPEC.md) · [Protected-scene tests](../TEST_PLAN.md)
3. **Verified revision to rendering and readiness.** A generated board becomes ready on its permitted document and geometry. A flattened slide recomposes on document and appearance changes using a base frame valid for the same authorization, display and geometry. The static-PDF fixture requires visible work from both devices, correct single-strength ink and an erasure with no unrelated desktop movement. [Capture decision](../DECISIONS/0003-stream-and-protection.md) · [Projection lifecycle](../ARCHITECTURE.md) · [Static-scene tests](../TEST_PLAN.md)

### Gaps

No paired renderer or physical privacy experiment ran in this review. Before enabling a projection, exercise a real moving cover, selection, undo, late decoder callback and receiver reconnect with synthetic secrets. Compare the actual received data and pixels. A screenshot of the Mac overlay alone cannot demonstrate this property. [Protected-scene acceptance](../TEST_PLAN.md)

## Does the design match the competitive workflows on the proposed platforms?

### Takeaway

The owner’s iPad must show a changing Mac display. Padmote’s public demo establishes the reference drawing and presentation interactions. A compiled donor, a blank annotation surface or a local-only pointer demonstration cannot establish parity with that combined product. [Interactive showcase](https://padmote.com/) · [Reference and live-display tests](../PADMOTE_PARITY.md)

### Cited findings

- The publisher describes six-digit pairing, automatic USB-C, optional Bluetooth pointer assistance, cursor actions and slide clearing. Its release history also identifies compatible-app gestures, drawing restoration and Mac idle-sleep management. It publishes macOS 14 and iPadOS 17 floors. The catalog describes observable behavior and does not specify which native USB route or pointer implementation it uses. [Vendor support](https://padmote.com/support) · [Publisher’s version history](https://apps.apple.com/us/app/padmote/id6760023067)
- I checked the donor’s `PKCanvasView` and 18-only picker construction against the failed 17.0 build diagnostic. Apple documents `SCContentFilter.includedDisplays` from macOS 15.2 and `includeMenuBar` from 14.2. The M4 performance host is outside Apple’s Sonoma compatibility list. A single successful compilation on the current SDK cannot exercise these floors. [Donor picker](https://github.com/gmemo/ipad-overlay/blob/3f2c0eff7fc3ed1cc58ff554774039f8740646ae/ipad-app/IpadOverlay/Canvas/PencilCanvas.swift#L115-L162) · [Build baseline](BASELINE.md) · [Display introspection](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/includeddisplays.md) · [Menu bar property](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/includemenubar.md) · [Sonoma-compatible hardware](https://support.apple.com/en-us/105113)
- Quartz uses the primary display’s upper-left origin. Its global event posting API inserts an event into the event stream, and its process-directed API names a PID. Neither signature takes a tab, protected sheet or presenter-window identity. The existing capture and input code therefore cannot prove that a remote click or slide change will reach the intended surface. [Apple display coordinates](https://developer.apple.com/documentation/coregraphics/cgconfiguredisplayorigin%28_%3A_%3A_%3A_%3A%29) · [Global event posting](https://developer.apple.com/documentation/coregraphics/cgevent/post%28tap%3A%29) · [Process-directed event](https://developer.apple.com/documentation/coregraphics/cgevent/posttopid%28_%3A%29)

### Inferences

- **Verified platform and control corrections.** The design identifies the selected display explicitly on the Sonoma fallback, guards newer inspection properties and requires fresh local authorization if a restricted picker grant is insufficient. Cursor positions use the selected Quartz bounds and its half-open edges. A signed target fixture changes the actual window, tab or sheet between checking and dispatch, and during drag release. Presentation adapters must distinguish a verified transition from a key delivery, animation or end of deck before clearing. An adapter without this evidence remains a named parity gap. [Platform and control architecture](../ARCHITECTURE.md) · [Control and presentation fixtures](../TEST_PLAN.md)
- **Verified scope corrections.** The P0 LAN slice and the complete parity release have separate exit criteria. USB must carry actual ink and video alone with radios disabled. BLE assistance must show pointer continuity during a bounded primary pause. Whether it emulates the competitor’s overlay pointer or system pointer remains an observable question. P13 now covers idle-sleep management and release of any assertion on Stop, loss or lock. Ordinary preview/ink works without Accessibility authorization. [Parity scorecard](../PADMOTE_PARITY.md) · [Risk owners](../RISKS_AND_OPEN_QUESTIONS.md) · [Security](../SECURITY.md)

### Gaps

Real iPadOS 17 input, Sonoma filter behavior, public cable routing, BLE continuity, guardable OS gestures, observed slide changes, multi-monitor/Spaces behavior and participant-visible ink are unverified. A qualification row needs the hardware, OS, app version, precise source mode and receiver evidence. The numerical targets require three separate visible measurements for local ink, remote ink and returned video, with stalled or dropped frames recorded. [Device and receiver matrix](../TEST_PLAN.md) · [Benchmark method](D-streaming.md)

## Does the revised implementation plan establish each prerequisite in time?

### Takeaway

The first version introduced protected projection after the first networked semantic snapshot and grouped essential and parity-only feasibility in a single gate. The revised graph and tasks resolve both sequencing errors. I found no remaining blocking issue in the planning documents. They are ready for the owner’s decision on scope and implementation. [Revised dependencies and milestone exits](../IMPLEMENTATION_PLAN.md) · [Decisions proposed for approval](../RISKS_AND_OPEN_QUESTIONS.md)

### Cited findings

- I independently compared the two licence copies to their pinned upstream files. Both match byte for byte. I also checked the stored build logs for the two successful generic donor builds, the failing 17.0 picker compile and the 1,320 successful upstream XCTest results. These are the only runtime/build claims I relied on. No integrated product result follows from them. [Recorded commands and environment](BASELINE.md) · [Source and licence inventory](../UPSTREAM_INTEGRATION.md)
- M2 introduces snapshots, deltas and drafts before live video. Its development calibration needs a distinct readiness fixture. The revised M2 checks semantic disclosure before first export and uses a development-only synthetic calibration surface. Shipping preview retains its own snapshot, geometry and frame requirements. [M2 and M3 tasks](../IMPLEMENTATION_PLAN.md) · [Shipping readiness rules](../PROTOCOL_SPEC.md) · [Integration tests](../TEST_PLAN.md)
- The updated dependency graph separates the baseline, minimum-OS/TLS, capture/media and later parity probes. A missing cable or projector does not prevent an in-memory document test. Each applicable supported configuration still needs its physical evidence. Oversize document and timed fade cases now have explicit bounded outcomes and tests, including an admissible 16 MiB snapshot and the first over-limit byte. [Milestones](../IMPLEMENTATION_PLAN.md) · [Limits and fade profile](../PROTOCOL_SPEC.md) · [Boundary fixtures](../TEST_PLAN.md)

### Inferences

Keep one host, one shared package and one authority. Start with synthetic local inputs and signed device builds. A measured shortfall in the proposed TLS/TCP media path would justify an alternative transport experiment. The unfamiliar-slide task with a real participant establishes LIVE. P0 also needs its consent, recovery, placement and latency evidence. A parity claim needs every required scorecard row, including the short code, available gestures and cable and pointer-assist behavior. [Architecture alternatives](C-integration.md) · [LIVE and parity scorecard](../PADMOTE_PARITY.md) · [Release gate](../IMPLEMENTATION_PLAN.md)

### Gaps

Independent review closes this planning step. Owner approval, a signed feasibility pass, the full hardware/receiver matrix, measured latency and resource use, permission and packaging evidence, and independent review of each implemented milestone remain outstanding. A failed guardability, USB, floor or sharing trial must lead to a recorded limitation or an owner-approved scope revision before a release claim. [Acceptance evidence](../TEST_PLAN.md) · [Open decisions](../RISKS_AND_OPEN_QUESTIONS.md)

### Addendum after inspecting the installed Mac Host

I independently matched the executable hash for Padmote Host 1.0.5 (65), verified its signature, and checked both Mach-O slices. Each targets macOS 14.0 and imports native networking, Bluetooth and Quartz input functions. Neither directly links ScreenCaptureKit, VideoToolbox or AVFoundation, and the checked capture/encode symbols were absent from its undefined imports. This narrows the evidence to this executable and these APIs. The changing-slide test on a physical iPad remains necessary. The installed x86_64 slice also makes Intel coverage a separate product decision alongside the proposed Apple silicon qualification. [Installed bundle findings](PADMOTE_HOST.md) · [Product platform scope](../PRODUCT_SPEC.md)

The two USB-multiplexing identifiers are present. They establish a cable-investigation lead without establishing an active route, public API or throughput. On a routed USB candidate, record the interface and traffic. On a host-mediated candidate, identify the transport endpoints, isolate other routes, unplug the cable and verify loss of the authorized ink and video session. The LAN opener and trust roles remain specified independently. A changed wired opener needs an explicit security review. The passive inspection involved no launch, pairing or physical-device test. [Cable investigation](../IMPLEMENTATION_PLAN.md) · [USB risk](../RISKS_AND_OPEN_QUESTIONS.md)
