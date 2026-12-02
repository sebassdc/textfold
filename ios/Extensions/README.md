# TextFold iOS extensions

The Safari extension captures the rendered HTTP or HTTPS tab when the reader taps **Save this page**. It uses the same snapshot, Defuddle and Readability scripts as the desktop extension. Safari controls site and frame access. The Share extension accepts one original file, web link or text selection. A link carries its URL alone.

```mermaid
flowchart LR
    Safari[Safari capture] --> Handoff
    Share[Share sheet] --> Handoff
    Handoff{App Group available} -->|Yes| Inbox[Shared inbox]
    Handoff -->|No| Files[Transfer file in Files]
    Inbox --> Import[TextFold import]
    Files --> Import
```

## Embed both targets

Include the fragment from the app's XcodeGen spec at `ios/project.yml`. Merge these entries into the existing app target and use the app's existing Info.plist. Remove any earlier extension target definitions and redundant extension sources or dependencies when adopting the fragment.

```yaml
include:
  - path: Extensions/extensions.yml
options:
  deploymentTarget:
    iOS: "17.0"
settings:
  base:
    TEXTFOLD_WEB_BUNDLE_ID: app.textfold.web
    MARKETING_VERSION: "1.0"
    CURRENT_PROJECT_VERSION: "1"
targets:
  TextFoldWeb:
    type: application
    platform: iOS
    templates: [TextFoldExtensionHost]
    sources: [WebApp/App]
    info:
      path: WebApp/App/Info.plist
      properties:
        TextFoldAppGroup: $(TEXTFOLD_APP_GROUP_ID)
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $(TEXTFOLD_WEB_BUNDLE_ID)
        CODE_SIGN_ENTITLEMENTS: $(TEXTFOLD_APP_GROUP_ENTITLEMENTS)
```

If your project root differs, set `TEXTFOLD_EXTENSIONS_DIR` to the location of `ios/Extensions` relative to `$(SRCROOT)`. XcodeGen resolves source paths relative to the fragment. The `TextFoldExtensionHost` template adds the shared Swift sources, the host inbox service and the two embedded extensions. The extension bundle IDs follow the app ID with `.safari` and `.share`. Keep all three bundle versions aligned.

For a team whose provisioning profiles support App Groups, register `group.<containing-app-bundle-id>` against the app and both extensions. Add these two settings under the project-level `settings.base` for that signing configuration.

```yaml
TEXTFOLD_APP_GROUP_ID: group.$(TEXTFOLD_WEB_BUNDLE_ID)
TEXTFOLD_APP_GROUP_ENTITLEMENTS: $(TEXTFOLD_EXTENSIONS_DIR)/AppGroup.entitlements
```

If the app already uses an entitlement file, add the group to that file and keep its app target setting pointed there. For a Personal Team build, leave both settings empty so no target requests the entitlement. Signing and installation still depend on the team's available App IDs, profiles and device registration. [Configure App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [Personal Team limits](https://developer.apple.com/support/compare-memberships/)

## Connect the import service

Create one `SharedImportService` per library and keep its receipt directory in the app's private persistent library storage. Drain the inbox on launch and when the app becomes active. In the Files picker, allow JSON and send names ending in `SharedImport.transferSuffix` to the same service.

```swift
let shares = SharedImportService(
    receipts: libraryDirectory.appendingPathComponent("share-receipts", isDirectory: true)
)
let report = try await shares.drain(using: importSharedItem)
let outcome = try await shares.importTransferFile(pickedURL, using: importSharedItem)
```

The app supplies `importSharedItem` as an async closure accepting a `SharedImport`. Route the payload through the app's existing import flows.

- `snapshot` carries `textfold/snapshot` v1 with the original HTML, page URL, title and optional reading views. Prepare the captured bytes as untrusted input. For example, call `TextFoldImporter.importData(Data(snapshot.html.utf8), fileName: "article.html", sourceURL: URL(string: snapshot.url))`. Keep capture provenance with the imported document.
- `file` carries original bytes and a display filename. Route prepared TextFold documents and supported originals to their respective importers. Use an app-generated path if an importer requires a temporary file.
- `text` carries plain UTF-8 text. `link` carries an HTTP or HTTPS URL for the existing link import flow.

Finish the library write before returning from the closure. The service writes a receipt before removing the inbox item. Use `item.id` as a stable idempotency key in the importer so a retry after a crash between the library write and the receipt reopens the existing document. An import failure or cancellation leaves a queued file for retry. Report per-item failures from `drain` in the app. The transfer file the reader picked remains in Files. Use the same receipt directory for both import routes.

## Save through Files

- **Share sheet.** Pick TextFold, then **Save Transfer File**. Choose an On My iPhone location in Files for a local copy. Open the app and pick the saved `*.textfold-share.json` file. Cancelling the Files picker returns to the share sheet without saving a copy.
- **Safari.** Enable TextFold under Safari extensions and grant it access on the site. Tap **Save this page**. If the inbox is unavailable, choose **Save transfer file** in the popup and select **Save to Files** when Safari offers it. The popup also offers **Download transfer file**. If Safari blocks both export options, its Share sheet can still hand off the page URL as a transfer file.
- Transfers contain the shared content, including rendered text from signed-in pages. Keep them in a location appropriate for the source. The extensions use the shared container or a destination the reader selects.

Limits are 8 MiB for a snapshot or original file, 1 MiB for selected text and 12 MiB for the complete transfer file. If a reading view would push a capture over its limit, the snapshot retains the original HTML. The inbox deduplicates normalized links, identical text, identical files of the same type and identical snapshots of the same URL. A new HTML capture of the same URL can import as a new revision.

## Run the checks

From the repository root:

```sh
swift test --package-path ios/Extensions
node --test ios/Extensions/Tests/capture.test.cjs tests/extension.test.cjs
```

On a signed device, exercise both the group and Files paths with a scripted page, a link, selected text and a document. Verify a repeat import preserves existing notes. Also check denied Safari site access, Files picker cancellation and import after app relaunch.
