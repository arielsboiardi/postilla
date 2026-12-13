# Palimpsest test fixtures

Every file here is generated, never taken from anyone's documents. Most are written byte
by byte by `Tests/FixtureMaker` (independent of Palimpsest's own writer), with fixed dates
and IDs and the author "NoteIt tests", so making them again gives the same bytes. To
make them again, from `apple/Packages/Palimpsest`:

```bash
swift run palimpsest-fixtures Tests/PalimpsestTests/Fixtures
```

`xref-stream.pdf` and `encrypted.pdf` need mutool (`brew install mupdf-tools`).

The tests write what they save to `Tests/Output/` (git-ignored), named after the test,
so the results can be opened in Preview, Acrobat or mutool and compared with these.

| Fixture | Made by | Covers |
|---|---|---|
| `classic.pdf` | FixtureMaker | One classic table; two pages; a sticky note with a popup on page 1, a highlight on page 2 |
| `classic-subsections.pdf` | FixtureMaker | A table in two subsections, a free entry with generation 1, a page object with generation 1 |
| `xref-stream.pdf` | `mutool clean -Z classic.pdf` | A cross-reference stream and object streams, as MuPDF writes them |
| `xref-stream-predictor.pdf` | FixtureMaker | A cross-reference stream with FlateDecode and a PNG Up predictor, /W [1 3 1]; an uncompressed object stream holding the font and an annotation |
| `hybrid.pdf` | FixtureMaker | A classic table with /XRefStm: the table marks the compressed objects free, the stream lists them |
| `updated-classic.pdf` | FixtureMaker | `classic.pdf` and two incremental updates: a note changed and a square added, then the highlight freed |
| `updated-stream.pdf` | FixtureMaker | `xref-stream-predictor.pdf` and an update in an uncompressed cross-reference stream (/W [1 4 2]) that replaces an object from the object stream |
| `inherited.pdf` | FixtureMaker | A page tree three levels deep: /Resources and /MediaBox on the root, /Rotate and /CropBox on inner nodes, a page with its own /MediaBox |
| `annots-indirect.pdf` | FixtureMaker | /Annots as an indirect array; a note with a popup and a reply (/IRT, /RT /R); a Replace pair (caret, strikeout with /IRT and /RT /Group) |
| `form.pdf` | FixtureMaker | AcroForm with a text field merged with its widget, a checkbox (/AP /N with /Yes and /Off), a radio group of three widgets, a combo box with /Opt pairs, and a field tree (`applicant.name`, `applicant.email`) |
| `signed.pdf` | FixtureMaker | `form.pdf` with a certification signature field: /ByteRange covering the file, /DocMDP /P 2, catalog /Perms. The signature itself is zeros: only the structure is checked |
| `links.pdf` | FixtureMaker | Three pages; a link with an explicit destination, a link with a named destination (/Names /Dests tree), outline items |
| `broken-offsets.pdf` | FixtureMaker | `classic.pdf` with every table offset 7 bytes off |
| `broken-no-xref.pdf` | FixtureMaker | `classic.pdf` without its table, trailer and startxref |
| `broken-truncated.pdf` | FixtureMaker | `classic.pdf` cut off inside its last object (/Info) |
| `encrypted.pdf` | `mutool clean -E aes-256 -O owner classic.pdf` | AES-256 with an empty user password: Palimpsest must refuse to write it |
| `coregraphics.pdf` | Core Graphics | Two pages drawn with `CGContext`, as Apple's PDF writer lays out a file |
| `appearance-drawing.pdf` | Core Graphics | A 24 × 24 page with a half-transparent circle: an annotation appearance drawn the way Postilla will draw them |
| `pdfkit-saved.pdf` | PDFKit | `coregraphics.pdf` with a note added and saved by PDFKit (`dataRepresentation`) |
