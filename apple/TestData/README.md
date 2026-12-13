# Test documents

Documents the Apple app's tests read (`apple/PostillaTests`), and for Export Annotations the
Windows and Linux app's too (`desktop/tests/tst_export.cpp`): both apps are checked
against the same files and the same expected Markdown. The tests made them, not taken
from anyone's files, and saved them as Postilla saves (standard annotations; a Replace is a
StrikeOut linked to its Caret by /IRT), so any reader can open them: Preview, Acrobat,
`mutool show`, the Windows and Linux app.

| File                  | What's in it |
| --------------------- | ------------ |
| `export-marks.pdf`    | 2 Letter pages of five lines of 18 pt Helvetica. Each page has a Replace (“teh” → “the”), a Delete (“very very”), an Insert (“not” after “is”), a yellow highlight on “Pack my box” with the note “Check the quote”, and a sticky note in two lines. |
| `export-marks.md`     | What Export Annotations should write for `export-marks.pdf` as Markdown (title “Draft”). Written by hand, not made again. |
| `export-overflow.pdf` | One page of the same text with 30 sticky notes of long comments near the top: more than fit beside the page. |
| `export-rotated.pdf`  | Four 300 × 200 pages, each with a black square at 20…60, 20…60, turned 0°, 90°, 180° and 270°. |
| `readme-example.pdf`  | A short page of prose (“1 Introduction”) marked as an editor would: a deletion, two corrections, an insertion, a highlight with a question, a sticky note. Its proof is the picture in the main README. |
| `readme-example.md`   | What Export Annotations should write for `readme-example.pdf` as Markdown (title “Introduction”). Checked by hand. |
| `links.pdf`           | 3 Letter pages of links, written out by hand (PDFKit can't write a working /Dest): page 1 has a named destination, a named destination whose name has byte-order marks inside (as some layout programs write), an explicit destination, a destination by name (catalog /Dests, PDF 1.1), a go-to action and a web address; page 3 links back to page 1. Pages 2 and 3 have a line of text where each one lands. |
| `buttons.pdf`         | One Letter page, written out by hand: a radio group “size” with buttons A (chosen), B and C, and a checkbox “agree” (not ticked). Each button has its own drawing for each state, normal and down (`/AP /N` and `/D`: its on state and `/Off`), as ISO 32000 asks; the page says how to see what PDFKit's saves did to them. |
| `beamer.pdf`          | Six slides as LaTeX Beamer writes them with pdfLaTeX: navigation links to named destinations (`/A /GoTo /D (Navigation2)`), a table of contents, links between slides and to a web address, outlines, soft shadows, everything in compressed object streams. Made from `sources/beamer.tex`. |
| `article.pdf`         | Two A4 pages of an article as XeLaTeX (xdvipdfmx) writes it: a table of contents, links to sections, an equation and footnotes, a web address, outlines, embedded OpenType fonts. Made from `sources/article.tex`. |
| `links-damaged.pdf`   | The same links as a PDFKit save on macOS 27.2 leaves them once their actions were read: each /Dest link also has an /A whose page is a name (`/#2323` and the page number), and the go-to action has only that. Page 3 has one more link, whose two destinations disagree (the bad name says page 1, its /Dest page 2). |

## Output

Every test run writes what it exported to `Output/` here (git ignores it), to open and
compare with the documents above (the desktop app's tests write theirs to
`desktop/tests/output/`, under the same names):

- `export-marks proof.pdf`, `export-overflow proof.pdf`, `export-rotated proof.pdf`: the
  proofs (each page beside a margin of notes);
- `export-marks.md`: the Markdown, to compare with `export-marks.md` here;
- `export-marks printed with notes in margin.pdf`: what the print panel's “Notes in margin”
  prints;
- `readme-example proof.pdf` and `readme-example.md`: the example in the main README;
- `links saved.pdf`, `links saved after use.pdf`, `links saved 1 times.pdf` … `3 times`,
  `links with copied pages.pdf`, `links copied out.pdf`: what saving `links.pdf` wrote
  (`LinkTargetsTests`);
- `buttons filled.pdf` and `buttons filled twice.pdf`: `buttons.pdf` with B chosen and the
  box ticked, then C chosen in that save; `buttons filled in a view.pdf`: the same first
  change, made with the form shown (`ButtonAppearancesTests`);
- `export-rotated with stamps.pdf`: `export-rotated.pdf` cropped, each page with a red
  cross stamp and a blue square at the same bounds, and for each turn the page as shown
  and as saved (`export-rotated with stamps, 90° shown.png`, `… 90° saved.png`, …): the
  cross sits in the square in both (`FillSignTests`);
- for every document here, `… copy 1.pdf` … `copy 3.pdf` (Save a Copy three times),
  `… copy from another opening.pdf`, `… saved.pdf` and `… saved twice.pdf` (`SaveIntegrityTests`);
- for `beamer.pdf`, `article.pdf`, `readme-example.pdf` and `export-marks.pdf`, each save of
  the workflows (`SaveWorkflowTests`, `RandomEditsTests`): `… annotated.pdf`, `… edited
  again.pdf`, `… undone.pdf`, `… pages edited.pdf`, `… pages made into a file.pdf` and so
  on, with “trial” in the name for the trial setting; where a page looked otherwise on
  file than on screen, `… page N screen.png` and `… page N saved.png`.

Copies saved without edits are the same byte for byte but for the file's /ID, which PDFKit
makes anew on every save. To compare two leaving it out:

```bash
cd apple/TestData/Output
cmp <(perl -0pe 's{/ID\s*\[[^\]]*\]}{/ID []}g' "links copy 1.pdf") \
    <(perl -0pe 's{/ID\s*\[[^\]]*\]}{/ID []}g' "links copy 2.pdf")
```

Other saves hold the same and are laid out differently: a save of a save (PDFKit numbers
a file's objects anew when it writes it), or one after links were used (PDFKit writes
their keys in another order). The tests compare those object by object
(`PostillaTests/PDFComparison.swift`: every value from the catalog down, and the document
info).

## Making them again

```bash
cd apple
TEST_RUNNER_POSTILLA_MAKE_FIXTURES=1 xcodebuild test -project Postilla.xcodeproj -scheme Postilla \
    -destination 'platform=macOS' -only-testing:PostillaTests/AnnotationExportTests/testMakeFixtures \
    -only-testing:PostillaTests/LinkTargetsTests/testMakeFixtures
```

`beamer.pdf` and `article.pdf` are made by LaTeX (TeX Live), with fixed dates so that
making them again gives the same bytes:

```bash
apple/TestData/sources/make-latex.sh
```

The main README's picture, `docs/export-proof.png`, is the README example's proof, drawn
by MuPDF from a test run's output (from the repository's top folder):

```bash
mutool draw -r 144 -o docs/export-proof.png "apple/TestData/Output/readme-example proof.pdf" 1
```
