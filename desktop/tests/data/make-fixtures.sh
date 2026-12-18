#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Regenerates the test PDFs in this folder. Needs MuPDF's `mutool`.
#
# text.pdf   12 pages of Helvetica/Times text; page 5 is landscape. Each page has a
#            blue title box ("Page N"), 30 lines "Line L of page N: the quick brown fox…"
#            in 13 pt Times from x = 72, baselines from 187 pt below the top, 17 pt
#            apart, and a red diagonal line (a path, not text) near the bottom.
# locked.pdf text.pdf encrypted with AES-256, user password "secret".
# blanks.pdf 1 page (612 x 792) of 12 pt Helvetica: "Name: " and 20 underscores from (72, 700)
#            (PDF space); "Date: " and 10 underscores, 4 spaces, "Place: " and 10 underscores
#            from (72, 670); "snake_case and a__b are no blanks" from (72, 640); and
#            "Turned: ________" running up from (500, 300).
#            Page 2, in 10 pt Helvetica (PDF space): "Surname: " and 28 dots from (72, 700);
#            "City: " and 10 dots with spaces between from (72, 670); "Note: " and 4
#            ellipses from (72, 655); "Phone:" from (72, 640), a 0.5 pt line from (110, 638)
#            to (250, 638); "Underlined text" from (300, 640) on a line from 300 to 380;
#            "Email:" from (72, 600) and a box 150 x 20 outlined from (110, 592); a bar 1 pt
#            thick filled from (72, 560) to (200, 561), with no text by it; and a rule
#            across the page at 520.
# turned.pdf 1 page of 14 pt Helvetica, "Centre distance (mm)" over "Second line here" (17 pt
#            apart), running up from (200, 300) and down from (400, 600) (PDF space).
# labels.pdf 6 pages ("Sheet N") numbered by its /PageLabels: i, ii, iii, 1, 2, A-1.
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

for i in $(seq 1 12); do
    if [ "$i" = 5 ]; then w=792; h=612; else w=612; h=792; fi
    {
        echo "%%MediaBox 0 0 $w $h"
        echo "%%Font F1 Helvetica"
        echo "%%Font F2 Times-Roman"
        echo "0.2 0.4 0.8 rg 50 $((h - 120)) $((w - 100)) 60 re f"
        echo "BT /F1 36 Tf 1 1 1 rg 70 $((h - 100)) Td (Page $i) Tj ET"
        echo "BT /F2 13 Tf 0 0 0 rg 72 $((h - 170)) Td 17 TL"
        for l in $(seq 1 30); do
            echo "(Line $l of page $i: the quick brown fox jumps over the lazy dog, again and again.) '"
        done
        echo "ET"
        echo "0.9 0.2 0.2 RG 3 w 72 80 m $((w - 72)) 140 l S"
    } > "$work/p$(printf %02d "$i").txt"
done

mutool create -o text.pdf "$work"/p*.txt
mutool clean -E aes-256 -U secret -O owner text.pdf locked.pdf

{
    echo "%%MediaBox 0 0 612 792"
    echo "%%Font F1 Helvetica"
    echo "BT /F1 14 Tf 17 TL 0 1 -1 0 200 300 Tm (Centre distance \\(mm\\)) Tj T* (Second line here) Tj ET"
    echo "BT /F1 14 Tf 17 TL 0 -1 1 0 400 600 Tm (Centre distance \\(mm\\)) Tj T* (Second line here) Tj ET"
} > "$work/turned.txt"
mutool create -o turned.pdf "$work/turned.txt"

# columns.pdf  1 page of two columns of 10 pt Times, 40 lines each, 12 pt apart: the
#              left from x = 60, the right from x = 320, first baselines 92 pt from
#              the top. Each line is "Left line L ..." or "Right line L ...".
{
    echo "%%MediaBox 0 0 612 792"
    echo "%%Font F2 Times-Roman"
    for side in Left Right; do
        if [ "$side" = Left ]; then x=60; else x=320; fi
        echo "BT /F2 10 Tf $x 700 Td 12 TL"
        for l in $(seq 1 40); do
            echo "($side line $l: wrinkles in thin films and the lazy dog) '"
        done
        echo "ET"
    done
} > "$work/columns.txt"
mutool create -o columns.pdf "$work/columns.txt"

# outline.pdf  3 blank pages with a table of contents: "Chapter 1" (page 1) containing
#              "Section 1.1" (page 2, 292 pt from the top), then "Chapter 2" (page 3).
#
# The four apple-*.pdf files were saved before the app was renamed, so they have NoteIt's
# keys (/NoteItSpline, /NoteItOpacity and so on) where it now writes Postilla's: they also
# check that files saved then still read. Keep them as they are.
# apple-lines.pdf is not made here: the Apple app (PDFKit) saved it, to check that its
#              Lines read here. An open Line through (100,192), (200,92), (300,172) and a
#              closed one through (100,492), (250,472), (220,342), (120,372), in points
#              from the top left.
# apple-arrows.pdf is not made here either: the Apple app's AnnotationFactory saved it with
# PDFKit (a straight Line with an arrow at its end, a curve with arrows at both; see
# readsArrowsFromTheAppleApp), with the author left empty.
# apple-opacity.pdf is not made here either: PDFKit saved it, as the Apple app saves
#              opacity (in the drawing, and in NoteIt's keys): a red area filled from
#              (100,128) to (300,168) with its outline at 60% and its fill at 50%, and a
#              highlight at 40% from (100,240) to (300,260).
# apple-textboxes.pdf is not made here either: PDFKit saved it, with the Apple app's
#              text box layout (TextBoxLayout) and no author, as six FreeText
#              annotations, their top-left corners at x = 100 and, from the top,
#              100: "Hello, world", Helvetica 14, growing;
#              160: "The quick brown fox…", Times-Bold 18, 200 wide, centred, red on yellow;
#              300: "Line one\nLine two", Courier-Oblique 12, growing, right-aligned, blue;
#              380: "日本語のテキスト", Helvetica 14, growing;
#              440: "Avenir", AvenirNext-Bold 16, growing;
#              500: "Ελληνικά café", Helvetica-BoldOblique 14, growing.
# replace-edge-cases.pdf is not made here either: a hand-made file of Replace marks that
#              are easy to read wrongly, also read by the Apple app's tests. Each page
#              says what it tests; a strikeout's note names the caret it goes with:
#              1  two pairs with identical bounds, linked crosswise (Strike A → REPLACE
#                 ALPHA, Strike B → REPLACE BETA);
#              2  two pairs whose carets share one /NM (C → CHARLIE, D → DELTA);
#              3, 4  the same /NM on two pages (E → ECHO, F → FOXTROT);
#              5  two strikeouts grouped with one caret (G1 → GOLF; G2 is unpaired);
#              6  unpaired: a caret alone, a plain strikeout, one whose /IRT is a sticky
#                 note and one whose /IRT is the caret on page 3.
cat > "$work/outline.pdf" <<'PDF'
%PDF-1.7
1 0 obj << /Type /Catalog /Pages 2 0 R /Outlines 10 0 R >> endobj
2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >> endobj
3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> endobj
4 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> endobj
5 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >> endobj
10 0 obj << /Type /Outlines /First 11 0 R /Last 13 0 R /Count 2 >> endobj
11 0 obj << /Title (Chapter 1) /Parent 10 0 R /Next 13 0 R /First 12 0 R /Last 12 0 R /Count -1 /Dest [3 0 R /XYZ 0 792 0] >> endobj
12 0 obj << /Title (Section 1.1) /Parent 11 0 R /Dest [4 0 R /XYZ 0 500 0] >> endobj
13 0 obj << /Title (Chapter 2) /Parent 10 0 R /Prev 11 0 R /Dest [5 0 R /XYZ 0 792 0] >> endobj
trailer << /Root 1 0 R >>
%%EOF
PDF
# The hand-written file has no cross-reference table; mutool rebuilds it.
mutool clean "$work/outline.pdf" outline.pdf

# links.pdf    Links on page 1: "See Section 3" to page 3, 300 pt from the top; a citation
#              "[2]" to page 2 with no position (a numbered reference list, where entry 2
#              runs over two lines); and a web link to https://example.org.
cat > "$work/links.pdf" <<'PDF'
%PDF-1.7
1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >> endobj
6 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >>
  /Contents 7 0 R /Annots [10 0 R 11 0 R 12 0 R] >> endobj
7 0 obj << >> stream
BT /F1 12 Tf 72 700 Td (See Section 3 for details) Tj ET
BT /F1 12 Tf 72 660 Td (As shown before) Tj ET
BT /F1 12 Tf 200 660 Td ([2]) Tj ET
BT /F1 12 Tf 72 620 Td (Visit example.org) Tj ET
endstream endobj
10 0 obj << /Type /Annot /Subtype /Link /Rect [72 695 220 712] /Border [0 0 0] /Dest [5 0 R /XYZ 0 492 0] >> endobj
11 0 obj << /Type /Annot /Subtype /Link /Rect [199 655 216 672] /Border [0 0 0] /Dest [4 0 R /Fit] >> endobj
12 0 obj << /Type /Annot /Subtype /Link /Rect [72 615 200 632] /Border [0 0 0] /A << /S /URI /URI (https://example.org) >> >> endobj
4 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >> /Contents 8 0 R >> endobj
8 0 obj << >> stream
BT /F1 10 Tf 72 700 Td (1. A. Author, First paper title, Journal 1 \(2020\).) Tj ET
BT /F1 10 Tf 72 686 Td (2. B. Author, Second paper with a title long enough) Tj ET
BT /F1 10 Tf 84 672 Td (to wrap onto a second line, Journal 2 \(2021\).) Tj ET
BT /F1 10 Tf 72 658 Td (3. C. Author, Third paper, Journal 3 \(2022\).) Tj ET
BT /F1 10 Tf 72 644 Td (4. D. Author, Fourth paper, Journal 4 \(2023\).) Tj ET
endstream endobj
5 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >> /Contents 9 0 R >> endobj
9 0 obj << >> stream
BT /F1 12 Tf 72 700 Td (Page three, top.) Tj ET
BT /F1 12 Tf 72 480 Td (Section 3 starts here.) Tj ET
endstream endobj
trailer << /Root 1 0 R >>
%%EOF
PDF
mutool clean "$work/links.pdf" links.pdf

# form.pdf     A form (AcroForm) on two pages. Page 1, labels at x = 72 and fields from
#              x = 150, from the top: "name" (text; a second widget of the same field is on
#              page 2), "address" (multi-line text), "subscribe" (checkbox, on state Yes),
#              "size" (radio buttons S, M, L), "country" (combo box: Japan, Italy, France,
#              Germany), "colour" (list box: Red, Green, Blue, Yellow), "id" (read-only
#              text, A-1234), "zip" (text, at most 5 characters) and "signature" (an
#              empty signature field). Values are empty unless given.
cat > "$work/form.pdf" <<'PDF'
%PDF-1.7
1 0 obj << /Type /Catalog /Pages 2 0 R /AcroForm 5 0 R >> endobj
2 0 obj << /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >> endobj
5 0 obj << /Fields [10 0 R 13 0 R 14 0 R 15 0 R 19 0 R 20 0 R 21 0 R 22 0 R 23 0 R]
  /DA (/Helv 0 Tf 0 g) /DR << /Font << /Helv 6 0 R /ZaDb 7 0 R >> >> /NeedAppearances true >> endobj
6 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >> endobj
7 0 obj << /Type /Font /Subtype /Type1 /BaseFont /ZapfDingbats >> endobj
3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >>
  /Contents 8 0 R /Annots [11 0 R 13 0 R 14 0 R 16 0 R 17 0 R 18 0 R 19 0 R 20 0 R 21 0 R 22 0 R 23 0 R] >> endobj
8 0 obj << >> stream
BT /F1 12 Tf 72 698 Td (Name) Tj 0 -50 Td (Address) Tj 0 -84 Td (Subscribe) Tj 0 -40 Td (Size) Tj
0 -50 Td (Country) Tj 0 -60 Td (Colour) Tj 0 -80 Td (ID) Tj 0 -40 Td (ZIP) Tj 0 -70 Td (Signature) Tj ET
BT /F1 10 Tf 172 528 Td (S) Tj 50 0 Td (M) Tj 50 0 Td (L) Tj ET
endstream endobj
4 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >>
  /Contents 9 0 R /Annots [12 0 R] >> endobj
9 0 obj << >> stream
BT /F1 12 Tf 72 698 Td (Name again) Tj ET
endstream endobj
10 0 obj << /FT /Tx /T (name) /DA (/Helv 12 Tf 0 g) /Kids [11 0 R 12 0 R] >> endobj
11 0 obj << /Type /Annot /Subtype /Widget /Parent 10 0 R /Rect [150 692 400 712] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
12 0 obj << /Type /Annot /Subtype /Widget /Parent 10 0 R /Rect [150 692 400 712] /P 4 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
13 0 obj << /Type /Annot /Subtype /Widget /FT /Tx /T (address) /Ff 4096 /DA (/Helv 10 Tf 0 g) /Rect [150 600 400 660] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
14 0 obj << /Type /Annot /Subtype /Widget /FT /Btn /T (subscribe) /V /Off /AS /Off /Rect [150 560 166 576] /P 3 0 R /F 4 /DA (/ZaDb 0 Tf 0 g) /MK << /BC [0.5 0.5 0.5] /CA (4) >>
  /AP << /N << /Yes 30 0 R /Off 31 0 R >> >> >> endobj
15 0 obj << /FT /Btn /T (size) /Ff 49152 /V /Off /Kids [16 0 R 17 0 R 18 0 R] >> endobj
16 0 obj << /Type /Annot /Subtype /Widget /Parent 15 0 R /AS /Off /Rect [150 522 166 538] /P 3 0 R /F 4 /DA (/ZaDb 0 Tf 0 g) /MK << /BC [0.5 0.5 0.5] /CA (l) >> /AP << /N << /S 32 0 R /Off 31 0 R >> >> >> endobj
17 0 obj << /Type /Annot /Subtype /Widget /Parent 15 0 R /AS /Off /Rect [200 522 216 538] /P 3 0 R /F 4 /DA (/ZaDb 0 Tf 0 g) /MK << /BC [0.5 0.5 0.5] /CA (l) >> /AP << /N << /M 32 0 R /Off 31 0 R >> >> >> endobj
18 0 obj << /Type /Annot /Subtype /Widget /Parent 15 0 R /AS /Off /Rect [250 522 266 538] /P 3 0 R /F 4 /DA (/ZaDb 0 Tf 0 g) /MK << /BC [0.5 0.5 0.5] /CA (l) >> /AP << /N << /L 32 0 R /Off 31 0 R >> >> >> endobj
19 0 obj << /Type /Annot /Subtype /Widget /FT /Ch /T (country) /Ff 131072 /Opt [(Japan) (Italy) (France) (Germany)] /DA (/Helv 12 Tf 0 g) /Rect [150 470 300 490] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
20 0 obj << /Type /Annot /Subtype /Widget /FT /Ch /T (colour) /Opt [(Red) (Green) (Blue) (Yellow)] /DA (/Helv 12 Tf 0 g) /Rect [150 380 300 440] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
21 0 obj << /Type /Annot /Subtype /Widget /FT /Tx /T (id) /Ff 1 /V (A-1234) /DA (/Helv 12 Tf 0 g) /Rect [150 330 300 350] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
22 0 obj << /Type /Annot /Subtype /Widget /FT /Tx /T (zip) /MaxLen 5 /DA (/Helv 12 Tf 0 g) /Rect [150 290 230 310] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
23 0 obj << /Type /Annot /Subtype /Widget /FT /Sig /T (signature) /Rect [150 200 350 250] /P 3 0 R /F 4 /MK << /BC [0.5 0.5 0.5] >> >> endobj
30 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 16 16] /Resources << /Font << /ZaDb 7 0 R >> >> >> stream
0.5 G 0.5 0.5 15 15 re S BT /ZaDb 12 Tf 0 g 2.5 3.5 Td (4) Tj ET
endstream endobj
31 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 16 16] >> stream
0.5 G 0.5 0.5 15 15 re S
endstream endobj
32 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 16 16] /Resources << /Font << /ZaDb 7 0 R >> >> >> stream
0.5 G 0.5 0.5 15 15 re S BT /ZaDb 10 Tf 0 g 3.5 4.5 Td (l) Tj ET
endstream endobj
trailer << /Root 1 0 R >>
%%EOF
PDF
mutool clean "$work/form.pdf" form.pdf

for i in 1 2 3 4 5 6; do
    printf '%%%%MediaBox 0 0 300 400\n%%%%Font F1 Helvetica\nBT /F1 24 Tf 40 300 Td (Sheet %s) Tj ET\n' "$i" > "$work/l$i.txt"
done
mutool create -o "$work/labels.pdf" "$work"/l*.txt
cat > "$work/labels.js" <<'JS'
var doc = Document.openDocument(scriptArgs[0]);
doc.setPageLabels(0, "r", "", 1);
doc.setPageLabels(3, "D", "", 1);
doc.setPageLabels(5, "D", "A-", 1);
doc.save(scriptArgs[1], "compress");
JS
mutool run "$work/labels.js" "$work/labels.pdf" labels.pdf

{
    echo "%%MediaBox 0 0 612 792"
    echo "%%Font F1 Helvetica"
    echo "BT /F1 12 Tf 72 700 Td (Name: ____________________) Tj ET"
    echo "BT /F1 12 Tf 72 670 Td (Date: __________    Place: __________) Tj ET"
    echo "BT /F1 12 Tf 72 640 Td (snake_case and a__b are no blanks) Tj ET"
    echo "BT /F1 12 Tf 0 1 -1 0 500 300 Tm (Turned: ________) Tj ET"
} > "$work/blanks1.txt"
{
    echo "%%MediaBox 0 0 612 792"
    echo "%%Font F1 Helvetica"
    echo "BT /F1 10 Tf 72 700 Td (Surname: ............................) Tj ET"
    echo "BT /F1 10 Tf 72 670 Td (City: . . . . . . . . . .) Tj ET"
    echo "BT /F1 10 Tf 72 655 Td (Note: \\205\\205\\205\\205) Tj ET"
    echo "BT /F1 10 Tf 72 640 Td (Phone:) Tj ET"
    echo "0.5 w 110 638 m 250 638 l S"
    echo "BT /F1 10 Tf 300 640 Td (Underlined text) Tj ET"
    echo "0.5 w 300 638 m 380 638 l S"
    echo "BT /F1 10 Tf 72 600 Td (Email:) Tj ET"
    echo "0.5 w 110 592 150 20 re S"
    echo "72 560 128 1 re f"
    echo "0.5 w 36 520 m 576 520 l S"
} > "$work/blanks2.txt"
mutool create -o blanks.pdf "$work/blanks1.txt" "$work/blanks2.txt"
