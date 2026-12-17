// SPDX-License-Identifier: GPL-3.0-or-later
//
// Annotations (ISO 32000-2, 12.5).

import CoreGraphics
import Foundation

/// An annotation dictionary, and its object if it has one yet.
public struct Annotation: Hashable {
    /// The annotation's object; nil for one not added yet.
    public var id: ObjectID?
    public var dictionary: PDFDictionary

    public init(id: ObjectID? = nil, dictionary: PDFDictionary) {
        self.id = id
        self.dictionary = dictionary
    }

    /// A new annotation of `subtype` (12.5.2), printable (/F 4), with a modification date.
    public init(subtype: PDFName, rect: CGRect) {
        self.init(dictionary: ["Type": .name("Annot"), "Subtype": .name(subtype), "Rect": .rect(rect),
                               "F": .integer(AnnotationFlags.print.rawValue)])
        setModified()
    }

    public var subtype: PDFName? { dictionary.name("Subtype") }

    public var rect: CGRect {
        get { dictionary["Rect"]?.rectValue ?? .zero }
        set { dictionary["Rect"] = .rect(newValue) }
    }

    /// /Contents.
    public var contents: String? {
        get { dictionary["Contents"]?.textValue }
        set { dictionary["Contents"] = newValue.map(PDFObject.text) }
    }

    /// /NM: the annotation's name, unique on its page.
    public var name: String? {
        get { dictionary["NM"]?.textValue }
        set { dictionary["NM"] = newValue.map(PDFObject.text) }
    }

    /// /T: for markup annotations, the author.
    public var author: String? {
        get { dictionary["T"]?.textValue }
        set { dictionary["T"] = newValue.map(PDFObject.text) }
    }

    /// Sets /M, when it was last modified, as a date string (7.9.4).
    public mutating func setModified(_ date: Date = Date()) {
        dictionary["M"] = .date(date)
    }

    /// /C: the colour, as 0 (transparent), 1 (gray), 3 (RGB) or 4 (CMYK) components.
    public var color: [Double]? {
        get { dictionary["C"]?.arrayValue?.compactMap(\.numberValue) }
        set { dictionary["C"] = newValue.map(PDFObject.numbers) }
    }

    /// /IC: the interior colour (squares, circles, lines).
    public var interiorColor: [Double]? {
        get { dictionary["IC"]?.arrayValue?.compactMap(\.numberValue) }
        set { dictionary["IC"] = newValue.map(PDFObject.numbers) }
    }

    /// /CA: opacity (markup annotations).
    public var opacity: Double? {
        get { dictionary.number("CA") }
        set { dictionary["CA"] = newValue.map(PDFObject.number) }
    }

    /// /F.
    public var flags: AnnotationFlags {
        get { AnnotationFlags(rawValue: dictionary.integer("F") ?? 0) }
        set { dictionary["F"] = newValue.rawValue == 0 ? nil : .integer(newValue.rawValue) }
    }

    /// /BS /W: the border width. Setting it writes a border style dictionary.
    public var borderWidth: Double? {
        get { dictionary["BS"]?.dictionaryValue?.number("W") }
        set {
            guard let newValue else { dictionary["BS"] = nil; return }
            var bs = dictionary["BS"]?.dictionaryValue ?? ["Type": .name("Border")]
            bs["W"] = .number(newValue)
            if bs["S"] == nil { bs["S"] = .name("S") }
            dictionary["BS"] = .dictionary(bs)
        }
    }

    /// /IRT: the annotation this one replies to, or is grouped with.
    public var replyTo: ObjectID? {
        get { dictionary.reference("IRT") }
        set { dictionary["IRT"] = newValue.map { .reference($0) } }
    }

    /// /RT: /R (a reply, the default) or /Group.
    public var replyType: PDFName? {
        get { dictionary.name("RT") }
        set { dictionary["RT"] = newValue.map { .name($0) } }
    }

    /// /IT: the intent, such as /Replace or /StrikeOutTextEdit.
    public var intent: PDFName? {
        get { dictionary.name("IT") }
        set { dictionary["IT"] = newValue.map { .name($0) } }
    }

    /// /Popup.
    public var popup: ObjectID? {
        get { dictionary.reference("Popup") }
        set { dictionary["Popup"] = newValue.map { .reference($0) } }
    }

    /// /QuadPoints (text markup), as points in groups of four.
    public var quadPoints: [CGPoint]? {
        get { Self.points(dictionary["QuadPoints"]) }
        set { dictionary["QuadPoints"] = newValue.map(Self.numbers) }
    }

    /// /InkList (ink annotations): one array of points per stroke.
    public var inkList: [[CGPoint]]? {
        get { dictionary["InkList"]?.arrayValue?.compactMap(Self.points) }
        set { dictionary["InkList"] = newValue.map { .array($0.map(Self.numbers)) } }
    }

    /// The normal appearance (/AP /N) when it's one stream.
    public var normalAppearance: ObjectID? { dictionary["AP"]?.dictionaryValue?.reference("N") }

    /// Sets /AP to the given appearance streams (Form XObjects), each one stream.
    public mutating func setAppearance(normal: ObjectID, rollover: ObjectID? = nil, down: ObjectID? = nil) {
        var ap: PDFDictionary = ["N": .reference(normal)]
        if let rollover { ap["R"] = .reference(rollover) }
        if let down { ap["D"] = .reference(down) }
        dictionary["AP"] = .dictionary(ap)
    }

    /// Sets /AP /N to one appearance per state, and /AS to the current one (12.5.5).
    public mutating func setAppearanceStates(normal: [PDFName: ObjectID], current: PDFName) {
        var states = PDFDictionary()
        for key in normal.keys.sorted(by: { $0.string < $1.string }) { states[key] = .reference(normal[key]!) }
        dictionary["AP"] = .dictionary(["N": .dictionary(states)])
        dictionary["AS"] = .name(current)
    }

    static func points(_ object: PDFObject?) -> [CGPoint]? {
        guard let values = object?.arrayValue?.compactMap(\.numberValue) else { return nil }
        return stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
    }

    static func numbers(_ points: [CGPoint]) -> PDFObject {
        .numbers(points.flatMap { [Double($0.x), Double($0.y)] })
    }
}

extension ObjectSource {
    /// An annotation's dictionary with the values given by reference (any may be, 7.3.10)
    /// put in their place, so that they can be read without the file. What an annotation
    /// refers to as an object stays a reference: its page, popup, drawings, actions,
    /// files, and the annotation it replies to.
    public func directValues(of annotation: PDFDictionary) -> PDFDictionary {
        func direct(_ value: PDFObject, depth: Int) -> PDFObject {
            let resolved = resolve(value)
            switch resolved {
            case .stream: return value
            case .null: if case .reference(let id) = value, isUnreadable(id) { return value }
            case .array(let items) where depth < 8: return .array(items.map { direct($0, depth: depth + 1) })
            case .dictionary(let d) where depth < 8:
                return .dictionary(PDFDictionary(d.map { ($0.key, direct($0.value, depth: depth + 1)) }))
            default: break
            }
            return resolved
        }
        var out = annotation
        for (key, value) in annotation where Self.annotationValues.contains(key) {
            let found = direct(value, depth: 0)
            out[key] = found.isNull ? nil : found
        }
        // /AP, and its drawings by state, are dictionaries; the drawings are objects.
        if let ap = value("AP", in: annotation)?.dictionaryValue {
            out["AP"] = direct(.dictionary(ap), depth: 0)
        }
        return out
    }

    /// The keys whose values describe the annotation itself (12.5.2 and 12.5.6).
    private static var annotationValues: Set<PDFName> {
        ["Type", "Subtype", "Rect", "Contents", "NM", "M", "F", "AS", "Border", "C", "CA", "ca", "Lang", "T", "RC", "CreationDate",
         "Subj", "RT", "IT", "BS", "BE", "RD", "IC", "L", "LE", "LL", "LLE", "LLO", "Cap", "CP", "CO", "Vertices", "QuadPoints",
         "InkList", "Name", "Open", "State", "StateModel", "DA", "DS", "Q", "CL", "Sy", "Rotate", "H"]
    }
}

/// Annotation flags (12.5.3).
public struct AnnotationFlags: OptionSet, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let invisible = AnnotationFlags(rawValue: 1)
    public static let hidden = AnnotationFlags(rawValue: 2)
    public static let print = AnnotationFlags(rawValue: 4)
    public static let noZoom = AnnotationFlags(rawValue: 8)
    public static let noRotate = AnnotationFlags(rawValue: 16)
    public static let noView = AnnotationFlags(rawValue: 32)
    public static let readOnly = AnnotationFlags(rawValue: 64)
    public static let locked = AnnotationFlags(rawValue: 128)
    public static let toggleNoView = AnnotationFlags(rawValue: 256)
    public static let lockedContents = AnnotationFlags(rawValue: 512)
}

// MARK: Builders for the types Postilla writes (12.5.6)

extension Annotation {
    /// A text annotation (sticky note, 12.5.6.4).
    public static func text(rect: CGRect, contents: String?, color: [Double]? = [1, 1, 0], author: String? = nil,
                            icon: PDFName = "Note", open: Bool = false) -> Annotation {
        var a = Annotation(subtype: "Text", rect: rect)
        a.contents = contents
        a.color = color
        a.author = author
        a.dictionary["Name"] = .name(icon)
        if open { a.dictionary["Open"] = .bool(true) }
        a.flags = [.print, .noZoom, .noRotate]
        return a
    }

    /// A free text annotation (text box, 12.5.6.6). `defaultAppearance` is its /DA, such as
    /// "/Helv 12 Tf 0 g".
    public static func freeText(rect: CGRect, contents: String?, defaultAppearance: String,
                                author: String? = nil) -> Annotation {
        var a = Annotation(subtype: "FreeText", rect: rect)
        a.contents = contents
        a.author = author
        a.dictionary["DA"] = .string(PDFString(bytes: Array(defaultAppearance.utf8)))
        return a
    }

    /// A text markup annotation (12.5.6.10): Highlight, Underline, Squiggly or StrikeOut.
    /// `quads` holds four points per marked piece of text, in the order the standard gives:
    /// upper left, upper right, lower left, lower right.
    public static func markup(_ subtype: PDFName, quads: [CGPoint], color: [Double], author: String? = nil) -> Annotation {
        let bounds = quads.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        var a = Annotation(subtype: subtype, rect: bounds.isNull ? .zero : bounds)
        a.quadPoints = quads
        a.color = color
        a.author = author
        return a
    }

    /// A caret annotation (12.5.6.11).
    public static func caret(rect: CGRect, color: [Double], author: String? = nil) -> Annotation {
        var a = Annotation(subtype: "Caret", rect: rect)
        a.color = color
        a.author = author
        a.dictionary["Sy"] = .name("None")
        return a
    }

    /// An ink annotation (12.5.6.13): strokes in page space.
    public static func ink(strokes: [[CGPoint]], color: [Double], width: Double, author: String? = nil) -> Annotation {
        let points = strokes.flatMap { $0 }
        var bounds = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        bounds = bounds.isNull ? .zero : bounds.insetBy(dx: -width / 2, dy: -width / 2)
        var a = Annotation(subtype: "Ink", rect: bounds)
        a.inkList = strokes
        a.color = color
        a.borderWidth = width
        a.author = author
        return a
    }

    /// A square or circle annotation (12.5.6.8).
    public static func shape(_ subtype: PDFName = "Square", rect: CGRect, color: [Double], interior: [Double]? = nil,
                             width: Double = 1, author: String? = nil) -> Annotation {
        var a = Annotation(subtype: subtype, rect: rect)
        a.color = color
        a.interiorColor = interior
        a.borderWidth = width
        a.author = author
        return a
    }

    /// A rubber stamp annotation (12.5.6.12). `name` is its /Name, such as /Approved, or
    /// any name for an image stamp; give it an appearance.
    public static func stamp(rect: CGRect, name: PDFName = "Draft", author: String? = nil) -> Annotation {
        var a = Annotation(subtype: "Stamp", rect: rect)
        a.dictionary["Name"] = .name(name)
        a.author = author
        return a
    }

    /// A popup annotation (12.5.6.14) for `parent`.
    public static func popup(parent: ObjectID, rect: CGRect, open: Bool = false) -> Annotation {
        var a = Annotation(dictionary: ["Type": .name("Annot"), "Subtype": .name("Popup"), "Rect": .rect(rect),
                                        "Parent": .reference(parent)])
        if open { a.dictionary["Open"] = .bool(true) }
        return a
    }

    /// A link annotation (12.5.6.5) going to `page` of the same document, with no border.
    public static func link(rect: CGRect, toPage page: ObjectID, top: Double? = nil) -> Annotation {
        var a = Annotation(dictionary: ["Type": .name("Annot"), "Subtype": .name("Link"), "Rect": .rect(rect),
                                        "Border": [0, 0, 0]])
        a.dictionary["Dest"] = .array([.reference(page), .name("XYZ"), .null, top.map(PDFObject.number) ?? .null, .null])
        return a
    }
}

// MARK: Adding, changing and removing

extension Document {
    /// Makes replies to annotations that are removed (`removed`, by number) comments of
    /// their own: what someone wrote stays, and refers to nothing that's gone (/IRT, /RT,
    /// 12.5.6.2). A status set on a removed comment (/State) is only about it, and stays
    /// hidden as it is.
    func unlinkReplies(_ annotations: [ObjectID], to removed: Set<Int>) {
        for id in annotations {
            guard var d = object(id).dictionaryValue, let parent = d.reference("IRT"), removed.contains(parent.number),
                  d["State"] == nil else { continue }
            d["IRT"] = nil
            d["RT"] = nil
            set(id, to: .dictionary(d))
        }
    }
}

extension Annotation {
    /// Moves an annotation: its /Rect, and every other of its keys that places it on the
    /// page (12.5.6: the points of lines, ink, polygons, text markup and callouts).
    public static func move(_ d: inout PDFDictionary, dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        func moved(_ value: PDFObject) -> PDFObject {
            guard let items = value.arrayValue else { return value }
            var isY = false
            return .array(items.map { item in
                guard let n = item.numberValue else { return moved(item) }
                defer { isY.toggle() }
                return .number(n + (isY ? dy : dx))
            })
        }
        for key in ["Rect", "L", "InkList", "QuadPoints", "Vertices", "Path", "CL"] as [PDFName] {
            if let value = d[key] { d[key] = moved(value) }
        }
    }

    /// A text box's callout line (/CL, 12.5.6.6) is in page coordinates: moves it as the
    /// box moved from `old` to its present /Rect, when it did without changing size.
    public static func moveCallout(in d: inout PDFDictionary, from old: CGRect?) {
        guard let old, let new = d["Rect"]?.rectValue, let line = points(d["CL"]), line.count >= 2,
              abs(old.width - new.width) < 0.01, abs(old.height - new.height) < 0.01 else { return }
        let dx = new.minX - old.minX, dy = new.minY - old.minY
        guard dx != 0 || dy != 0 else { return }
        d["CL"] = numbers(line.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
    }
}

/// What else `Page.removeAnnotation` removes.
public struct RemoveOptions: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// The annotation's popup (/Popup, or a popup whose /Parent it is).
    public static let withPopup = RemoveOptions(rawValue: 1)
    /// Annotations replying to it (/IRT), and theirs in turn.
    public static let withReplies = RemoveOptions(rawValue: 2)
}

extension Page {
    /// Adds an annotation to the page and returns its object. Sets /P to the page, and
    /// /NM (a UUID) if it has none.
    @discardableResult
    public func addAnnotation(_ dictionary: PDFDictionary) throws -> ObjectID {
        var d = dictionary
        d["P"] = .reference(id)
        if d["NM"] == nil { d["NM"] = .text(UUID().uuidString) }
        if d["Type"] == nil { d["Type"] = .name("Annot") }
        let annotationID = document.add(.dictionary(d))
        try setAnnotationIDs(try annotationIDs + [annotationID])
        return annotationID
    }

    /// Adds `annotation` and returns its object.
    @discardableResult
    public func addAnnotation(_ annotation: Annotation) throws -> ObjectID {
        try addAnnotation(annotation.dictionary)
    }

    /// Replaces an annotation's dictionary.
    public func setAnnotation(_ id: ObjectID, to dictionary: PDFDictionary) throws {
        guard try annotationIDs.contains(where: { $0.number == id.number }) else {
            throw PalimpsestError.badObject(id, "not an annotation of page \(self.id.number)")
        }
        document.set(id, to: .dictionary(dictionary))
    }

    /// Writes `annotation` back to its object.
    public func setAnnotation(_ annotation: Annotation) throws {
        guard let id = annotation.id else { throw PalimpsestError.refused("the annotation has no object yet") }
        try setAnnotation(id, to: annotation.dictionary)
    }

    /// Takes an annotation off the page and frees its object, unless another page lists it
    /// too. Widgets can't be removed:
    /// forms are fill-only.
    public func removeAnnotation(_ id: ObjectID, options: RemoveOptions = .withPopup) throws {
        let ids = try annotationIDs
        guard ids.contains(where: { $0.number == id.number }) else {
            throw PalimpsestError.badObject(id, "not an annotation of page \(self.id.number)")
        }
        var removing = Set([id.number])
        var queue = [id]
        while let current = queue.popLast() {
            guard let d = document.object(current).dictionaryValue else { continue }
            if d.name("Subtype") == "Widget" { throw PalimpsestError.refused("form fields can't be removed") }
            for other in ids where !removing.contains(other.number) {
                guard let o = document.object(other).dictionaryValue else { continue }
                let isPopup = o.name("Subtype") == "Popup"
                    && (d.reference("Popup")?.number == other.number || o.reference("Parent")?.number == current.number)
                let isReply = o.reference("IRT")?.number == current.number && o.name("Subtype") != "Popup"
                if (isPopup && options.contains(.withPopup)) || (isReply && options.contains(.withReplies)) {
                    removing.insert(other.number)
                    queue.append(other)
                }
            }
        }
        try setAnnotationIDs(ids.filter { !removing.contains($0.number) })
        for page in try document.pages where page.id.number != self.id.number {
            guard let listed = try? page.annotationIDs else { continue }
            removing.subtract(listed.map(\.number))
        }
        document.unlinkReplies(ids.filter { !removing.contains($0.number) }, to: removing)
        for number in removing { document.free(document.reference(to: number)) }
    }

    /// The annotations on this page that reply to `id` (/IRT).
    public func replies(to id: ObjectID) throws -> [Annotation] {
        try annotations.filter { $0.replyTo?.number == id.number && $0.subtype != "Popup" }
    }
}
