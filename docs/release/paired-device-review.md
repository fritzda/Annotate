# Paired-device security review

The review covered the Mac host and iPad client from discovery through enrollment, display authorization, transport changes, reconnect and revocation. The normal build supports one remembered peer. Sharing requires a local display selection, Screen Recording permission and an unlocked Mac session.

| Finding | Release behavior |
| --- | --- |
| An inbound enrollment request could start the pairing UI before the owner chose Pair. | An unpaired Mac starts with its setup listeners closed. **Pair an iPad** opens the selected setup routes for 90 seconds. The iPad owner opens Connect and selects the advertised Mac. The deadline also governs code comparison, local approval and storing the key. Cancel, closing the window and locking the Mac close enrollment. |
| Discovery advertised the Mac’s local name. Opening messages also carried personal device names. | The setup advertisement uses **Annotate Mac** and a random instance. Enrolling devices use generic labels. A remembered peer recognizes a tag derived from its key and the current instance, then uses its locally stored name. New enrollment, revocation and restarting discovery after a lock rotate the instance. |
| A normal share wrote its initial bearer invitation to disk. The iPad could import the development file before choosing a remembered Mac. | A normal display grant is bound to the selected stored peer. The listener waits for its authenticated setup request before issuing an invitation. Route handoffs use the existing authenticated link. The normal host requires its local Share control. The optional file bridge requires the development build condition and a separate launch opt-in on each end. The unattended startup shortcut exists only in development builds. |
| An interrupted initial handshake could consume a paired invitation before the peer proved possession. | A paired client can retry within the original deadline. A successful handshake replaces that invitation with a fresh session credential. Forget stops the active share, closes setup connections and invalidates its discovery identity. |
| Automatic reconnect could leave unnecessary discovery services active and switch away from a healthy connection too early. | A healthy USB connection closes Wi-Fi and Bluetooth setup discovery. A healthy Wi-Fi connection keeps USB upgrade discovery available and suspends Bluetooth discovery. When the active route fails, permitted discovery resumes. A replacement must authenticate as the remembered peer and receive its own session credential before the existing connection drains its final ink. Explicit Stop ends the share even during a switch. |
| Diagnostic files inherited default file modes. | The Mac verifies ownership of its cache directory and restricts it to mode 0700. It atomically replaces diagnostic files with mode 0600 files. Diagnostics include counters, dimensions, status text and handshake outcomes. Raw tokens, pins, keys and screen pixels are absent from the diagnostic schema. |

## Verification

The tests use synthetic records and display data. The protocol vectors cover matching and mismatched identities, a fresh challenge, revocation, the enrollment deadline and cancellation. The Mac fixture uses an in-memory peer store and a loopback substitute for the USB endpoint. The pinned TLS fixture interrupts a legitimate initial connection, retries with the original offer, then authenticates again after its resume ticket expires. The cache fixture checks file and directory modes on disk, including replacement of an existing report. [Pairing privacy checks](../../LivePreview/Tests/PairPrivacyChecks.swift) · [Direct pairing checks](../../LivePreview/Tests/DirectPairingChecks.swift) · [TLS pairing checks](../../LivePreview/Tests/PairingChecks.swift)

The routing fixtures exercise a failed candidate, an interrupted switch, Stop during handoff, and preservation of ink on the chosen display. The Mac pairing dialog also checks the remembered identity again when the user confirms Forget. [Automatic route checks](../../LivePreview/Tests/AutomaticRouteChecks.swift) · [Route handoff checks](../../LivePreview/Tests/RouteHandoffChecks.swift)

The signed Mac and A16 iPad retained their pairing after an in-place update. A normal share authenticated on USB, switched to Bluetooth, and returned to USB. At each checkpoint, the Mac cache had no invitation file and the status report had mode 0600.

On the signed build at [7bcbb39](https://github.com/fritzda/Annotate/commit/7bcbb3935c82d03d1acdc6979d466e25861f44dd), the tester operated the PowerPoint slide arrows and Mac cursor from the paired A16 iPad. Both worked while PowerPoint was in front. The tester stayed on the iPad throughout and did not need to reopen the Mac sharing window to approve either control.

### PowerPoint slide clearing

The M4 Mac and A16 iPad shared the selected display over USB. In Presentation mode, the tester drew on slide 1, tapped the iPad’s forward arrow, drew on slide 2, and tapped the back arrow. Both screens cleared automatically on each slide change. The Mac recorded the mark count rising from zero to one and returning to zero twice while the share stayed live. The signed Mac ran the corrected slide reader at [d7db72a](https://github.com/fritzda/Annotate/commit/d7db72a99956cd25c270f02466f49d12e9c4d46b).

## What remains visible

A nearby observer can detect the generic service on enabled discovery media and correlate it while the current instance is active. Bonjour, Bluetooth and the local network may expose operating-system identifiers independently of Annotate. A compromised or unlocked authorized endpoint can access what the user shares. The review did not independently audit the operating system or certify third-party endpoint security.
