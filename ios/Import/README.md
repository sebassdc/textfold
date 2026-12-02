# TextFoldImport

Add this directory as a local Swift package and depend on its `TextFoldImport` library. It uses system frameworks and has no package downloads.

```swift
import TextFoldImport

let result = try TextFoldImporter.importFile(pickedURL)
let readerDocument = try result.assembled
let readerJSON = result.assembledJSON
let publicExport = result.projectionJSON
```

The web app wraps it with `resources.html(ReaderPage(payload: try result.assembled), mobile: true)`. The native reader can consume the same assembled data. Store `result.original` with `result.fileName` to offer access to the original. `projectionJSON` is the public `textfold/doc` v0 export. Tables, display equations, and page locations are available in the assembled value. `pdfmap` and `imagemap` use one-based page numbers and normalized boxes `[x0, y0, x1, y1]` measured from the upper left.

For Safari and other capture clients, call `TextFoldImporter.importData(snapshot, fileName: "article.html", sourceURL: pageURL)`. The caller acquires the snapshot and owns security-scoped file access. HTML parsing keeps the article's visible text, local anchors, links and embedded raster images. Online or relative images appear as their alt text when available. Run PDF and image imports off the main actor. The API throws a localized error when it cannot prepare an input.

The importer supports plain text, Markdown headings, lists, code, tables, links and TeX, HTML, CSV, TSV, PDFs, and ImageIO formats. It reads UTF-8 and BOM-tagged UTF-16 or UTF-32. PDFKit provides selectable PDF text, with Vision OCR for pages without a usable text layer and for images. PDF paragraph grouping and column order use geometric heuristics. Complex layouts, PDF table and equation recognition, Markdown footnotes, and native Office files are outside this parser's coverage.

Brief and Key use the first source sentence. Takeaway and Topic use successively shorter prefixes with token indices pointing back to the original. The projection marks these levels as local. Pass `language:` when the source language is known. The package tests run with `swift test --package-path ios/Import`.
