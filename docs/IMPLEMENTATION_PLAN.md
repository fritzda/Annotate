# Implementation plan

**M0 feasibility authorized December 11, 2026.** Deliver a live, usable view of a selected Mac display on iPad, then close the Padmote feature scorecard. Milestones below are independently reviewable increments. The M0 runs use isolated probes outside the product targets. The owner selected an M4 Mac and A16 iPad. [Device results and outstanding tests](research/M0-device-feasibility.md) [Product scope](PRODUCT_SPEC.md) · [Architecture](ARCHITECTURE.md) · [Protocol](PROTOCOL_SPEC.md) · [Parity acceptance](PADMOTE_PARITY.md)

## Sequence and ownership

```mermaid
flowchart LR
  Approval["Owner approves specification and plan"] --> Base["M0.1: source and local drawing baseline"]
  Approval --> Trust["M0.2: minimum OS and TLS proof"]
  Approval --> Video["M0.2: selected-display capture and codec proof"]
  Approval --> Later["M0.3: cable, BLE, short code and OS control probes"]
  Base --> M1["M1: shared drawing transactions"]
  Trust --> M2a["M2a: identity, grant and safe projection"]
  Video --> M3a["M3a: private local media fixture"]
  M1 --> M2b["M2b: secure multi-display ink"]
  M2a --> M2b
  M2b --> M3["M3: live selected Mac display"]
  M3a --> M3
  M1 --> M4a["M4a: tools and document persistence"]
  M3 --> M4["M4: parity canvas, tools and safe composition"]
  M4a --> M4
  M3 --> M5["M5: control, connection parity and recovery"]
  Later --> M5
  M4 --> M6["M6: device matrix and packaging"]
  M5 --> M6
```

Review each milestone against its tests with an engineer outside its implementation team. Retain a short evidence record with the source commit, hardware/OS, command or fixture, observed outcome and any remaining limitation. Failed safety, receiver, consent or parity tests remain open gates. Use isolated branches for parallel edits. Owner approves changes of product scope. The letter assignments refer to the research specialties in [the planning report](README.md).

The baseline, trust, media and parity feasibility tracks have individual exits. Local drawing fixtures can begin from the green upstream tests. A missing projector leaves the projector entry pending for M6. A blocked cable, BLE, short-code or OS-control experiment blocks the corresponding M5 parity feature. None of these peripherals is a prerequisite for M1 or a secure Wi-Fi preview. A failed identity proof blocks network admission; a failed source-exclusion check blocks desktop video.

The proposed repository layout keeps the existing Mac app and tests in `Annotate/` and `AnnotateTests/`. Add the native tablet target under `iPad/` and one local Swift package under `Shared/` for wire values, geometry and transaction fixtures. New filenames below are implementation destinations. Existing donor paths are relative to the separately pinned iPad Overlay source. Keep one owner for the shared schema and one for the Mac mutation boundary in each merge window. [Upstream map](UPSTREAM_INTEGRATION.md)

## M0 — Establish feasibility on the target devices

**Owner:** integration lead C, with A/B for baseline, D/F for capture and G for signing/permission tests. **Prerequisites:** planning approval for new spikes, a Mac/iPad/Pencil pair, a second receiver and a projector or external monitor for the physical rows. Existing baseline commands can run independently.

- [ ] **M0.1 Record the usable baseline.** Reuse the verified upstream SwiftPM build/test and native Xcode build results. On a signed local development build with a distinct ID, exercise a pen, undo, redaction, shortcut, Always-On, fullscreen and a second monitor. Record the physical receiver and test-figure results. Files: `Package.swift`, `project.yml`, `Annotate/AppDelegate.swift`, `Annotate/OverlayWindow.swift`, donor projects. Pass when every result in the baseline grid is a measurement or an identified blocker. [Existing builds](research/BASELINE.md)
- [ ] **M0.2 Prove the early platform choices.** Compile and run a guard for the iPadOS 18 picker plus a 17-compatible input surface. With synthetic display content, test consistent orientation, an app-excluding ScreenCaptureKit filter, hardware H.264 encode/decode and a GPU-backed view under the intended signing profiles. Test that the 14 and 17 deployment floors can negotiate the selected TLS exporter. Use a local preview or an isolated, authenticated fixture. Pass when each device can display the expected synthetic frame and agree on the channel binding.
- [ ] **M0.3 Retire parity risks early.** In separate small, removable experiments test a USB-C data cable without Wi-Fi, a local signed pointer/slide action, a two-device PAKE test vector exchange, and Bluetooth pointer-only delivery during a short Wi-Fi pause. Record paths, entitlements, APIs and failure conditions. Try public APIs on hardware without debugger tunnels or private frameworks. The core LAN slice can proceed if a parity item is blocked; the public parity claim stays open.

For M0.3 cable feasibility, test a routable cabled connection available to ordinary signed apps. The inspected commercial helper also contains USB-multiplexing identifiers. Evaluate the support, licensing, opening direction, stable peer binding and distribution implications of a host-mediated transport separately. Keep its choice open pending a clean-device test. [Installed host evidence](research/PADMOTE_HOST.md)

**Exit and risk.** Use the M4 and A16 for this run. Before claiming deployment-floor support, repeat the 14.0/14.1 capture path on a Sonoma-compatible M1/M2 Mac and the picker and TLS paths on iPadOS 17. Verify explicit display and own-app exclusion under standard Screen Recording authorization, and safe failure for an insufficient picker grant. Gate 14.2 menu-bar and 15.2 display-inspection properties separately. Validate no protected pixels and a receiver’s actual full-display capture before relying on overlay behavior. A failed floor, TLS or safe filter experiment reopens its ADR. [Physical and protocol tests](TEST_PLAN.md)

## M1 — Get two drawing sources through one Mac document

**Owner:** E for state, A for the Mac adapter. **Prerequisite:** stable upstream source, local baseline fixtures. **Files:** `Annotate/Models.swift`, `OverlayDocument.swift`, `OverlayWindow.swift`, `OverlayView.swift`, `AnnotationRenderer.swift`, `LinkedClear.swift`, proposed `Shared/Sources/AnnotationCore/`.

- [ ] **M1.1 Define values and transforms.** Add a display attachment and geometry generation, normalized points with optional pressure, stable object/gesture IDs and versioned styles. Preserve existing constant-width fixtures. Test exact corner, center, rotation, scale and malformed-input vectors in the package.
- [ ] **M1.2 Introduce the semantic commit path.** Adapt existing local mouse drawing and an in-memory replay of native iPad samples to the same host reducer. Replace single live slots with per-source drafts. Commit one transaction per complete gesture. Check dot, fast curve, cancellation and two interleaved same-color pens against offscreen pixel tests.
- [ ] **M1.3 Make destructive commands deterministic.** Resolve eraser intersections to object IDs, implement scoped clear and expected-head undo/redo, retain local linked global clear and cover paint order. Test late duplicate end, stale undo, sparse segments, two commits in one run-loop turn, and external data arriving mid-edit.

**Exit and risk:** one undo reverses exactly one committed gesture from either source. A remote undo/redo of linked Mac history returns `requiresLocalHistory` and leaves every display unchanged. Test with only one participant display granted. Local mouse, selection, keyboard and fade regressions pass. If indexed selection or an AppKit history assumption forces a second writable model, stop and revisit ADR 2.

## M2 — Deliver secure ink to the selected display

**Owner:** G for admission and permissions, F for displays, B and E for tablet input and state. **Prerequisites:** M0 platform checks. Admission can proceed alongside M1; accepting a remote edit depends on M1. **Files:** `Annotate/AppDelegate.swift`, `AppDelegate+Launch.swift`, `Annotate.entitlements`, `Info.plist`, proposed `Annotate/Session/`, `iPad/Session/`, `Shared/Sources/AnnotationWire/`, donor `Canvas/PencilCanvas.swift` and `Wire/Discovery.swift`.

- [ ] **M2.1 Authenticate and gate the first projection.** Implement local invitation, Keychain identities, TLS 1.3, peer proofs and staged enrollment. Add visible Stop/revoke. Before the first snapshot, delta or draft can leave the Mac, enforce the display grant and protection decision at the send boundary. Covered, unsupported or ambiguous scenes produce only the neutral slate. Test with authorized/unauthorized synthetic text, object IDs, undo data and two displays while video is absent. Exercise wrong peer, revoked credentials, partial pairing, oversized records and version mismatch.
- [ ] **M2.2 Address displays.** Map each permitted attachment to a document, overlay and epoch. Handle hot-plug, rotations, changes of scale, focus and detached documents. Verify local repaint and private display selection with a three-screen fixture, then a real external display. Scope remote clear to the active document.
- [ ] **M2.3 Complete the wireless bridge.** Receive begin/actual points/end, styles and P0 mutations. Restore a permitted snapshot and contiguous updates, cancel broken drafts, and reconcile a dropped acknowledgment. For this development-only test both devices can render the same bundled, synthetic calibration card and acknowledge its geometry. Never substitute the fixture for a missing real-stream frame in product mode. Verify accurate marks on the selected Mac display while its keyboard/mouse input continues. Test that a switch from the fixture to a protected scene releases no semantic data.

**Exit and risk:** prove one authenticated iPad can mark either of two displays, preserve Mac focus, clear/undo/redo each independently and recover without duplication. No listener from the donor ships. This ink-only milestone is useful for testing placement but does not meet the live-preview product requirement.

## M3 — Put the actual selected Mac desktop beneath the Pencil

**Owner:** D, with B for client presentation and G for the disclosure boundary. **Prerequisites:** M2 for network integration. The synthetic capture/codec fixture can run in parallel with M1/M2. **Files:** `Annotate/ScreenSampler.swift`, `Capture.swift` as filter/composition precedents, proposed `Annotate/Stream/`, `iPad/Preview/` and the shared media framing.

- [ ] **M3.1 Build the continuous pipeline.** Capture one permitted display, exclude host windows, encode bounded SDR H.264, issue a single-use media ticket, decode into a correctly fitted iPad view. Test configuration, keyframe, frame sequence, cutover between displays, changed aperture and decode failure. Evaluate cursor visibility separately from the real input pointer.
- [ ] **M3.2 Reconcile wet ink.** Render actual and predicted local samples on the tablet, discard superseded predictions, and exchange pending ink for a confirmed object by ID. Use separate masks/alpha checks for translucent strokes. Interrupt at each boundary and use slow video with fast ink to prove single rendering. Maintain functional preview during motion and on a static desktop.
- [ ] **M3.3 Enforce privacy and measure.** Disable media and semantic disclosure before an unsafe scene or permission transition. Verify from the receiver on a synthetic secret scene. Run LIVE and scenarios B–F, and record a receiver-observed full-display case. Benchmark Pencil→tablet, Pencil→Mac and Mac→tablet separately. Add adaptive downgrade, keyframe refresh and a stale-video state.

**Exit and risk:** an operator looking only at the tablet can mark a previously unseen object after it moves on the Mac. Physical results meet P0 latency and accuracy gates, and nothing leaks beneath protected compositions. Resource/thermal failure triggers profiling and adaptation before adding a transport dependency. This is the first usable preview milestone.

## M4 — Complete the annotation and canvas experience

**Owner:** H for UX, E/B for stroke and object state, A/D for Mac rendering/projection. **Prerequisites:** M1 for tools and persistence; M3 for integrated preview acceptance. **Files:** `AnnotationRenderer.swift`, `BoardManager.swift`, `ToolbarView.swift`, `ShortcutManager.swift`, proposed `iPad/Tools/`, `Shared/Sources/AnnotationCore/` and `Annotate/Documents/`.

- [ ] **M4.1 Draw and select.** Add pressure-aware coverage, highlighter, six shape variants with fills, resize grips and selection/movement. Preserve text, counters, redactions, upstream screenshot and shortcut behaviors. Verify style values at begin, identical draw/erase geometry and preservation of older objects. Add compatible Pencil hover/double-tap and touch-only alternatives; gate squeeze on suitable devices.
- [ ] **M4.2 Make the presenter tools fast.** Implement the five editable palette slots, four wheel presets, wheel reordering and direct segment choice, mirrored hover/selection, collapsible toolbar, five shape weights and opacity, temporary dot and vanishing arrow. Add 9:16/9:8 guides, the four canvas patterns, tint and opacity. Verify P01/P02/P04–P07/P10 and the supplied demo interactions with real Pencil and touch.
- [ ] **M4.3 Render covered scenes safely.** Generate an opaque board from approved document content. For cases needing Mac composition, define the committed revision actually baked into each frame and switch from local draft to baked pixels on presentation. Verify both decoded pixels and emitted object metadata through undo, color/opacity transitions, rotation and reconnect. Unsupported privacy-sensitive redactions stay on the neutral slate.
- [ ] **M4.4 Restore drawings.** Write the versioned local document atomically on the Mac with an explicit retention/forget control. Reopen under fresh capture authorization. Persist editable ink and preferences but exclude sampled desktop pixels, credentials, ephemeral gestures and unsafe history. Exercise interrupted writes, previous schema, detached monitor, host restart, private diagnostics and skippable setup. Run P13.

**Exit and risk:** reference shapes, tool-wheel selection, filled covers and opacity survive display changes, resizing, undo and restoration without drift or double darkening. Start a generated board with capture stopped. Check that commit and erase deliver a new flattened frame on a motionless PDF. Select and resize a fully visible object through a host-issued handle, deny a stale revision, then probe a covered object and empty space and verify indistinguishable results. A tablet cannot change the global Mac board or remove local privacy covers, directly or through undo. All drawing rows have receiver and iPad evidence.

## M5 — Match presentation, cursor and connection behavior

**Owner:** F/G for OS controls and distribution constraints, B for USB/Bluetooth onboarding, E for reconnection; H owns user-visible recovery. **Prerequisites:** M2 authenticated grants and display identity; integrated sign-off needs M3. **Files:** proposed `Annotate/Control/`, `Annotate/Session/`, `iPad/Controls/`, `iPad/Session/`, and shared control allowlist. Donor `Support/CallControl.swift` is a research reference only.

- [ ] **M5.1 Scope OS input.** Add explicit local arming, display and focused-app checks, primary/secondary click, bounded drag/button-up and permitted trackpad actions. Audit public API and sandbox support for each gesture/app. Exercise loss mid-drag, wrong focus, stale frames and canceled permission. Demonstrate P09/P11, including opt-in gestures while drawing.
- [ ] **M5.2 Advance one slide.** Add large edge controls and typed next/previous. Validate target and transition for Keynote, PowerPoint and Google Slides; clear only the selected presentation’s annotations once the transition is confirmed. A dispatch with unknown outcome is reported without automatic retry. Show a manual recovery action. Verify P08 while a second display retains notes and its own ink.
- [ ] **M5.3 Finish Quick Connect and alternate paths.** Integrate an independently reviewed six-digit enrollment protocol, expire/limit attempts and verify physical confirmation. Implement automatically selected USB transport only on a proven public route; with Wi-Fi off verify video and ink. For optional Bluetooth assist, bind stale-resistant pointer samples to the established grant, and disable immediately on revocation. Test transitions between routes; report measured cable and Bluetooth behavior separately. Pass P03/P12.
- [ ] **M5.4 Exercise recovery under load.** Script approved loopback/synthetic scenarios for gaps, out-of-order records, receipt expiry, snapshot races, concurrent edits, display sleep, grant expiry and stale media. Repeat on devices including brief iPad backgrounding. Check that a new session never replays physical controls, and Stop works under backpressure.

Acceptance also covers an exactly full snapshot, an oversized local document, a stationary desktop during an ink edit and the active-session idle-sleep policy. Preserve large Mac drawings, identify the blocked projection and allow a smaller/new shared canvas. Withhold a shared fade mode that lacks a matching host-time or safe composited representation.

**Exit and risk:** demonstrate that the right and bottom Quartz edges remain on the approved screen. Give the same process a deck, a notes window and a sheet. Change focus between validation and dispatch. Only an action demonstrably bound to the approved surface can pass, including a release after interruption. Close each parity row or carry an explicitly named blocker into the release decision. An undocumented USB route, unobservable slide result or unavailable gesture blocks the corresponding compatibility claim. Broader call controls and collaborative editing are separate future work.

## M6 — Verify and package

**Owner:** integration lead C with an independent reviewer, D/F for physical evidence, G for signing. **Prerequisites:** M4 and M5 integrated, each gate reviewed. **Files:** `project.yml`, `Package.swift`, app IDs, plists, signing settings, updater configuration and distribution licence resources in each applicable product.

- [ ] Run the full upstream regression suite, shared package tests, protocol fixtures and signed Mac/iPad tests on the minimum and reference platforms. Execute every named sharing, board, performance and parity row. Store consent-safe evidence and identify which OS/app/connection combination each result covers.
- [ ] Use distinct owner-controlled bundle IDs and URL schemes. Disable upstream updates and related upstream signing identities. Audit Xcode archives for both MIT notices, full bundled dependency terms, owned artwork, entitlements, Keychain isolation and accidental media/log retention. Exercise personal installation without requiring internet for use.
- [ ] Verify the chosen Mac Developer ID/notarization route if distributing, and the matching iPad provisioning/TestFlight path. Reinstall on a clean device, pair, present a real test deck and reopen the saved drawing. Provide installation and recovery instructions specific to the tested route.

**Completion:** the independent reviewer has seen device results for LIVE, P01–P13 and scenarios A–G, the known-limits matrix identifies capture modes, the security tests pass and the owner approves release. Until then the upstream build baseline is the available validation result. [Test plan](TEST_PLAN.md) · [Risk owners and experiments](RISKS_AND_OPEN_QUESTIONS.md)
