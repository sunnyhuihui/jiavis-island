"""Regenerate the blank Office templates with python-docx, openpyxl and python-pptx."""
from datetime import datetime
from io import BytesIO
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import re
import sys

from docx import Document
from openpyxl import Workbook, load_workbook
from pptx import Presentation

out = Path(__file__).resolve().parents[1] / "Resources" / "FinderTemplates"

def export(doc, suffix):
    buffer = BytesIO()
    props = doc.properties if suffix == "xlsx" else doc.core_properties
    if suffix == "xlsx":
        props.lastModifiedBy = props.creator = ""
    else:
        props.author = props.last_modified_by = props.comments = ""
    props.created = props.modified = datetime(2000, 1, 1)
    doc.save(buffer)
    path = out / ("Blank." + suffix)
    with ZipFile(buffer) as src, ZipFile(path, "w") as dst:
        for name in sorted(src.namelist()):
            data = src.read(name)
            if name == "docProps/core.xml":
                data = re.sub(rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", b"2000-01-01T00:00:00Z", data)
            dst.writestr(ZipInfo(name), data, compress_type=ZIP_DEFLATED)

if __name__ == "__main__":
    if "--check" not in sys.argv:
        out.mkdir(exist_ok=True)
        word = Document()
        word.add_paragraph()
        export(word, "docx")
        book = Workbook()
        book.active.title = "Sheet1"
        export(book, "xlsx")
        slides = Presentation()
        slides.slides.add_slide(slides.slide_layouts[6])
        export(slides, "pptx")
    assert [p.text for p in Document(out/"Blank.docx").paragraphs] == [""]
    sheet = load_workbook(out/"Blank.xlsx")
    assert sheet.sheetnames == ["Sheet1"] and sheet.active["A1"].value is None
    deck = Presentation(out/"Blank.pptx")
    assert len(deck.slides) == 1 and len(deck.slides[0].shapes) == 0
    for path in sorted(out.glob("Blank.*")):
        with ZipFile(path) as file:
            assert file.testzip() is None
            assert not any("vbaproject" in key.lower() for key in file.namelist())
            assert not any(b'TargetMode="External"' in file.read(key) for key in file.namelist() if key.endswith(".rels"))
            print(path.name, len(file.namelist()), "parts OK")
