# Postilla for Windows and Linux

The desktop version of Postilla, built with **Qt 6 (Qt Quick)**, **C++17** and **MuPDF**.
The Apple version (SwiftUI + PDFKit) lives at the root of this repository. Both save
standard PDF annotations, so files move freely between them.

**Status:** on a par with the Apple app: reading, annotating, and rotating and deleting
pages.

- **Tabs** in the title bar: beside the system's window buttons on macOS; on Windows and
  Linux with the app's own window buttons in each system's style (via QWindowKit, which
  keeps Windows' snap layouts, shadow and resizing). A **Home** tab with recent files
  (search, thumbnails, Open…), the open tabs restored at launch, each file reopening
  where it was last read, drag and drop.
- **Toolbar islands:** the sidebar, two pages, page overview and Hand on the left; the
  Annotate and Fill & Sign tabs in the middle, each opening its tools under them; page
  colours, the loupe and zoom on the right. The side islands match in width and give up
  buttons in step as the window narrows (all stay in the View menu); below 824 px the
  sidebar steps aside, so the window can narrow to 600 px.
- **Page number** in the bottom-right corner, with up and down arrows; it steps aside
  when a page runs under it, and comes back on page changes, under the pointer and while
  typing a number.
- **Back and Forward** through page jumps (links, outline, thumbnails, search, the page
  number): buttons in the bottom-left corner after a jump, until you read on; always
  Alt+Left / Alt+Right (⌘[ / ⌘] on macOS), the View menu and a mouse's side buttons.
- **Sidebar:** page thumbnails, outline, annotations (by page; click one to go to it,
  edit its note in place, right-click to delete), search (Ctrl+F; results with context).
  Drag its edge to resize, narrow it to close.
- **Pages:** continuous scrolling, zoom (toolbar, Ctrl+wheel, pinch, Ctrl +/−/0); single,
  two-page and two-page-with-cover layouts; page colours (dark, night, sepia,
  solarized); loupe; page overview (select, open, rotate, delete).
- **Text selection:** drag (across pages too), double-click a word, triple-click a line,
  Shift-click to extend, Select All, Copy, right-click menu.
- **Links:** click to follow; hover for a preview of the target. A citation linking to a
  page of numbered references previews just that reference.
- **Annotations:** highlight, underline, strikethrough (drag over text), pen, note
  (click, then type) and area (drag a box), each tool with its own colour; a bar over
  selected text to highlight, underline or strike it; marks that touch one of the same
  kind and colour join it. With the select tool, click an annotation for a bar to change
  its colour, line width or note, or delete it (Delete works too); drag notes, drawings
  and areas to move them, an area's grips to resize it, and the handles at a mark's ends
  to change the text it covers. The pen draws freehand or, with its Line stroke, a smooth
  line through points placed with clicks (a click on the first point closes it into a
  loop); drag a selected Line's points to reshape it, or the handles between them to bend
  it there, and double-click a point to remove it. Lines open the same in the Apple app.
  With a drawing tool, a click on one of its own kind selects it. Marks with a note show
  a post-it in the margin. Undo and redo; changes are saved to the file by themselves.
- **Forms:** click a text field to type in it (Tab and Shift+Tab move between fields,
  Return or a click elsewhere keeps the text, Esc drops it), tick checkboxes and radio
  buttons, pick from combo boxes and lists. Each change is one undo step.
- **Fill & Sign:** a third mode beside View and Annotate (with no tool picked, clicks fill
  in fields). Text and Date make text boxes (the date in a style picked from its ▾); Checkmark
  and Cross tick boxes; the Signature tool places a saved signature, drawn, typed in a
  handwriting font or made from a file (a picture becomes ink in the colour you pick; a PDF or
  SVG stays vector, in its own colours); the Stamp tool a standard stamp (Approved, Draft,
  Confidential…) or a text stamp of your own (optionally dated); the Image tool a picture.
  Click to place one, or drag to size it; drag a corner to resize it in proportion. Unsigned
  signature fields are flagged "Sign here": a click signs them. Stamps, marks and signatures
  come in a choice of inks or a colour of your own, and their bar recolours them once placed.
  They're kept in the app's data folder and look the same in the Apple app.
- **Changes from other apps:** a file changed on disk is read again. If it changed here
  too and that isn't saved yet, a bar asks which version to keep.
- **Print** (Ctrl+P) from the app's own dialog, with a preview: printer, copies, pages,
  paper, two-sided and black & white, as far as the printer's driver offers them.
  *Printer Settings…* has the rest of the driver's settings (tray, quality, stapling…):
  the driver's own window on Windows, its options as CUPS lists them on Linux. With or
  without annotations, or with *Notes in margin*: each page beside a margin where its
  annotations are written out. *Save as PDF* there writes a flattened copy, the text
  kept as text.
- **Export Annotations** (File menu, Ctrl+Shift+E): a PDF with each page beside a margin
  where every note and edit is written out ("Replace “teh” → “the”"), numbered and tied
  to its mark by a line, or the same list as Markdown. As in the Apple app, numbers and
  Markdown alike; the file itself isn't changed.
- **Presentation** (View ▸ Start Presentation, Ctrl+Alt+P; ⌥⌘P on macOS): the pages one
  at a time, full screen on the window's screen, scaled to fit on black, from the current
  page. Next: Right, Down, Space, Return, Page Down or a click (a click on a link follows
  it); previous: Left, Up, Backspace, Page Up, Shift+Space or a right click; Home and End
  for the first and last page. Type a page number and Return to go there (Esc clears it).
  B or . blacks the screen out, W or , whites it out; any other key brings the page back.
  Esc or Ctrl+W ends it, back in the editor on the page shown last (Back returns to where
  it started). The pointer hides after 2 s without moving. As in the Apple app.
- **Document Info** window (Ctrl+I), password-protected PDFs.
- **Menus:** the menu bar on macOS; elsewhere a ≡ menu at the end of the tab bar, or
  (View ▸ Show Menu Bar) a menu bar above the tabs.

Shortcuts follow the Apple app with ⌘ as Ctrl; its ⌃⌘ shortcuts are Ctrl+Shift and its
⌥⌘ ones Ctrl+Alt (e.g. Ctrl+Shift+S for the sidebar, Ctrl+Alt+2 for two pages,
Ctrl+Alt+P for the presentation).

## Build

Needs CMake 3.21+, Ninja, a C++17 compiler, Qt 6.9+ (Quick, Quick Controls 2) and MuPDF.
On Windows and Linux it also uses [QWindowKit](https://github.com/stdware/qwindowkit)
(Apache-2.0) for the title bar: an installed copy if CMake finds one, otherwise CMake
downloads version 1.5.0 with git when configuring. It needs Qt's private headers.

### macOS (for development)

```bash
brew install qt mupdf ninja cmake
cmake -S desktop -B desktop/build -G Ninja -DCMAKE_PREFIX_PATH="$(brew --prefix qt)" -DMUPDF_ROOT="$(brew --prefix mupdf)"
cmake --build desktop/build
open desktop/build/Postilla.app
```

### Linux (Debian/Ubuntu)

```bash
sudo apt install cmake ninja-build g++ git pkg-config qt6-base-dev qt6-base-private-dev qt6-declarative-dev qt6-declarative-private-dev libmupdf-dev libfreetype-dev libharfbuzz-dev libopenjp2-7-dev libjpeg-dev libjbig2dec0-dev libgumbo-dev libmujs-dev zlib1g-dev
cmake -S desktop -B desktop/build -G Ninja
cmake --build desktop/build
```

Package names differ between distributions, and the distribution's Qt must be 6.9 or newer.

### Windows

Install Qt 6.9+ with the Qt online installer (MSVC 2022 kit). MuPDF has no vcpkg port:
build its static libraries from the source release with
`msbuild platform/win32/mupdf.sln /t:mutool /p:Configuration=Release /p:Platform=x64 /p:PlatformToolset=v143`,
put `include/` and the `lib*.lib` files from `platform/win32/x64/Release/` in one folder
(`include/`, `lib/`), and configure with `-DCMAKE_PREFIX_PATH=<Qt dir>` and
`-DMUPDF_ROOT=<that folder>`. The Windows job in `.github/workflows/desktop.yml` does
exactly this.

### Flatpak (Linux)

```bash
flatpak-builder --user --install --force-clean build-flatpak desktop/flatpak/io.github.arielsboiardi.Postilla.yml
```

Needs `org.kde.Sdk//6.10` from Flathub. The manifest builds MuPDF from source and runs
the tests. CI builds the same Flatpak on every change to `desktop/`.

## Tests

```bash
cmake --build desktop/build && ctest --test-dir desktop/build --output-on-failure
```

They use the PDFs in `tests/data/` (regenerate them with `tests/data/make-fixtures.sh`)
and drive the real interface offscreen, with simulated mouse and keyboard input. Each
suite also runs as on Windows (`*-other`) and Linux (`*-linux`): `POSTILLA_PLATFORM=windows`
(or `other`) or `=linux` makes a Mac build use those shortcuts, the ≡ menu and that
system's window buttons in a frameless window, which also helps to try them by hand.

## Layout

| Path | What |
|---|---|
| `src/engine/` | `MuDocument`: the only code that calls MuPDF (all calls wrapped in `fz_try`) |
| `src/PdfDocument.*` | The document as seen from QML |
| `src/PageImageProvider.*` | Draws pages on worker threads (`image://pages/<doc>/<page>`) |
| `src/PageAppearance.*` | Page colours (recolours rendered pages) |
| `src/TextSelection.*` | The text selection, across pages; copying |
| `src/Workspace.*`, `src/RecentFiles.*` | Tabs and the session; recent files |
| `src/ReadingPositions.*` | Where each file was last read |
| `src/OutlineModel.*`, `src/SearchModel.*` | Sidebar outline and search |
| `src/LinkPreviewer.*` | What a link preview shows (port of `LinkPreviewer.swift`) |
| `src/WindowFrame.*`, `qml/WindowButtons.qml` | The tab bar as the title bar on Windows and Linux (QWindowKit) |
| `src/IconProvider.*`, `icons/` | Lucide icons (ISC licence), tinted to the theme |
| `tests/` | Engine and interface tests, test PDFs |
| `qml/` | Interface: `Main`, `TabBar`, `HomeView`, `DocumentPane` (one tab), `DocumentView` (pages), `Presentation` (full screen), `TopBar`, `Sidebar`, `AppActions`/`AppMenus`, `Theme`, `AppSettings` |

## Checking the interface without a screen

`POSTILLA_SNAPSHOT=out.png` saves the window after 2.5 s and quits:

```bash
POSTILLA_SNAPSHOT=out.png QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software ./Postilla file.pdf
```

## License

GPL-3.0-or-later, like the rest of Postilla. MuPDF is licensed under the AGPL-3.0, so a
build of this app that includes MuPDF is distributed under the AGPL-3.0 as a whole.
QWindowKit is licensed under the Apache-2.0; Windows and Linux builds that include it
must ship its licence notice.
