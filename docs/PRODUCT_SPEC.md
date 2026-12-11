# Product specification

**Decision requested:** approve planning for a native iPad annotation surface with Padmote feature parity and a live view of the selected Mac display. The user should be able to read a figure on the iPad, mark a particular data point, and see the same mark on the Mac and in a full-display presentation. The Mac’s mouse and keyboard remain available to the presenter.

## People and workflows

| Workflow | Expected outcome |
| --- | --- |
| First session | Launch the Mac menu-bar app and the native iPad app. Discover a nearby Mac offline, pair with physical confirmation, authorize named displays on the Mac and choose one on the iPad. Start capture after the user agrees. |
| Annotate a lecture or demonstration | The iPad shows the selected display’s moving content. Draw with Pencil or touch. The Mac’s passive overlay accepts direct remote annotation commands while the frontmost app retains focus. Switch to a different approved display from the iPad. |
| Present a deck | Draw circles, arrows and highlights. Use a temporary laser. In an explicitly enabled presentation session, use side arrows to advance or go back and begin the new slide clean. Keep presenter notes on their own display. |
| Operate the Mac | In Cursor mode, point, click and drag within the granted display using the approved Mac controls. Show the active Mac target. Return to Draw in one action. Navigate on iPad operates its local interface. |
| Share or record | Select the whole annotated display in the meeting or recorder. A receiving participant or recording confirms the result. Tell the user which display is active and how to check it. |
| Recover | Drop Wi-Fi mid-stroke. Preserve committed Mac ink. Blank sensitive content and cancel unfinished input on the iPad. Reconnect to the same authorized session or request a new grant. Restore the last valid display, document and tool without duplicate edits. |

## Priorities and release criteria

| Delivery | Requirements | Acceptance |
| --- | --- | --- |
| P0 live-preview milestone | Native Mac + iPad, offline Wi-Fi discovery, secure pairing, host consent and revocation, any active authorized display, live preview, aligned freehand ink, color and width, object eraser, per-display undo/redo and clear, persistent click-through Mac ink and disconnect recovery. | On an M4 and physical iPad, pass LIVE and scenarios B–F below plus a full-display receiver test. A static background or an ink-only receiver does not satisfy LIVE. |
| Functional parity release | All thirteen P01–P13 scorecard rows, including user-selectable canvas patterns, editable palette and wheel, laser/vanishing arrow, filled shapes, guides, mirrored tools, finger/Pencil modes, cursor and presentation controls, six-digit onboarding, cable, optional Bluetooth assist and document autosave. | Every row has a pass record with OS/app versions and hardware. Label any unresolved item as a release gap. Full-display tests must pass on each named supported receiver path. |
| Additional advanced annotation | Pressure-aware freehand, text, general fade, black/white boards, synchronized tools, keyboard shortcuts and annotated screenshots. Preserve Annotate’s local editing features. Add Pencil squeeze on compatible hardware after double-tap/hover parity. | Match stored shapes, geometry and paint order against golden fixtures. Existing Mac features retain their tested input paths and capture behavior. |
| Later options | Peer-to-peer Wi-Fi without a router, arbitrary preview regions, annotation export interchange, extra iPads/collaboration, call controls and a composited source for window-only sharing. | Each requires its own design and evidence. Ordinary USB and the scoped cursor/slide features are in the functional parity release. |

## Platform and operating constraints

The owner selected the M4 Mac and A16 iPad as the primary feasibility pair. The attached devices report macOS 26.7.3 and iPadOS 26.6.1. Compatibility claims for older systems require their own evidence. [Physical run and results](research/M0-device-feasibility.md)

- Recommend macOS 14+ on Apple silicon and iPadOS 17+. M4 is the reference performance host. The installed Padmote Host also ships an Intel slice. Preserve the existing Mac build’s architecture support where practical. Qualifying Intel capture, encoding and controls requires a separate hardware run and an owner decision on release coverage. The iPad donor’s iPadOS 18 tool-picker calls need a 17-compatible toolbar/picker path. [Build baseline](research/BASELINE.md) · [Installed host architectures](research/PADMOTE_HOST.md) · [Apple PencilKit changes](https://developer.apple.com/videos/play/wwdc2024/10214/) · [Competitor floors](https://padmote.com/support)
- Primary usage is local, offline and account-free. One active iPad and one live display stream per Mac. A grant may include several named displays. Slides, keys, capture grants and the identity of other monitors belong to the Mac user.
- After reconnect, re-use a preview grant only on the same unlocked host, peer, display and valid geometry within 60 seconds. End capture immediately on loss. Restoring disk-saved annotation vectors after a restart requires fresh authorization. Screen frames, captured redaction samples and desktop thumbnails are excluded from autosave. Classification and deletion controls are in the security spec.
- Targets on the reference LAN are P95 ≤25 ms Pencil-to-iPad ink, ≤50 ms Pencil-to-Mac, ≤100 ms Mac-to-iPad video and ≤3 s recovery after LAN reachability. Start with 1080-class SDR at 30 fps. Bandwidth, energy, thermal and degraded-link targets have explicit measurement protocols. None have been measured for the proposed product. [Benchmark design](research/D-streaming.md) · [Test plan](TEST_PLAN.md)
- Initial distribution is personal Xcode installation, followed by a separately signed Mac host and a provisioned iPad build. Scope of local control and Mac sandbox compatibility require a signed feasibility test. Ordinary ink and preview require no Accessibility grant. [Security and distribution](SECURITY.md)

## Sign-off scenarios

| ID | Demonstration and observable pass |
| --- | --- |
| A Academic presentation | A slide or PDF shared as a full display through Zoom shows precisely one circle and a translucent highlight to a receiver on a second device. The presenter can find the target while looking only at the iPad. |
| B Software demonstration | The presenter types, clicks and scrolls in a browser, editor or RStudio while ink remains visible. Remote ink never steals keyboard focus. |
| C Three-display workstation | Cycle between the built-in and two independent external displays. Distinct colors and histories survive switching. No reconfiguration of macOS display settings is necessary. |
| D Interrupted presentation | Disconnect at begin, mid-stroke, after commit/before acknowledgment and while dragging. Previously committed ink remains. An unfinished stroke disappears, an acknowledged or ambiguous commit occurs at most once, and any held mouse button is released. |
| E Placement | On mixed-DPI and rotated displays target four corners, edges and the center. The mathematical transform round-trips within one logical point. Hardware results meet the separate physical tolerance. |
| F Private display | An unknown or revoked device receives no stream, annotation data, display inventory or input access. A paired device can see only its granted display choices. Stopping clears both channels and the iPad preview. |
| G Functional parity | Complete the Padmote scorecard on compatible hardware, with independent results for the unsupported-app and permission-denied paths. [Parity scorecard](PADMOTE_PARITY.md) |

General remote desktop, shell access, arbitrary keyboard forwarding, cloud collaboration, non-Apple platforms, payment infrastructure and changes to macOS display management are outside this release. An external application can record the screen independently. Compatibility claims must identify the exact capture source and mode that passed. [UX specification](UX_SPEC.md) · [Architecture](ARCHITECTURE.md)
