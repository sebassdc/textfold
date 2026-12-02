# Validate and reinstall the iPhone releases

## Development environment

Use Xcode 27.2 with the iOS 27.2 iPhone Duo simulator runtime. The evaluated host uses Xcode build 27B52. Select that Xcode per command if another developer directory is active. An unsigned simulator build and a device-signed build are separate artifacts.

```sh
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun simctl list devices available
xcrun simctl list devicetypes | rg 'iPhone Duo'
xcrun devicectl list devices
```

In T3 Code, enable **Device hub** and **Agent device access** under Settings → Integrations → Devices. Start a new agent session after enabling them. In that session, list the devices, open the matching Duo in the Device panel and use the returned device-pinned command to operate it. Verify a screenshot after opening the TextFold app. This environment has opened the Duo and returned a live screenshot from the Device panel. Recheck access in each new session. Use the device-bound command for launches, input and screenshots on the shared simulator.

Use the [Duo probe](../../tools/ios-duo-probe/) for the prepared-reader smoke test. It exercises a temporary native host, separate from the product target. For subsequent product tests, run the actual Xcode app scheme and UI test bundle against a specific Duo simulator UDID. Save the xcresult, app build, screenshots and document/notes exports together. Distinguish tests that click DOM controls from XCTest taps and touch gestures.

## Evidence for every feature row

Record the feature ID, fixture and digest, baseline git SHA, candidate git SHA, build number, device and runtime, entry point, user action, expected observation, actual result and evidence path. Record whether a result exercised the desktop app UI, a CLI, the simulator app UI, a physical phone, or an external service. Use an isolated library and disposable accounts or credentials explicitly provided for testing. Preserve failed evidence before reruns.

For each row, record a pass, observed failure, pending test, or platform-specific alternative with evidence and its limitation. Keep setup failures separate from product failures. A source pointer establishes that the feature exists. A mock establishes a local contract. Full parity requires the corresponding user action and resulting state. A test that proves five level controls says nothing about two-finger input, screen readers, performance or PDF page alignment.

| Run | Actions | Passing evidence |
|---|---|---|
| Desktop reference | Exercise Electron with the controlled fixture. Save a note, select a takeaway, traverse its evidence and export. Run CLI or extension separately for features reached that way. | Source quote, stable IDs, exported bytes and screenshots at the recorded revision. |
| Compact and open Duo | Start in compact mode, select a passage, change level, open, partially fold, rotate, close and revisit. Use Simulator posture controls or the physical hinge. | Record the active display/geometry at each step. The same passage, evidence, language, draft and zoom survive. Controls and selection handles remain accessible. |
| Recovery and offline | Turn off connectivity, kill and relaunch, import duplicate/damaged/older documents, interrupt generation and interrupt a save. | Existing notes and attachments remain intact. The reader shows an actionable recovery state. After reconnecting, generation resumes without duplicating replies. |
| Accessibility and scale | Use VoiceOver on-device, large Dynamic Type, Reduce Motion, right-to-left and CJK samples, a long paper, a dense table and equations. | Reading and focus order, selectable source quotations, fallback behavior, memory, frame timing and opening times are recorded per build. |
| Integration | Use the real share sheet, Files picker, Safari permission flow, URL deep link, and the chosen desktop companion or direct model provider. | Output lands in the document library and survives relaunch. Revoked access, unavailable service and cancellation produce recoverable results. |
| Reinstall | Download published artifact and manifest, compare SHA-256, install, launch, import a known paper, write and reopen a note. Repeat from the first-release tag after installing native alongside it. | Build number, commit, note ID, source quote and successful launch are bound to the archived version. |

Physical gates include real touch/hinge continuity, VoiceOver, sustained performance, signing and the installation the tester receives. Signed-in web capture and live account providers need their own acceptance checks. Report pending checks by name.

## Installable, pinned releases

1. Use a dedicated iOS tag such as `ios-web-1.0.0`, then `ios-native-1.0.0`. The repository's `v*` tags trigger desktop and PyPI publishing. Keep the iOS release out of the desktop latest-update path. Target the user’s fork. Register distinct web and native bundle IDs and preserve the original one for reinstalls.
2. Before signing, inspect Xcode’s available development team, device registration, provisioning permissions, chosen distribution route and app capabilities. This Mac has an Apple Development identity. The initial local keychain check found zero Apple Distribution identities. This does not establish App Store Connect or cloud-signing access. Device discovery alone does not establish Developer Mode, trust or provisioning.
3. Prefer a development-signed install on the tester’s registered Duo for the first test if provisioning permits. Use the matching signed app with `xcrun devicectl device install app --device "$DEVICE" "$SIGNED_APP"`. Launch the bundle ID and verify its version and saved data. For a registered-device ad hoc distribution, export a signed IPA with a suitable profile. TestFlight is an optional delivery channel if the team has access. Track provisioning or TestFlight expiry separately from the durable source pin. Apple documents the [distribution options](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases).
4. Archive the tag, full commit SHA, toolchain and dependency locks, simulator app ZIP, fixture package, parity reports, screenshots, signing/export instructions and SHA-256 manifest. Produce an xcarchive plus the appropriate signed device artifact for the actual route. Keep signing identities, credentials, provisioning details and device-specific distribution artifacts in an access-controlled location. Put the device artifact location and renewal method in the tester handoff. Only publish inputs suitable for the fork’s visibility. Build and signing jobs must never include the tester’s library.
5. Verify the released bytes independently from a new download and a clean simulator. Exercise an in-place reinstall on the tester’s phone using the same bundle ID, after backing up test documents. Record install and launch separately. Preserve the app and its source tag while native development proceeds. If signing later expires, rebuild that tag with the recorded toolchain and re-sign for the registered device.

A simulator ZIP is immediately reusable on a compatible Mac. A physical iPhone requires a currently valid provisioning or distribution route. The release handoff must tell the tester exactly which file to use, where to retrieve it, how to reinstall it and when it needs renewal.

The initial desktop reference used TextFold 0.10.58. The focused host checks passed 44 Python and 31 Node tests. The Duo probe passed in the compact viewport at 382 × 678 CSS pixels on runtime build 24B91016s. It activated the five zoom buttons programmatically, compared the restored Full text, and checked KaTeX, Mermaid and overflow. CoreSimulator reported a data migration diagnostic during disposable-device startup on the first verification run. Installation, launch and all reader assertions subsequently succeeded. Re-run the probe at the candidate commit before using its output as release evidence.
