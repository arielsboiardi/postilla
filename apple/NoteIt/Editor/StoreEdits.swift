import Palimpsest
import PalimpsestKit
import PDFKit

// The trial setting "Edit areas without PDFKit" (`ReadingSettings.palimpsestAreas`):
// areas are kept by Palimpsest (`EditableFile`) and shown by PDFKit through stand-ins.
// NoteIt's editing code still changes a stand-in's PDFKit properties, as for any
// annotation; each edit then becomes a change to the file's objects, written by
// `AreaKeys` and drawn by Palimpsest, and is undone by putting the objects back.

extension EditableFile {
    /// A file with its areas kept by Palimpsest, their stand-ins showing NoteIt's own
    /// style keys.
    static func noteIt(data: Data) throws -> EditableFile {
        try EditableFile(data: data, ownedTypes: ["Square", "Circle"]) { standIn, d in
            for key in [PDFAnnotationKey.noteItOpacity, .noteItFillOpacity] {
                if let n = d.number(PDFName(String(key.rawValue.dropFirst()))) {
                    standIn.setValue(NSNumber(value: n), forAnnotationKey: key)
                } else {
                    standIn.removeValue(forAnnotationKey: key)
                }
            }
            if d["NoteItNoOutline"]?.boolValue == true {
                standIn.setValue(NSNumber(value: true), forAnnotationKey: .noteItNoOutline)
            } else {
                standIn.removeValue(forAnnotationKey: .noteItNoOutline)
            }
            standIn.applyStoredStyle()
        }
    }
}

/// An area's keys (12.5.6.8), from the properties NoteIt's editing code gives an
/// annotation: what PDFKit's writer did for areas, done by NoteIt.
enum AreaKeys {
    static func write(_ a: PDFAnnotation, into d: inout PDFDictionary) {
        d["Rect"] = .rect(a.bounds.standardized)
        d["C"] = components(a.color)
        d["CA"] = nil
        let opacity = Double(a.opacity)
        d["NoteItOpacity"] = opacity < 0.999 ? .number(opacity) : nil
        if let fill = a.fillColor {
            d["IC"] = components(fill)
            d["NoteItFillOpacity"] = .number(Double(a.fillOpacity))
        } else {
            d["IC"] = nil
            d["NoteItFillOpacity"] = nil
        }
        var bs: PDFDictionary = ["Type": .name("Border"), "S": .name("S")]
        if a.hasOutline {
            d["NoteItNoOutline"] = nil
            bs["W"] = .number(Double(a.lineWidth))
            if let border = a.border, border.style == .dashed, let pattern = border.dashPattern as? [NSNumber], !pattern.isEmpty {
                bs["S"] = .name("D")
                bs["D"] = .numbers(pattern.map(\.doubleValue))
            }
        } else {
            d["NoteItNoOutline"] = .bool(true)
            bs["W"] = .integer(0)
        }
        d["BS"] = .dictionary(bs)
        d["Border"] = nil
        d["Contents"] = a.contents.flatMap { $0.isEmpty ? nil : PDFObject.text($0) }
    }

    /// The area's appearance, with NoteIt's opacities for its line and its inside.
    static func draw(_ annotation: Annotation, in document: Document) throws -> ObjectID {
        let d = annotation.dictionary
        return try Appearance.drawShape(annotation, lineOpacity: d.number("NoteItOpacity") ?? 1,
                                        fillOpacity: d.number("NoteItFillOpacity") ?? 1, in: document)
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
                AreaKeys.write(standIn, into: &d)
                guard d != before else { return }
                var area = Annotation(id: standIn.objectID, dictionary: d)
                area.setModified()
                area.setAppearance(normal: try AreaKeys.draw(area, in: doc))
                try filePage.setAnnotation(area)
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
                    var d: PDFDictionary = ["Type": .name("Annot"), "Subtype": .name(PDFName(annotation.subtypeName)),
                                            "F": .integer(AnnotationFlags.print.rawValue)]
                    AreaKeys.write(annotation, into: &d)
                    if let author = annotation.userName { d["T"] = .text(author) }
                    var area = Annotation(dictionary: d)
                    area.setModified()
                    area.dictionary["CreationDate"] = area.dictionary["M"]
                    area.setAppearance(normal: try AreaKeys.draw(area, in: doc))
                    guard let pageID = store.pageID(of: page) else { throw PalimpsestError.refused("a page the file doesn't have yet") }
                    ids.append(try Palimpsest.Page(document: doc, id: pageID).addAnnotation(area))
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
