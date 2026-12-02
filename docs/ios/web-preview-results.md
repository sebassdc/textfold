# iPhone web preview parity results

The first installable web preview is `ios-web-0.1.0-preview.1` at `d3f0fc10d0799af7a31831fb4854129a8a69f2f9`. Both Release manifests name this commit, bundle ID `app.textfold.web`, version 0.1.0 build 1, iOS 17 minimum and SDK 27.2. The saved simulator ZIP and the signed device archive matched their respective SHA-256 manifests. A saved physical install log reports `app.textfold.web` installed. The launch attempt was denied because the phone was locked, so physical runtime acceptance is open. [Installation guide](install.md)

## Feature row counts

The [reader matrix](reader-matrix.md) contains R01–R60 and the [engine matrix](engine-matrix.md) contains E01–E15. A partial row has specific evidence at its own layer. A completed row requires the entire acceptance scenario, including its fixture variants. A row can appear in several layers. Counts within each row of this table total 75.

| Evidence layer | Partial reader | Partial engine | Partial total | Complete | No qualifying evidence |
|---|---:|---:|---:|---:|---:|
| Installed TextFold 0.10.58 baseline | 37 | 9 | 46 | 0 | 29 |
| Pre-tag development simulator UI | 11 | 1 | 12 | 0 | 63 |
| Tagged web source and host wiring | 39 | 10 | 49 | 0 | 26 |
| macOS component tests from the tag | 23 | 12 | 35 | 0 | 40 |
| Tagged web app runtime | 3 | 1 | 4 | 0 | 71 |
| Separate native app runtime | 0 | 0 | 0 | 0 | 75 |

The desktop harness supplied observed portions of 46 rows across the installed Electron renderer, its sidecar and its bundled CLI. Its prepared model-shaped layers establish display and source-evidence behavior. The XLSX stored HTML preserves table cells the public JSON omits. The PDF conversion preserved bytes but interleaved columns and omitted some source text. The macOS Swift checks use different fixtures, so the two PDF results cannot establish comparative quality. [Desktop baseline](desktop-baseline.md) · [Per-row desktop evidence](../../tools/ios-parity/evidence/results.json)

## Downloaded preview on the Duo simulator

The published simulator ZIP passed manifest verification and installed over the existing app. After relaunch the prior imported paper and bookmark remained available. From Choose Files, the tester imported a real desktop transfer folder for “River survey field notes”. The reader exposed its six annotations, and the native Source pane exposed both pages of its PDF including the rotated page. Rotating the half-open Duo to laptop posture exposed the native Notes pane. The tester added a whole-document note through the UI and invoked Desktop Annotation Edits. The share-sheet payload contained the new note ID, text and desktop revision. The desktop importer applied the change to the original isolated fixture library. A copy with a different revision rejected it. The return leg used the share-sheet payload extracted from the simulator. Completion of the final system Save to Files dialog remains unverified.

This supplies partial tagged runtime evidence for R15 (original PDF), R22 (note creation), R41 (folder import) and E11 (notes interchange). A cold clean install, PDF-to-passage synchronization, overlapping selections and complete mixed-file scenarios remain open.

## Saved development UI

The saved `web-product-development` run predates the tag. Its nine `screen.png` files match the hashes in `results.json`. The paired `accessibility.txt` files identify TextFold and the reader instance, with XCTest fallback where simulator accessibility snapshots were unavailable. Screenshots show the bundled **Reading the River** example in all nine combinations.

| Simulator posture | Portrait | Landscape left and right |
|---|---|---|
| Closed | Single reader, 466 × 678 capture | Single reader, 678 × 466 captures |
| Half-open | Reader and Notes, 669 × 951 capture | Reader and Source side by side, 951 × 669 captures |
| Open | Reader and Source stacked, 669 × 951 capture | Reader and Source side by side, 951 × 669 captures |

The visible labels cover Full, Brief, Key, Takeaway and Topic, and accessibility lists **Zoom level**. The captures show Full, the example’s headings and a seeded highlight. Level changes, pinch reversal, Find activation and VoiceOver traversal remain open. The Source panels in those captures show document metadata. PDF drawing and source synchronization need their own fixture.

`paste-import.txt` and `paste-reopened.txt` show **Shared text** with the original filename and both synthetic source sentences in the reading view. `bookmarks-reopened.txt` shows a Bookmarks cell bearing the first passage. This records the pasted item and bookmark on reopen. A cold relaunch, exact position restoration, bookmark activation and protection against opening a same-title document remain open. The nine foreground images are posture snapshots. Continuity of selection, scroll and focus across transitions remains open.

## Component and host boundaries

The pinned [Xcode project spec](../../ios/project.yml) embeds the Share and Safari targets, compiles the app-group inbox host and links Import, DuoLayout and Transfer into TextFoldWeb. The app imports prepared HTML or supported local sources, owns web storage, handles URLs and share-sheet exports, and can show a retained PDF with PDFKit. The tagged page runs in standalone mode and strips PDF.js and embedded PDF bytes. PDFKit has no reader-to-page synchronization bridge. The app shares the retained PDF through **Original File**, separately from Interactive HTML. The desktop source fidelity report depends on the desktop comparison endpoint. [Host code](../../ios/WebApp/App/) · [Reader packaging](../../ios/WebApp/bundle-reader.sh)

The tag contains Annotations, Intelligence and Zotero packages outside the web target's dependency graph. Package behavior can qualify a component row. Native UI integration, real model calls, account access and the separate native app remain open. The bundled **Ask the whole text** label is visible in the development capture. A working model provider remains unverified. [Annotations](../../ios/Annotations/) · [Intelligence](../../ios/Intelligence/) · [Zotero](../../ios/Zotero/)

The independent macOS checks ran Swift package suites for Import, DuoLayout, Transfer, Extensions, Annotations, Intelligence and Zotero, the capture JavaScript suite, and the Library store harness. Import exercised PDFKit/Vision on macOS, including two-column ordering and a synthetic scan. Capture used a fake browser environment. Intelligence and Zotero used fake providers or transports, and the opt-in Apple model test was skipped. Transfer copied a real two-document export made by the tagged desktop CLI in a scratch library. The Library harness exercised five storage scenarios and byte-preserved a production-format example export. The checked-in app-hosted WebKit tests have assertions for programmatic level changes, math, Mermaid, HTML reopen and note messages. Those app-hosted tests remain unrun in this reconciliation, which used saved UI evidence. [Package tests](../../ios/) · [WebKit tests](../../ios/WebApp/Tests/ReaderTests.swift)

## Remaining acceptance runs

Use the fixtures and row-specific criteria in both matrices. Record the app bundle, exact commit and build, fixture hash, OS, device, actions and outcome for each run. Use the prepared desktop export for display comparisons and the original files for conversion comparisons.

1. **Tagged builds and interaction, R01–R13, R17–R18, R43, R55, R57–R58.** Install the pinned simulator artifact, then launch the signed source on an unlocked phone. Import the desktop paper with networking disabled. Tap all levels, use hardware keys, reverse a pinch anchored on a named word and expand one paragraph at Key. Search for an omitted Full word and step through matches. Use the rich fixture to open the source report, step through relation and equation targets, pan the figure and overflow table, and compare touch behavior with the desktop reference. The source report needs a host data path before it can pass. Open the bookmarked passage after force quit. Repeat mid-action through closed, half-open and open in both landscape directions and portrait, plus a conventional iPhone. Record paragraph, level and focus before and after with VoiceOver enabled. Run a real upgrade over an earlier build when one exists.
2. **Originals, intake and conversions, R14–R16, R19–R21, R40–R41, R47, R52, E01–E07.** Import the prepared PDF, original two-column PDF, rotated page, locked PDF and a skewed scan. Compare retained bytes, extraction order, footnotes, source match and missing-match behavior. Tap a PDF passage and follow the prepared reader passage back to the page. A visible PDF alone covers display. In Files, select supported and unsupported items together, then cancel and retry. Compare local Markdown with a relative image, wide CSV and Office/EPUB/MHTML cases against desktop assembled blocks. Run public-link and source-specific fallback fixtures independently.
3. **Notes, library, export and links, R22–R39, R42–R46, R53, R56, E11, E13.** Long-press a known passage, save an overlapping highlight and note, edit the draft, background, force quit and reopen. Compare stable IDs, exact quote, tokens and mark shades across English and German. Export HTML, PDF, Markdown and notes variants, then open each in a receiving app or Files. Inspect wide-table PDF pagination and original availability. Import a two-document bundle from Files, return one edit and replay it after a desktop revision change. Expect a conflict with the prior desktop notes intact. Open valid, stale and malformed URLs from an actual external app while TextFold is closed, warm and active. Exercise library search, rename, trash and restore with a same-title control and compare retained originals and bookmarks.
4. **Provisioned and separate-host workflows, R26–R31, R48–R51, R54, R59–R60, E02–E04, E08–E15.** Enable both extensions on a provisioned build. Capture a permitted synthetic signed-in Safari page with rendered math and frames, compare with URL-only import, then reopen the app offline. Test denied permission, duplicate share, Files fallback and retry. Once exposed in an app, cancel generation after two sections and reopen to resume only missing work. Exercise unavailable and throttled providers with existing layers intact. Verify Zotero personal/group browsing, attachment association and revoked access with an authorized test account. Exercise Obsidian, terminals, App Intents, WebMCP and any paired desktop through each actual host before recording support.
