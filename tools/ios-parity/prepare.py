"""Build synthetic inputs and seed a prepared paper using the installed payload."""
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import zlib
from zipfile import ZipFile, ZipInfo

from textfold import local, notes, pdf, pdfdoc, store, tokens, translate


def png():
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    row = b"\0" + bytes.fromhex("2b5675") * 32 + bytes.fromhex("dec553") * 32 + bytes.fromhex("518d7a") * 32
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 96, 36, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * 36)) + chunk(b"IEND", b""))


def pdf_bytes():
    page1 = (
        "BT /F1 18 Tf 44 748 Td (River survey field notes) Tj ET\n"
        "BT /F1 12 Tf 44 700 Td (Survey method) Tj 0 -24 Td "
        "(The river survey measured water clarity) Tj 0 -16 Td "
        "(across four tributaries.) Tj 0 -22 Td "
        "(The ultraviolet sentinel remained) Tj 0 -16 Td (outside the reported mean.) Tj ET\n"
        "BT /F1 12 Tf 332 700 Td (Observations) Tj 0 -24 Td "
        "(The reference curve uses a square term.) Tj 0 -16 Td "
        "(The survey gate was viewed from above.) Tj ET\n"
        "0.17 0.34 0.46 rg 334 500 102 58 re f\n"
        "BT /F1 10 Tf 332 480 Td (Figure 1. The survey gate.) Tj ET\n"
        "BT /F1 9 Tf 44 54 Td (1. Only duplicate field readings were used.) Tj ET\n"
    )
    page2 = "BT /F1 14 Tf 62 710 Td (Rotated field log) Tj 0 -26 Td (The second page is rotated.) Tj ET\n"

    def stream(text):
        return f"<< /Length {len(text)} >>\nstream\n{text}endstream"

    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>", stream(page1), stream(page2),
        "<< /Title (River survey field notes) >>",
    ]
    result, offsets = bytearray(b"%PDF-1.4\n"), []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(result))
        result.extend(f"{i} 0 obj\n{obj}\nendobj\n".encode("ascii"))
    xref = len(result)
    result.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for offset in offsets:
        result.extend(f"{offset:010} 00000 n \n".encode("ascii"))
    result.extend(f"trailer << /Size {len(objects) + 1} /Root 1 0 R /Info 8 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode("ascii"))
    return result


def write_xlsx(path):
    main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    pkg = "http://schemas.openxmlformats.org/package/2006"
    with ZipFile(path, "w") as book:
        members = {
            "[Content_Types].xml": f'<Types xmlns="{pkg}/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
            "_rels/.rels": f'<Relationships xmlns="{pkg}/relationships"><Relationship Id="rId1" Type="{rel}/officeDocument" Target="xl/workbook.xml"/></Relationships>',
            "xl/workbook.xml": f'<workbook xmlns="{main}" xmlns:r="{rel}"><sheets><sheet name="Readings" sheetId="1" r:id="rId1"/></sheets></workbook>',
            "xl/_rels/workbook.xml.rels": f'<Relationships xmlns="{pkg}/relationships"><Relationship Id="rId1" Type="{rel}/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
            "xl/worksheets/sheet1.xml": f'<worksheet xmlns="{main}"><sheetData>'
            '<row r="1"><c r="A1" t="inlineStr"><is><t>Station</t></is></c><c r="B1" t="inlineStr"><is><t>Count</t></is></c></row>'
            '<row r="2"><c r="A2" t="inlineStr"><is><t>Offline</t></is></c><c r="B2"><v>24</v></c></row>'
            '</sheetData></worksheet>',
        }
        for name, xml in members.items():
            book.writestr(ZipInfo(name), xml)


def write_docx(path):
    word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    math = "http://schemas.openxmlformats.org/officeDocument/2006/math"
    pkg = "http://schemas.openxmlformats.org/package/2006"
    rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    members = {
        "[Content_Types].xml": f'<Types xmlns="{pkg}/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
        "_rels/.rels": f'<Relationships xmlns="{pkg}/relationships"><Relationship Id="rId1" Type="{rel}/officeDocument" Target="word/document.xml"/></Relationships>',
        "word/document.xml": f'<w:document xmlns:w="{word}" xmlns:m="{math}"><w:body><w:p>'
        '<w:r><w:t xml:space="preserve">The calibration formula is </w:t></w:r>'
        '<m:oMath><m:sSup><m:e><m:r><m:t>x</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:oMath>'
        '<w:r><w:t>.</w:t></w:r></w:p></w:body></w:document>',
    }
    with ZipFile(path, "w") as doc:
        for name, xml in members.items():
            doc.writestr(ZipInfo(name), xml)


def text_tokens(text):
    return tokens.tokenize_text(text, out=[])


def annotated_paper(folder, original):
    # The PDF renderer needs a PDF-shaped ID. The Markdown is a hand-prepared companion to the typeset original.
    pid = pdfdoc.pid_of(original)
    raw = (folder / "paper.md").read_text(encoding="utf-8")
    _, html, meta = local._read_md(raw, "paper.md")
    local.store_doc(pid, html, {"id": pid, **meta}, "source.md", raw, lambda out: local.Images(out, folder).resolve)
    assert pdf.keep(pid, original)
    doc = store.assemble(pid)
    first = next(u for u in doc["units"].values()
                 if tokens.plain(u["toks"], doc["atoms"]).startswith("The river survey measured"))
    second = next(u for u in doc["units"].values()
                  if tokens.plain(u["toks"], doc["atoms"]).startswith("Café and 東京"))
    assert len(first["sents"]) == 2
    first["lad"] = {
        "role": "result", "ev": [0], "brief": text_tokens("Clarity surveyed. Four tributaries sampled."),
        "tn": len(text_tokens("Clarity surveyed.")),
        "topic": [{"t": "Clarity", "s": 1, "k": 0}, {"t": "sampled", "k": 5}],
    }
    chunk = next(c for c in doc["chunks"] if first["id"] in c["units"])
    chunk["lad"] = {"take": text_tokens("A survey of the river."), "topic": [1, 4]}
    doc["edges"].append({"f": first["id"], "t": second["id"], "tk": "unit", "rel": "supports"})
    store.save_en(doc, "fixture/manual")
    en = store.read(pid, "en")
    en["version"] = "2026-01-02T03:04:05Z"
    store.write(pid, "en", en)
    first["tr"] = {"de": translate.assemble(first, {
        "sentences": ["Die Flussstudie hat vier Nebenflüsse untersucht.", "Der Ultraviolettwert blieb außerhalb des Mittels."],
        "takeaway": "Flussstudie abgeschlossen", "reason": "Vier Nebenflüsse untersucht", "topic": "Flussstudie",
    }, doc["atoms"], "de", lambda message: print(message))}
    doc["meta"]["titles"] = {"de": "Feldnotizen zur Flussstudie"}
    store.save_tr(doc, "de", en["version"], "fixture/manual", partial=True)

    time = en["version"]
    german = store.read(pid, "tr-de")
    store.write(pid, "tr-de", {**german, "version": time})
    anchor = {"unit": first["id"], "section": chunk["id"], "lang": "en", "level": 4, "tokens": [1, 2], "sents": [0],
              "quote": {"exact": "river survey", "prefix": "The ", "suffix": " measured"}}
    marks = notes.read(pid)
    marks["format"] = "paperfold/notes"
    marks["notes"] = [
        {"id": "n-survey", "kind": "highlight", "created": time, "updated": time, "anchor": anchor,
         "text": "Calibration checked in the field.", "shade": 3, "thread": [], "fixture_extra": {"keep": True}},
        {"id": "n-whole", "kind": "note", "created": time, "updated": time,
         "anchor": {"on": "paper", "unit": None, "section": None, "lang": "en", "level": 4, "quote": {"exact": ""}},
         "text": "Whole-paper field note.", "thread": []},
        {"id": "n-overlap", "kind": "highlight", "created": time, "updated": time,
         "anchor": {**anchor, "level": 2, "tokens": None,
                    "shown": {"words": [0, 1], "exact": "Clarity surveyed"}}, "shade": 1, "text": "", "thread": []},
        {"id": "n-lost", "kind": "highlight", "created": time, "updated": time,
         "anchor": {**anchor, "tokens": None, "sents": None, "quote": {"exact": "Removed station code"},
                    "lost": {"unit": first["id"], "section": chunk["id"], "tokens": [1, 2], "sents": [0], "since": time}},
         "text": "Lost passage fixture.", "thread": []},
        {"id": "n-ask", "kind": "ask", "created": time, "updated": time, "anchor": anchor, "text": "",
         "thread": [
             {"q": "Where was the survey?", "a": f"Four tributaries. [[{first['id']}]]", "takeaway": "Four tributaries.", "cites": [first["id"]],
              "lang": "en", "at": time},
             {"q": "Was it exhaustive?", "a": "Coverage may be limited. [[?]] The third source is missing. [[!12]]",
              "takeaway": "Coverage may be limited.",
              "cites": [], "lang": "en", "at": time},
         ]},
        {"id": "n-legacy", "kind": "ask", "created": time, "updated": time, "anchor": anchor, "text": "",
         "ask": {"q": "What was sampled?", "a": "The river.", "takeaway": "The river.", "cites": [first["id"]], "lang": "en", "at": time}},
    ]
    notes._write(pid, marks)
    assembled = store.assemble(pid)
    return {"paper": pid, "first": first["id"], "second": second["id"], "section": chunk["id"],
            "translationGaps": assembled["meta"]["gaps"]["de"]}


def main():
    path = Path.cwd()
    assert store.DATA == Path(os.environ["TEXTFOLD_DATA"])
    assert store.DATA.parent == path.parent, "Fixture data must stay beside the input folder."
    original = pdf_bytes()
    (path / "gate.png").write_bytes(png())
    (path / "original.pdf").write_bytes(original)
    # A different byte ID exercises conversion without opening the preseeded paper instead.
    (path / "convert.pdf").write_bytes(original + b"% conversion input\n")
    write_xlsx(path / "readings.xlsx")
    write_docx(path / "calibration.docx")
    manifest = annotated_paper(path, original)
    manifest["files"] = {name: sha256((path / name).read_bytes()).hexdigest()
                         for name in ("paper.md", "gate.png", "original.pdf", "convert.pdf", "readings.xlsx", "calibration.docx")}
    print(json.dumps(manifest))


if __name__ == "__main__":
    main()
