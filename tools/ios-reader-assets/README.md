# iOS reader assets

From a clean checkout with [uv](https://docs.astral.sh/uv/) installed, run this from the repository root:

```sh
uv run --no-project --with-requirements requirements.txt python tools/ios-reader-assets.py /path/to/ReaderAssets
```

An Xcode build script can use absolute paths to `requirements.txt` and the script in
the checkout. Generate into a dedicated build directory, then copy the output
as bundle resources. Preserve the `runtime/` directory structure and its
license files when copying. Generation uses an isolated temporary TextFold
library and overwrites the generated files on repeat runs. Use a fresh output
directory when packaging a release so it contains only the current assets.

| Asset | What it contains |
| --- | --- |
| `example.html` | The production single-file TextFold reader with the example document and its note. Open it directly. |
| `example.json` | The public [`textfold/doc` projection](../../docs/format.md) with five reading levels. |
| `example-rich.json` | The assembled document with full tokens, blocks, stable IDs, and the saved notes in a top-level `notes` array. |
| `runtime/reader-template.html` | The production reader shell configured for the adjacent offline resources. |
| `runtime/` | Reader CSS and JavaScript, translations, fonts, KaTeX, Mermaid, and their license files. |

## Rendering imported Markdown

The phone importer must convert Markdown to the rich document shape, including
the unit, atom and block IDs it assigned and any saved notes. Use
`example-rich.json` to test the same rendering path with a desktop-assembled
document. The template consumes the assembled data rather than source Markdown.

Replace `{{TITLE}}` with the HTML-escaped title and `{{DATA}}` with the
serialized rich JSON. Escape literal `<` in that JSON as `\u003c` before
inserting it into the script element. Replace each placeholder once so titles
and text containing placeholder strings remain literal. Use the URL of the
bundled template as the base URL when loading the result, so its relative scripts,
styles and fonts resolve next to the template. Imported attachments must also
resolve locally or be embedded in the document. Pass a notes array using the
[TextFold notes format](../../docs/notes-format.md) to seed the reader with those notes.

## Fixture

`example.md` and `example-notes.json` are original synthetic examples under
the repository's Apache 2.0 license. The example covers accented text, inline
math, a displayed equation, a table, a Mermaid diagram, and an anchored note.
The JSON projection uses a fixed fixture export time for repeatable builds.

```sh
uv run --no-project --with-requirements requirements.txt python -m unittest discover -s tests -p test_ios_reader_assets.py
```
