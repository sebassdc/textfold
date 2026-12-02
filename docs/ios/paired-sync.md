# Sync a desktop library with an iPhone

Open the sync-enabled desktop build and the native iPhone app on the same private network. In the desktop library choose **Connect iPhone**, enable sync, select the papers to share, and show a new pairing code. On iPhone choose **Settings → Desktop sync → Connect desktop** and scan the code. The sheet also accepts the desktop's copied pairing code. Accept the local network permission on iPhone when prompted.

Return to the iPhone library to sync edits or use **Settings → Desktop sync → Sync now**. Downloaded documents remain readable offline. The desktop app needs to be running with sync enabled for transfers. After restarting the desktop app, enable sync again. A change of desktop IP address may require pairing again. Use the desktop pairing controls to revoke a phone.

The phone verifies the desktop certificate against the QR fingerprint before sending its one-time ticket. It saves its revocable credential in Keychain. Updates reuse the existing document entry and reading position. Unchanged papers skip the download. A changed paper currently transfers its full bundle, including cached attachments. Annotations merge by ID. Concurrent edits to the same note retain a separate iPhone copy.

The sync-enabled development build was exercised with a synthetic desktop library. The iPhone Duo simulator paired using the code-entry route, downloaded *River survey field notes*, created a passage note, and returned it to the desktop's stored notes on leaving the reader. Physical camera pairing, cross-device reading positions, and remote AI jobs are outside this verification. [Protocol](sync-backend-contract.md)
