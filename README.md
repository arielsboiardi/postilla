<p align="center">
  <img src="apple/Postilla/Workspace/Assets.xcassets/AppIcon.appiconset/mac-256.png" width="128" height="128" alt="Postilla's icon: the page of an old book, with an illuminated P and notes in the margin">
</p>

<h1 align="center">Postilla</h1>

<p align="center">
  <b>Read PDFs and write in their margins, as readers always have.</b><br>
  A free, open-source PDF reader and annotator for Mac, Windows and Linux.<br>
  No subscription, no account, no cloud.
</p>

<p align="center">
  <a href="https://github.com/arielsboiardi/postilla/releases/latest/download/Postilla-macOS.zip"><img src="docs/download/macos.svg" width="260" height="72" alt="Download for macOS"></a>
  <a href="https://github.com/arielsboiardi/postilla/releases/latest/download/Postilla-Windows-x64.zip"><img src="docs/download/windows.svg" width="260" height="72" alt="Download for Windows"></a>
  <a href="https://github.com/arielsboiardi/postilla/releases/latest/download/Postilla-Linux-x86_64.flatpak"><img src="docs/download/linux.svg" width="260" height="72" alt="Download for Linux"></a>
</p>

<p align="center">
  <sub>
    Linux on ARM: <a href="https://github.com/arielsboiardi/postilla/releases/latest/download/Postilla-Linux-aarch64.flatpak">aarch64 Flatpak</a> ·
    <a href="https://github.com/arielsboiardi/postilla/releases">All releases and install notes</a> ·
    iPhone and iPad: not released yet ·
    <a href="#build">Build from source</a>
  </sub>
</p>

> [!NOTE]
> **NoteIt is now Postilla.** Same app, new name: a *postilla* was a note written in the
> margin of a medieval book. Your books need not be medieval. This repository moved from
> `arielsboiardi/noteit` to `arielsboiardi/postilla`, and the old links redirect. Files you
> annotated with NoteIt open in Postilla just as before.

> [!WARNING]
> **Early version.** Postilla is young (0.x): expect rough edges and changes between
> versions. Annotations are standard, so other readers can always open your files, but
> keep backups of the ones that matter. Bug reports are welcome.

![A page proofread in Postilla and exported: the page with its marks, and beside it, in a wider margin, each edit written out, numbered and tied to its mark by a line](docs/export-proof.png)

## What sets it apart

- **Standard PDF annotations, everywhere.** Everything you mark is saved in the PDF itself,
  as the PDF standard defines it: it shows up, and can be edited, in Preview, Acrobat and
  any other reader. No sidecar files, no private format, nothing to export.
- **One app on every system.** The Apple app (SwiftUI, PDFKit) and the Windows and Linux app
  (Qt, MuPDF) work alike, and the same file moves freely between them.
- **Free, with every feature.** No subscription and no paid tier: organizing pages, merging
  PDFs and proofreading marks are included, as is everything else.
- **Proofreading as Acrobat does it.** Strike out, replace and insert text with standard
  caret marks that Acrobat and other readers show as edits.
- **Proofs you can hand on.** Export Annotations puts each page beside a margin where every
  edit and note is written out, numbered and tied to its mark: "Replace “recieve” →
  “receive”", "Insert “always” after “cannot”". Send it as a PDF, print it, or export the
  same list as Markdown. The original file isn't touched.
- **Marks you can fix.** Drag the handles at a highlight's ends to change the text it
  covers; touching marks of the same kind and colour join into one.
- **Lines you can reshape.** The pen draws freehand or a smooth line through points you
  place; move a point and the line bends there. Open lines can end in arrows.
- **Made for reading papers.** Hover a link for a preview of its target; a citation shows
  just the reference it points to. Back and forward through jumps, a loupe, page colours
  (dark, night, sepia, solarized).
- **Follows the file.** A PDF changed by another app (a LaTeX build, say) is read again; if
  you have unsaved changes too, Postilla asks which version to keep. Digitally signed PDFs
  are never rewritten behind your back.
- **Your file, kept as it was.** On the Mac, saving adds your changes after the file's own
  bytes, as the PDF standard allows, instead of writing the file anew: what you didn't
  change stays byte for byte, and signatures stay valid for what they signed.

## Features

- **Annotate and Fill & Sign tabs**, each opening its tools, in islands floating over the
  pages; the page number in a corner of its own, stepping aside when a page runs under it.
  Windows narrow enough for two side by side
- **Annotate:** highlight, underline (straight or squiggly), strikethrough, replace and
  insert text, pen (freehand or line), sticky note, area (a box around a figure or
  equation, solid or dashed, with a fill colour), text box. Each tool remembers its colour
- **A bar over selected text** to highlight, underline, strike or copy it
- **Edit annotations:** click one to change its colour, width or note; drag notes, drawings
  and areas; Delete removes. A note on any annotation, shown as a post-it in the margin
- **Page overview** (⌥⌘G): select pages, then rotate, delete, drag to a new place, copy and
  paste between documents; insert blank pages or the pages of another PDF (all, or ranges
  as in a print dialog, "1–3, 7"), or drop PDFs between pages to merge them; a new
  document from the selected pages
- **Fill in forms:** a form opens as a static page, with a bar offering to turn its fields
  on (or Annotate ▸ Fill In Form Fields, in both apps). Then click a text field to type (Tab
  and ⇧Tab move between fields), tick checkboxes and radio buttons, pick from combo boxes
  and lists; each change is one undo step
- **Fill & Sign:** Text, Signature, Date, Checkmark, Cross, Stamp and Image tools. Draw a
  signature, type your name in a handwriting font, or make one from a picture of it on paper
  (it becomes ink) or a PDF or SVG (kept as vectors); place it with the Signature tool (click,
  or drag to size), or with a click on a "Sign here" flag or an empty signature field. Stamps,
  marks and signatures come in a choice of inks or a colour of your own, and can be recoloured
  after they're placed
- **Stamps** (in Fill & Sign): the standard ones (Approved, Draft, Confidential…) and your own
  text stamps (optionally with the date and time); pictures with the Image tool; resizing keeps
  their proportions
- **Sidebar:** thumbnails, outline, annotation list, search
- **Tabs** and a Home screen with recent files; each file reopens where you left it
- **Print** with or without annotations, which also saves a flattened copy
- **Export annotations** (⇧⌘E; Ctrl+Shift+E on Windows and Linux) as a Markdown list, or as a proof to hand
  to someone: each page beside a margin where every note and edit is written out
  ("Replace “teh” → “the”", "Insert “not” after “is”"), numbered and tied to its mark by
  a line. The print panel's *Notes in margin* prints the same proof
- **Presentation** (⌥⌘P; Ctrl+Alt+P on Windows and Linux): the pages one at a time,
  filling the screen, on black. Arrows, Space or a click to move on; type a page number
  and Return to jump; B or W blacks or whites the screen out; Esc returns to the editor
  on the page shown last
- Autosave, undo and redo, password-protected PDFs

Shortcuts: ⇧⌘A annotate mode, ⌃⌘1–9 tools, ⌘F search, ⌃⌘S sidebar, ⌥⌘I properties,
⌥⌘G page overview, ⌘[ / ⌘] back and forward through page jumps, ⌘+ / ⌘− / ⌘0 zoom,
⌥⌘P presentation. On Windows and Linux ⌘ is Ctrl and ⌥ is Alt (see the
[desktop README](desktop/README.md)).

## How it compares

Postilla (the Apple app and the Windows and Linux app) next to other PDF annotators.
✅ yes · ◐ partly · — no · paid: only with a paid version or subscription · ? not known.
Other apps as of December 2026, free versions; corrections are welcome.

| Feature                                   | Postilla | Preview | Acrobat Reader | PDF Expert | Foxit PDF Reader | Skim | Okular | Xournal++ |
| ----------------------------------------- | :------: | :-----: | :------------: | :--------: | :--------------: | :--: | :----: | :-------: |
| Saves standard PDF annotations¹           |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ◐   |   ✅   |     —     |
| Saves only the changes, after the file⁴   |    ◐     |    —    |       ✅       |     ?      |        ?         |  —   |   ?    |     —     |
| Highlight, underline, strikethrough       |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |    ✅     |
| Squiggly underline                        |    ✅    |    —    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |     —     |
| Insert and replace text (proofreading)    |    ✅    |    —    |       ✅       |     —      |        ✅        |  —   |   —    |     —     |
| Change a mark's text afterwards (handles) |    ✅    |    —    |       —        |     —      |        —         |  —   |   —    |     —     |
| Sticky notes                              |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |     —     |
| A note on any annotation                  |    ✅    |    —    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |     —     |
| Freehand pen                              |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |    ✅     |
| Pressure-sensitive pen                    |    —     |    —    |       —        |    paid    |        —         |  —   |   —    |    ✅     |
| Eraser for pen strokes                    |    —     |    —    |       —        |    paid    |        ✅        |  —   |   —    |    ✅     |
| Smooth curves with editable points        |    ✅    |    —    |       —        |     —      |        —         |  —   |   —    |     —     |
| Rectangle                                 |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |    ✅     |
| Straight line, arrow                      |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |    ✅     |
| Dashed outlines, separate fill colour     |    ✅    |    —    |       ✅       |    paid    |        ✅        |  —   |   —    |     —     |
| Text box                                  |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  ✅  |   ✅   |    ✅     |
| Stamps and visible signatures             |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  —   |   ✅   |     —     |
| Signature from a picture or vector file   |    ✅    |    ◐    |       ✅       |    paid    |        ✅        |  —   |   —    |     —     |
| Checkmark, cross and date tools           |    ✅    |    —    |       ✅       |    paid    |        ✅        |  —   |   —    |     —     |
| Fill in forms                             |    ✅    |   ✅    |       ✅       |    paid    |        ✅        |  —   |   ✅   |     —     |
| Annotation list in the sidebar            |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ✅  |   ✅   |     —     |
| Export annotations as text or Markdown    |    ✅    |    —    |      paid      |    paid    |        ◐         |  ✅  |   —    |     —     |
| Print, with or without annotations        |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ✅  |   ✅   |    ✅     |
| Flattened copy (Save as PDF from Print)   |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ✅  |   ✅   |    ✅     |
| Replies, author, review status            |    —     |    —    |       ✅       |    paid    |        ✅        |  —   |   ✅   |     —     |
| Rotate, delete and rearrange pages        |    ✅    |   ✅    |      paid      |    paid    |       paid       |  —   |   —    |    ✅     |
| Insert or merge pages                     |    ✅    |   ✅    |      paid      |    paid    |       paid       |  —   |   —    |    ✅     |
| Edit the PDF's own text²                  |    —     |    —    |      paid      |    paid    |       paid       |  —   |   —    |     —     |
| Reloads when the file changes on disk     |    ✅    |    —    |       —        |     —      |        —         |  ✅  |   ✅   |     —     |
| Reopens a file where you left off         |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ✅  |   ✅   |     —     |
| Back and forward through page jumps       |    ✅    |   ✅    |       ✅       |     ✅     |        ✅        |  ✅  |   ✅   |     —     |
| Full-screen presentation                  |    ◐³    |   ✅    |       ✅       |     —      |        ✅        |  ✅  |   ✅   |    ✅     |
| Runs on                                   |  Mac, iPad, iPhone, Windows, Linux  | Mac | Mac, Windows | Mac, iPad, iPhone | Mac, Windows | Mac | Linux, Windows | Mac, Windows, Linux |

¹ Annotations other readers can show and edit. **Skim** keeps its notes in the file's
extended attributes, outside the PDF (lost when the file is emailed or synced by many
services); it writes them into the PDF only on export, after which Skim can't edit them.
**Xournal++** keeps them in its own `.xopp` file next to the PDF; exporting a PDF flattens
them into the page. **Okular** saves standard annotations into the PDF; older versions kept
them in a file of their own. **PDF Expert** is free only for reading: every tool
that changes a PDF needs its subscription.

² PDF is a final-form format, made to show a page exactly as it was laid out rather than to
be edited: text is stored as glyphs placed one by one, with no paragraphs to reflow and
often only the letters already used in its fonts. Editors work around this, and the result
can shift or break the layout. Postilla annotates instead and leaves the page as it is;
editing text may come later.

³ On Mac, Windows and Linux: not yet on iPad or iPhone.

⁴ An incremental update (ISO 32000): the file's bytes are kept and the changes added after
them, so nothing else in the file is touched and a signed file keeps valid signatures.
**Postilla** does this on the Mac (see [Saving](#saving)); on Windows and Linux it still
writes the whole file. **Preview** writes the whole file anew. **Skim** and **Xournal++**
don't write annotations into the file itself (see ¹).

## Build

Requires Xcode 16 or newer. Targets macOS 15+ and iOS 18+.

```bash
open apple/Postilla.xcodeproj
```

Pick the *My Mac* or an iOS simulator destination and run. Source files live in
`apple/Postilla/` as a synchronized folder: new files are picked up automatically.

To sign with your Apple developer team (needed for a device), copy
`apple/Config/Local.xcconfig.example` to `apple/Config/Local.xcconfig` and fill in your team ID.
Git ignores that file, so keep the team out of Xcode's Signing settings: a team picked
there is written into the project file.

## Layout

| Path | What |
|---|---|
| `apple/` | The macOS and iOS app (SwiftUI, PDFKit) |
| `apple/Postilla/App/` | App entry point, menu commands |
| `apple/Postilla/Document/` | `PDFFileDocument` — loading and saving |
| `apple/Postilla/Editor/` | `EditorState` (tools, undo, search), annotation factory |
| `apple/Postilla/Views/` | `AnnotatingPDFView` (mouse/touch input), sidebar, toolbar, inspector |
| `apple/Postilla/Workspace/` | Home screen, tabs, recent files |
| `apple/Postilla/Support/` | Cross-platform type aliases and helpers |
| `apple/Packages/Palimpsest/` | Palimpsest, Postilla's own library for saving PDFs as updates — see its [design](apple/Packages/Palimpsest/DESIGN.md) |
| `apple/Config/` | Info.plist, entitlements, signing settings |
| `desktop/` | The Windows and Linux app (Qt Quick, C++, MuPDF) — see its [README](desktop/README.md) |

## Saving

The Apple app saves through **Palimpsest**, Postilla's own PDF library (Swift, GPLv3, in
`apple/Packages/Palimpsest`; no PDFium, MuPDF or qpdf). A save is an incremental update, as
ISO 32000 allows: the file's original bytes are kept as they were, and only the objects that
changed are written after them. PDFKit still shows the document and makes the edits;
Palimpsest takes from PDFKit's copy only what changed and adds it to the file. So:

- what PDFKit doesn't know stays in the file: tagged structure (accessibility), optional
  content, XMP metadata, embedded files, named destinations (links into the file by name,
  `paper.pdf#chapter-two`, keep working);
- digitally signed PDFs can be annotated as Acrobat does it: the update comes after the
  signed bytes, which the signatures still cover. Postilla asks before saving one, and never
  writes one anew;
- saves of large files are fast: only what changed is written, at the end of the file;
- the saves of one session are merged into a single update when the document closes, so
  autosave doesn't leave a trail of small updates behind.

Settings ▸ "Add changes to the end of the file" (on by default) turns this off. Encrypted
PDFs are still saved whole, through PDFKit, and so is a file whose changes can't be
written as an update; a bar says why the first time. A whole save through PDFKit writes
the file anew, and before macOS 27 it also drops the file's named destinations; Postilla
gives each link its destination first, so links within the file keep working.

**Trial: "Edit annotations without PDFKit".** With this setting (off by default, for files
opened after turning it on), the annotations Postilla makes (highlights, underlines,
strikeouts, carets, notes, text boxes, stamps, areas, lines and drawings) are kept and
changed by Palimpsest itself, and PDFKit only shows them: what PDFKit doesn't keep in an
annotation stays as the file has it.

The Windows and Linux app saves through MuPDF, which writes the whole file.

## License

Postilla is free software: you can redistribute it and/or modify it under the terms of the
[GNU General Public License](LICENSE) as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version (`GPL-3.0-or-later`).

It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
[LICENSE](LICENSE) for details.

Copyright © 2026 Ariel S. Boiardi

### Name and icon

The license covers the source code only. The names "Postilla" and "Postilla PDF" and the app icon
are not licensed under the GPL. If you distribute a modified version,
give it a different name and icon so it is not mistaken for the official app.

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first: contributors
are asked to sign a Contributor License Agreement.
