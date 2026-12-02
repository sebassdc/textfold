"""Exercise the iOS resource generator and reopen the fixture with TextFold."""
import html
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from bs4 import BeautifulSoup

from textfold import fold, local, notes, store
from textfold.storage import LocalDirectoryBackend
from textfold.tokens import plain

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "tools" / "ios-reader-assets.py"
FIXTURES = SCRIPT.with_suffix("")


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def payload(page):
    return json.loads(page.select_one("script#paper-data").string)


class IOSReaderAssets(unittest.TestCase):
    def test_rich_fixture_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            output = work / "Reader Assets"
            subprocess.run([sys.executable, SCRIPT, output], cwd=work, check=True)
            projection = read_json(output / "example.json")
            rich = read_json(output / "example-rich.json")
            page = BeautifulSoup((output / "example.html").read_text(encoding="utf-8"), "html.parser")
            saved = payload(page)

            self.assertEqual(page.title.string, "Reading the River")
            self.assertEqual(projection["format"], "textfold/doc")
            self.assertEqual(saved["katex"], "inside")
            self.assertEqual(saved["mermaid"], "inside")
            self.assertFalse(page.select("script[src], link[rel=stylesheet][href]"))
            self.assertEqual(saved["meta"]["id"], projection["id"])
            for key in ("meta", "atoms", "units", "chunks", "blocks", "bib", "edges", "alias", "notes"):
                self.assertEqual(saved[key], rich[key])
            self.assertTrue(any(a["kind"] == "math" and 'alttext="v"' in a["html"] for a in saved["atoms"].values()))
            self.assertTrue(any(b["k"] == "eq" and 'alttext="Q = A v"' in b["html"] for b in saved["blocks"]))
            self.assertTrue(any(b.get("kind") == "table" and "<th" in b["html"] and "Spring" in b["html"]
                                for b in saved["blocks"]))
            self.assertTrue(any("pf-mermaid" in b.get("html", "") and "Mountain snow" in b["html"]
                                for b in saved["blocks"]))

            # Import the original Markdown into another library and restore the note from the HTML export.
            with store.use_backend(LocalDirectoryBackend(work / "reopened")):
                pid = local.import_file(FIXTURES / "example.md")
                self.assertEqual(pid, saved["meta"]["id"])
                reopened = store.assemble(pid)
                self.assertEqual(json.loads(json.dumps(reopened)), {k: v for k, v in rich.items() if k != "notes"})
                notes.correct(pid, lambda data: data.update(notes=saved["notes"]))
                restored_notes = notes.read(pid)["notes"]
                self.assertEqual(restored_notes, read_json(FIXTURES / "example-notes.json")["notes"])
                anchor = restored_notes[0]["anchor"]
                self.assertIn(anchor["unit"], next(c["units"] for c in reopened["chunks"] if c["id"] == anchor["section"]))
                unit = reopened["units"][anchor["unit"]]
                start, end = anchor["tokens"]
                self.assertEqual(plain(unit["toks"][start:end + 1], reopened["atoms"]), anchor["quote"]["exact"])
                self.assertIn("Côte du Pin", plain(unit["toks"], reopened["atoms"]))
                reread = fold.document(pid)
                reread["provenance"]["exported"] = projection["provenance"]["exported"]
                self.assertEqual(reread, projection)

            self.check_runtime(output / "runtime", rich)

            repeat = work / "Second Build"
            subprocess.run([sys.executable, SCRIPT, repeat], cwd=work, check=True)
            for path in output.rglob("*"):
                if path.is_file():
                    self.assertEqual(path.read_bytes(), (repeat / path.relative_to(output)).read_bytes(), path.name)

    def check_runtime(self, runtime, rich):
        template = (runtime / "reader-template.html").read_text(encoding="utf-8")
        replacements = {
            "{{TITLE}}": html.escape(rich["meta"]["title"]),
            "{{DATA}}": json.dumps(rich, ensure_ascii=False).replace("<", r"\u003c"),
        }
        filled = re.sub(r"\{\{(?:TITLE|DATA)\}\}", lambda m: replacements[m[0]], template)
        page = BeautifulSoup(filled, "html.parser")
        self.assertEqual(page.title.string, "Reading the River")
        self.assertEqual(payload(page), rich)

        references = {tag["src"] for tag in page.select("script[src]")}
        references.update(tag["href"] for tag in page.select("link[rel=stylesheet]"))
        self.assertEqual(references, {"reader.css", "reader.js", "i18n.js", "vendor/fonts/fonts.css",
                                      "vendor/katex/katex.min.css", "vendor/katex/katex.min.js",
                                      "vendor/mermaid/mermaid.min.js"})
        for ref in references:
            path = runtime / ref
            self.assertTrue(path.is_file(), ref)
            if ref.endswith(".css"):
                for url in re.findall(r"url\(([^)]+)\)", path.read_text(encoding="utf-8")):
                    if not url.startswith("data:"):
                        self.assertTrue((path.parent / url.strip("'\"")).is_file(), f"{ref}: {url}")
