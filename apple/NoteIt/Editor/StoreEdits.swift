import Palimpsest
import PalimpsestKit
import PDFKit

// The trial setting "Edit without PDFKit" (`ReadingSettings.palimpsestAreas`): areas,
// drawings and lines are kept by Palimpsest (`EditableFile`) and shown by PDFKit through
// stand-ins. NoteIt's editing code still changes a stand-in's PDFKit properties, as for
// any annotation; each edit then becomes a change to the file's objects, its keys
// written by `StoreKeys` and its appearance drawn by Palimpsest (areas) or by PDFKit as a
// brush (the rest), and is undone by putting the objects back.

extension EditableFile {
    /// The types NoteIt edits in Palimpsest: areas, drawings and lines (a line is a Line
    /// when straight and Ink when curved, and turns from one to the other).
    static let noteItTypes: Set<PDFName> = ["Square", "Circle", "Ink", "Line"]

    /// A file with those kept by Palimpsest, their stand-ins showing NoteIt's own keys.
    static func noteIt(data: Data) throws -> EditableFile {
        try EditableFile(data: data, ownedTypes: noteItTypes) { standIn, d in
            StoreKeys.mirrorNoteItKeys(d, onto: standIn)
            standIn.applyStoredStyle()
        }
    }
}

/// An annotation's keys, from the properties NoteIt's editing code gives it: what
/// PDFKit's writer did, done by NoteIt, for the types Palimpsest keeps.
enum StoreKeys {
    static func write(_ a: PDFAnnotation, into d: inout PDFDictionary) {
        let subtype = PDFName(a.subtypeName)
        d["Subtype"] = .name(subtype)
        d["Rect"] = .rect(a.bounds.standardized)
        d["C"] = components(a.color)
        d["CA"] = nil
        writeNoteItKeys(of: a, into: &d)
        let opacity = Double(a.opacity)
        d["NoteItOpacity"] = opacity < 0.999 ? .number(opacity) : nil
        var bs: PDFDictionary = ["Type": .name("Border"), "S": .name("S"), "W": .number(Double(a.lineWidth))]
        if let border = a.border, border.style == .dashed, border.lineWidth > 0,
           let pattern = border.dashPattern as? [NSNumber], !pattern.isEmpty {
            bs["S"] = .name("D")
            bs["D"] = .numbers(pattern.map(\.doubleValue))
        }
        d["BS"] = .dictionary(bs)
        d["Border"] = nil
        d["Contents"] = a.contents.flatMap { $0.isEmpty ? nil : PDFObject.text($0) }
        let origin = a.bounds.origin
        switch subtype {
        case "Square", "Circle":
            if let fill = a.fillColor {
                d["IC"] = components(fill)
                d["NoteItFillOpacity"] = .number(Double(a.fillOpacity))
            } else {
                d["IC"] = nil
                d["NoteItFillOpacity"] = nil
            }
            if a.hasOutline {
                d["NoteItNoOutline"] = nil
            } else {
                d["NoteItNoOutline"] = .bool(true)
                d["BS"] = .dictionary(["Type": .name("Border"), "S": .name("S"), "W": .integer(0)])
            }
        case "Ink":
            d["L"] = nil
            d["LE"] = nil
            d["InkList"] = .array((a.paths ?? []).map { path in
                .numbers(points(of: path).flatMap { [Double($0.x + origin.x), Double($0.y + origin.y)] })
            })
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

    /// The appearance: Palimpsest's drawing for areas, PDFKit's (the brush) for the rest.
    static func draw(_ annotation: Annotation, as shown: PDFAnnotation, in document: Document) throws -> ObjectID {
        let d = annotation.dictionary
        switch annotation.subtype {
        case "Square", "Circle":
            return try Appearance.drawShape(annotation, lineOpacity: d.number("NoteItOpacity") ?? 1,
                                            fillOpacity: d.number("NoteItFillOpacity") ?? 1, in: document)
        default:
            guard let picture = StoreAnnotation.pdfKitPicture(of: shown) else {
                throw PalimpsestError.refused("PDFKit can't draw the annotation")
            }
            return try Appearance.importing(page: 0, of: picture, into: document)
        }
    }

    // MARK: NoteIt's keys

    /// NoteIt's own keys (/NoteIt…), which PDFKit holds for it: the dictionary takes the
    /// annotation's, and loses those it no longer has.
    private static func writeNoteItKeys(of a: PDFAnnotation, into d: inout PDFDictionary) {
        for key in d.map(\.key) where key.string.hasPrefix("NoteIt") { d[key] = nil }
        for (key, value) in a.annotationKeyValues {
            guard let name = (key as? String).map({ $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }),
                  name.hasPrefix("NoteIt"), let object = pdfObject(value, names: name == "NoteItLineEndings") else { continue }
            d[PDFName(name)] = object
        }
    }

    static func mirrorNoteItKeys(_ d: PDFDictionary, onto a: PDFAnnotation) {
        for (key, _) in a.annotationKeyValues {
            guard let name = key as? String, name.dropFirst(name.hasPrefix("/") ? 1 : 0).hasPrefix("NoteIt") else { continue }
            a.removeValue(forAnnotationKey: PDFAnnotationKey(rawValue: name.hasPrefix("/") ? name : "/" + name))
        }
        for (key, value) in d where key.string.hasPrefix("NoteIt") {
            if let object = foundationValue(value) {
                a.setValue(object, forAnnotationKey: PDFAnnotationKey(rawValue: "/" + key.string))
            }
        }
    }

    private static func pdfObject(_ value: Any, names: Bool) -> PDFObject? {
        switch value {
        case let n as NSNumber:
            return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String:
            let bare = s.hasPrefix("/") ? String(s.dropFirst()) : s
            return names ? .name(PDFName(bare)) : .text(s)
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
        case .name(let n): return n.string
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

    /// Makes what NoteIt's editing code did to a stand-in's properties a change to the
    /// file, with an undo step. Nothing changed: nothing recorded.
    func commitStore(_ standIn: StoreAnnotation, actionName: String) {
        guard let store, let page = standIn.page, let pageID = store.pageID(of: page) else { return }
        do {
            let change = try store.edit { doc in
                let filePage = Palimpsest.Page(document: doc, id: pageID)
                var d = doc.object(standIn.objectID).dictionaryValue ?? [:]
                let before = d
                StoreKeys.write(standIn, into: &d)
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
                for (page, annotation) in items {
                    var d: PDFDictionary = ["Type": .name("Annot"), "F": .integer(AnnotationFlags.print.rawValue)]
                    StoreKeys.write(annotation, into: &d)
                    if let author = annotation.userName { d["T"] = .text(author) }
                    var new = Annotation(dictionary: d)
                    new.setModified()
                    new.dictionary["CreationDate"] = new.dictionary["M"]
                    new.setAppearance(normal: try StoreKeys.draw(new, as: annotation, in: doc))
                    guard let pageID = store.pageID(of: page) else { throw PalimpsestError.refused("a page the file doesn't have yet") }
                    ids.append(try Palimpsest.Page(document: doc, id: pageID).addAnnotation(new))
                }
            }
            registerStoreUndo(change, actionName: actionName, undone: false)
        } catch {
            FileBridge.log.error("Areas couldn't be added: \(error.localizedDescription, privacy: .public)")
            return []
        }
        return ids.compactMap { store.standIn(for: $0) }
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
