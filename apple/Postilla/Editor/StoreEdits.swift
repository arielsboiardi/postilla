import Palimpsest
import PalimpsestKit
import PDFKit

// The trial setting "Edit without PDFKit" (`ReadingSettings.palimpsestAreas`): the
// annotations Postilla makes are kept by Palimpsest (`EditableFile`) and shown by PDFKit through
// stand-ins. Postilla's editing code still changes a stand-in's PDFKit properties, as for
// any annotation; each edit then becomes a change to the file's objects, its keys
// written by `StoreKeys` and its appearance drawn by Palimpsest (areas) or by PDFKit as a
// brush (the rest), and is undone by putting the objects back.

extension EditableFile {
    /// The types Postilla edits in Palimpsest, every type it makes: areas, drawings and
    /// lines (a line is a Line when straight and Ink when curved, and turns from one to
    /// the other), highlights, underlines, strikeouts and carets (a Replace mark is one of
    /// each: the strikeout's /IRT is its caret, see `ReplaceLinks`), notes, text boxes and
    /// stamps.
    static let appTypes: Set<PDFName> = ["Square", "Circle", "Ink", "Line", "Highlight", "Underline", "Squiggly",
                                         "StrikeOut", "Caret", "Text", "FreeText", "Stamp"]

    /// A file with those kept by Palimpsest, their stand-ins showing the app's own keys.
    static func postilla(data: Data) throws -> EditableFile {
        try EditableFile(data: data, ownedTypes: appTypes, drawsItself: { MarkupDrawing.draw($0, in: $1) }) { standIn, d, document in
            StoreKeys.mirrorAppKeys(d, onto: standIn)
            StoreKeys.mirrorTextEditKeys(d, in: document, onto: standIn)
            standIn.applyStoredStyle()
        }
    }
}

/// An annotation's keys, from the properties Postilla's editing code gives it: what
/// PDFKit's writer did, done by Postilla, for the types Palimpsest keeps.
enum StoreKeys {
    static func write(_ a: PDFAnnotation, into d: inout PDFDictionary) {
        let subtype = PDFName(a.subtypeName)
        d["Subtype"] = .name(subtype)
        d["Rect"] = .rect(a.bounds.standardized)
        // A text box's colour is its background (clear: none).
        d["C"] = subtype == "FreeText" ? a.textBoxBackground.map(components) : components(a.color)
        d["CA"] = nil
        writeAppKeys(of: a, into: &d)
        let opacity = Double(a.opacity)
        d["PostillaOpacity"] = opacity < 0.999 ? .number(opacity) : nil
        // A border style is for shapes and lines (12.5.4); text markup has none.
        if subtype == "FreeText" {
            // No border: text boxes have none (12.5.4: a /BS width of 0).
            d["BS"] = .dictionary(["W": .integer(0)])
        } else if hasBorder(subtype) {
            var bs: PDFDictionary = ["Type": .name("Border"), "S": .name("S"), "W": .number(Double(a.lineWidth))]
            if let border = a.border, border.style == .dashed, border.lineWidth > 0,
               let pattern = border.dashPattern as? [NSNumber], !pattern.isEmpty {
                bs["S"] = .name("D")
                bs["D"] = .numbers(pattern.map(\.doubleValue))
            }
            d["BS"] = .dictionary(bs)
        } else {
            d["BS"] = nil
        }
        d["Border"] = nil
        d["Contents"] = a.contents.flatMap { $0.isEmpty ? nil : PDFObject.text($0) }
        // Its name, and a Replace mark's intent and reply type (12.5.6.4, Table 176; the
        // strikeout's /IRT is set by `EditorState`, which knows the caret's object).
        if let name = a.annotationName { d["NM"] = .text(name) }
        if let intent = a.value(forAnnotationKey: .intent) as? String { d["IT"] = .name(PDFName(bare(intent))) }
        if let reply = a.value(forAnnotationKey: .replyType) as? String { d["RT"] = .name(PDFName(bare(reply))) }
        let origin = a.bounds.origin
        switch subtype {
        case "Highlight", "Underline", "Squiggly", "StrikeOut":
            // Page coordinates, four points per line in the order readers use (upper left,
            // upper right, lower left, lower right; 12.5.6.10). PDFKit's are relative to
            // the bounds' origin.
            d["QuadPoints"] = .numbers((a.quadrilateralPoints ?? []).flatMap { value -> [Double] in
                let p = value.pdfPoint
                return [Double(p.x + origin.x), Double(p.y + origin.y)]
            })
        case "Square", "Circle":
            if let fill = a.fillColor {
                d["IC"] = components(fill)
                d["PostillaFillOpacity"] = .number(Double(a.fillOpacity))
            } else {
                d["IC"] = nil
                d["PostillaFillOpacity"] = nil
            }
            if a.hasOutline {
                d["PostillaNoOutline"] = nil
            } else {
                d["PostillaNoOutline"] = .bool(true)
                d["BS"] = .dictionary(["Type": .name("Border"), "S": .name("S"), "W": .integer(0)])
            }
        case "Ink":
            d["L"] = nil
            d["LE"] = nil
            d["InkList"] = .array((a.paths ?? []).map { path in
                .numbers(points(of: path).flatMap { [Double($0.x + origin.x), Double($0.y + origin.y)] })
            })
        case "Text":
            d["Name"] = .name(PDFName(iconName(a.iconType)))
        case "FreeText":
            // Its font and text colour (12.5.6.6, 12.7.4.3), its alignment, and its turn.
            d["DA"] = FileBridge.defaultAppearance(of: a).map { .string(PDFString(bytes: Array($0.utf8))) }
            d["Q"] = .integer(a.alignment == .center ? 1 : a.alignment == .right ? 2 : 0)
            d["Rotate"] = a.textBoxTurns == 0 ? nil : .integer(a.textBoxTurns * 90)
        case "Stamp":
            if let name = a.stampName, !name.isEmpty { d["Name"] = .name(PDFName(bare(name))) }
        case "Line":
            d["InkList"] = nil
            d["L"] = .numbers([a.startPoint.x + origin.x, a.startPoint.y + origin.y,
                               a.endPoint.x + origin.x, a.endPoint.y + origin.y].map(Double.init))
            let ends = [a.startLineStyle, a.endLineStyle]
            d["LE"] = ends.allSatisfy({ $0 == .none }) ? nil : .array(ends.map { .name(StoreAnnotation.lineStyleName($0)) })
        default:
            break
        }
    }

    private static func bare(_ name: String) -> String { name.hasPrefix("/") ? String(name.dropFirst()) : name }

    /// A Replace mark's keys onto its stand-ins, as PDFKit holds them for its own
    /// annotations: the /NM, /IT and /RT, and on the strikeout the in-memory link to its
    /// caret (`ReplaceLinks`), read from its /IRT.
    static func mirrorTextEditKeys(_ d: PDFDictionary, in document: Document, onto a: PDFAnnotation) {
        if let name = d["NM"].flatMap({ document.resolve($0).textValue }) {
            a.setValue(name, forAnnotationKey: .annotationName)
            if a.isCaret { a.setValue(name, forAnnotationKey: .postillaCaret) }
        }
        if let intent = d.name("IT") { a.setValue("/" + intent.string, forAnnotationKey: .intent) }
        if let reply = d.name("RT") { a.setValue("/" + reply.string, forAnnotationKey: .replyType) }
        if a.subtypeName == "StrikeOut", d.name("RT") == "Group", case .reference(let caret)? = d["IRT"],
           let target = document.object(caret).dictionaryValue, target.name("Subtype") == "Caret",
           let name = target["NM"].flatMap({ document.resolve($0).textValue }) {
            a.setValue(name, forAnnotationKey: .postillaReplacedBy)
        }
    }

    /// A text note's icon name (12.5.6.4, Table 175).
    private static func iconName(_ icon: PDFTextAnnotationIconType) -> String {
        switch icon {
        case .comment: "Comment"
        case .key: "Key"
        case .help: "Help"
        case .newParagraph: "NewParagraph"
        case .paragraph: "Paragraph"
        case .insert: "Insert"
        default: "Note"
        }
    }

    private static func hasBorder(_ subtype: PDFName) -> Bool {
        ["Square", "Circle", "Ink", "Line"].contains(subtype)
    }

    /// The appearance: Palimpsest's drawing for areas, Postilla's for the types it draws
    /// (notes, text boxes, stamps placed here, carets and squiggly underlines), PDFKit's
    /// (the brush) for the rest.
    static func draw(_ annotation: Annotation, as shown: PDFAnnotation, in document: Document) throws -> ObjectID {
        let d = annotation.dictionary
        func imported(_ picture: Data?) throws -> ObjectID {
            guard let picture else { throw PalimpsestError.refused("the annotation can't be drawn") }
            return try Appearance.importing(page: 0, of: picture, into: document)
        }
        switch annotation.subtype {
        case "Square", "Circle":
            return try Appearance.drawShape(annotation, lineOpacity: d.number("PostillaOpacity") ?? 1,
                                            fillOpacity: d.number("PostillaFillOpacity") ?? 1, in: document)
        case "Text":
            // Postilla's post-it, as it shows notes (upright in the annotation's own space).
            return try imported(StoreAnnotation.picture(of: shown.bounds) {
                StickyNoteDrawing.drawPostIt(in: shown.bounds, color: shown.color, context: $0)
            })
        case "FreeText":
            return try imported(StoreAnnotation.picture(of: shown.bounds) { TextBoxDrawing.draw(shown, in: $0) })
        case "Stamp":
            // Placed here: Postilla draws it. Otherwise (moved, resized, its note changed) it
            // keeps its drawing, which a reader fits to its new /Rect (12.5.5).
            if shown is StampAnnotation { return try imported(StoreAnnotation.pdfKitPicture(of: shown)) }
            if case .reference(let drawing)? = d["AP"]?.dictionaryValue?["N"] { return drawing }
            return try imported(StoreAnnotation.pdfKitPicture(of: shown))
        default:
            // Squiggly underlines (and carets) PDFKit doesn't draw: Postilla's own drawing,
            // which PDFKit's drawing hook doesn't reach for a picture.
            let picture = MarkupDrawing.draws(shown)
                ? StoreAnnotation.picture(of: shown.bounds) { _ = MarkupDrawing.draw(shown, in: $0) }
                : StoreAnnotation.pdfKitPicture(of: shown)
            guard let picture else {
                throw PalimpsestError.refused("PDFKit can't draw the annotation")
            }
            return try Appearance.importing(page: 0, of: picture, into: document)
        }
    }

    // MARK: The app's keys

    /// The app's own keys (/Postilla…), which PDFKit holds for it: the dictionary takes the
    /// annotation's, and loses those it no longer has. Keys a file has from before the
    /// rename (/NoteIt…) go: the stand-in holds them under the new names.
    private static func writeAppKeys(of a: PDFAnnotation, into d: inout PDFDictionary) {
        for key in d.map(\.key) where isAppKey(key.string) { d[key] = nil }
        for (key, value) in a.annotationKeyValues {
            guard let name = (key as? String).map({ $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }),
                  name.hasPrefix("Postilla"), !isMarker(name), let object = pdfObject(value, names: name == "PostillaLineEndings") else { continue }
            d[PDFName(name)] = object
        }
    }

    /// The file's keys of the app onto `a`, under their present names: `PDFAnnotation`'s
    /// `storedValue` and `setStored` read and write those.
    static func mirrorAppKeys(_ d: PDFDictionary, onto a: PDFAnnotation) {
        for (key, _) in a.annotationKeyValues {
            guard let name = key as? String, isAppKey(String(name.dropFirst(name.hasPrefix("/") ? 1 : 0))),
                  !isMarker(bare(name)) else { continue }
            a.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: name.hasPrefix("/") ? name : "/" + name))
        }
        for (key, value) in d where isAppKey(key.string) && !isMarker(key.string) {
            if let object = foundationValue(value) {
                a.setValue(object, forAnnotationKey: PDFAnnotationKey(rawValue: "/" + presentName(key.string)))
            }
        }
    }

    /// One of the app's keys, under its name or the one it had before the rename (NoteIt).
    private static func isAppKey(_ name: String) -> Bool {
        name.hasPrefix("Postilla") || name.hasPrefix("NoteIt")
    }

    /// A Replace mark's link, kept in memory and never written (`ReplaceLinks`).
    private static func isMarker(_ name: String) -> Bool {
        name == bare(ReplaceLinks.caretMarker) || name == bare(ReplaceLinks.strikeMarker)
    }

    /// A key of the app as it's named now.
    private static func presentName(_ name: String) -> String {
        name.hasPrefix("NoteIt") ? "Postilla" + name.dropFirst("NoteIt".count) : name
    }

    private static func pdfObject(_ value: Any, names: Bool) -> PDFObject? {
        switch value {
        case let n as NSNumber:
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String:
            // A leading "/" is a name, as PDFKit writes it (/PostillaStamp /Check).
            let bare = s.hasPrefix("/") ? String(s.dropFirst()) : s
            return names || s.hasPrefix("/") ? .name(PDFName(bare)) : .text(s)
        case let items as [Any]:
            return .array(items.compactMap { pdfObject($0, names: names) })
        default:
            return nil
        }
    }

    private static func foundationValue(_ value: PDFObject) -> Any? {
        switch value {
        case .bool(let b): return NSNumber(value: b)
        case .integer(let i): return NSNumber(value: i)
        case .real(let r): return NSNumber(value: r)
        // With its "/", so it's written back as a name (`pdfObject`).
        case .name(let n): return "/" + n.string
        case .string: return value.textValue
        case .array(let items): return items.compactMap(foundationValue) as NSArray
        default: return nil
        }
    }

    /// The points of a stroke (end points of its segments), relative to the bounds' origin.
    private static func points(of path: PlatformBezierPath) -> [CGPoint] {
        var points: [CGPoint] = []
        path.cgPath.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint, .addLineToPoint: points.append(e.points[0])
            case .addQuadCurveToPoint: points.append(e.points[1])
            case .addCurveToPoint: points.append(e.points[2])
            default: break
            }
        }
        return points
    }

    /// sRGB components of a colour, opaque.
    private static func components(_ color: PlatformColor) -> PDFObject {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let rgb = c.count >= 3 ? Array(c.prefix(3)) : [c[0], c[0], c[0]]
        return .numbers(rgb.map { (Double($0) * 1000).rounded() / 1000 })
    }
}

extension EditorState {
    /// Whether `annotation`, not yet in the document, would be one of the store's on
    /// `page` (a page added since the file was saved isn't the store's yet).
    func storeOwns(_ annotation: PDFAnnotation, on page: PDFPage) -> Bool {
        guard let store, !(annotation is StoreAnnotation), store.pageID(of: page) != nil else { return false }
        return store.owns(type: annotation.type)
    }

    /// Makes what Postilla's editing code did to a stand-in's properties a change to the
    /// file, with an undo step. Nothing changed: nothing recorded.
    func commitStore(_ standIn: StoreAnnotation, actionName: String) {
        guard let store, let page = standIn.page, let pageID = store.pageID(of: page) else { return }
        do {
            let change = try store.edit { doc in
                let filePage = Palimpsest.Page(document: doc, id: pageID)
                var d = doc.object(standIn.objectID).dictionaryValue ?? [:]
                let before = d
                StoreKeys.write(standIn, into: &d)
                if let caret = Self.replacedBy(standIn, on: page) { d["IRT"] = .reference(caret) }
                guard d != before else { return }
                var annotation = Annotation(id: standIn.objectID, dictionary: d)
                annotation.setModified()
                annotation.setAppearance(normal: try StoreKeys.draw(annotation, as: standIn, in: doc))
                try filePage.setAnnotation(annotation)
            }
            guard !change.isEmpty else { return }
            registerStoreUndo(change, actionName: actionName, undone: false)
        } catch {
            FileBridge.log.error("An area edit couldn't be made: \(error.localizedDescription, privacy: .public)")
            store.revert(standIn)
        }
    }

    /// Adds areas to the file; returns their stand-ins.
    @discardableResult
    func addToStore(_ items: [(PDFPage, PDFAnnotation)], actionName: String) -> [StoreAnnotation] {
        guard let store, !items.isEmpty else { return [] }
        var ids: [ObjectID] = []
        do {
            let change = try store.edit { doc in
                // Carets added here, by name: a Replace strikeout added with its caret links to it.
                var carets: [String: ObjectID] = [:]
                var strikes: [(ObjectID, PDFAnnotation, PDFPage)] = []
                for (page, annotation) in items {
                    var d: PDFDictionary = ["Type": .name("Annot"), "F": .integer(AnnotationFlags.print.rawValue)]
                    StoreKeys.write(annotation, into: &d)
                    if d["NM"] == nil { d["NM"] = .text(UUID().uuidString) }
                    if let author = annotation.userName { d["T"] = .text(author) }
                    var new = Annotation(dictionary: d)
                    new.setModified()
                    new.dictionary["CreationDate"] = new.dictionary["M"]
                    new.setAppearance(normal: try StoreKeys.draw(new, as: annotation, in: doc))
                    guard let pageID = store.pageID(of: page) else { throw PalimpsestError.refused("a page the file doesn't have yet") }
                    let id = try Palimpsest.Page(document: doc, id: pageID).addAnnotation(new)
                    ids.append(id)
                    if annotation.isCaret, let name = annotation.annotationName { carets[name] = id }
                    if annotation.value(forAnnotationKey: .postillaReplacedBy) != nil { strikes.append((id, annotation, page)) }
                }
                for (id, strike, page) in strikes {
                    guard let caret = Self.replacedBy(strike, on: page, added: carets),
                          var d = doc.object(id).dictionaryValue else { continue }
                    d["IRT"] = .reference(caret)
                    doc.set(id, to: .dictionary(d))
                }
            }
            registerStoreUndo(change, actionName: actionName, undone: false)
        } catch {
            FileBridge.log.error("Areas couldn't be added: \(error.localizedDescription, privacy: .public)")
            return []
        }
        return ids.compactMap { store.standIn(for: $0) }
    }

    /// A Replace strikeout's caret (its /IRT): the caret named by its link, added with it
    /// or one of the file's on its page. nil for any other annotation.
    static func replacedBy(_ strike: PDFAnnotation, on page: PDFPage, added: [String: ObjectID] = [:]) -> ObjectID? {
        guard strike.subtypeName == "StrikeOut",
              let name = strike.value(forAnnotationKey: .postillaReplacedBy) as? String else { return nil }
        if let id = added[name] { return id }
        return (page.annotations.first { $0.isCaret && $0.annotationName == name } as? StoreAnnotation)?.objectID
    }

    /// Takes areas (stand-ins) out of the file.
    func removeFromStore(_ standIns: [StoreAnnotation], actionName: String) {
        guard let store, !standIns.isEmpty else { return }
        let pages = standIns.map { $0.page.flatMap(store.pageID(of:)) }
        do {
            let change = try store.edit { doc in
                for (standIn, pageID) in zip(standIns, pages) {
                    guard let pageID else { continue }
                    try Palimpsest.Page(document: doc, id: pageID).removeAnnotation(standIn.objectID, options: .withPopup)
                }
            }
            registerStoreUndo(change, actionName: actionName, undone: false)
        } catch {
            FileBridge.log.error("Areas couldn't be removed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func registerStoreUndo(_ change: Document.Change, actionName: String, undone: Bool) {
        undoManager?.registerUndo(withTarget: self) { target in
            guard let store = target.store else { return }
            if undone { store.redo(change) } else { store.undo(change) }
            target.registerStoreUndo(change, actionName: actionName, undone: !undone)
        }
        undoManager?.setActionName(actionName)
        storeDidChange()
    }

    private func storeDidChange() {
        if let selected = selectedAnnotation as? StoreAnnotation, selected.page == nil { selectedAnnotation = nil }
        didChangeAnnotations()
    }
}
