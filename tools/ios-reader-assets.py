"""Generate the example and offline web reader resources for the iOS app."""
import argparse
import json
import shutil
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

FIXTURES = Path(__file__).resolve().with_suffix("")
ROOT = FIXTURES.parents[1]
sys.path.insert(0, str(ROOT))

from textfold import build, fold, local, notes, store
from textfold.storage import LocalDirectoryBackend

FIXTURE_EXPORT_TIME = "2026-12-02T00:00:00Z"


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def write_runtime(output):
    output.mkdir(exist_ok=True)
    for name in ("reader.css", "reader.js", "i18n.js"):
        shutil.copyfile(build.WEB / name, output / name)
    for name in ("fonts", "katex", "mermaid"):
        shutil.copytree(build.VENDOR / name, output / "vendor" / name, dirs_exist_ok=True)
    for name in ("LICENSE", "NOTICE"):
        shutil.copyfile(ROOT / name, output / name)

    head = build.fonts_head("vendor/") + """
<link rel="stylesheet" href="reader.css">
<link rel="stylesheet" href="vendor/katex/katex.min.css">
<script src="vendor/katex/katex.min.js"></script>
<script src="vendor/mermaid/mermaid.min.js"></script>"""
    scripts = '<script src="i18n.js"></script><script src="reader.js"></script>'
    template = (build.WEB / "template.html").read_text(encoding="utf-8")
    template = (template.replace("{{CLASS}}", "static").replace("{{SIDEBAR}}", "")
                .replace("{{HEAD}}", head).replace("{{SCRIPTS}}", scripts))
    (output / "reader-template.html").write_text(template, encoding="utf-8")


def generate(output):
    output.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix="textfold-ios-assets-") as library, store.use_backend(LocalDirectoryBackend(library)):
        pid = local.import_file(FIXTURES / "example.md")
        fixture_notes = FIXTURES / "example-notes.json"
        if json.loads(fixture_notes.read_text(encoding="utf-8"))["paper"]["id"] != pid:
            raise ValueError("example-notes.json belongs to a different example.md revision")
        shutil.copyfile(fixture_notes, store.pdir(pid) / "notes.json")
        annotations = notes.read(pid)["notes"]

        rich = store.assemble(pid)
        projection = fold.document(pid)
        projection["provenance"]["exported"] = FIXTURE_EXPORT_TIME
        saved = {"notes": annotations, "saved": "ios-example", "lang": rich["meta"]["lang"]}
        html = build.page(rich, app=False, saved=saved)
        (output / "example.html").write_text(html, encoding="utf-8")
        write_json(output / "example.json", projection)
        write_json(output / "example-rich.json", {**rich, "notes": annotations})

    write_runtime(output / "runtime")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="directory for generated resources")
    generate(parser.parse_args().output)


if __name__ == "__main__":
    main()
