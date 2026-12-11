# ADR 1 — Keep Annotate as the Mac host

**Proposed for approval, December 11, 2026.** The chosen fork has a tested AppKit overlay, UUID-bearing annotations, screenshot support, shortcuts and per-display behavior. The native iPad donor supplies real Pencil input but its Mac target draws into one movable region and its peers maintain different histories. Both alternatives need new video, authentication and session state. [Annotated source comparison](../research/C-integration.md)

| Strategy | Benefit | Cost or use |
| --- | --- | --- |
| 1. Annotate host and native donor iPad | Retains the largest body of Mac behavior and regression tests. | Extract the semantic commit path from the window; adapt the tablet input. Recommended shipping structure. |
| 2. iPad Overlay host | Fast reproduction of its single-region demo. | Rebuild AppKit tools, document ownership, multi-display lifecycle, capture and regression coverage. Reconsider if the product becomes primarily an ink receiver. |
| 3. Extract both into a new application | Clean cross-platform model from the start. | Transfers both UI lifecycles and makes upstream updates harder. Extract only proven common geometry, commands and wire values initially. |
| 4. Keep both Mac processes | Superficial isolation of upstream repositories. | Requires an IPC contract, process discovery, distinct permissions, two lifecycles and recovery rules. Profile queue separation before proposing a media helper. |
| 5. Minimal compatibility bridge | Cheap, reversible proof that two input sources share a document and one undo step. | Use in-memory fixtures first; a production compatibility listener would reintroduce the donor’s trust and state assumptions. |

**Decision.** Do 5 as an experiment, adopt 1 if direct local/remote transactions preserve local editing, linked clear and click-through. Use one iPad target and one shared Swift package in the fork. Stop and reassess 3 if the spike cannot pass single-history, concurrent-input and renderer parity tests without duplicating editable state. Capture and signing gates apply to every strategy. The independent comparison covers complexity, maintainability, upstream churn, duplication, performance, tests, fidelity, coupling and distribution. [Integration matrix](../research/C-integration.md) · [Source inventory](../UPSTREAM_INTEGRATION.md)
