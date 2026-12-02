# Transfer TextFold documents to iPhone

1. On desktop, export the documents you want to read. Use their stored document IDs. The destination must be a new folder with an existing parent.

   ```sh
   python -m textfold.mobile_transfer export --output ~/Downloads/reading-bundle md-graphs-a1b2c3d4 2605.00089
   ```

   The command uses the active desktop library. Set `TEXTFOLD_DATA` to use a different library. Keep the original export folder on desktop for the return step.

2. Copy the folder to the phone with Files. If you share it as a ZIP, expand the ZIP in Files first. An app using `TextFoldTransfer` can copy the folder from the Files picker into its own storage and open the selected `reader.html` in a JavaScript-enabled reader. Keep script access to the bundle's reader isolated from privileged app APIs. The Files preview alone may display the HTML without running the reader.

3. Open the document and add, edit, or delete notes. In the reader's notes menu, choose **Export desktop edits** and save the JSON file. A Swift host can also save the same JSON through its Files exporter. Return the JSON file to desktop.

4. Quit the desktop app and stop any `textfold serve` process for this library before importing. Pass the original export folder and the ID of the document whose edits you want to apply.

   ```sh
   python -m textfold.mobile_transfer import-notes ~/Downloads/reading-bundle md-graphs-a1b2c3d4 ~/Downloads/md-graphs-a1b2c3d4.mobile-edits.json
   ```

   The importer applies one document's operations together. If the document changed since export, the command exits with status 3. Keep the original bundle and the returned edits. Export a fresh bundle and reconcile the notes you want to keep. A replay after a successful write also returns a conflict. Invalid input exits with status 2.

## Bundle contents

`manifest.json` uses `textfold/mobile-bundle` version 1. It records the bundle ID, each document's ID, title and revision, and the size and SHA-256 of each file relative to `documents/<id>/`. The manifest identifies the desktop export and does not establish who sent a copied bundle. Use your own exports and keep the original desktop copy.

Each `documents/<id>/` folder contains `reader.html`, the rich assembled `document.json`, `notes.json`, and the stored source and document files under `files/`. That includes saved originals, layers, cached figures, and opaque document extensions. Stored PDFs and other original files can be opened separately from the reader. Export only uses already cached images and originals. It leaves out model reply caches and prior versions.

The return file uses `textfold/mobile-edits` version 1. It binds the operations to the bundle ID, document ID and desktop revision. An `add` carries a new highlight or note with its stable ID and a valid document anchor. An `update` changes text and shade on an existing highlight or note. A `delete` names one existing annotation. The importer keeps existing anchors, creation dates, conversation data, and note extensions on retained notes. It validates the whole change list before saving the notes file. It uses the local backend's revision check at save. Desktop readers in other processes do not share that backend's lock, so keep them closed during import.

## Swift host

Add `ios/Transfer` as a local package and link `TextFoldTransfer`. Pick a `.folder` with SwiftUI `fileImporter`. Run validation and the copy off the main actor. Pass a new app-owned destination whose parent already exists. `copyFromFiles` uses security-scoped access, checks paths and hashes, and publishes the local copy only after verification.

```swift
import TextFoldTransfer

let bundle = try TransferBundle.copyFromFiles(pickedURL, to: appOwnedFolder)
let documentID = bundle.documents[0].id
let readerURL = try bundle.readerURL(for: documentID)
let originalURLs = try bundle.documents[0].originalPaths.map {
    try bundle.fileURL($0, for: documentID)
}
```

After the reader loads, evaluate `window.textfoldTransferEdits()` on that reader's page. Pass the returned string to `TransferEditsFile(readerJSON:bundle:documentID:)` and present SwiftUI `fileExporter` with content type `.json`. The reader's built-in download also uses this JSON. The package handles the Files boundary for a host app. The desktop server stays on loopback, and the transfer works without a companion connection.
