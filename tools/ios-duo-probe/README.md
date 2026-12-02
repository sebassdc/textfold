# iPhone Duo reader probe

Run from the repository root on a Mac with Xcode, the iPhone Duo simulator runtime, and uv. Supply a fresh output directory.

```sh
uv run --no-project --with-requirements requirements.txt python tools/ios-duo-probe/run.py --output /tmp/textfold-duo-check
```

The harness imports the bundled Markdown fixture with Textfold's local importer and exports the production static reader into a temporary Swift app. A WKWebView opens the bundled file. JavaScript activates the reader's own five buttons, records displayed text after each transition, and returns to Full. The checks cover distinct levels, restored text, horizontal overflow, KaTeX and Mermaid. Generation uses Textfold's local fallback and requires no model credentials.

The result directory contains the observed text, viewport, build and revision in `result.json`, plus the final primary-display simulator screenshot in `reader.png`. The run creates and deletes a dedicated simulator and a temporary library. A failed reader assertion raises an error after saving both artifacts.

This probe exercises the compact presentation on the default display. Physical touch, opening and closing the device, frame pacing, live model output, persistent annotations and the desktop service require separate checks.
