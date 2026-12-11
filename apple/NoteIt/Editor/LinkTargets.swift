import PDFKit

/// Where an internal link goes, also when PDFKit can't tell.
///
/// PDFKit (as of macOS 27.2) writes every go-to destination with a name such as `/#232`
/// where the page's reference belongs, so a link it has saved no longer opens anywhere,
/// in PDFKit or Preview. It does that to a link with a `/Dest` as soon as its `action` has
/// been read: the getter makes an action, and saving writes it. So links are asked for
/// their `destination` first (which leaves them as they are), and a destination without a
/// page is looked for in the file itself, as ISO 32000 reads it: the link's `/A /D`, then
/// its `/Dest` (often a named destination, which a file shouldn't have beside an action
/// but PDFKit's saves keep). Only if neither has a standard destination is PDFKit's bad
/// name read, for the page number it ends in. And links that came with a /Dest are saved
/// that way (`keepDestinations`), whoever read their actions.
enum LinkTargets {
    // MARK: Keeping links as they came

    /// Links that came with a /Dest and no /A (weakly held: nothing is written for them).
    private static let destinationLinks = NSHashTable<PDFAnnotation>.weakObjects()

    /// Notes the links on `pages` that go to a /Dest and have no /A, as their file has
    /// them: on opening a document or adding pages, before anything reads their actions.
    /// (PDFKit writes the /A it makes into its copy of the file too, so this can't be
    /// told later.)
    static func noteDestinationLinks(on pages: [PDFPage]) {
        for page in pages {
            for link in page.annotations where link.type == "Link" {
                guard let (object, _) = fileObject(of: link),
                      value(object, "Dest") != nil, value(object, "A") == nil else { continue }
                destinationLinks.add(link)
            }
        }
    }

    /// Whether `link` was noted above: an /A it has is PDFKit's, not an edit.
    static func cameWithDestination(_ link: PDFAnnotation) -> Bool { destinationLinks.contains(link) }

    /// Takes off the actions PDFKit gave the links noted above, so they're saved (or
    /// copied) as they came. PDFKit adds an /A when a link's `action` is read (by the app
    /// or by PDFKit itself, on hover) and would save it with a page it can't find again
    /// (see above); without it, PDFKit writes the /Dest it read. (Before macOS 27, saving
    /// writes links anew: see `savingLinksWhereTheFileSays`.)
    static func keepDestinations(in document: PDFDocument) {
        for index in 0..<document.pageCount {
            for link in document.page(at: index)?.annotations ?? [] where destinationLinks.contains(link) {
                if link.annotationKeyValues.keys.contains(where: { "\($0)" == "/A" }) { link.action = nil }
            }
        }
    }

    /// What `write` makes of `document` (a save of it), with its links where their file
    /// says.
    ///
    /// Before macOS 27, PDFKit writes every link anew when it saves, to the page it reads
    /// itself: none for a /Dest that is a name in the catalog's /Dests, the first page for
    /// one it can't find (as in links an earlier save damaged), even beside a /Dest that
    /// says otherwise. There, for the save only, every internal link is given the
    /// destination its file gives it (`destination(of:in:)`), which PDFKit then writes;
    /// then the links are as they were again (a link given a page of this document must not
    /// be copied to another). From macOS 27, which keeps links as they came, `write` is
    /// all that's done.
    static func savingLinksWhereTheFileSays(in document: PDFDocument, _ write: () -> Data?) -> Data? {
        guard #unavailable(macOS 27) else { return write() }
        var changed: [(link: PDFAnnotation, action: PDFAction?, destination: PDFDestination?)] = []
        for index in 0..<document.pageCount {
            for link in document.page(at: index)?.annotations ?? [] where link.type == "Link" {
                guard let wanted = destination(of: link, in: document), let page = wanted.page else { continue }
                let current = link.destination
                if let current, current.page == page,
                   abs(current.point.x - wanted.point.x) < 0.5, abs(current.point.y - wanted.point.y) < 0.5 { continue }
                changed.append((link, link.action, current))
                let destination = PDFDestination(page: page, at: wanted.point)
                link.action = PDFActionGoTo(destination: destination)
                link.destination = destination
            }
        }
        defer {
            for (link, action, destination) in changed {
                link.action = action
                link.destination = destination
            }
        }
        return write()
    }

    // MARK: Following

    /// The destination of `link` (on a page of `document`), or nil if it isn't an internal
    /// link: one to a page of `document`. (A link on a page copied from another document
    /// may go to that document's pages.) Never reads the link's `action`.
    static func destination(of link: PDFAnnotation, in document: PDFDocument) -> PDFDestination? {
        if let destination = link.destination, let page = destination.page {
            return document.index(for: page) != NSNotFound ? destination : nil
        }
        // The file's page numbers are this document's only on its own pages.
        guard let (object, file) = fileObject(of: link), file == document.documentRef else { return nil }
        var candidates: [CGPDFObjectRef] = []
        var action: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(object, "A", &action), let action,
           name(action, "S") == "GoTo", let d = value(action, "D") {
            candidates.append(d)
        }
        if let dest = value(object, "Dest") { candidates.append(dest) }
        // What the standard reads first (the action, then the /Dest beside it, which a file
        // shouldn't have but other readers fall back on); PDFKit's bad page names last.
        for pdfKitNames in [false, true] {
            for candidate in candidates {
                if let destination = resolve(candidate, in: document, file: file, pdfKitNames: pdfKitNames) {
                    return destination
                }
            }
        }
        return nil
    }

    // MARK: File objects

    /// The link's object in the file its page came from (which, for a page copied from
    /// another document, is that document's), and that file. Nil for a link added since.
    private static func fileObject(of link: PDFAnnotation) -> (CGPDFDictionaryRef, CGPDFDocument)? {
        guard let filePage = link.page?.pageRef, let file = filePage.document,
              let object = linkObject(for: link, in: filePage) else { return nil }
        return (object, file)
    }

    /// The link's own object among the page's /Annots: the one link with its /Rect.
    private static func linkObject(for link: PDFAnnotation, in filePage: CGPDFPage) -> CGPDFDictionaryRef? {
        var array: CGPDFArrayRef?
        guard let dictionary = filePage.dictionary, CGPDFDictionaryGetArray(dictionary, "Annots", &array),
              let annots = array else { return nil }
        var matches: [CGPDFDictionaryRef] = []
        for i in 0..<CGPDFArrayGetCount(annots) {
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &entry), let entry, name(entry, "Subtype") == "Link",
                  let bounds = rect(entry), close(bounds, link.bounds) else { continue }
            matches.append(entry)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// A destination as the file gives it: an explicit one ([page /XYZ left top zoom] and
    /// the like), a dictionary holding one in /D, or a name or string naming one.
    private static func resolve(_ object: CGPDFObjectRef, in document: PDFDocument, file: CGPDFDocument,
                                pdfKitNames: Bool,
                                depth: Int = 0) -> PDFDestination? {
        guard depth < 4 else { return nil }
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(object, .array, &array), let array {
            return explicit(array, in: document, file: file, pdfKitNames: pdfKitNames)
        }
        var dictionary: CGPDFDictionaryRef?
        if CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary, let d = value(dictionary, "D") {
            return resolve(d, in: document, file: file, pdfKitNames: pdfKitNames, depth: depth + 1)
        }
        guard let catalog = file.catalog else { return nil }
        var nameValue: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &nameValue), let nameValue {
            // A name looks in the catalog's /Dests.
            var dests: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(catalog, "Dests", &dests), let dests,
                  let target = value(dests, String(cString: nameValue)) else { return nil }
            return resolve(target, in: document, file: file, pdfKitNames: pdfKitNames, depth: depth + 1)
        }
        var string: CGPDFStringRef?
        if CGPDFObjectGetValue(object, .string, &string), let string {
            // A string looks in the /Dests name tree, comparing bytes: names written by
            // some tools aren't valid text (UTF-16 with byte-order marks inside).
            var names: CGPDFDictionaryRef?
            var tree: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
                  CGPDFDictionaryGetDictionary(names, "Dests", &tree), let tree,
                  let target = lookUp(bytes(string), in: tree) else { return nil }
            return resolve(target, in: document, file: file, pdfKitNames: pdfKitNames, depth: depth + 1)
        }
        return nil
    }

    /// [page /Type numbers…]. The page is a page object or a page index (as in a remote
    /// go-to), as the standard has it; with `pdfKitNames`, also PDFKit's bad name for it
    /// (see above), which ends in the page number.
    private static func explicit(_ array: CGPDFArrayRef, in document: PDFDocument, file: CGPDFDocument,
                                 pdfKitNames: Bool) -> PDFDestination? {
        guard CGPDFArrayGetCount(array) >= 1 else { return nil }
        var pageIndex: Int?
        var pageDictionary: CGPDFDictionaryRef?
        var integer: CGPDFInteger = 0
        var pageName: UnsafePointer<CChar>?
        if CGPDFArrayGetDictionary(array, 0, &pageDictionary), let pageDictionary {
            pageIndex = (1...max(1, file.numberOfPages)).first { file.page(at: $0)?.dictionary == pageDictionary }
                .map { $0 - 1 }
        } else if CGPDFArrayGetInteger(array, 0, &integer) {
            pageIndex = integer
        } else if pdfKitNames, CGPDFArrayGetName(array, 0, &pageName), let pageName {
            var text = Substring(String(cString: pageName))
            guard text.hasPrefix("#") else { return nil }
            while text.hasPrefix("#23") { text = text.dropFirst(3) }
            if text.hasPrefix("#") { text = text.dropFirst() }
            pageIndex = Int(text).map { $0 - 1 }
        }
        guard let pageIndex, pageIndex >= 0, let page = document.page(at: pageIndex) else { return nil }

        var type: UnsafePointer<CChar>?
        let kind = CGPDFArrayGetName(array, 1, &type) ? type.map { String(cString: $0) } : nil
        func number(_ i: Int) -> CGFloat {
            var n: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &n) ? n : kPDFDestinationUnspecifiedValue
        }
        let point: CGPoint
        switch kind {
        case "XYZ": point = CGPoint(x: number(2), y: number(3))
        case "FitH", "FitBH": point = CGPoint(x: kPDFDestinationUnspecifiedValue, y: number(2))
        case "FitR": point = CGPoint(x: number(2), y: number(5))
        default: point = CGPoint(x: kPDFDestinationUnspecifiedValue, y: kPDFDestinationUnspecifiedValue)
        }
        return PDFDestination(page: page, at: point)
    }

    /// The value for `key` in a name tree (/Names pairs in leaves, /Kids above them).
    private static func lookUp(_ key: Data, in node: CGPDFDictionaryRef, depth: Int = 0) -> CGPDFObjectRef? {
        guard depth < 32 else { return nil }
        var names: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Names", &names), let names {
            var i = 0
            while i + 1 < CGPDFArrayGetCount(names) {
                var string: CGPDFStringRef?
                var target: CGPDFObjectRef?
                if CGPDFArrayGetString(names, i, &string), let string, bytes(string) == key,
                   CGPDFArrayGetObject(names, i + 1, &target), let target {
                    return target
                }
                i += 2
            }
        }
        var kids: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
            // Every kid is searched: /Limits written by some tools don't sort as bytes do.
            for i in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(kids, i, &kid), let kid,
                   let found = lookUp(key, in: kid, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    // MARK: Values

    private static func value(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFObjectRef? {
        var object: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &object) ? object : nil
    }

    private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func bytes(_ string: CGPDFStringRef) -> Data {
        guard let pointer = CGPDFStringGetBytePtr(string) else { return Data() }
        return Data(bytes: pointer, count: CGPDFStringGetLength(string))
    }

    private static func rect(_ dictionary: CGPDFDictionaryRef) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Rect", &array), let array, CGPDFArrayGetCount(array) == 4
        else { return nil }
        var n = [CGPDFReal](repeating: 0, count: 4)
        for i in 0..<4 { guard CGPDFArrayGetNumber(array, i, &n[i]) else { return nil } }
        return CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1]))
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.maxX - b.maxX) < 0.5 && abs(a.maxY - b.maxY) < 0.5
    }
}
