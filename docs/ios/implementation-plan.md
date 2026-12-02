# TextFold for iPhone and iPhone Duo

## Release brief

Ship two independently installable apps. First ship the existing web reader in a SwiftUI app. Pin that release so a tester can reinstall it throughout the native rewrite. Immediately after pinning and verifying a working simulator release, begin a second app that implements the reader, document engine and application flows in Swift. Its interface uses SwiftUI and native Apple frameworks.

**Existing pattern.** TextFold already separates document preparation, detached document storage and rendering. Use the assembled document, source materials, attachments and notes as the interchange boundary. The public five-level JSON projection loses tables, tokens and other rendering data. See the [storage contract](../document-storage.md), [format](../format.md), [notes anchors](../notes-format.md) and [desktop architecture](../../desktop/README.md).

| Gate | Deliverable | Evidence that opens the next gate |
|---|---|---|
| Desktop reference | Feature matrices, reference corpus, expected outputs | Each row has a reproducible action, an expected observable result and baseline evidence or an explicit open item. |
| Web-reader parity | Installable SwiftUI host, existing web reader, document preparation and integrations | Desktop and Duo results reconciled for every row. All supported flows pass through the app. Platform-specific equivalents have named evidence. Unresolved functional gaps keep parity open. |
| Pinned iPhone release | Versioned remote release, source, simulator artifact, device install path and evidence manifest | Retrieve from the remote, verify hashes, install the archived build on a clean simulator, and reopen a persisted annotation. Track installation and launch on the physical Duo separately. |
| Native parity | Independently installable SwiftUI implementation, Swift document and generation engine | Repeat the same corpus and tests against all three apps. Check the native release’s dependency graph and run disconnected with its companion unavailable. |
| Native release | Second pinned release, migration/export instructions, verified rollback | Reinstall the original web release, open the same exported paper, and compare notes and evidence against the native app. |

### Release order

```mermaid
flowchart LR
  D[Desktop reference] -->|fixtures and expected results| W[Web reader on Duo]
  W -->|working build and simulator reinstall| R[Pinned web release]
  R -->|same corpus and independent bundle ID| S[SwiftUI and Swift engine]
  S -->|three-way parity and reinstall| N[Pinned native release]
```

### Document flow

```mermaid
flowchart LR
  I[Files, Share or Safari] -->|source bytes| E[Document preparation]
  E -->|revisioned document and assets| L[Local library]
  L -->|stable units and language layers| W[Web reader, release one]
  L -->|same contract| S[SwiftUI reader, release two]
  W -->|anchored edits| A[Notes and reading position]
  S -->|anchored edits| A
  A -->|revision-checked save| L
```

The two app installations have separate containers. The diagram describes the common data contract. Exchange files explicitly for A/B tests. A newer installation must never migrate the comparison copy in place.

## Work packages and ownership

1. **Baseline and fixtures.** The desktop verification worker inventories the [reader and library](reader-matrix.md) and the [engine and integrations](engine-matrix.md). Capture the actual Electron flow as well as Python and JS contract tests. Build redistributable fixtures with a multilingual paragraph, inline and display math, a diagram, tables, images, notes on a generated line, and a translated note. Add a long paper, selectable two-column PDF, scan, Office files, and a scripted page behind a test login. Include damaged, duplicate and old documents. Freeze the input bytes, expected source IDs and evidence in a fixture manifest. Keep personal papers and credentials outside released fixtures.
2. **Web app foundation.** One worker owns SwiftUI navigation, Files/Share intake, library, scene restoration and a repeatable Xcode project with app, test and extension targets. Another owns the desktop package writer and Swift reader of the package. Agree on manifest version, supported versions, revisions, relative asset names, digests, atomic writes and preservation of unknown files. Reject invalid paths and incomplete archives before changing the library. Importing the same revision twice preserves notes. Test interrupted imports, subsequent revisions, stale writes and export back to desktop. Use a distinct bundle identifier for each app at the start.
3. **Web reader and services.** Load app-bundled reader code against local document data. Keep imported content separate from privileged navigation or native callbacks. Implement typed commands for note edits, selection, open-original, generation and export. Deduplicate writes and flush drafts across scene changes. Restore unit, sentence, zoom, language and draft. Route the existing reader’s API calls to local storage and documented providers. For preparation still done on desktop, design an optional authenticated companion with pairing, per-document permissions, reconnectable jobs, cancellation and cached progress. Never expose the current loopback-only server directly. Track every companion dependency in the matrix. Precomputed pages alone do not satisfy generation, editing or import acceptance.
4. **Duo layout and compatibility.** Use one passage view in compact width and an optional source/evidence pane on the inner display. SwiftUI ArrangementView and reserved regions govern placement. Keep the reader’s chosen zoom as the device changes pose. Replace desktop-only hover and keyboard paths with accessible touch controls. Build iOS equivalents for live Safari capture, document sharing, external links and annotation export. Validate original PDF alignment, selection crossing math, deep links, typing with the keyboard visible, and VoiceOver order. Track desktop-specific process discovery and terminal plugins as external integrations. Document both the phone path and its limits.
5. **Freeze and distribute release one.** Follow the [release procedure](release-and-validation.md). Preserve the exact app, project and input fixtures. Record per-row results, pairing/offline requirements, build settings and known platform limitations. A development snapshot may be installed earlier. Only a remotely retrieved and successfully installed build passes the release gate.
6. **SwiftUI rendering.** Start on the next branch from the pinned source. Keep the installed web app as an oracle. First render a single real section with a cited takeaway, formula, table and a saved note. Then add all five levels, continuous semantic zoom with stable word identity, section map, original/brief provenance, search, selections, relation links, accessibility, translation and evidence panes. Use native text layout where SwiftUI needs finer selection or shaping. Implement native math and diagram layout, PDFKit original pages and native editing/export. Match reference content, anchors and transition behavior. Test on long documents under memory pressure. Have an independent worker audit the shipping reader for WKWebView/JS rendering dependencies.
7. **Swift engine and integrations.** Port source-by-source against the corpus. Implement parsing, normalized block/token identity, assets, section and sentence splitting, OCR and page coordinates, then the deterministic no-model ladder. Add validated model output, evidence mapping, cancellation, resume, translations, citations and conversation persistence. Test with recorded provider responses before live credentialed cases. Use Swift networking and Keychain for direct provider access. External models and sites remain external services. The native app owns its parsing, orchestration, storage and rendering. Native Safari capture can use Safari’s page scripting boundary to acquire the DOM. That script must not render the reader or implement the core engine. Keep desktop accounts and terminal plugins as explicitly paired integrations. No native parity sign-off while core work silently requires the phase-one host or Python.
8. **Compatibility and cutover.** Execute the entire matrix against both installed iOS releases on the same runtime and corpus. Compare exported notes, source quotations, evidence indices, language and revision handling against desktop. Open legacy documents and unknown fields. Measure cold open, zoom responsiveness, peak memory and whole-paper generation against the pinned web release on the same device and fixture. Report distributions and observed regression sources. Run the physical checks and archive the native release separately. The web tag, artifacts and rebuild procedure remain available.

## How agents can work in parallel

The coordinator owns the contract, branch integration, parity verdict and release pins. Assign a single writer per package: document interchange, mobile app and Duo UI, engine/importers, or verification. Give each worker its own fixture directory, simulator or simulator lease, and evidence destination. Reconcile shared contract changes before integrating either side. Review sibling implementations against the same fixture without sharing their expected output generator. Run desktop and iOS checks on the integrated commit after combining changes.

## Scope and decisions

The web phase supplies a useful phone app and a reference implementation for native development. Give the tester the pinned web build and installation instructions. Continue into native development while a physical-device check awaits the tester. The native target covers the whole product. Platform-specific alternatives need an explicit row and a working user journey. If a capability cannot be delivered on iOS, present the exact gap and alternatives before calling the release equivalent. Neither signing expiry nor a beta distribution service’s availability can make an iOS binary permanently installable. Keep the tag, reproducible rebuild inputs and re-signing instructions.

Changes touch the fork’s mobile code, test fixtures, optional desktop document export and companion interfaces. Existing desktop documents, notes, APIs, release tags and update feeds remain compatible. Use synthetic data for testing. A separate scoped decision is needed only if distribution requires spend, new account consent or an unavailable signing credential.
