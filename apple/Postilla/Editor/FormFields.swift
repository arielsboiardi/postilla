import PDFKit

/// Filling in a PDF's form: text fields, checkboxes, radio buttons, combo boxes and lists.
///
/// The app fills fields itself rather than leaving clicks to PDFKit, so every change is
/// an undo step and marks the document changed, on the Mac and on iPad alike. Fields
/// aren't created or removed here.
///
/// PDFKit saves a button's state in its own way: `/V` as a string and, unless `/AS` is
/// set too, the old appearance state, which other apps then show unticked. So a button
/// gets both (see `setButton`). It also saves a changed button's appearance as one
/// drawing, losing its states; saving puts them back and writes `/V` as a name
/// (`ButtonAppearances`), and `onStateName` copes with files saved before that.
extension PDFAnnotation {
    var isWidget: Bool { subtypeName == "Widget" }

    /// A field the user fills in: text, a checkbox or radio button, or a choice; not a
    /// push button, a signature field or a read-only field.
    var isFillableField: Bool {
        guard isWidget, !isReadOnly else { return false }
        switch widgetFieldType {
        case .text, .choice: return true
        case .button: return widgetControlType == .checkBoxControl || widgetControlType == .radioButtonControl
        default: return false
        }
    }

    var isTextField: Bool { isWidget && widgetFieldType == .text }
    var isChoiceField: Bool { isWidget && widgetFieldType == .choice }
    var isCheckbox: Bool { isWidget && widgetFieldType == .button && widgetControlType == .checkBoxControl }
    var isRadioButton: Bool { isWidget && widgetFieldType == .button && widgetControlType == .radioButtonControl }
    /// An empty signature field: a click on it places a signature there.
    var isSignatureField: Bool { isWidget && widgetFieldType == .signature && !isReadOnly }
    /// A signature field with a signature placed over it (Postilla signs a field by placing
    /// a visible signature centred on it).
    var isSignedField: Bool {
        guard isSignatureField, let page else { return false }
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        return page.annotations.contains { $0.isSignature && $0.bounds.contains(centre) }
    }

    /// The name of a button's "on" state. PDFKit reports "Yes" for buttons whose named
    /// states it lost when it last saved them; then the appearance state, if on, says it.
    var onStateName: String {
        let name = buttonWidgetStateString
        if name == "Yes", let state = appearanceStateName, state != "Off" { return state }
        return name.isEmpty ? "Yes" : name
    }

    /// `/AS`, without the slash.
    var appearanceStateName: String? {
        guard let raw = value(forAnnotationKey: .appearanceState) as? String else { return nil }
        return raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
    }

    var isButtonOn: Bool {
        if buttonWidgetState == .onState { return true }
        if let state = appearanceStateName { return state != "Off" }
        return false
    }

    /// Turns a checkbox or radio button on or off, in a way PDFKit and other apps read
    /// back the same: the state, and the appearance state as a name.
    func setButton(on: Bool, stateName: String) {
        if on {
            buttonWidgetState = .onState
            setValue("/" + stateName, forAnnotationKey: .appearanceState)
        } else {
            buttonWidgetState = .offState
            setValue("/Off", forAnnotationKey: .appearanceState)
        }
    }

    /// The text a field shows, for the annotation list and accessibility.
    var fieldDisplayValue: String {
        if isCheckbox || isRadioButton { return isButtonOn ? onStateName : "Off" }
        return widgetStringValue ?? ""
    }
}

/// The values of a set of widgets, for undo.
struct FieldValues {
    struct Entry {
        let annotation: PDFAnnotation
        let string: String?
        let on: Bool
        let stateName: String
    }

    let entries: [Entry]

    init(_ annotations: [PDFAnnotation]) {
        entries = annotations.map { annotation in
            let isButton = annotation.isCheckbox || annotation.isRadioButton
            return Entry(annotation: annotation,
                         string: isButton ? nil : annotation.widgetStringValue,
                         on: isButton && annotation.isButtonOn,
                         stateName: isButton ? annotation.onStateName : "")
        }
    }

    func apply() {
        for entry in entries {
            if entry.annotation.isCheckbox || entry.annotation.isRadioButton {
                entry.annotation.setButton(on: entry.on, stateName: entry.stateName)
            } else {
                entry.annotation.widgetStringValue = entry.string ?? ""
            }
        }
    }

    func sameValues(as other: FieldValues) -> Bool {
        guard entries.count == other.entries.count else { return false }
        return zip(entries, other.entries).allSatisfy { $0.string == $1.string && $0.on == $1.on }
    }
}

extension PDFDocument {
    /// Every widget of the field named `name`, on all pages.
    func widgets(named name: String) -> [PDFAnnotation] {
        var result: [PDFAnnotation] = []
        for index in 0..<pageCount {
            guard let page = page(at: index) else { continue }
            result += page.annotations.filter { $0.isWidget && $0.fieldName == name }
        }
        return result
    }

    /// The fields Tab moves through, in order: page by page, top to bottom, then left to right.
    func fillableTextFields() -> [PDFAnnotation] {
        var result: [PDFAnnotation] = []
        for index in 0..<pageCount {
            guard let page = page(at: index) else { continue }
            result += page.annotations
                .filter { $0.isFillableField && $0.isTextField }
                .sorted { a, b in
                    // On about the same line, left first.
                    if abs(a.bounds.maxY - b.bounds.maxY) > min(a.bounds.height, b.bounds.height) / 2 {
                        return a.bounds.maxY > b.bounds.maxY
                    }
                    return a.bounds.minX < b.bounds.minX
                }
        }
        return result
    }
}

extension EditorState {
    /// Changes field values as one undo step. Every widget of the touched fields is
    /// recorded, as PDFKit copies a value to all widgets of the same name.
    func changeFields(_ annotations: [PDFAnnotation], actionName: String, change: () -> Void) {
        let names = Set(annotations.compactMap(\.fieldName))
        var widgets = annotations
        for name in names {
            for widget in document.widgets(named: name) where !widgets.contains(where: { $0 === widget }) {
                widgets.append(widget)
            }
        }
        let before = FieldValues(widgets)
        change()
        let after = FieldValues(widgets)
        guard !before.sameValues(as: after) else { return }
        registerFieldRestore(before, current: after, actionName: actionName)
    }

    private func registerFieldRestore(_ snapshot: FieldValues, current: FieldValues, actionName: String) {
        undoManager?.registerUndo(withTarget: self) { target in
            snapshot.apply()
            target.registerFieldRestore(current, current: snapshot, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        fieldsDidChange(snapshot.entries.compactMap(\.annotation.page))
    }

    /// Ticks or unticks a checkbox (with every checkbox of its field that has the same
    /// "on" state), or turns a radio button on (and the others of its group off).
    func pressButton(_ widget: PDFAnnotation) {
        guard widget.isFillableField else { return }
        let siblings = widget.fieldName.map { document.widgets(named: $0) } ?? [widget]
        if widget.isRadioButton {
            // Read the state names before any change: PDFKit may forget them on the way.
            let names = siblings.map(\.onStateName)
            let chosen = widget.onStateName
            // A radio button that's on stays on (as in other apps).
            guard !widget.isButtonOn else { return }
            // Buttons sharing a state name go on together, except under the stand-in name
            // "Yes", which says nothing about which is which.
            let states = zip(siblings, names).map { ($0, $1, $0 === widget || ($1 == chosen && $1 != "Yes")) }
            changeFields(siblings, actionName: "Choose Option") {
                // The others off first: PDFKit keeps one on/off state for the whole group
                // (the field's /V), so turning one off after the chosen one went on would
                // turn the group off again.
                for (sibling, name, on) in states where !on { sibling.setButton(on: false, stateName: name) }
                for (sibling, name, on) in states where on { sibling.setButton(on: true, stateName: name) }
            }
        } else {
            let name = widget.onStateName
            let turnOn = !widget.isButtonOn
            let together = siblings.filter { $0.onStateName == name }
            changeFields(together, actionName: turnOn ? "Tick Box" : "Untick Box") {
                for box in together { box.setButton(on: turnOn, stateName: name) }
            }
        }
    }

    /// Sets a text or choice field's value (all its widgets show it).
    func setFieldValue(_ value: String, of widget: PDFAnnotation) {
        guard widget.isFillableField, (widget.widgetStringValue ?? "") != value else { return }
        changeFields([widget], actionName: widget.isChoiceField ? "Choose Option" : "Fill Field") {
            widget.widgetStringValue = value
        }
    }

    private func fieldsDidChange(_ pages: [PDFPage]) {
        var seen: Set<ObjectIdentifier> = []
        for page in pages where seen.insert(ObjectIdentifier(page)).inserted {
            pdfView?.annotationsChanged(on: page)
        }
        fieldRevision += 1
        onChange?()
    }

    // MARK: Typing in a text field

    /// Starts typing in a text field.
    func beginFieldEditing(_ widget: PDFAnnotation) {
        guard widget.isFillableField, widget.isTextField, widget.page != nil else { return }
        endTextEditing()
        if let current = fieldEditingAnnotation, current !== widget { endFieldEditing() }
        noteEditingAnnotation = nil
        selectedAnnotation = nil
        fieldEditingAnnotation = widget
        pdfView?.showFieldEditor(for: widget)
    }

    /// Stops typing: `commit` keeps what was typed (one undo step), otherwise it's dropped.
    func endFieldEditing(commit: Bool = true) {
        guard let widget = fieldEditingAnnotation else { return }
        let text = pdfView?.fieldEditorText
        fieldEditingAnnotation = nil
        pdfView?.hideFieldEditor()
        if commit, let text { setFieldValue(text, of: widget) }
    }

    /// Tab and Shift-Tab: the next or previous text field, from the one being typed in.
    func moveFieldEditing(forward: Bool) {
        guard let current = fieldEditingAnnotation else { return }
        let fields = document.fillableTextFields()
        endFieldEditing()
        guard !fields.isEmpty else { return }
        let index = fields.firstIndex { $0 === current } ?? (forward ? -1 : 0)
        let next = fields[(index + (forward ? 1 : -1) + fields.count) % fields.count]
        if let page = next.page, let view = pdfView {
            let visible = view.convert(view.bounds, to: page)
            if !visible.contains(next.bounds) { view.go(to: next.bounds.insetBy(dx: -40, dy: -40), on: page) }
        }
        beginFieldEditing(next)
    }
}

// MARK: - Blanks

/// A blank to write in, as Fill & Sign offers it: a row of underscores ("Name: ________")
/// or dots ("Name: ........"), a line drawn under empty space, or an empty box outlined.
/// Its box (the blank's width, a line of text tall), the baseline to write on, and the size
/// of the form's text there (0 when there is none to go by), in page coordinates. The
/// Windows and Linux app finds the same (`MuDocument::blanks`).
struct FormBlank: Equatable {
    let rect: CGRect
    let baseline: CGFloat
    var fontSize: CGFloat = 0
}

extension PDFPage {
    /// Shorter runs are more often punctuation than a place to write.
    private static let blankMinUnderscores = 3
    private static let blankMinDots = 5
    private static let blankMinWidth: CGFloat = 18

    /// The page's blanks: on level text, runs of three underscores or more and of five
    /// dots or more (an ellipsis counting three); level lines drawn, 30 points long or more,
    /// with no text on them; and empty boxes outlined, a line or two of text tall. None on
    /// a page shown turned, where a text box wouldn't be level with them.
    func formBlanks() -> [FormBlank] {
        guard rotation % 360 == 0 else { return [] }
        var blanks = textBlanks()
        let drawn = PageRules(page: self)
        let width = bounds(for: .mediaBox).width
        for box in drawn.boxes where (10...40).contains(box.height) && box.width < 0.8 * width {
            let inside = box.insetBy(dx: 1.5, dy: 1.5)
            guard !hasText(in: inside) else { continue }
            let size = textSize(beside: box, baseline: box.midY - 4)
            let tall = size > 0 ? min(size, 0.75 * box.height) : min(12, 0.7 * box.height)
            // A line of text in the middle of the box.
            blanks.append(FormBlank(rect: inside, baseline: box.midY - 0.35 * tall, fontSize: size > 0 ? tall : 0))
        }
        for line in drawn.lines where line.width < 0.8 * width {
            // An edge of a box is no line to write on.
            guard !drawn.boxes.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(line) }) else { continue }
            let size = textSize(beside: line, baseline: line.maxY + 2)
            let tall = size > 0 ? size : 12
            let baseline = line.maxY + max(1.5, 0.2 * tall)
            let box = CGRect(x: line.minX, y: line.minY - 1, width: line.width, height: baseline + 0.85 * tall - line.minY + 1)
            // Written on already (an underline, or a filled-in form): not a blank.
            let above = CGRect(x: box.minX + 1, y: line.maxY + 1.5, width: box.width - 2, height: box.maxY - line.maxY - 1.5)
            if !hasText(in: above) { blanks.append(FormBlank(rect: box, baseline: baseline, fontSize: size)) }
        }
        return merged(blanks)
    }

    /// The blanks written as underscores or dots.
    ///
    /// Boxes come from selections: `characterBounds(at:)` drifts from `string` by one
    /// character after each line break, and gives turned text an unturned box.
    private func textBlanks() -> [FormBlank] {
        guard let text = string as NSString? else { return [] }
        let page = bounds(for: .mediaBox)
        var blanks: [FormBlank] = []
        var start = -1, end = -1, count = 0, kind = 0
        var run = CGRect.null
        func flush() {
            defer { start = -1; count = 0; kind = 0; run = .null }
            let least = kind == 1 ? Self.blankMinUnderscores : Self.blankMinDots
            guard kind != 0, count >= least, run.width >= Self.blankMinWidth,
                  let blank = textBlank(NSRange(location: start, length: end - start), line: run)
            else { return }
            blanks.append(blank)
        }
        for i in 0..<text.length {
            let c = text.character(at: i)
            // A space may be inside a blank (". . . . ."); anything else ends it.
            if c == 0x20 || c == 0xA0 { continue }
            let charKind = c == 0x5F || c == 0xFF3F ? 1 : c == 0x2E || c == 0x2026 ? 2 : 0
            if charKind != kind { flush() }
            guard charKind != 0, let box = selection(for: NSRange(location: i, length: 1))?.bounds(for: self),
                  // Level text only, on the page: an underscore, a dot or an ellipsis is no
                  // wider than its line is tall (turned, it's a line's height wide).
                  box.width > 0, box.width <= box.height * 1.1, page.contains(box)
            else {
                flush()
                continue
            }
            // Characters apart (spaced out by the layout), or on another line, are
            // separate blanks.
            if start >= 0, box.minX - run.maxX > max(box.width, 0.4 * box.height) || abs(box.minY - run.minY) > 0.5 {
                flush()
            }
            if start < 0 { start = i }
            kind = charKind
            end = i + 1
            count += c == 0x2026 ? 3 : 1
            run = run.union(box)
        }
        flush()
        return blanks
    }

    /// The blank the characters in `range` draw, `line` their line's box: the baseline is
    /// the font's descent above its bottom.
    private func textBlank(_ range: NSRange, line: CGRect) -> FormBlank? {
        var baseline = line.minY + line.height * 0.23
        var size: CGFloat = 0
        if let font = fontOfLast(in: selection(for: range)) {
            size = font.pointSize
            let descent = CTFontGetDescent(font as CTFont)
            if descent > 0, descent < line.height / 2 { baseline = line.minY + descent }
        }
        return FormBlank(rect: line, baseline: baseline, fontSize: size)
    }

    /// The font of the last character in `selection` that isn't a space.
    private func fontOfLast(in selection: PDFSelection?) -> PlatformFont? {
        guard let text = selection?.attributedString, text.length > 0 else { return nil }
        let characters = text.string as NSString
        for i in stride(from: text.length - 1, through: 0, by: -1) {
            let c = characters.character(at: i)
            guard c != 0x20, c != 0xA0, c != 0x0A, c != 0x0D else { continue }
            return text.attribute(.font, at: i, effectiveRange: nil) as? PlatformFont
        }
        return nil
    }

    /// The size of the text beside `rect` on the line at `baseline` (its label), if any:
    /// from the left, or else the right.
    private func textSize(beside rect: CGRect, baseline: CGFloat) -> CGFloat {
        // Through the middle of the letters.
        let left = CGRect(x: rect.minX - 150, y: baseline + 1, width: 149, height: 5)
        let right = CGRect(x: rect.maxX + 1, y: baseline + 1, width: 150, height: 5)
        for side in [left, right] {
            if let font = fontOfLast(in: selection(for: side)) { return font.pointSize }
        }
        return 0
    }

    /// Whether any text (but spaces) is drawn inside `rect`, not just reaching into it.
    private func hasText(in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0, let lines = selection(for: rect)?.selectionsByLine() else { return false }
        return lines.contains { line in
            guard let text = line.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let both = line.bounds(for: self).intersection(rect)
            return !both.isNull && both.width > 0.5 && both.height > 0.3 * line.bounds(for: self).height
        }
    }

    /// One blank for a run written in pieces, or a line drawn twice or as a thin box.
    private func merged(_ blanks: [FormBlank]) -> [FormBlank] {
        var result: [FormBlank] = []
        for blank in blanks.sorted(by: { ($0.baseline.rounded(), -$0.rect.minX) > ($1.baseline.rounded(), -$1.rect.minX) }) {
            if let i = result.firstIndex(where: {
                abs($0.baseline - blank.baseline) < 2.5 && blank.rect.minX - $0.rect.maxX < 1 && $0.rect.minX - blank.rect.maxX < 1
            }) {
                let other = result[i]
                result[i] = FormBlank(rect: other.rect.union(blank.rect), baseline: other.baseline,
                                      fontSize: max(other.fontSize, blank.fontSize))
            } else {
                result.append(blank)
            }
        }
        return result
    }

    /// The blanks not yet filled in: not covered by a form field or a text box.
    func openFormBlanks(_ blanks: [FormBlank]) -> [FormBlank] {
        let taken = annotations.filter { ($0.isWidget || $0.isTextBox) && $0.shouldDisplay }.map(\.bounds)
        return blanks.filter { blank in
            !taken.contains { box in
                let both = box.intersection(blank.rect)
                return !both.isNull && both.width * both.height > 0.3 * blank.rect.width * blank.rect.height
            }
        }
    }
}

/// The level lines a page's own drawing draws (stroked level segments, and filled shapes no
/// thicker than a heavy rule) and the boxes it outlines, in page coordinates: what
/// `formBlanks` looks for. Read from the page's content stream, as PDFKit doesn't say what
/// a page draws. Drawings inside form XObjects aren't looked into.
private final class PageRules {
    private(set) var lines: [CGRect] = []
    private(set) var boxes: [CGRect] = []

    static let minLength: CGFloat = 30
    static let maxThickness: CGFloat = 2.5

    private var ctm = CGAffineTransform.identity
    private var lineWidth: CGFloat = 1
    private var stack: [(CGAffineTransform, CGFloat)] = []
    /// The path being built, as subpaths of points on the page; `closed` and `curved` per subpath.
    private var subpaths: [(points: [CGPoint], closed: Bool, curved: Bool)] = []

    init(page: PDFPage) {
        guard let pageRef = page.pageRef, let table = CGPDFOperatorTableCreate() else { return }
        Self.register(table)
        let stream = CGPDFContentStreamCreateWithPage(pageRef)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(table)
    }

    private static func me(_ info: UnsafeMutableRawPointer?) -> PageRules {
        Unmanaged<PageRules>.fromOpaque(info!).takeUnretainedValue()
    }

    private static func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
        var values: [CGFloat] = []
        for _ in 0..<count {
            var value: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &value) else { return nil }
            values.append(CGFloat(value))
        }
        return values.reversed()
    }

    private static func register(_ table: CGPDFOperatorTableRef) {
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let me = PageRules.me(info)
            me.stack.append((me.ctm, me.lineWidth))
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let me = PageRules.me(info)
            if let (ctm, width) = me.stack.popLast() { me.ctm = ctm; me.lineWidth = width }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let n = PageRules.numbers(scanner, 6) else { return }
            let me = PageRules.me(info)
            me.ctm = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(me.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "w") { scanner, info in
            guard let n = PageRules.numbers(scanner, 1) else { return }
            PageRules.me(info).lineWidth = n[0]
        }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            guard let n = PageRules.numbers(scanner, 2) else { return }
            let me = PageRules.me(info)
            me.subpaths.append(([CGPoint(x: n[0], y: n[1]).applying(me.ctm)], false, false))
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            guard let n = PageRules.numbers(scanner, 2) else { return }
            let me = PageRules.me(info)
            guard !me.subpaths.isEmpty else { return }
            me.subpaths[me.subpaths.count - 1].points.append(CGPoint(x: n[0], y: n[1]).applying(me.ctm))
        }
        for op in ["c", "v", "y"] {
            let callback: CGPDFOperatorCallback = { scanner, info in
                // A curved shape is no rule or box; the pen moves to the curve's end.
                var values: [CGFloat] = []
                var value: CGPDFReal = 0
                while CGPDFScannerPopNumber(scanner, &value) { values.append(CGFloat(value)) }
                let me = PageRules.me(info)
                guard values.count >= 2, !me.subpaths.isEmpty else { return }
                me.subpaths[me.subpaths.count - 1].curved = true
                me.subpaths[me.subpaths.count - 1].points.append(CGPoint(x: values[1], y: values[0]).applying(me.ctm))
            }
            CGPDFOperatorTableSetCallback(table, op, callback)
        }
        CGPDFOperatorTableSetCallback(table, "h") { _, info in
            let me = PageRules.me(info)
            guard !me.subpaths.isEmpty else { return }
            me.subpaths[me.subpaths.count - 1].closed = true
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            guard let n = PageRules.numbers(scanner, 4) else { return }
            let me = PageRules.me(info)
            let corners = [CGPoint(x: n[0], y: n[1]), CGPoint(x: n[0] + n[2], y: n[1]),
                           CGPoint(x: n[0] + n[2], y: n[1] + n[3]), CGPoint(x: n[0], y: n[1] + n[3])]
            me.subpaths.append((corners.map { $0.applying(me.ctm) }, true, false))
        }
        for op in ["S", "s"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in PageRules.me(info).paint(stroke: true) }
        }
        for op in ["f", "F", "f*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in PageRules.me(info).paint(stroke: false) }
        }
        for op in ["B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                let me = PageRules.me(info)
                let path = me.subpaths
                me.paint(stroke: false)
                me.subpaths = path
                me.paint(stroke: true)
            }
        }
        CGPDFOperatorTableSetCallback(table, "n") { _, info in PageRules.me(info).subpaths = [] }
    }

    private func paint(stroke: Bool) {
        defer { subpaths = [] }
        let scale = sqrt(abs(ctm.a * ctm.d - ctm.b * ctm.c))
        let width = lineWidth * scale
        if stroke && width > Self.maxThickness { return }
        for subpath in subpaths where !subpath.curved && !subpath.points.isEmpty {
            let points = subpath.closed ? subpath.points + [subpath.points[0]] : subpath.points
            let xs = points.map(\.x), ys = points.map(\.y)
            let shape = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            var square = true
            var level: [CGRect] = []
            for (a, b) in zip(points, points.dropFirst()) {
                let flat = abs(a.y - b.y) < 0.5, upright = abs(a.x - b.x) < 0.5
                if !flat && !upright { square = false }
                if flat && abs(a.x - b.x) >= Self.minLength {
                    let half = max(0.25, width / 2), y = (a.y + b.y) / 2
                    level.append(CGRect(x: min(a.x, b.x), y: y - half, width: abs(a.x - b.x), height: 2 * half))
                }
            }
            if !stroke {
                if shape.width >= Self.minLength && shape.height <= Self.maxThickness { lines.append(shape) }
            } else if subpath.closed && square && shape.height > Self.maxThickness {
                // An outlined box: its edges are no lines to write on.
                if shape.width >= Self.minLength { boxes.append(shape) }
            } else {
                lines += level
            }
        }
    }
}
