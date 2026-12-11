# Native paired display architecture

Use the Annotate fork as the Mac host, adapt iPad Overlay’s native Pencil input and keep one authoritative annotation document per display on the Mac. A live stream of the selected desktop supplies the iPad background. A temporary stroke appears under the Pencil immediately and is replaced atomically by the Mac-confirmed annotation. The implementation starts after approval.

## Components and dependencies

```mermaid
flowchart LR
  MacInput["AppKit input, shortcuts and intents"] --> Store["Mac display documents and history"]
  IPadInput["UIKit / PencilKit input"] --> Preview["iPad canvas and provisional ink"]
  IPadInput --> Session["Authenticated control session"]
  Session --> Store
  Store --> Windows["Per-display Annotate panels"]
  Store --> Projection["Authorized display projection"]
  Projection --> Session
  Session --> Preview
  Select["Mac display grant and protection policy"] --> Projection
  Select --> Capture["ScreenCaptureKit selected display"]
  Capture --> Gate["Mac privacy check / safe composition"]
  Gate --> Encoder["VideoToolbox H.264"]
  Encoder --> Media["Bound encrypted media connection"]
  Media --> Decoder["iPad decoder and video surface"]
  Decoder --> Preview
  Windows --> Audience["Physical Mac and full-display capture"]
```

| Boundary | Responsibility and source |
| --- | --- |
| Mac application | Keep launch/menu/settings, AppKit panels, local shortcuts and local capture in the Annotate target. Adapt `AppDelegate`, `OverlayWindow`, `OverlayView`, `OverlayDocument` and `AnnotationRenderer`. Centralize document mutation and map input by display. Keep control handlers separate from the drawing methods. [Mac research](research/A-annotate.md) |
| Shared Swift package | Foundation/CoreGraphics values for display geometry, object IDs, sample batches, styles, transactions, allowed projections, wire decoding and deterministic stroke geometry. No AppKit/PencilKit classes, decoder surfaces or Keychain secrets in a serialized document. Both apps depend on the same package. |
| iPad target | SwiftUI shell over UIKit input, Pencil interactions, optional system tool picker, a decoder view and a read-only committed replica. Adapt `PencilCanvas` and discovery presentation. Toolbar, wheel and speculative live input use the same selected tool. [iPad research](research/B-ipad-overlay.md) |
| Mac display/media service | Resolve a granted display against live `NSScreen` and `SCDisplay`. Reuse the own-application exclusion check in `ScreenSampler.contentFilter(displayID:)`. Drive continuous `SCStream` and VideoToolbox on bounded background queues. Keep the screenshot compositor on its existing path. [Streaming research](research/D-streaming.md) |
| Pairing, permissions and OS controls | Network.framework, Keychain and explicit Mac-side grants bind peer, scope, display and session. Cursor/slide dispatch checks an active local grant, application focus and permission. BLE assist, when enabled at parity, carries short-lived pointer positions only. [Security design](SECURITY.md) |

Keep the shared package small enough to test without a window server. The Mac actor owns document mutation, history and presentation-policy changes. Read-only render representations and value copies may leave it. Decoder work, disk writes, service discovery and encodes never run in the stroke input callback. A single Mac host avoids a separately installed overlay, IPC and two copies of history. Five approaches and their exit criteria are recorded in the integration decision. [Integration ADR](DECISIONS/0001-integration-host.md) · [Source map](UPSTREAM_INTEGRATION.md)

## Session and display lifecycle

1. Mac launches as a menu-bar app; Pencil pairing and capture start from an explicit local action. iPad can discover an enabled local service. Pairing establishes durable identity. A separate, visible Mac grant names permitted displays and actions.
2. Mac enumerates active displays, resolves each into a session-local opaque identifier and associates the document with an attachment. Only authorized choices reach the iPad. Names, resolutions and display counts cannot authorize a replacement display.
3. Select one display, cancel unfinished old gestures, invalidate old control/media tickets and reset the decoder. A video-backed surface needs a permitted snapshot plus the first matching keyframe. A generated opaque board becomes ready when its permitted board scene and geometry are installed; the capture service can stay off. The paired iPad may switch among granted displays without changing macOS mirroring.
4. The output panel covers the full assigned screen, is transparent and click-through for remote use, and is ordered without activating the app. Only an explicit local editing action takes key focus. Refit retained panels on display changes. Order an empty passive panel out when feasible. Validate fullscreen, Spaces, status menus, Dock and sheets on hardware. [Overlay and sharing](research/F-overlay-sharing.md)
5. On lost connection, halt capture and release input state. Keep committed annotations on Mac, wipe the iPad preview, and briefly retain preview consent under the 60-second lease. Lock, explicit Stop, revocation, restart or an expired lease ends consent. A detached display loses its grant. Park its document locally. If identity is ambiguous on reattachment or restoration, let the user assign the saved document and authorize the new display.

On macOS 14.0/14.1, use normal Screen Recording authorization and the exact chosen `SCDisplay` with the validated own-app exclusion filter. If a system-picker-only grant cannot prove both source identity and exclusion, stop and present that limitation. An independent, locally initiated standard-permission flow can then be offered. Availability-gate `SCContentFilter.includedDisplays` (15.2+) and `includeMenuBar` (14.2+). Never reconstruct a broader filter from limited picker consent. Test on a Sonoma-compatible Mac in addition to the M4 performance host. [Apple filter sources](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/includeddisplays) · [Menu bar availability](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/includemenubar) · [Sonoma hardware](https://support.apple.com/en-us/105113)

## Drawing, history and geometry

Both local and remote input pass semantic values through begin, append, end or cancel. The adapter snapshots tool and width at begin. Coalesced real points can reach the Mac immediately; predicted points live only on the iPad. Transient gestures have an owner and ID, including separate drafts for simultaneous use of the same pen by Mac and iPad. One successful gesture creates one undoable Mac transaction. The host publishes a monotonic revision and stable object IDs. Remote undo/redo names the observed history head to avoid undoing a different person’s next stroke. Preserve Annotate’s explicit linked multi-display clear as a separate local action. [State research](research/E-annotation-state.md) · [Wire contract](PROTOCOL_SPEC.md)

If the next history step belongs to a linked Mac clear, remote Undo and Redo return `requiresLocalHistory` without exposing any other display. The Mac retains its existing linked action. Check the scope of the inverse transaction before applying it.

P0 retains constant-width ink, with optional pressure carried on actual samples. At parity/advanced stages the same geometry routine interpolates pressure into a filled outline for pen, skips thinning for marker, and handles dots and end caps. Cache derived paths per style/geometry version. Erase against visible swept geometry, including between samples. Shapes, text, selection handles and counters retain upstream paint ordering around covering shapes. Serialize portable style and geometry. AppKit colors, Bézier caches, selection indices and live text fields remain presentation details. Fade and vanishing arrows use host lifetimes. A client never reconstructs redo by drawing a second copy.

Normalized coordinates refer to the upright display’s visible content, with (0,0) at its top left. Let the aspect-fitted iPad content rectangle be `(l,t,w,h)` in points. A contact maps to `u=(x-l)/w, v=(y-t)/h`. For AppKit screen frame `(ox,oy,W,H)`, global position is `(ox+uW, oy+(1-v)H)`. Stroke width is in logical Mac points. Encoded pixel dimensions, content aperture, padding and rotation metadata belong to the video transform. Transform raw orientation to upright exactly once. On geometry change, cancel drafts, reproject committed normalized anchors, hold input until fresh video, and recheck protection. Letterbox bars reject new strokes. [Coordinate examples](research/E-annotation-state.md)

Mac cursor control has its own transform. Use the selected display’s `CGDisplayBounds` with its upper-left global origin and clip the right and bottom endpoints inside that display’s half-open bounds. Do not pass the AppKit panel coordinates to an OS event. Bind control to a locally approved surface and verify the hit target, including sheets, notes and other same-process windows. Use targeted delivery where the public API can preserve that binding through dispatch and original-target release. Mark an unsupported action unavailable if a focus change could retarget it. [Quartz global display bounds](https://developer.apple.com/documentation/coregraphics/cgdisplaybounds%28_%3A%29) · [Control validation](TEST_PLAN.md)

## Video, privacy and convergence

```mermaid
sequenceDiagram
  participant P as iPad
  participant M as Mac authority
  participant V as Mac encoder
  P->>M: Select an approved display
  M-->>P: Geometry, projection snapshot and media grant
  V-->>P: New media epoch, configuration and keyframe
  P->>M: Begin and batch actual samples
  Note over P: Show replaceable local ink at once
  M-->>P: Accepted live samples for other inputs
  P->>M: End gesture
  M-->>P: Committed object ID and document revision
  Note over P: Replace draft in the same display update
```

For ordinary desktop scenes, exclude the entire host app from the iPad capture, include the real cursor according to session preference, and draw each confirmed object once on the iPad. Capture the selected display at a capped aspect-preserving SDR resolution; use hardware H.264 with real-time pacing and no frame reordering. Start at 30 fps, roughly 1080-class, 3–8 Mbit/s on the reference link. Request immediate presentation on the iPad, discard obsolete work and request an IDR after loss or reconfiguration. Downshift rate/resolution when queues grow. A long stall blanks or marks the preview stale and suspends coordinate-sensitive actions. The media socket is separate from reliable ink/control so large frames cannot sit ahead of a pen command in the same TCP stream. Shared radio contention remains measurable. [Media alternatives and benchmarks](research/D-streaming.md)

App-excluding capture can reveal desktop pixels hidden by a Mac redaction, opaque board or cover. The Mac gates **both** media and annotation metadata before sending them. During early milestones any protected or unsupported composition sends a neutral slate, cancels input, and flushes queued frames and projected vectors. At parity a board may be generated from authorized board content alone. For translucent canvases, filled covers and other scenes requiring blending, use a tested Mac-side safe composition; sensitive content and hidden object values stay on the Mac. When sending flattened scene content, identify which layer/revision is baked and retire corresponding local content so highlights remain single strength. Do not combine baked ink with an independent persistent copy. Earlier authorized frames already received by a peer cannot be recalled. [Capture and disclosure ADR](DECISIONS/0003-stream-and-protection.md)

For a flattened scene, exclude all in-progress gestures from the encode. Each frame identifies its baked document revision. The iPad drops provisional ink at presentation of the first frame containing that commit. For object editing the Mac hit-tests the authorized visible region at the presented revision and issues a short-lived selection handle. Covered objects are indistinguishable from empty space. Return only the eligible visible selection geometry, without disclosing hidden IDs, text or undo contents.

On a static slide, ScreenCaptureKit may have no new desktop frame when a presenter draws or erases. Wake the compositor from document, appearance and protection changes as well as from capture. Reuse a base frame only while its display, authorization, geometry and protection epoch still match. The tablet edits only its display's explicitly shared canvas. The existing global Mac board and local privacy covers stay Mac-controlled. A remote erase, clear, inverse transaction or opacity change cannot lift them. [Existing board implementation](https://github.com/epilande/Annotate/blob/02108099591bd70ca12f440e7fa54b6c2eda90c8/Annotate/BoardManager.swift#L20-L55)

Third-party display sharing captures the physical Mac presentation independently of the private iPad capture filter. Single-window and browser-tab sources often omit separate overlay windows. Publish only the source modes actually verified with a receiver or output recording. [Compatibility matrix](TEST_PLAN.md)

## Failure recovery and persistence

The host rejects stale geometry, expired grants, gaps in durable sequence and replayed OS controls. An interrupted draft is cancelled. An uncertain commit is reconciled by ID or snapshot. Resume with a snapshot at a known revision followed by contiguous deltas, with a fresh decoder configuration before exposing input. A mismatched major version produces a local compatibility prompt. Retain source attribution, signed identity and protocol fixture tests across upstream upgrades. [Wire contract](PROTOCOL_SPEC.md) · [Implementation plan](IMPLEMENTATION_PLAN.md)

The parity build autosaves logical annotations atomically on the Mac, with a schema version and locally confirmed display association. Restore through the same reducer, then publish a new authorized snapshot. Exclude screen pixels, redaction sample images, pairing material, undoable control actions and temporary pointer positions. Provide a visible Forget Drawing action and test crash recovery, older schema migration and ambiguous monitor identity. [Product priorities](PRODUCT_SPEC.md) · [Risks and open questions](RISKS_AND_OPEN_QUESTIONS.md)
