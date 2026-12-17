// SPDX-License-Identifier: GPL-3.0-or-later
//
// Interactive forms, fill-only (ISO 32000-2, 12.7), and what signatures allow (12.8).

import Foundation

/// A terminal form field: one with a value, and widgets that show it.
public struct FormField: Hashable {
    public enum Kind: Hashable { case text, checkbox, radio, pushButton, choice, signature, unknown }

    public let id: ObjectID
    /// The full name: the partial names (/T) of the field and its ancestors, joined by periods.
    public let fullName: String
    public let kind: Kind
    /// /Ff, inherited.
    public let flags: Int
    /// The widget annotations: the field itself when they are merged, or its kids.
    public let widgetIDs: [ObjectID]

    public var isReadOnly: Bool { flags & 1 != 0 }
    public var isMultiSelect: Bool { flags & (1 << 21) != 0 }
}

/// A value to give a field.
public enum FieldValue: Hashable {
    /// A text field's text.
    case text(String)
    /// A checkbox's on state (the name its widgets draw it with).
    case on
    /// A checkbox or radio button group turned off.
    case off
    /// A button's state by name: a radio button's option.
    case state(PDFName)
    /// A choice field's selection (export values).
    case choice([String])
}

/// The document's interactive form (12.7.3).
public struct AcroForm {
    public let document: Document
    public let dictionary: PDFDictionary

    /// The terminal fields, in tree order.
    public var fields: [FormField] {
        var result: [FormField] = []
        var seen = Set<Int>()
        func walk(_ id: ObjectID, parentName: String?, inheritedType: PDFName?, inheritedFlags: Int, depth: Int) {
            guard depth < 64, !seen.contains(id.number), let d = document.object(id).dictionaryValue else { return }
            seen.insert(id.number)
            let partial = d["T"]?.textValue
            let name = [parentName, partial].compactMap { $0 }.joined(separator: ".")
            let type = d.name("FT") ?? inheritedType
            let flags = d.integer("Ff") ?? inheritedFlags
            let kids = (document.value("Kids", in: d)?.arrayValue ?? []).compactMap(\.referenceValue)
            let fieldKids = kids.filter { kid in
                guard let k = document.object(kid).dictionaryValue else { return false }
                return k["T"] != nil || (k.name("Subtype") != "Widget" && k["Kids"] != nil)
            }
            if fieldKids.isEmpty {
                var widgets = kids.filter { document.object($0).dictionaryValue?.name("Subtype") == "Widget" }
                if d.name("Subtype") == "Widget" { widgets.insert(document.reference(to: id.number), at: 0) }
                result.append(FormField(id: document.reference(to: id.number), fullName: name,
                                        kind: Self.kind(type, flags), flags: flags, widgetIDs: widgets))
            } else {
                for kid in fieldKids {
                    walk(kid, parentName: name.isEmpty ? nil : name, inheritedType: type, inheritedFlags: flags,
                         depth: depth + 1)
                }
            }
        }
        for field in (document.value("Fields", in: dictionary)?.arrayValue ?? []).compactMap(\.referenceValue) {
            walk(field, parentName: nil, inheritedType: nil, inheritedFlags: 0, depth: 0)
        }
        return result
    }

    public func field(named fullName: String) -> FormField? {
        fields.first { $0.fullName == fullName }
    }

    static func kind(_ type: PDFName?, _ flags: Int) -> FormField.Kind {
        switch type {
        case "Tx": return .text
        case "Ch": return .choice
        case "Sig": return .signature
        case "Btn":
            if flags & (1 << 16) != 0 { return .pushButton }
            if flags & (1 << 15) != 0 { return .radio }
            return .checkbox
        default: return .unknown
        }
    }
}

extension Document {
    /// The interactive form, if the document has one.
    public var acroForm: AcroForm? {
        guard let catalog = try? catalog, let d = value("AcroForm", in: catalog)?.dictionaryValue else { return nil }
        return AcroForm(document: self, dictionary: d)
    }

    /// A field's value (/V, inherited from its ancestors).
    public func value(of field: FormField) -> PDFObject? {
        var id: ObjectID? = field.id
        for _ in 0..<64 {
            guard let current = id, let d = object(current).dictionaryValue else { return nil }
            if let v = value("V", in: d) { return v }
            id = d.reference("Parent")
        }
        return nil
    }

    /// The states a button field's widgets have drawings for (/AP /N keys), /Off excepted.
    public func exportStates(of field: FormField) -> [PDFName] {
        var states: [PDFName] = []
        for widget in field.widgetIDs {
            for state in normalStates(widget) where state != "Off" && !states.contains(state) { states.append(state) }
        }
        return states
    }

    /// The state a button's widget is drawn on in (/AP /N's key that isn't /Off); nil when
    /// it has no drawing by state.
    public func onState(ofWidget widget: ObjectID) -> PDFName? { normalStates(widget).first { $0 != "Off" } }

    /// A choice field's options (12.7.5.4, /Opt): the value each stands for, and the text
    /// it's shown as.
    public func options(of field: FormField) -> [(export: String, text: String)] {
        var id: ObjectID? = field.id
        for _ in 0..<64 {
            guard let current = id, let d = object(current).dictionaryValue else { return [] }
            if let options = value("Opt", in: d)?.arrayValue {
                return options.map { option in
                    let pair = resolve(option).arrayValue?.compactMap { resolve($0).textValue }
                    let text = resolve(option).textValue ?? ""
                    return (pair?.first ?? text, pair?.last ?? text)
                }
            }
            id = d.reference("Parent")
        }
        return []
    }

    private func normalStates(_ widget: ObjectID) -> [PDFName] {
        // /N is a dictionary of states, not one stream.
        guard let d = object(widget).dictionaryValue, let ap = value("AP", in: d)?.dictionaryValue,
              case .dictionary(let n)? = value("N", in: ap) else { return [] }
        return n.keys
    }

    /// Sets a field's value as the standard types it (12.7.5): a text string for text
    /// fields, a name for buttons (with each widget's /AS set to the state it has a
    /// drawing for, or /Off), and a string or an array of strings for choices (with /I).
    /// Appearance dictionaries are never changed.
    ///
    /// Returns the widgets that need a new appearance (text and choice fields): PDF 2.0
    /// deprecates /NeedAppearances, so the app must draw each one and call
    /// `setAppearance(_:ofWidget:)`.
    @discardableResult
    public func setValue(_ newValue: FieldValue, of field: FormField) throws -> [ObjectID] {
        guard var fieldDictionary = object(field.id).dictionaryValue else { throw PalimpsestError.badObject(field.id, "not a field") }
        var widgets: [Int: PDFDictionary] = [:]
        for w in field.widgetIDs where w.number != field.id.number {
            widgets[w.number] = object(w).dictionaryValue
        }
        func setState(_ state: PDFName) {
            fieldDictionary["V"] = .name(state)
            for w in field.widgetIDs {
                let has = normalStates(w).contains(state)
                if w.number == field.id.number {
                    fieldDictionary["AS"] = .name(has ? state : "Off")
                } else {
                    widgets[w.number]?["AS"] = .name(has ? state : "Off")
                }
            }
        }
        var needAppearance: [ObjectID] = []
        switch (field.kind, newValue) {
        case (.text, .text(let text)):
            fieldDictionary["V"] = .text(text)
            fieldDictionary["RV"] = nil // the old text's (12.7.5.3)
            needAppearance = field.widgetIDs
        case (.checkbox, .on):
            setState(exportStates(of: field).first ?? "Yes")
        case (.checkbox, .off), (.radio, .off):
            setState("Off")
        case (.checkbox, .state(let s)), (.radio, .state(let s)):
            setState(s)
        case (.choice, .choice(let values)):
            let chosen = field.isMultiSelect ? values : Array(values.prefix(1))
            if chosen.count == 1 {
                fieldDictionary["V"] = .text(chosen[0])
            } else if chosen.isEmpty {
                fieldDictionary["V"] = nil
            } else {
                fieldDictionary["V"] = .array(chosen.map(PDFObject.text))
            }
            // /I: the selected options' indexes, sorted (12.7.5.4).
            let indexes = options(of: field).enumerated().compactMap { chosen.contains($0.element.export) ? $0.offset : nil }
            fieldDictionary["I"] = indexes.isEmpty ? nil : .array(indexes.map { .integer($0) })
            needAppearance = field.widgetIDs
        default:
            throw PalimpsestError.refused("\(newValue) doesn't fit a \(field.kind) field")
        }
        set(field.id, to: .dictionary(fieldDictionary))
        for (number, d) in widgets { set(reference(to: number), to: .dictionary(d)) }
        return needAppearance
    }

    /// Sets a widget's normal appearance (/AP << /N appearance >>), for a text or choice
    /// field whose value changed.
    public func setAppearance(_ appearance: ObjectID, ofWidget widget: ObjectID) throws {
        guard var d = object(widget).dictionaryValue else { throw PalimpsestError.badObject(widget, "not a widget") }
        d["AP"] = .dictionary(["N": .reference(appearance)])
        set(widget, to: .dictionary(d))
    }
}

// MARK: Signatures (12.8)

/// A signature field, and what its signature allows.
public struct SignatureInfo: Hashable {
    public let fieldName: String
    public let fieldID: ObjectID
    /// /ByteRange of the signature dictionary: [offset length offset length].
    public let byteRange: [Int]
    /// How long the file was when it was signed (the end of /ByteRange).
    public var signedLength: Int? { byteRange.count == 4 ? byteRange[2] + byteRange[3] : nil }
    /// A certification (/DocMDP) signature.
    public let isCertification: Bool
    /// /DocMDP /P, for a certification signature: 1 no changes, 2 form filling and
    /// signing, 3 also annotations (12.8.2.2).
    public let permissions: Int?
}

extension Document {
    /// The signed signature fields.
    public var signatures: [SignatureInfo] {
        guard let form = acroForm else { return [] }
        let certification = (try? catalog).flatMap { value("Perms", in: $0)?.dictionaryValue }?.reference("DocMDP")
        return form.fields.compactMap { field in
            guard field.kind == .signature, let v = value(of: field), let sig = v.dictionaryValue else { return nil }
            let range = (value("ByteRange", in: sig)?.arrayValue ?? []).compactMap(\.integerValue)
            var permissions: Int?
            var isCertification = false
            let sigID = object(field.id).dictionaryValue?.reference("V")
            if let certification, sigID?.number == certification.number { isCertification = true }
            for reference in (value("Reference", in: sig)?.arrayValue ?? []).compactMap({ resolve($0).dictionaryValue }) {
                if reference.name("TransformMethod") == "DocMDP" {
                    isCertification = true
                    permissions = resolve(reference["TransformParams"] ?? .null).dictionaryValue?.integer("P") ?? 2
                }
            }
            return SignatureInfo(fieldName: field.fullName, fieldID: field.id, byteRange: range,
                                 isCertification: isCertification, permissions: permissions)
        }
    }

    /// The certification signature's /DocMDP permission, if the document has one.
    public var changePermission: Int? { signatures.compactMap(\.permissions).min() }
}
