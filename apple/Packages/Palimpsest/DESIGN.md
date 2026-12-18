# Palimpsest: design

Palimpsest is Postilla's own library for changing PDF files. It writes every change as an
**incremental update** (ISO 32000-2, 7.5.6): the file's original bytes stay as they are,
and changed and new objects are appended after them, with a new cross-reference section
and a trailer whose /Prev points to the one before. A palimpsest is a page written over
without the old writing being erased.

Status: milestones 0–7 are built, on branch `palimpsest` (see "What is built" below).
The Mac app saves through Palimpsest, behind a setting that is on by default. Encryption
(milestone 8) is next.

| Decision | Choice |
|---|---|
| Name | Palimpsest (Swift module `Palimpsest`) |
| Where | A local Swift package in Postilla at `apple/Packages/Palimpsest`, moved to its own repository later (at 1.0 at the earliest) |
| Licence | GPLv3, like Postilla. Contributions come under Postilla's CLA. Each file carries an `SPDX-License-Identifier: GPL-3.0-or-later` line. |
| Dependencies | Foundation, plus Apple's Compression framework for Flate. No PDFium, MuPDF or QPDF. |
| v1 includes | reading every non-encrypted file layout, incremental writes, annotations, fill-only form fields, page edits, full rewrite |
| v1 leaves out | encrypted files (Palimpsest refuses them, and Postilla saves them the old way) |

## What is built

About 5,000 lines in `Sources/Palimpsest`, and 2,800 of tests and fixture maker. `swift
test` runs 118 tests, which check every saved file with Palimpsest, mutool, Core
Graphics and PDFKit, and compare page renders before and after. A second library in
the package, **PalimpsestKit** (`Sources/PalimpsestKit`, about 1,400 lines), saves a
PDFKit document as an update of its file (`FileBridge`, see "Saving PDFKit documents"),
with tests of its own (`Tests/PalimpsestKitTests`); Postilla's use of it is tested in
`apple/PostillaTests/IncrementalSaveTests.swift`.

| File | What it does |
|---|---|
| `Object.swift`, `PDFDocEncoding.swift` | The object model, text and date strings, errors |
| `Parser.swift`, `Serializer.swift`, `Filters.swift` | Reading and writing PDF syntax; the text filters (Flate and LZW with PNG and TIFF predictors, ASCIIHex, ASCII85, RunLength) |
| `PDFFile.swift` | The reader: classic, stream and hybrid sections, /Prev chains, object streams, the repair scan |
| `Document.swift`, `Writers.swift` | Changes (`set`, `add`, `free`), the incremental writer, the full rewrite, the check after writing, /ModDate and XMP dates |
| `Pages.swift`, `Annotations.swift`, `Appearance.swift` | Pages and inheritance; annotations, builders and removal; importing appearances |
| `Forms.swift` | The field tree, `setValue`, widget appearances, signature information |
| `PageEdits.swift` | Rotating, removing, moving, reordering and importing pages; dangling outline items |
| `PageLabels.swift` | The document's page numbering (/PageLabels, 12.4.2), read and dropped |
| `EditedCopy.swift` | `adoptEdits(from:pages:)`: taking an editor's changes from a copy another library wrote (`FileBridge`) |
| `PalimpsestKit/FileBridge.swift` | Saving a PDFKit document as an update of its file: matching, what changed, the read-back check |
| `Document.swift` (journal) | `recordingChange`, `undo`, `redo`: undo by putting back the objects an edit changed |
| `Appearance.swift` (drawing) | `drawShape`: square and circle appearances; `standalonePage`: an appearance as a one-page PDF, for Core Graphics |
| `PalimpsestKit/EditableFile.swift` | Trial: a file kept by Palimpsest for the whole session: annotations shown in PDFKit by stand-ins, pages and field values changed in the file first |
| `PalimpsestKit/PageSource.swift` | The file pages are inserted from, read by Palimpsest |
| `PalimpsestKit/PageOrder.swift` | Putting PDFKit's pages in an order without its page exchange, which fails after an insertion |
| `PalimpsestKit/InsertedFields.swift` | Form fields on pages put into PDFKit's document: names of their own, their values and button states kept (PDFKit takes fields of one name for one field) |
| `PalimpsestKit/EditStamps.swift` | `markEdited()` and `EditStamp`: an app's record of the annotations it changed, undo included |

Where the code differs from the draft above:

- Rectangles and matrices are Core Graphics types (`CGRect`, `CGAffineTransform`).
  `Annotation.id` is optional, and nil for an annotation that hasn't been added. The
  modification date is set with `setModified(_:)`.
- `movePages(at:to:)` takes the destination as an index among the pages that *aren't*
  moved, as Postilla's page sidebar does. `setPageOrder(_:)` takes a whole new order.
- Every page edit rebuilds the tree as one flat root node, including inserting pages.
- `danglingDestinations()` lists outline items only, not named destinations.
- `Document.changePermission` gives the lowest /DocMDP permission of the signatures.
- When importing pages, every annotation on pages that aren't imported is left behind,
  not only widgets. This avoids orphan replies.
- `Appearance.form(bbox:content:resources:in:)` makes an appearance from content
  operators directly, for simple ones such as a text field's value.

## Why

PDFKit (macOS 27.2) rewrites the whole file when it saves, and damages what it doesn't
model. Postilla has about 1,600 lines that repair PDFKit's output after the fact:
link destinations (`LinkTargets`), Replace marks' /IRT, /RT and /NM (`ReplaceLinks`), and
checkbox and radio button appearance dictionaries (`ButtonAppearances`, PR #25). Each
one is a patch on bytes that should never have been changed. If Postilla writes only the
objects it changed, every object it didn't touch stays exactly as its author wrote it.
That includes objects Postilla doesn't understand.

Incremental updates also keep **digital signatures valid** (12.8): the signed byte range
is never rewritten. A file with a signature that doesn't forbid changes (see /DocMDP
under "Signed files" below) no longer has to be held back from autosave.

## Scope

In v1:

- **Reading**: classic cross-reference tables, cross-reference streams, hybrid files
  (/XRefStm), object streams, a chain of earlier updates (/Prev), and a repair scan for
  files whose cross-reference is missing or wrong.
- **Object model and serializer**: every PDF object type, written back in a canonical
  form.
- **Incremental writer**: changed, new and freed objects appended in a new section of
  the same kind as the file's last one.
- **Document layer**:
  - the page tree, with inherited attributes;
  - annotations: add, change, delete, and reply links (/IRT, /RT, /Popup);
  - appearance streams imported from a one-page PDF (Postilla's drawing);
  - AcroForm fields, fill-only: text, checkbox, radio and choice values, /AS, and the
    field tree;
  - page edits: rotate, delete, reorder, and insert pages copied from another PDF.
- **Full rewrite**: a new file holding only the objects reachable from the catalog, for
  untitled documents built from other files' pages, and for an optional "Save compacted".

Not goals (v1 or later):

- **Drawing or rendering.** Palimpsest never draws. PDFKit keeps displaying pages, and
  the app draws appearances with Core Graphics (see "How Postilla uses it").
- **Content stream editing.** Page content is copied byte for byte. It is never parsed,
  except to say which resources a Form XObject uses.
- **Creating form fields or signatures.** Forms are fill-only. Visible signatures stay
  what they are today: an ink or stamp annotation, not a /Sig field.
- **Fonts, text layout and text extraction.**
- **Linearized output.** An incremental update ends a file's linearization, as the
  standard expects. Readers then fall back to the full cross-reference (Annex F).

v1 limits:

- **Encrypted files** (a trailer with /Encrypt) open read-only. Palimpsest throws
  `PalimpsestError.encrypted` from any write, and Postilla saves them through PDFKit with
  its present repairs. Adding encryption (RC4 and AES, security handlers R2–R6, empty
  user password) is milestone 8.
- **Free object numbers** are never reused: new objects are numbered from the trailer's
  /Size. This is allowed, and the file grows only by the size of a few entries. Numbers
  the file refers to without having the object (7.3.10: null) are passed over
  (`PDFFile.danglingNumbers`), or those references would become references to the new
  object.
- **Image filters are never decoded.** Palimpsest decodes Flate and LZW (with PNG and
  TIFF predictors), ASCIIHex, ASCII85 and RunLength, for object streams, cross-reference
  streams, XMP and content streams it joins. Other streams are copied as they are.
- **A reference's generation isn't checked** against its object's (7.3.10 makes such a
  reference null): damaged files often get it wrong.
- **The file's header version is never changed.** If a write needs a later version
  (for example a cross-reference stream in a file that declares 1.4), /Version is set
  in the catalog (7.7.2), as an update is allowed to do.
- **Apple platforms only** for now (Compression framework). Linux would need system zlib
  behind the same inflate/deflate functions.

## Layers

```
 Postilla (PDFKit display, bookkeeping, Core Graphics appearances)
   │
   ▼
 Document layer   Document, Page, Annotation, FormField, PageImporter, Appearance
   │
   ▼
 Edits            what's changed: set / add / free objects, on top of the file
   │
   ├──► IncrementalWriter   original bytes + new section + trailer
   └──► RewriteWriter       a whole new file
   │
   ▼
 Reader           cross-reference chain, object streams, repair scan
   │
   ▼
 Object model     PDFObject, Lexer/Parser, Serializer, Flate
```

### 1. Object model, parser and serializer (7.2, 7.3)

```swift
public struct ObjectID: Hashable, Sendable { public var number: Int; public var generation: Int }

public enum PDFObject: Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case string(PDFString)          // the bytes, and whether it was written as hex
    case name(PDFName)              // the bytes, after #xx decoding
    case array([PDFObject])
    case dictionary(PDFDictionary)
    case stream(PDFStream)          // only as an indirect object's value
    case reference(ObjectID)
}

public struct PDFDictionary: Hashable, Sendable {
    // Keeps the file's key order, so written objects are easy to diff.
    public subscript(key: PDFName) -> PDFObject? { get set }
}

public struct PDFStream: Hashable, Sendable {
    public var dictionary: PDFDictionary   // /Length is written by the serializer
    public var encodedData: Data           // as in the file; never decoded unless asked
    public func decodedData() throws -> Data
}
```

- A **lexer** works on raw bytes (`Data`), not on Latin-1 strings. Postilla's present code
  uses `String(…, encoding: .isoLatin1)` and regular expressions, which break on binary
  stream data.
- The **parser** follows 7.3 exactly. That covers nested string parentheses and escapes,
  `#xx` in names, `-.5` and `4.` numbers, and comments. Parsing is limited to a depth of 64.
- A stream's length comes from /Length. If /Length is an indirect reference, it is
  resolved. If it's wrong, the parser looks for `endstream` instead, like most readers
  do, and records a warning.
- A number written wrong is read as other readers do, with a warning (1.2.3 as 1.2,
  12-34 as 12), so that the object it's in isn't lost.
- The **serializer** writes integers as integers and reals without an exponent (7.3.3),
  in the fewest digits that read back as the same value, so a file's own numbers stay as
  they were. Numbers an app computes are rounded to 6 decimals (`PDFObject.number`). Strings are written literal or hex, as they came. Names
  are escaped with `#xx`. Its output parses back to an equal object (a round-trip test
  checks this).
- `PDFString` has `textValue`, which reads a text string as UTF-16BE with a byte-order
  mark, UTF-8 with a byte-order mark (new in PDF 2.0), or PDFDocEncoding (7.9.2.2).
  `PDFString(text:)` writes PDFDocEncoding when it can and UTF-16BE otherwise.

### 2. Reader (7.5)

```swift
public final class PDFFile {
    public init(data: Data) throws           // reads the trailer chain, not the objects
    public let data: Data                     // the original bytes, never changed
    public var trailer: PDFDictionary { get } // the newest trailer, merged as 7.5.6 says
    public var isEncrypted: Bool { get }
    public var wasRepaired: Bool { get }      // the cross-reference had to be rebuilt
    public var lastSectionKind: SectionKind { get }   // .table, .stream, or .hybrid
    public func object(_ id: ObjectID) throws -> PDFObject   // parsed lazily, cached
    public func resolve(_ object: PDFObject) throws -> PDFObject
}
```

- It reads `startxref`, then each section and trailer back through /Prev. A newer
  entry overrides an older one. In hybrid files, an object is looked for in the table,
  then in the section's /XRefStm, then in /Prev (7.5.8.4); one the table marks free and
  the stream has is the stream's, since that is how it's hidden from older readers.
  A /Prev loop ends the chain, so it can't hang; a /Prev or /XRefStm that leads nowhere
  is damage, since the objects of the sections behind it would be missing.
- **Bytes before the header** (7.5.2): when the offsets don't lead anywhere from the
  file's start, they are counted from `%PDF-` (`PDFFile.origin`), and an update's are too.
- **Object streams** (7.5.7) are decoded when one of their objects is first asked for,
  then cached. An object in an object stream is never a stream and has generation 0.
- **Cross-reference streams** (7.5.8): /W, /Index, and type 0, 1 and 2 entries. Their
  data is Flate with a PNG predictor.
- **Repair scan.** It runs when the file is opened, if `startxref` is missing or out of
  range, or an entry of an object the document uses doesn't point at `n g obj`. (Wrong
  entries of objects nothing uses are left alone: no reader meets them.) It never runs
  later, so a file that could be updated when opened still can. It scans the whole file
  for `n g obj` and keeps the last one of each number, in the file itself or in an
  object stream. It finds the trailer (`trailer` or an /XRef stream) with /Root,
  and if there is none it uses the first object whose /Type is /Catalog.
- **Unreadable objects** (syntax that makes no sense, an object stream in an unknown
  filter or cut short) read as null, with a warning, but are known (`isUnreadable`). An
  update leaves them where they are. What would lose one throws instead: a whole new
  file, an import, a new page tree when a page is one. The repair scan lists those it
  finds; when it can't read an object stream, any object the file refers to and doesn't
  have counts as unreadable.
- Every offset and length is checked against the data. A bad file gives an error,
  never a crash or an endless loop. The fuzz test in the test plan checks this.

### 3. Edits and writers (7.5.4–7.5.8)

```swift
public final class Document {
    public let file: PDFFile
    public func object(_ id: ObjectID) throws -> PDFObject   // the edited value if there is one
    public func set(_ id: ObjectID, to object: PDFObject)     // replace an existing object
    public func add(_ object: PDFObject) -> ObjectID          // a new number from /Size on
    public func free(_ id: ObjectID)                          // delete an object
    public var hasChanges: Bool { get }

    public func incrementalUpdate() throws -> Data   // only the bytes to append
    public func savedData() throws -> Data           // file.data + incrementalUpdate()
    public func rewrittenData() throws -> Data       // a new file, objects renumbered
}
```

**The incremental writer** appends the following after the original bytes, starting
with a line break if the file doesn't end with one:

1. each changed or new object as `n g obj … endobj`, at its own offset. Objects are
   never put in an object stream, so that any reader can find them;
2. a new section of the same kind as the file's last one:
   - **classic table or hybrid file**: a classic `xref` table with one subsection per
     run of consecutive numbers, and a `trailer` with /Size, /Root, /Info, /ID and
     /Prev pointing at the last section's start. In a hybrid file the old /XRefStm is
     still reached through /Prev, so it is not copied.
   - **cross-reference stream**: an object of /Type /XRef with /W [1 n 2] (n wide enough
     for the largest offset), /Index, /Prev and the trailer keys. It is Flate-compressed
     without a predictor and lists its own entry, as 7.5.8.3 requires.
3. `startxref`, the section's offset, and `%%EOF`.

Rules the writer follows:

- **Freed objects**: entry type `f`, with the generation raised by one (7.5.4). The
  section rewrites object 0's entry so that the free list goes through the freed
  numbers and then the file's earlier free ones.
- **/Size** is the highest number in the file + 1 (Table 15), new objects left out of
  the update not counted.
- **/ID** (14.4): the first string stays the same. The second is new for each save (an
  MD5 of the time, the file's length and the new section). If the file has no /ID,
  both strings are created.
- **/Info**: `/ModDate` is only changed if the app asks
  (`document.setModificationDate(_:)`), which also updates the XMP `xmp:ModifyDate` if
  there is a /Metadata stream, adding it if the metadata has none (PDF/A wants the two to
  agree). The date is found by its namespace: older files write xap:ModifyDate. Postilla asks for it on every save.
- **A repaired file** (`wasRepaired`) gets no update: `incrementalUpdate()` and
  `savedData()` throw `PalimpsestError.damaged`. Other readers may read a damaged file
  otherwise than the repair scan did (an older revision of an object, say), and a
  section listing the scan's reading would make every reader show it, for objects the
  editor never touched too. The app writes such a file whole (`rewrittenData()`), when
  it decides to, as MuPDF and PdfCraft do.
- **Checking.** Before `savedData()` returns, it parses the result again from its own
  `startxref`. It checks that every changed object reads back equal and that the page
  count hasn't changed, and otherwise it throws. Postilla never writes a file that fails
  this check.

**The full rewrite** starts at the trailer's /Root and /Info, follows every reference,
and renumbers the objects it reaches from 1. It writes a `%PDF-1.7` header (or the
source's version, if later) followed by a binary comment, the objects, and one classic
table. It keeps streams as they are encoded and sets a new /ID. Object streams in the
output are a later option.

### 4. Document layer (7.7, 12.5, 12.7)

The document layer is a set of helpers on top of `Document`. Each one only reads and
sets objects through `object` and `set`, `add` and `free`. An app that needs something
the helpers don't offer can always work with the dictionaries directly.

```swift
extension Document {
    public var catalog: PDFDictionary { get throws }
    public var pageCount: Int { get throws }
    public func page(at index: Int) throws -> Page
    public var pages: [Page] { get throws }
    public var acroForm: AcroForm? { get throws }
    public var signatures: [SignatureInfo] { get throws }   // read-only, see "Signed files"
}

public struct Page {
    public let id: ObjectID
    public var dictionary: PDFDictionary { get throws }
    // Inherited attributes (7.7.3.4): /Resources, /MediaBox, /CropBox, /Rotate
    public func inherited(_ key: PDFName) throws -> PDFObject?
    public var annotationIDs: [ObjectID] { get throws }      // /Annots, which may be a reference
    public func annotation(_ id: ObjectID) throws -> Annotation

    public func addAnnotation(_ dictionary: PDFDictionary) throws -> ObjectID  // sets /P, appends to /Annots
    public func setAnnotation(_ id: ObjectID, to dictionary: PDFDictionary) throws
    public func removeAnnotation(_ id: ObjectID, options: RemoveOptions = .withPopup) throws
}

public struct Annotation {
    public var id: ObjectID?           // nil until it's added to a page
    public var dictionary: PDFDictionary
    public var subtype: PDFName?
    public var rect: CGRect
    public var name: String?           // /NM
    public var replyTo: ObjectID?      // /IRT
}
```

Notes on the annotation helpers:

- `addAnnotation` writes the new annotation object and a new version of the page, or of
  its /Annots array if /Annots is an indirect array. It sets /P on the annotation, and
  /NM if the dictionary has none (a UUID), because /NM is how replies and Postilla's
  bookkeeping find an annotation again.
- `removeAnnotation` takes the annotation out of /Annots and frees it. With
  `.withPopup` it removes the annotation's /Popup the same way. Replies (/IRT) are left
  alone unless `.withReplies` is passed. Palimpsest refuses to remove a widget, because
  forms are fill-only.
- `Annotation` builders for the subtypes Postilla writes: Text, FreeText, Highlight,
  Underline, StrikeOut, Squiggly, Caret, Ink, Square, Stamp, Popup. Each one fills in
  the keys 12.5.6 requires. Any other subtype can be written as a plain dictionary.

**Appearances (12.5.5, 8.10).** An `Appearance` is a Form XObject, and Palimpsest makes
one from page 1 of a separate small PDF:

```swift
public struct Appearance {
    /// Page `index` of `pdf` as a Form XObject: its content stream, its /Resources and
    /// every object they need, copied into `document`. /BBox is the page's /CropBox.
    public static func importing(page index: Int = 0, of pdf: Data, into document: Document,
                                 matrix: CGAffineTransform = .identity) throws -> ObjectID
}

extension Annotation {
    public mutating func setAppearance(normal: ObjectID, rollover: ObjectID? = nil, down: ObjectID? = nil)
    public mutating func setAppearanceStates(normal: [PDFName: ObjectID], current: PDFName)  // /AP /N dictionary + /AS
}
```

Importing an appearance uses the same deep copy as importing pages. That copy:

- follows references from the copied object;
- skips /Parent, and every /P pointing back to the source's pages;
- gives each copied object a new number, and copies each source object only once.

The copied page's content streams are joined into one stream. If they use different
filters, each is decoded and the joined stream is Flate-compressed again. That is the
only time Palimpsest decodes content.

**Form fields** (12.7, fill-only):

```swift
public struct AcroForm {
    public func field(named fullName: String) throws -> FormField?   // "parent.child" names
    public var fields: [FormField] { get throws }                     // terminal fields
}

public struct FormField {
    public let id: ObjectID
    public var fullName: String
    public var kind: Kind                  // .text, .checkbox, .radio, .pushButton, .choice, .signature
    public var value: PDFObject? { get throws }   // /V, inherited
    public var widgetIDs: [ObjectID]
    public var exportStates: [PDFName] { get throws }   // for buttons: the /AP /N names other than /Off
}

extension Document {
    /// Sets /V on the field, as the standard types it: a text string for text fields,
    /// a name for buttons, a string or an array of strings for choices. For buttons it
    /// also sets each widget's /AS to the state it has a drawing for, or /Off. It never
    /// touches /AP /N dictionaries.
    public func setValue(_ value: FieldValue, of field: FormField) throws
    /// Sets one widget's normal appearance (for a text or choice field), drawn by the app.
    public func setAppearance(_ appearance: ObjectID, ofWidget widget: ObjectID) throws
}
```

PDF 2.0 deprecates /NeedAppearances (12.7.3). So after the app changes a text field's
value it must also give the field's widgets a new appearance, and the API makes that a
second call that the app can't miss: `setValue` returns the widgets that need one.

**Page edits (7.7.3):**

```swift
extension Document {
    public func setRotation(_ degrees: Int, ofPage index: Int) throws      // /Rotate on the page itself
    public func removePages(at indexes: IndexSet) throws
    public func movePages(at indexes: IndexSet, to destination: Int) throws
    public func importPages(_ indexes: [Int], of source: PDFFile, at destination: Int) throws -> [ObjectID]
}
```

How the page edits work:

- **Rotate** sets /Rotate on the page itself, even if it was inherited.
- **Remove** and **move** rebuild the page tree as one flat /Pages node, with the same
  object number as the old root and the root's inheritable attributes kept. First,
  every inherited attribute is written onto each page that relied on it. That is a
  new version of only the root and the pages that inherited something.
- **Remove**, **move** and **import** (any change to the pages' order) take the
  document's numbering (/PageLabels) out of the catalog: it is a table by place (from
  page 3 on, count 1, 2, 3...), so the pages would be numbered wrongly. Without it, every
  reader numbers them by place. It is part of the edit's change, so undoing the edit
  brings it back. `pageLabels()` reads it ("i", "ii", "A-1").
- **Remove** also does the following:
  - it frees the pages it removes, and their annotations;
  - it takes their widgets out of /AcroForm /Fields and out of their parents' /Kids;
  - it leaves outline items and named destinations that point at a removed page as
    they are. Those still resolve to a freed object, which readers treat as no
    destination, so the app may want to remove them; `danglingDestinations()` lists them.
- **Import** deep-copies each page and everything it references from the source file.
  The source must not be encrypted. Inherited attributes become the copy's own. Its
  annotations come along, with /P set to the new page. Link destinations that pointed
  at the source's other pages are kept only if that page is imported in the same call;
  otherwise they are dropped and listed in the result. Widgets come along with their
  fields:
  - a field whose full name already exists in the document is renamed by adding a
    suffix to its partial name (/T);
  - the field's top-level ancestor is added to /AcroForm /Fields, creating /AcroForm if
    there is none;
  - /DR fonts that the document doesn't have are merged in.

  Layers (optional content, 8.11) the page uses are added to /OCProperties, on or off as
  in the source (`adoptLayers(from:)`): a layer not listed there is drawn. A page asked
  for twice is imported twice, its annotations and fields too; its links go to the first
  copies of the other pages.
- **Rich text** (/RC, and a field's /RV) goes when the plain text it was made for
  changes: PDFKit leaves it, and readers that show it would show the old text.
- **A callout line** (/CL) moves with its text box, which PDFKit moves alone.
- **Replies** to a removed comment stay, as comments of their own (`unlinkReplies`): their
  /IRT and /RT go. A status set on it (/State) stays as it is, hidden.

### Signed files (12.8)

`signatures` lists each /Sig field's name, whether its /ByteRange covers the file as it
was when signed, and any /DocMDP or /FieldMDP permissions: /P 1 means no changes, 2
means form filling and signing, and 3 also allows annotations. Palimpsest doesn't check
signatures cryptographically and doesn't stop a write. Postilla uses `signatures` to
decide whether a save may happen without asking. For example, adding an annotation to
a file with /DocMDP /P 2 is a change the signer didn't allow, so the app should warn.

## Public API: three examples

### Add a sticky note

```swift
import Palimpsest

let document = try Document(file: PDFFile(data: original))
let page = try document.page(at: 0)

var note = Annotation.text(
    rect: CGRect(x: 72, y: 700, width: 24, height: 24),
    contents: "Check this figure",
    color: [1, 0.85, 0.2],
    author: "Reviewer",
    icon: "Comment")
// The appearance: drawn by the app (see below) into a one-page PDF.
note.setAppearance(normal: try Appearance.importing(of: drawnIcon, into: document))
let noteID = try page.addAnnotation(note.dictionary)

let popup = Annotation.popup(parent: noteID, rect: CGRect(x: 100, y: 620, width: 200, height: 100))
let popupID = try page.addAnnotation(popup.dictionary)
var withPopup = try page.annotation(noteID)
withPopup.dictionary["Popup"] = .reference(popupID)
try page.setAnnotation(noteID, to: withPopup.dictionary)

document.setModificationDate(Date())
let saved = try document.savedData()     // original bytes + one update
```

### Change a form field's value

```swift
let document = try Document(file: PDFFile(data: original))
guard let form = try document.acroForm else { return }

// A checkbox: /V and each widget's /AS become /Yes (its on state), /AP /N is untouched.
if let agree = try form.field(named: "terms.agree") {
    try document.setValue(.on, of: agree)
}

// A text field: the value, then an appearance for each widget, drawn by the app.
if let name = try form.field(named: "applicant.name") {
    let needAppearance = try document.setValue(.text("Jane Doe"), of: name)
    for widget in needAppearance {
        let drawn = try drawFieldAppearance(widget)               // app's Core Graphics drawing
        try document.setAppearance(try Appearance.importing(of: drawn, into: document),
                                   ofWidget: widget)
    }
}
let saved = try document.savedData()
```

### Delete an annotation

```swift
let document = try Document(file: PDFFile(data: original))
let page = try document.page(at: 2)
try page.removeAnnotation(ObjectID(number: 41, generation: 0), options: [.withPopup])
let saved = try document.savedData()
// Object 41 and its popup are now free entries (generation 1) in the new section;
// their old bytes are still in the file, unreachable.
```

## Saving PDFKit documents (PalimpsestKit)

PDFKit keeps doing what it does well: displaying pages, hit-testing, drawing
annotations while they are edited. Palimpsest writes the file. Between the two sits
`FileBridge`, in the package's second library, PalimpsestKit, so that any app built on
PDFKit can save this way. What an app does:

- open the file with PDFKit, and make a bridge from the same bytes;
- call `markEdited()` on every annotation it changes, and keep an `EditStamp` with each
  undo step (applying it on undo puts back the annotation's version and /M);
- save with `save(_:)`, write what it returns, and call `didSave(_:document:)`.

`FileBridge.Options` holds what an app adds: how PDFKit's copy is written (Postilla runs
its repairs for links, Replace marks and buttons, `ReplaceLinks.standardData`), how a
file read back is prepared (as the app prepares one it opens), and which changes PDFKit
makes on its own aren't edits (for Postilla, the /A and /Dest PDFKit changes when a
link's action is read). Postilla's are `FileBridge.Options.postilla`.

**Opening a file.** The bridge matches each PDFKit page to its page object (by index;
media box and rotation must agree) and each annotation to its object: PDFKit lists a
page's annotations in /Annots order (a popup may be missing on either side), and each
pair must agree on subtype, /Rect (PDFKit shows note icons 24 points wide, so for them
the top left corner) and /NM. It keeps each annotation's edit version and a fingerprint:
every key PDFKit holds for it, described by content (colours as components, actions and
destinations by what they point to, ink strokes by every point), never by address. A
file that can't be matched object for object (encrypted, damaged, or with an annotation
written into /Annots directly) gets no bridge.

**What changed.** An annotation changed if its edit version did (the app said so), or,
as a safety net, if its fingerprint did; the second is saved all the same and reported
(`unrecordedChanges`), as a missing `markEdited()` call or something PDFKit changed on
its own. Widgets of a field count as changed together. An edit undone has its old version
back, and isn't written.

**Saving.** PDFKit writes its copy of the document, and the bridge tells Palimpsest what
of it to take (`Document.adoptEdits(from:pages:)`):

- each page: the original page it is, or new (blank, pasted, from another file). A page
  from another file is imported from that file's bytes, not from PDFKit's copy
  (`noteInserted(_:from:index:)`, `PageSource`): PDFKit drops /CL, /Vertices, /BE, /RD,
  /IRT, /LL, other apps' keys and /NM from a page given to another document. What was
  then edited on it is taken from the copy. Pages of a file Palimpsest can't read (an
  encrypted one) still come from PDFKit's copy, with a log entry;
- each annotation: unchanged (the file's object is kept as it is), changed (the copy's
  dictionary goes into the original object, keeping keys PDFKit drops, such as
  /StructParent, /OC and /IRT), or new;
- popups PDFKit made up for notes that have none are left out; a note's own popup stays;
- so is a popup whose parent isn't on the page: PDFKit keeps the popup of an annotation
  it no longer lists (one deleted, or a stand-in of the trial setting below) and writes
  it with a copy of that annotation as its parent. Taken, it would bring the deleted
  annotation back as an object only the popup refers to, and the match after the save
  would fail, refusing every later save (a deletion then never reaches the file).

New annotations get /Type, /P, /NM and (markup) /CreationDate, which PDFKit leaves out.
Streams that refer to nothing else (PDFKit gives each drawing its own copy of a 2.6 KB
colour profile) are copied once per save, and not at all when the file already has an
identical one in its annotations' drawings.

For a changed widget, only its state (/AS) and its field's value (/V, on the field, not
the widget) are taken, with what describes the value (/RV is dropped, a choice field's
/I worked out again); it keeps its own drawings when it has one for its new state. If
neither it nor the copy has a drawing for that state (PDFKit's `/ChoiceN` names),
Palimpsest refuses rather than write a button that shows nothing. Signature fields are
never taken. A choice field's value is written as the option's export value (12.7.5.4):
PDFKit writes the text the option is shown as.

Pages missing from the copy are taken out of the page tree, the order is the copy's, and
a rotation that differs is set on the page. A page taken out isn't freed: it stays in the
file outside the tree, with its annotations (its widgets leave the form), its inherited
attributes made its own. Undoing its deletion after a save then brings back the file's
own page, links and drawings as they were (`Document.isTakenOutPage`; the bridge
remembers such pages and pairs them again), not a copy PDFKit writes anew. Earlier
revisions hold its bytes anyway, so keeping it costs nothing. Nothing changed means nothing written: a save without edits
leaves the file as it was, byte for byte. After a save the bridge matches the document
again to what was written, so each save adds one update to the one before.

**Reading back.** Before an update is returned, PDFKit opens it, and on every page the
save changed, each annotation must read back as the document shows it, wherever
PDFKit's own copy does (what that copy doesn't keep either, such as the size PDFKit
gives a new note, no save can). A widget moved, say, isn't in the update (only its
value and state are), and the check catches it.

**Falling back.** Whenever an update can't be made (Palimpsest refuses, or the read-back
differs), `save` returns PDFKit's copy, saying why (`Saved.whyWhole`), and the app
decides. Postilla never writes it over a signed file (whose signatures an update keeps
valid for what they sign, and a new file removes): it says so and offers Save a Copy.
Other files are written whole, and a bar says why the first time. Settings ▸ "Add
changes to the end of the file" turns the bridge off.

**Untitled documents** have no file to add to: their first save is PDFKit's, and later
saves add to it.

**Merging a session's saves.** While a document is open, every save (⌘S or autosave)
is a working save: autosave writes one a couple of seconds after each edit. When the
document closes (its tab, or the app quitting), Postilla replaces them with one update
(`Document.mergingUpdates(of:since:)`): the file's bytes as opened, then what the
session's updates changed in all. Objects keep their numbers. Drawings replaced during
the session, objects changed and set back (a page turned and turned back), and
everything written more than once (a PDF/A file's XMP metadata, rewritten on each save
to keep its dates in step) are written once or not at all. A paper annotated with eleven
autosaves went from 356 KB of updates to 50 KB.

It is the one time Postilla rewrites bytes it already wrote, and only its own from this
session. It merges only when:

- every save in the session added to the file as it was opened (no whole save between);
- the file on disk is exactly what Postilla last wrote (no other app or sync changed it);
- the file isn't signed;
- the merged file reads as the last save: every object the same under the same number,
  the untouched ones where the opened file has them, and it passes the save rules.

Otherwise the file is left as saved, which is valid at every moment: a crash before
closing just leaves the session's separate updates. Closing the window isn't closing the
documents: the tabs stay open with their undo history, which may need drawings a merge
leaves out, so the merge waits for them to close.

For comparison, MuPDF (1.28) writes each incremental save as its own update, leaves
replaced objects in the file, and doesn't update /Info or the XMP metadata; making a file
smaller means rewriting it whole (`mutool clean`, garbage collection). Its journal
(`pdf_save_journal`, `pdf_save_snapshot`) keeps a session's work outside the file instead.

## Palimpsest as the model (moving off PDFKit's writer)

`FileBridge` still lets PDFKit decide what an annotation is: an edit is whatever PDFKit's
copy says, and every macOS release that changes how PDFKit reads or writes annotations
(as 27 did for links) reaches the files Postilla saves. The aim is that PDFKit only shows
pages and lets the user select text; Palimpsest holds the file, every edit changes its
objects, and Palimpsest draws the appearances of what Postilla makes, as MuPDF and
PdfCraft do.

**How it works** (built for squares and circles, `EditableFile`):

- When a file opens, Palimpsest reads it and PDFKit shows it. Each annotation of a type
  Palimpsest owns is taken off PDFKit's page and replaced by a stand-in
  (`StoreAnnotation`): a `PDFAnnotation` whose `draw(with:in:)` draws the file's own
  appearance stream with Core Graphics (the form as a one-page PDF,
  `Appearance.standalonePage`, mapped into /Rect as 12.5.5 says). PDFKit still hit-tests
  it and draws it with the page.
- An edit is a function of the document: it sets the annotation's keys and draws its
  appearance again (`Appearance.drawShape`). `EditableFile.edit` records what it changed
  (`Document.recordingChange`), and the stand-ins on the pages it touched are drawn again.
- Undo puts back the objects the edit changed (`undo`), redo puts back what it made
  (`redo`). An edit that throws leaves nothing. Objects set back to what the file has are
  not written: an edit undone writes nothing. Changes are kept by object number, which
  updates keep, so an edit made before a save can be undone after it, and the next save
  writes the undo. An object freed by a save and brought back by undo keeps its old
  generation, which the references to it name (7.5.4 gives the next generation to an
  object *reusing* the number, which this isn't).
- Saving is `savedData()`: the changed objects after the file's bytes, checked by reading
  them back. There is no PDFKit copy, no matching and no fingerprint.
- A stand-in never reads the file while drawing (PDFKit draws on other threads): each
  change gives it a ready drawing.

**What the trial shows** (`EditableFileTests`, `JournalTests`): a square added, moved,
undone, redone and saved; the page PDFKit draws from the saved file is the page the
stand-ins drew (fewer than 0.1% of pixels differ); undoing before a save writes nothing,
after a save writes the removal; 400 squares on a page draw in 3.5 ms with stand-ins and
3.2 ms when PDFKit draws them from the file.

**In Postilla**, behind Settings ▸ "Edit annotations without PDFKit (trial)", off by
default (`StoreEdits.swift`, `StoreEditsTests`), for every type Postilla makes: areas,
drawings, lines, highlights, underlines (straight and squiggly), strikeouts and carets
(Insert and Replace marks), notes, text boxes and stamps:

- A file opened with it on is read by `EditableFile`; its squares, circles, ink, lines,
  highlights, underlines, strikeouts, carets, notes, text boxes and stamps are stand-ins, each where its annotation was in PDFKit's list
  (the annotations after it are added again, PDFKit only adding at the end), so the
  order PDFKit lists, draws and saves is the file's (a Postilla line is a Line when straight, Ink when curved, and
  turns from one to the other in place). A `FileBridge` built on the store (`store:`) takes every other edit from
  PDFKit as before, leaves the stand-ins to the store, and builds its update on the
  store's document, so one save writes both.
- Each edit says what it changes (`AnnotationEdit`: colour, bounds, a line's points…). On
  an annotation of PDFKit's it sets the properties (`apply(to:)`); on a stand-in it
  writes only its own keys into the file's object (`write(into:now:)`; Postilla's
  own /Postilla… keys, and /Postilla… ones from before the rename taken as those), its appearance is drawn, and the change is the
  undo step. Areas are drawn by Palimpsest; drawings and lines by PDFKit as a brush
  (`StoreAnnotation.pdfKitPicture`, imported with `Appearance.importing`); notes,
  text boxes, carets and squiggly underlines by Postilla's own drawing code
  (`StoreAnnotation.picture(of:draw:)`), as it shows them; a stamp placed here by its
  own drawing, and a stamp moved or resized keeps the drawing it has. While a drag changes a
  stand-in (a point of a line, a range, a corner), it's drawn from its properties as
  PDFKit draws them (`StoreAnnotation.isBeingEdited`), and its file's drawing is made
  when the drag ends; a stamp, whose drawing only the file has, is moved and resized as
  its drawing. On a turned page, PDFKit's drawing for an appearance is made from a copy
  on no page, since PDFKit turns most types' drawings by their page's turn. New areas and deleted ones are
  added to and removed from the file's objects.
- **What an edit doesn't touch stays the file's.** PDFKit's properties can't hold a CMYK
  colour, a line's /Slash end or another app's icon, so nothing is read back from them:
  an edit changes its own keys only. An annotation only moved, or given another note,
  keeps its drawing, another app's included.
- **Pages** are turned, moved, deleted and inserted in the file first, and PDFKit's list
  is made to match (`EditableFile.insertPages`, `edit`). An inserted page's annotations
  are the store's at once. A deleted page stays in the file outside the tree
  (`Document.takeOutPages`), as in a save through the copy. The numbering (/PageLabels) leaves the file
  with any change to the pages' order, in the same undo step; Postilla shows the pages'
  numbers as the file has them (`FileBridge.pageLabels`).
- **Fields** are filled in the file (`fill`, `press`), and PDFKit's widgets follow, also
  on undo. Buttons use the drawings they have; text and choices are drawn by PDFKit. A
  field the form doesn't list, one with several values, or a button without drawings by
  state is filled through PDFKit as before.
- **A save doesn't use PDFKit's copy** when the store has everything PDFKit shows
  (`FileBridge.outsideStore`): it's `savedData()`, read back. Debug builds still make the
  copy, to compare. Otherwise (a link changed, a page from an encrypted file) the save is
  the bridge's; `savedThroughCopy` says why.
- An annotation listed on several pages has a stand-in on each, and deleting it from one
  page leaves it on the others.
- Values the file gives by reference (/Rect 7 0 R) are followed before anything is shown
  (`directValues(of:)`).
- Each new look is drawn anew, so a drawing replaced before a save is an object nothing refers
  to: an update leaves out objects added since the last save that nothing it writes
  refers to (`Document.unreferencedNewObjects`). They're kept aside, and an undo after
  the save that brings back what refers to one brings it back too (`rebased(onto:)`).
  Streams that refer to nothing (the colour profile each PDFKit picture carries) are
  imported once and shared, across saves too, and not at all when the file already has
  the same stream (`Document.sharedStream`, which looks among the file's streams of the
  same length). Objects set to what the file already has (a radio button set /Off that
  was off) aren't written either (`Document.leftOut`).
- A stand-in draws its file's drawing on screen, unless the app draws the type its own
  way (`StoreAnnotation.screenDrawing`): Postilla shows notes as its upright post-it,
  and a text box being typed in not at all (the text view over it shows the text).
  A note's stand-in is 24 points wide, its top left where the file's /Rect has it, as
  PDFKit shows notes; PDFKit's popups for the replaced annotations are taken off the
  page (the file's stay in the file as they are), and so is the popup PDFKit gives any
  text note put on a page, which it would list and save as its own. (PDFKit empties the
  note with it, so its text is set again.)
- A text box's /DA is written from its font and colour (`FileBridge.defaultAppearance`,
  a string: PDFKit 27.2 writes a new box's /DA as a name in a file read from disk, and
  readers lose its font), /Q from its alignment, /C from its background (none when
  clear), /BS width 0, and Postilla's turn as /Rotate; a stand-in reads them back.
  Without the trial setting, the bridge still writes a text box's /DA where PDFKit's
  copy has it wrong. A kept annotation that the file shows otherwise than the screen is
  written again rather than the save refused.
- Postilla's keys whose value is a name are kept with a leading "/" on the annotation
  (as PDFKit writes them: /PostillaStamp /Check) and written as names.
- Pages taken out as a new file (a document of some pages, pages copied or dragged
  out) are written by Palimpsest whenever the file has a bridge, with the trial setting
  or without: `FileBridge.currentDocument(of:)` builds what a save would write (the
  store's objects and PDFKit's edits), and `importPages` takes the pages from it. PDFKit
  alone would write the stand-ins without their drawings, used links with both /A and
  /Dest, and objects nothing uses.
- The store pairs its pages with PDFKit's by identity, so areas stay with their pages
  through page edits. Only a page the store couldn't take (see above) isn't its own; an
  area drawn on it is PDFKit's, and stays PDFKit's.
- When the update can't be made, nothing is written over the file (as for signed files):
  Save a Copy writes PDFKit's copy elsewhere.

**Not tried yet**: stand-ins in the live `PDFView` (tiles, scrolling, the selection
overlay), popups of owned annotations (a note's stand-in has
none; Postilla edits a note's text in its own card), live previews of style sliders, and
recolouring a stamp once placed (Postilla offers it only on its own `StampAnnotation`,
which a stand-in isn't; the stamp's content is in memory only, so its drawing can't be
made again in another colour).

**Phases**:

1. *Pages* (done, behind the trial setting). Page edits (insert, remove, move, rotate,
   pages from other files) are edits of the document, and PDFKit's pages are moved to
   match. Not done: untitled and
   extracted documents become `Document()` with imported pages (`importPages`), so they
   keep their annotations' objects.
2. *Annotations Postilla makes*: squares and circles (done, behind the trial setting),
   ink and lines (done, drawn by the brush), highlights and underlines (done: their
   /QuadPoints in page space, no /BS; squiggly ones drawn by Postilla's `MarkupDrawing`,
   which PDFKit doesn't draw), strikeouts and carets (done: a Replace mark's strikeout
   gets /IRT to its caret's object, /RT /Group and /IT /StrikeOutTextEdit, its caret /IT
   /Replace and an /NM; the link Postilla keeps in memory (`ReplaceLinks`) is read from
   /IRT onto the stand-ins and never written; carets drawn by `MarkupDrawing`), notes
   (done: /Name from the icon, drawn as Postilla's post-it), text boxes (done: /DA, /Q,
   /Rotate, drawn by `TextBoxDrawing`) and stamps (done: /Name for a standard stamp,
   /PostillaStamp as a name). For each type:
   - *Keys*: a translator writes the type's keys from the properties Postilla's editing
     code sets on its stand-in, as `AreaKeys` does for areas. This is what keeps PDFKit's
     writer out of the file, and is the work per type.
   - *Drawing*: at first PDFKit's, as a brush: the stand-in draws itself as PDFKit would
     (`super.draw`) into a one-page PDF, which `Appearance.importing` makes its
     appearance. Fonts come embedded with it, which covers text boxes. PDFKit then
     decides only how an annotation looks, never what the file says.
   - *Checked*: each type, saved, must look the same in PDFKit and in MuPDF (a test
     comparing renders where the annotations are, against the same page unedited), so a
     macOS release that draws differently is caught.
   - *Later*: Palimpsest's own drawing in place of the brush, type by type where it
     matters: shapes (done), then markup, ink and lines; text boxes last (fonts, 9.6).
3. *Forms* (done, behind the trial setting): values set with `Forms.setValue`. Checkboxes and radio buttons keep their
   own drawings for each state; text fields drawn by the brush, then by Palimpsest with
   the field's /DA font.
4. *Annotations from other apps*: owned as they are; an edit of one draws its appearance
   again only when Palimpsest can draw that type, and otherwise keeps it.
5. *Undo*: Postilla's undo steps hold `Document.Change`s instead of `AnnotationSnapshot`s
   (done for areas).
6. When every type is owned: `FileBridge`, `ReplaceLinks`, `ButtonAppearances` and the
   link repairs leave Postilla; PalimpsestKit keeps `FileBridge` for other PDFKit apps.

## ISO 32000-2 sections

Clause numbers below are from ISO 32000-2:2020. The form clauses (12.7) are numbered
differently than in ISO 32000-1, so check those numbers against the standard before
citing them in code.

| Topic | Clause |
|---|---|
| Lexical conventions, objects, strings, names, streams | 7.2, 7.3 |
| Filters (text filters, predictors) | 7.4.2–7.4.5 |
| File header, body, cross-reference table, trailer | 7.5.2–7.5.5 |
| **Incremental updates** | **7.5.6** |
| Object streams | 7.5.7 |
| Cross-reference streams, hybrid-reference files | 7.5.8, 7.5.8.4 |
| Encryption (v1: refuse) | 7.6 |
| Catalog (/Version) | 7.7.2 |
| Page tree, inheritance of page attributes | 7.7.3, 7.7.3.4 |
| Text strings (PDFDocEncoding, UTF-16BE, UTF-8) | 7.9.2.2 |
| Dates | 7.9.4 |
| Form XObjects | 8.10 |
| Destinations | 12.3.2 |
| Annotations: common entries, flags, appearance streams | 12.5.2–12.5.5 |
| Annotation types (markup, text, free text, text markup, caret, ink, stamp, popup, widget) | 12.5.6 |
| Interactive forms, field dictionaries, field types (buttons, text, choice) | 12.7 |
| Digital signatures, /DocMDP, /FieldMDP | 12.8 |
| Metadata (/Info, XMP) | 14.3 |
| File identifiers (/ID) | 14.4 |
| Linearization (what an update does to it) | Annex F |

## Test plan

Fixtures are committed to the repository and documented. They are generated, never taken
from anyone's documents:

- `Tests/PalimpsestTests/Fixtures/`: the PDFs, with a `README.md` listing each one, what
  it covers and how it was made.
- `Tests/FixtureMaker/`: a small Swift program that writes fixtures **byte by byte**,
  independent of Palimpsest's serializer and writer, so the writer isn't tested against
  itself. It sets a neutral author ("NoteIt tests") and fixed dates and IDs, so that
  running it again gives the same bytes.
- `Tests/Output/` (git-ignored): every test writes its result there under a readable
  name, so it can be opened in Preview, Acrobat or mutool and compared.

Fixtures:

| Fixture | Covers |
|---|---|
| `classic.pdf` | One classic table, two pages, a few annotations |
| `classic-subsections.pdf` | A table in several subsections, free entries, generation > 0 |
| `xref-stream.pdf` | Cross-reference stream with object streams (made from `classic.pdf` with `mutool clean -Z`) |
| `xref-stream-predictor.pdf` | Cross-reference stream with a PNG predictor and /W [1 3 1] |
| `hybrid.pdf` | Classic table plus /XRefStm |
| `updated-classic.pdf`, `updated-stream.pdf` | Two earlier incremental updates: an object changed, one freed, one added |
| `inherited.pdf` | Page tree three levels deep, /Resources, /MediaBox and /Rotate inherited |
| `annots-indirect.pdf` | /Annots as an indirect array, popups, a reply (/IRT) |
| `form.pdf` | Text, checkbox and radio fields (with /AP /N state dictionaries), a choice field, a field tree with inherited /FT |
| `signed.pdf` | A /Sig field with /ByteRange and /DocMDP /P 2 (a dummy signature: only structure is checked) |
| `broken-offsets.pdf`, `broken-no-xref.pdf`, `broken-truncated.pdf` | Wrong offsets, no table, cut off in the middle of an object |
| `encrypted.pdf` | AES-256 with an empty user password (`mutool clean -E aes-256`): must be refused for writing |
| `coregraphics.pdf`, `pdfkit-saved.pdf` | Made by Core Graphics and by PDFKit, as Postilla meets them in real use |

Checks for every write test:

1. **The original bytes are untouched**: the output starts with exactly the input's bytes.
2. **Palimpsest reads it back**: the changed objects are equal, everything else is
   unchanged, and the page count is the same.
3. **mutool accepts it without repair**: `mutool show out.pdf trailer` and
   `mutool clean out.pdf /dev/null` produce no warnings on stderr. `mutool show out.pdf
   xref` lists the expected entries. The tests are skipped, with a message, if mutool
   isn't installed.
4. **PDFKit and Core Graphics open it**: `PDFDocument(data:)` shows the new, changed or
   missing annotation, with the right subtype, bounds and contents. `CGPDFDocument`
   reads /IRT as a reference to the caret.
5. **Pages look the same**: every page is rendered before and after, and they must match
   except where an annotation was added. This reuses `PDFComparison.swift` from
   PostillaTests.
6. **Signatures**: in `signed.pdf`, the bytes /ByteRange covers are the same in the output.
7. **The rules every save must keep** (`SaveAudit`, which debug builds of Postilla also run
   on every save, logging what it finds as faults): nothing written that nothing uses,
   nothing written again as it was, no stream written twice or that the file already
   has; annotations as the standard has them (/DA a string, no link with both /A and
   /Dest, appearances that draw something, /P the page listing them); a page tree whose
   /Count and /Parent agree with /Kids.

Other tests:

- Round-trip tests of the parser and serializer on every object type and the edge cases
  in 7.3. Text string encoding tests.
- A **fuzz test**: each fixture with random bytes flipped or cut. It must never crash
  or hang (each case has a time limit); errors are fine.
- **Integrity tests** (`IntegrityTests`, `IntegrityKitTests`): small files made byte by
  byte, each with something that was once lost or misread, or that stopped the reader
  (huge numbers, dangling references, unreadable objects, hidden layers, rich text).
- **Repeated saves**: ten saves in a row, each adding one annotation and removing
  another. The file must still check out, and its /Prev chain must have 10 more links.
- **Random edits** (`PalimpsestKitTests/StressTests`): edits, undos, redos and saves in
  random order, in the store and in PDFKit's document, each save read again and compared
  with what was shown. The same runs each time; `PALIMPSEST_STRESS_SECONDS=300 swift test
  --filter StressTests` runs more. A failure names its run and lists its steps.
- **Workflows** (`PostillaTests/SaveWorkflowTests`): files other programs made (pdfLaTeX's
  slides, XeLaTeX's article, PDFKit's saves) worked on as people do, with and without the
  trial setting: every tool, links used, pages turned, moved, added and deleted, edits
  undone across saves, pages made into a file. Every save is checked as above, and every
  page must look on file as it did on screen. **Random edits** (`RandomEditsTests`): the
  same, in sequences drawn from fixed seeds. **PDFKit's quirks** (`PDFKitQuirksTests`):
  what PDFKit does that Postilla works around, checked as it does it now, so that a macOS
  that changes it is noticed.
- **Postilla integration tests** in PostillaTests: open a fixture, edit through
  `EditorState`, save through the bridge, and check the result as above. Do the same
  for Replace marks, links, checkboxes and radio buttons, which are the three PDFKit
  bugs. Each of those must now come out right without any repair code.

## Milestones

Each milestone is one PR to `main`, from its own branch.

| # | Milestone | Done when |
|---|---|---|
| 0 | Package skeleton, `FixtureMaker`, the fixtures and their README | `swift test` runs; fixtures open in Preview and mutool |
| 1 | Object model, lexer, parser, serializer, Flate | Round-trip and edge-case tests pass |
| 2 | Reader: classic, stream and hybrid sections, object streams, /Prev chain, repair scan | Every fixture's objects read; fuzz test passes |
| 3 | Incremental writer (both section kinds, free entries, /ID, repaired files), check after writing | Checks 1–4 on every fixture for set, add and free |
| 4 | Document layer: pages, inheritance, annotations, appearance import | The sticky note and delete examples work, and Postilla's annotation types round-trip |
| 5 | Forms: field tree, `setValue`, widget appearances, signatures info | The form example works; checkboxes and radio buttons keep their /AP /N |
| 6 | Page edits: rotate, remove, move, import (with fields and links) | Page tests on `inherited.pdf` and `form.pdf` |
| 7 | Full rewrite, then Postilla's `FileBridge` behind a setting, PDFKit fallback, integration tests, README parity row | Postilla saves through Palimpsest by default for unencrypted files (built; README row pending) |
| 8 | Encryption (RC4, AES-128 and AES-256, R2–R6, empty user password), then remove the repair code | Encrypted fixtures save incrementally |

Size estimate: about 4,000–5,000 lines for the library (the reader and writer about
1,800, the document layer about 1,700, page import and rewrite about 800), plus as many
again in tests. Postilla's bridge would be about 600 lines.

## Planned features

Decided with the user, not built yet.

### Version history (nearly free with incremental saves)

Every incremental save is a complete version of the document: the original, then each
update ending with its own `%%EOF` (7.5.6). A file saved only by Postilla, or by other
tools that also add updates (Acrobat does; Preview usually rewrites the whole file and
loses the history), carries its whole history. Postilla could:

- **List the versions** in a file: each update's offset and its save date (the `/ModDate`
  it set). An optional label per update could be recorded too, for example in the
  update's /Info or in an XMP entry, so versions can be named.
- **Show one**: the file cut at that version's `%%EOF` is a valid PDF, opened read-only.
- **Restore one**: as a *new* update that sets every object changed since then back to
  that version's value and frees what was added since. History stays whole, and
  signatures stay valid (a restore is an edit, so certification rules still apply).
  Cutting the file instead would also work but loses everything after.

What ends a history: Compact File (below), a whole save through PDFKit's copy, and
other apps that rewrite the file. A signed revision can be shown the way Acrobat's
"view signed version" does.

Undo within a session already crosses saves: saving doesn't clear the undo history, and
the next save writes the undo as one more update. Since a session's saves are merged
when the document closes (see "Merging a session's saves"), a version is a session: what
the file was when it was closed, not every autosave.

### Compact File (a user choice, never automatic)

Incremental saves only grow a file. **File ▸ Compact File…** writes the open document
anew through Palimpsest (`rewrittenData()`): only objects still in use, so old versions,
deleted annotations and pages (and what they showed) are gone. Before it runs, it says
that earlier versions will be lost; on a signed file it is refused (a rewrite breaks
signatures). It should also:

- keep the first string of /ID (14.4), so the file is still the same document;
- compress streams stored uncompressed, and pack small objects into object streams with
  a cross-reference stream (7.5.7, 7.5.8);
- write identical streams once.

The app may *suggest* it (for example once updates have grown a file by half), never do it
on its own.

### Whole saves through Palimpsest instead of PDFKit's copy

Today a whole save of the open document is PDFKit's copy with Postilla's repairs, which
brings back PDFKit's keys (`/ChoiceN` states, `/Open 1`, a /DA name, dropped /IRT). Three
cases can move to `currentDocument(of:).rewrittenData()` now:

- **Untitled documents**: their bytes are already Palimpsest's (`pdfData(ofPages:)`), but
  only the PDFDocument is kept; keep the bytes and give the document a bridge.
- **"Add changes to the end of the file" off**: the bridge exists; write the whole file
  instead of the update.
- **Damaged files**: match them on their repaired objects and save them whole, which
  also repairs them.

Files the bridge can't match need Palimpsest to own every annotation type (phase 2
above); encrypted files need milestone 8.

## Open points for review

1. **Writing a classic table into a file whose last section is a stream.** This design
   always matches the last section's kind. A classic table there would also be legal,
   but readers that only understand classic tables still couldn't read the file's
   older objects, so matching gains nothing and loses nothing.
2. **Page removal flattens the page tree.** This is simplest and always valid, but it
   rewrites the tree root even for one removed page. The alternative edits only the
   path to that page.
3. **Annotation matching on open.** This design uses the same heuristics as
   `ReplaceLinks.filePairs`. A stricter option would give up and save through PDFKit
   when any annotation on a changed page can't be matched with certainty.
4. **The name `FileBridge`** for PalimpsestKit's PDFKit layer.
