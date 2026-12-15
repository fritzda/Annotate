# Paired-device security review

The review covered the Mac host and iPad client from discovery through enrollment, display authorization, transport changes, reconnect and revocation. The normal build supports one remembered peer. Sharing requires a local display selection, Screen Recording permission and an unlocked Mac session.

| Finding | Release behavior |
| --- | --- |
| An inbound enrollment request could start the pairing UI before the owner chose Pair. | An unpaired Mac starts with its setup listeners closed. **Pair an iPad** opens the selected setup routes for 90 seconds. The iPad owner opens Connect and selects the advertised Mac. The deadline also governs code comparison, local approval and storing the key. Cancel, closing the window and locking the Mac close enrollment. |
| Discovery advertised the Mac’s local name. Opening messages also carried personal device names. | The setup advertisement uses **Annotate Mac** and a random instance. Enrolling devices use generic labels. A remembered peer recognizes a tag derived from its key and the current instance, then uses its locally stored name. New enrollment, revocation and restarting discovery after a lock rotate the instance. |
| A normal share wrote its initial bearer invitation to disk. The iPad could import the development file before choosing a remembered Mac. | A normal display grant is bound to the selected stored peer. The listener waits for its authenticated setup request before issuing an invitation. Route handoffs use the existing authenticated link. The normal host requires its local Share control. The optional file bridge requires the development build condition and a separate launch opt-in on each end. The unattended startup shortcut exists only in development builds. |
| An interrupted initial handshake could consume a paired invitation before the peer proved possession. | A paired client can retry within the original deadline. A successful handshake replaces that invitation with a fresh session credential. Forget stops the active share, closes setup connections and invalidates its discovery identity. |
| Diagnostic files inherited default file modes. | The Mac verifies ownership of its cache directory and restricts it to mode 0700. It atomically replaces diagnostic files with mode 0600 files. Diagnostics include counters, dimensions, status text and handshake outcomes. Raw tokens, pins, keys and screen pixels are absent from the diagnostic schema. |

## Verification

The tests use synthetic records and display data. The protocol vectors cover matching and mismatched identities, a fresh challenge, revocation, the enrollment deadline and cancellation. The Mac fixture uses an in-memory peer store and a loopback substitute for the USB endpoint. The pinned TLS fixture interrupts a legitimate initial connection, retries with the original offer, then authenticates again after its resume ticket expires. The cache fixture checks file and directory modes on disk, including replacement of an existing report. [Pairing privacy checks](../../LivePreview/Tests/PairPrivacyChecks.swift) · [Direct pairing checks](../../LivePreview/Tests/DirectPairingChecks.swift) · [TLS pairing checks](../../LivePreview/Tests/PairingChecks.swift)

## What remains visible

A nearby observer can detect the generic service on enabled discovery media and correlate it while the current instance is active. Bonjour, Bluetooth and the local network may expose operating-system identifiers independently of Annotate. A compromised or unlocked authorized endpoint can access what the user shares. The review did not independently audit the operating system or certify third-party endpoint security.
