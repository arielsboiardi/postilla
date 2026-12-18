import SwiftUI
import PalimpsestKit
import PDFKit
import Combine

enum SidebarTab: String, CaseIterable, Identifiable {
    case thumbnails, outline, annotations, search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thumbnails: "Pages"
        case .outline: "Outline"
        case .annotations: "Annotations"
        case .search: "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .thumbnails: "rectangle.grid.1x2"
        case .outline: "list.bullet.indent"
        case .annotations: "highlighter"
        case .search: "magnifyingglass"
        }
    }
}

/// Per-window editing state: mode, tools, panels, search, and every change to the document.
///
/// All document changes go through this type so they are undoable and mark the
/// document as edited.
final class EditorState: ObservableObject {
    let document: PDFDocument
    /// Frames drawn over the page (selection outline, floating markup bar).
    /// Kept separate so scrolling doesn't re-render the whole window.
    let overlay = OverlayState()

    // MARK: Mode and tools

    @Published var mode: EditorMode = .read {
        didSet {
            guard mode != oldValue else { return }
            // The closing mode's tool is put down.
            if !tool.isViewTool && tool.mode != mode { tool = lastViewTool }
        }
    }

    /// The pointer tool (Select or Hand) to go back to when a tool is put down.
    private var lastViewTool: AnnotationTool = .select

    /// A magnifying lens that follows the pointer (Mac).
    @Published var showsLoupe = false {
        didSet { if !showsLoupe { overlay.updateLoupe(nil) } else { pdfView?.refreshLoupe() } }
    }

    @Published var loupeShape: LoupeShape =
        LoupeShape(rawValue: UserDefaults.standard.string(forKey: ReadingSettings.loupeShapeKey) ?? "") ?? .circle {
        didSet {
            UserDefaults.standard.set(loupeShape.rawValue, forKey: ReadingSettings.loupeShapeKey)
            pdfView?.refreshLoupe()
        }
    }

    @Published var loupeMagnification: Double = {
        let saved = UserDefaults.standard.double(forKey: ReadingSettings.loupeMagnificationKey)
        return saved > 0 ? saved : 2
    }() {
        didSet {
            UserDefaults.standard.set(loupeMagnification, forKey: ReadingSettings.loupeMagnificationKey)
            pdfView?.refreshLoupe()
        }
    }

    /// Page colours for reading: normal, dark, sepia, solarized (Mac).
    @Published var pageAppearance: PageAppearance =
        PageAppearance(rawValue: UserDefaults.standard.string(forKey: ReadingSettings.pageAppearanceKey) ?? "") ?? .normal {
        didSet {
            UserDefaults.standard.set(pageAppearance.rawValue, forKey: ReadingSettings.pageAppearanceKey)
            if pageAppearance != .normal {
                UserDefaults.standard.set(pageAppearance.rawValue, forKey: ReadingSettings.lastPageAppearanceKey)
            }
            pdfView?.applyPageAppearance(pageAppearance)
        }
    }

    /// Single page, two pages, or two pages with the cover on its own.
    @Published var pageLayout: PageLayout =
        PageLayout(rawValue: UserDefaults.standard.string(forKey: ReadingSettings.pageLayoutKey) ?? "") ?? .single {
        didSet {
            guard pageLayout != oldValue else { return }
            UserDefaults.standard.set(pageLayout.rawValue, forKey: ReadingSettings.pageLayoutKey)
            guard let view = pdfView else { return }
            // Keep the page being read in view across the change.
            let page = view.currentPage
            applyPageLayout(to: view)
            view.layoutDocumentView()
            if let page { view.go(to: page) }
            refreshOverlaysAfterLayout()
        }
    }

    private func applyPageLayout(to view: AnnotatingPDFView) {
        switch pageLayout {
        case .single:
            view.displayMode = .singlePageContinuous
            view.displaysAsBook = false
        case .twoUp:
            view.displayMode = .twoUpContinuous
            view.displaysAsBook = false
        case .twoUpCover:
            view.displayMode = .twoUpContinuous
            view.displaysAsBook = true
        }
    }

    /// The page-colours button: switches between Normal and the last style used.
    func togglePageAppearance() {
        if pageAppearance != .normal {
            pageAppearance = .normal
        } else {
            let last = UserDefaults.standard.string(forKey: ReadingSettings.lastPageAppearanceKey)
            pageAppearance = PageAppearance(rawValue: last ?? "") ?? .dark
        }
    }

    @Published var tool: AnnotationTool = .select {
        didSet {
            guard tool != oldValue else { return }
            if tool != .select { selectedAnnotation = nil }
            if tool.isViewTool { lastViewTool = tool }
            pdfView?.toolDidChange()
        }
    }

    /// Whether the Pen draws freehand or places the points of a smooth line.
    @Published var penStroke: PenStroke = .freehand {
        didSet { if penStroke != oldValue { pdfView?.finishLine() } }
    }

    /// Whether the Underline tool draws a straight line or a squiggly one.
    @Published var underlineStyle: UnderlineStyle = .straight
    /// What the Proofreading tool does: strike out, replace or insert text.
    @Published var textEdit: TextEdit = .strikeOut {
        didSet { if textEdit != oldValue { pdfView?.toolDidChange() } }
    }

    /// The kind of markup a text-markup tool makes now (the Underline tool's style).
    func markupSubtype(for tool: AnnotationTool) -> PDFAnnotationSubtype? {
        tool == .underline ? underlineStyle.subtype : tool.markupSubtype
    }

    /// The tool's title as it is set now: "Squiggly", "Replace Text"...
    func title(for tool: AnnotationTool) -> String {
        switch tool {
        case .ink: penStroke == .line ? PenStroke.line.title : tool.title
        case .underline: underlineStyle.title
        case .strikeOut: textEdit.title
        default: tool.title
        }
    }

    /// The Proofreading tool placing carets: a click between two characters inserts text.
    var insertsText: Bool { tool == .strikeOut && textEdit == .insert }

    @Published private var styles: [AnnotationTool: ToolStyle] =
        Dictionary(uniqueKeysWithValues: AnnotationTool.allCases.map { ($0, $0.defaultStyle) })

    // MARK: Panels

    #if os(macOS)
    @Published var showsSidebar = true
    #else
    @Published var showsSidebar = false
    #endif
    /// Whether the window has room for the sidebar beside the pages. Narrower, the sidebar
    /// steps aside without `showsSidebar` changing, and comes back as the window widens.
    @Published var sidebarFits = true
    /// How much wider the window must be for the sidebar to fit, while it doesn't.
    var widthMissingForSidebar: CGFloat = 0
    @Published var showsPageOverview = false
    @Published var sidebarTab: SidebarTab = .thumbnails

    // MARK: Document state

    /// Bumped on every document change so lists and thumbnails refresh.
    @Published private(set) var revision = 0
    @Published private(set) var currentPageIndex = 0
    @Published private(set) var zoomPercent = 100

    @Published var searchText = ""
    @Published private(set) var searchResults: [PDFSelection] = []
    @Published var focusSearchToken = 0
    /// The text box being typed in.
    @Published private(set) var textEditingAnnotation: PDFAnnotation?
    /// The form field being typed in (FormFields.swift).
    @Published var fieldEditingAnnotation: PDFAnnotation?
    /// Counts changes to form fields, which aren't in the annotation list.
    @Published var fieldRevision = 0
    /// Whether the document has form fields to fill in or sign. Such a document opens as
    /// a static page: its fields show what they hold but take no clicks, until the user
    /// turns them on (`formFieldsEnabled`, from the bar `FormFieldsBar` shows).
    @Published private(set) var hasFormFields = false
    /// Whether form fields take clicks (and are tinted, and empty signature fields
    /// flagged). Off for each document opened; on for the document once turned on.
    @Published var formFieldsEnabled = false {
        didSet {
            guard formFieldsEnabled != oldValue else { return }
            if !formFieldsEnabled { endFieldEditing() }
            refreshOverlays()
        }
    }
    /// The user closed the bar offering to turn form fields on (for this document, while
    /// it's open).
    @Published var formFieldsBarDismissed = false
    /// The annotation whose note card is open.
    @Published var noteEditingAnnotation: PDFAnnotation? {
        didSet { if noteEditingAnnotation !== oldValue { refreshOverlays() } }
    }
    /// iOS: the Document Info sheet (on the Mac it's a window).
    @Published var showsDocumentInfo = false

    /// The signature the Signature tool places, and the stamp the Stamp tool places.
    @Published var activeSignature: Signature?
    @Published var activeStamp: StampChoice? = .standard(.approved)
    /// Colours signatures, stamps and marks were last changed to, which the next ones
    /// placed take (by `StampContent.inkKey`).
    @Published var stampInks: [String: PlatformColor] = [:]
    /// The image the Image tool places.
    @Published var activeImage: ImageStamp?
    /// How the Date tool writes the date.
    @Published var dateStyle = DateStyle(rawValue: UserDefaults.standard.string(forKey: DateStyle.key) ?? "") ?? .numeric {
        didSet { UserDefaults.standard.set(dateStyle.rawValue, forKey: DateStyle.key) }
    }
    /// Sheets for making a signature or a text stamp, and choosing an image stamp.
    @Published var showsSignatureCreator = false
    @Published var showsTextStampCreator = false
    @Published var showsImageStampPicker = false
    /// The signature field to sign once the signature being made is saved.
    var fieldAwaitingSignature: PDFAnnotation?

    @Published var selectedAnnotation: PDFAnnotation? {
        didSet {
            guard selectedAnnotation !== oldValue else { return }
            // Selecting something else ends typing in a text box.
            if let editing = textEditingAnnotation, selectedAnnotation !== editing {
                endTextEditing(select: false)
            }
            // So does typing in a form field.
            if selectedAnnotation != nil, fieldEditingAnnotation != nil { endFieldEditing() }
            refreshOverlays()
        }
    }

    /// The PDF view showing this document. Owned here (not by SwiftUI) so it survives
    /// SwiftUI rebuilding the window: every navigation, search and zoom goes to the
    /// view that's actually on screen, and scroll position and zoom are kept.
    private(set) var pdfView: AnnotatingPDFView?
    /// The file kept by Palimpsest, when its areas are (see `StoreEdits`); nil otherwise.
    var store: EditableFile? {
        didSet {
            store?.pageChanged = { [weak self] page in self?.pdfView?.annotationsChanged(on: page) }
        }
    }
    /// Some pages as a new file, written by Palimpsest from what a save would write
    /// (`FileBridge.pdfData(ofPages:of:)`). Set by the document when it has a bridge.
    var writePages: (([Int]) throws -> Data)?
    /// Told of each page inserted from another file, and which it is of that file: a save
    /// takes it from there (`FileBridge.noteInserted`). Set by the document with a bridge.
    var noteInserted: ((PDFPage, PageSource, Int) -> Void)?
    /// The file the pages' numbers are read from (its /PageLabels), as the document shows
    /// them (`FileBridge.pageLabels`). Set by the document when it has a bridge.
    var numberingFile: FileBridge? {
        didSet { refreshPageLabels() }
    }
    /// Without a file: the pages in the order they were read in, and what PDFKit called
    /// them then.
    private var readNumbering: (pages: [ObjectIdentifier], labels: [String]) = ([], [])
    var undoManager: UndoManager?
    /// Called after every change to the document (including undo and redo), e.g. to autosave.
    var onChange: (() -> Void)?

    private var cancellables: Set<AnyCancellable> = []

    /// The file this document is read from, to reopen it where it was last read
    /// (ReadingPositions). nil for untitled documents.
    var readingURL: URL?
    /// Set once the view has been taken to the kept position, so the scrolling that
    /// does it isn't taken for reading.
    private var positionShown = false
    private var pendingPositionSave: DispatchWorkItem?
    private var liveEdit: (annotation: PDFAnnotation, before: AnnotationSnapshot)?
    /// What the gesture has come to: the change to make when it ends.
    private var lastLiveEdit: AnnotationEdit?

    private lazy var linkPreviewer = LinkPreviewer(document: document)
    private var previewLink: (link: PDFAnnotation, content: LinkPreviewContent)?

    init(document: PDFDocument) {
        self.document = document
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }
        // Links that go to a /Dest, so saving keeps them so (see `LinkTargets`).
        LinkTargets.noteDestinationLinks(on: pages)
        // Buttons' drawings for each state, before PDFKit draws any anew (see
        // `ButtonAppearances`).
        ButtonAppearances.noteSources(on: pages)
        hasFormFields = Self.hasFormFields(on: pages)
        // What PDFKit calls the pages as read, until a file says (`numberingFile`).
        readNumbering = (Self.pageOrder(of: document), (0..<document.pageCount).map { document.page(at: $0)?.label ?? "" })
        Self.readAppState(of: document)
        refreshPageLabels()
    }

    /// What the app reads of a document beyond what PDFKit does (not edits: nothing is saved
    /// for it). Also done to a saved file read back, to compare it with the document.
    static func readAppState(of document: PDFDocument) {
        // Replace marks as one mark each: PDFKit doesn't read their /IRT link.
        ReplaceLinks.linkPairs(in: document)
        // Opacity, fills and missing outlines, as stored in the app's keys (PDFKit doesn't
        // read them back on its own).
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] where annotation.isUserAnnotation {
                annotation.applyStoredStyle()
            }
        }
    }

    // MARK: - View hookup

    /// The document's PDF view, created on first use.
    func hostedPDFView() -> AnnotatingPDFView {
        if let view = pdfView { return view }
        // Sticky notes are drawn as the app's post-it rather than PDFKit's icon.
        StickyNoteDrawing.install()
        let view = AnnotatingPDFView()
        view.document = document
        applyPageLayout(to: view)
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.autoScales = true
        view.editor = self
        attach(view)
        view.applyPageAppearance(pageAppearance)
        return view
    }

    private func attach(_ view: AnnotatingPDFView) {
        pdfView = view
        cancellables.removeAll()
        let center = NotificationCenter.default

        center.publisher(for: .PDFViewPageChanged, object: view)
            .sink { [weak self] _ in self?.syncCurrentPage(); self?.refreshOverlaysAfterLayout() }
            .store(in: &cancellables)
        // Jumps (thumbnails, search, links) don't always post a scroll notification;
        // keep post-its and overlays in step with the pages on screen.
        center.publisher(for: .PDFViewVisiblePagesChanged, object: view)
            .sink { [weak self] _ in self?.refreshOverlaysAfterLayout() }
            .store(in: &cancellables)
        center.publisher(for: .PDFViewScaleChanged, object: view)
            .sink { [weak self] _ in self?.syncZoom(); self?.refreshOverlays() }
            .store(in: &cancellables)
        center.publisher(for: .PDFViewSelectionChanged, object: view)
            .sink { [weak self] _ in self?.selectionDidChange() }
            .store(in: &cancellables)

        // Keep overlays glued to the page while scrolling.
        #if os(macOS)
        if let clip = view.internalScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            center.publisher(for: NSView.boundsDidChangeNotification, object: clip)
                .sink { [weak self] _ in self?.didScroll() }
                .store(in: &cancellables)
        }
        #else
        if let scroll = view.internalScrollView {
            scroll.publisher(for: \.contentOffset)
                .sink { [weak self] _ in self?.didScroll() }
                .store(in: &cancellables)
        }
        #endif

        syncCurrentPage()
        syncZoom()
        // Pages are laid out after the view appears; sweep again once they are.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshOverlays() }
    }

    private func syncCurrentPage() {
        guard let page = pdfView?.currentPage else { return }
        let index = document.index(for: page)
        publishLater { if index != $0.currentPageIndex { $0.currentPageIndex = index } }
    }

    /// PDFKit posts page and scale changes while SwiftUI is updating views (the view is
    /// made in `makeNSView`, and new insets re-fit the page in `updateNSView`); publishing
    /// then is undefined behaviour, so published state follows on the next turn.
    private func publishLater(_ change: @escaping (EditorState) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            change(self)
        }
    }

    private func syncZoom() {
        guard let view = pdfView else { return }
        let percent = Int((view.scaleFactor * 100).rounded())
        publishLater { if percent != $0.zoomPercent { $0.zoomPercent = percent } }
        syncPagesUnderPagePill()
    }

    /// Whether the pages reach under the page number in the bottom-right corner (zoomed
    /// in): the number then steps aside while reading.
    @Published private(set) var pagesUnderPagePill = false
    /// The corner the page number covers, in points from the PDF view's bottom-right.
    static let pagePillCorner = CGSize(width: 80, height: 170)

    private func syncPagesUnderPagePill() {
        guard let view = pdfView else { return }
        let bounds = view.bounds
        let corner = Self.pagePillCorner
        #if os(macOS)
        let y = view.isFlipped ? bounds.maxY - corner.height : bounds.minY
        #else
        let y = bounds.maxY - corner.height
        #endif
        let zone = CGRect(x: bounds.maxX - corner.width, y: y, width: corner.width, height: corner.height)
        let covered = view.visiblePages.contains { page in
            view.convert(page.bounds(for: view.displayBox), from: page).intersects(zone)
        }
        publishLater { if covered != $0.pagesUnderPagePill { $0.pagesUnderPagePill = covered } }
    }

    // MARK: - Tools

    func style(for tool: AnnotationTool) -> ToolStyle { styles[tool.styleTool] ?? tool.styleTool.defaultStyle }

    func setStyle(_ style: ToolStyle, for tool: AnnotationTool) { styles[tool.styleTool] = style }

    /// Picks a tool, switching to its mode. Picking the active annotation tool again puts
    /// it down (Select, in the same mode).
    func toggle(_ newTool: AnnotationTool) {
        if newTool.isViewTool {
            tool = newTool
            return
        }
        mode = newTool.mode
        tool = (tool == newTool) ? lastViewTool : newTool
    }

    /// Picks an annotation tool, leaving it picked if it already is (choosing how it
    /// works from its menu).
    func pick(_ newTool: AnnotationTool) {
        mode = newTool.mode
        tool = newTool
    }

    // MARK: - Navigation

    var pageCount: Int { document.pageCount }

    /// Goes to a page. A jump the user asked for is a step Back can undo; going back to
    /// where a document was (reloading it) isn't.
    func go(toPage index: Int, recordsHistory: Bool = true) {
        guard let page = document.page(at: index) else { return }
        if recordsHistory { recordJump(to: page) }
        pdfView?.go(to: page)
    }

    /// Goes to an outline entry or a link's destination.
    func go(to destination: PDFDestination) {
        recordJump(to: destination.page)
        pdfView?.go(to: destination)
    }

    func reveal(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        recordJump(to: page)
        pdfView?.go(to: annotation.bounds.insetBy(dx: -40, dy: -80), on: page)
        selectedAnnotation = annotation
    }

    func zoom(by factor: CGFloat) {
        guard let view = pdfView else { return }
        setZoom(view.scaleFactor * factor)
    }

    func setZoom(_ scale: CGFloat) {
        guard let view = pdfView else { return }
        view.autoScales = false
        view.scaleFactor = min(max(scale, view.minScaleFactor), view.maxScaleFactor)
    }

    func zoomToFit() {
        pdfView?.autoScales = true
    }

    #if os(macOS)
    /// Presents the document full screen from the current page, on the window's screen.
    /// Afterwards the editor shows the page presented last (a jump Back can undo).
    @MainActor func startPresentation() {
        guard !Presentation.shared.isActive, pageCount > 0,
              let screen = pdfView?.window?.screen ?? NSScreen.main else { return }
        // A line being drawn is finished first, so it shows in the presentation.
        pdfView?.finishLine()
        pdfView?.cancelLinkHover()
        let start = pdfView?.currentPage ?? document.page(at: 0)
        Presentation.shared.start(document, from: start, on: screen) { [weak self] page in
            guard let self, let page, page != self.pdfView?.currentPage else { return }
            self.go(toPage: self.document.index(for: page))
        }
    }
    #endif

    // MARK: - Search

    func runSearch() {
        document.cancelFindString()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            searchResults = []
            pdfView?.highlightedSelections = nil
            return
        }
        let results = document.findString(query, withOptions: [.caseInsensitive, .diacriticInsensitive])
        results.forEach { $0.color = PlatformColor.systemYellow.withAlphaComponent(0.5) }
        searchResults = results
        pdfView?.highlightedSelections = results
    }

    func show(_ result: PDFSelection) {
        recordJump(to: result.pages.first)
        pdfView?.setCurrentSelection(result, animate: true)
        pdfView?.go(to: result)
    }

    /// The sidebar button and its menu command: hides the sidebar, or shows it, widening
    /// the window when it's too narrow to hold it.
    func toggleSidebar() {
        if showsSidebar && sidebarFits {
            showsSidebar = false
        } else {
            showSidebar()
        }
    }

    func showSidebar() {
        showsSidebar = true
        #if os(macOS)
        guard !sidebarFits, let window = pdfView?.window, let screen = window.screen else { return }
        // Wider by what's missing, kept on the screen: moved left if it would run off the
        // right edge, as wide as the screen at most.
        let visible = screen.visibleFrame
        var frame = window.frame
        frame.size.width = min(frame.width + widthMissingForSidebar.rounded(.up), visible.width)
        if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
        window.setFrame(frame, display: true, animate: true)
        #endif
    }

    func beginSearch() {
        showSidebar()
        sidebarTab = .search
        focusSearchToken += 1
    }

    // MARK: - Text selection and overlays

    private func selectionDidChange() {
        // PDFKit paints selections character by character, which leaves gaps where a
        // PDF reports empty character boxes (common around ligatures like "fi").
        // We hide its fill and draw whole-line bands in the overlay instead.
        if let selection = pdfView?.currentSelection, selection.color != .clear {
            selection.color = .clear
        }
        let text = pdfView?.currentSelection?.string ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            overlay.showsTextBar = false
        }
        refreshOverlays()
    }

    /// Called when the user finishes selecting text with the Select tool.
    func textSelectionFinished() {
        let text = pdfView?.currentSelection?.string ?? ""
        overlay.showsTextBar = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        refreshOverlays()
    }

    func hideTextBar() {
        overlay.showsTextBar = false
        refreshOverlays()
    }

    // MARK: - Link previews

    func showLinkPreview(for link: PDFAnnotation) {
        guard var content = linkPreviewer.content(for: link) else { return }
        #if os(macOS)
        // The preview is a picture of the target, outside the PDF view: give it the page colours.
        if let image = content.image, pageAppearance != .normal {
            content = LinkPreviewContent(image: PageAppearanceFilters.apply(pageAppearance, to: image),
                                         size: content.size, caption: content.caption,
                                         renderScale: content.renderScale)
        }
        #endif
        previewLink = (link, content)
        refreshOverlays()
    }

    func hideLinkPreview() {
        guard previewLink != nil else { return }
        previewLink = nil
        refreshOverlays()
    }

    // MARK: - Back and Forward
    // Jumps (links, outline, thumbnails, search, the page number, the annotation list)
    // are kept as pages to go back to; scrolling and zooming aren't. The bar's Back and
    // Forward buttons show after a jump and hide once reading goes on (a scroll a little
    // later, or a while without one); ⌘[ and ⌘] work all the same.

    private var backPages: [PDFPage] = []
    private var forwardPages: [PDFPage] = []
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var showsHistoryButtons = false
    private var lastHistoryStep = Date.distantPast
    private var hideHistoryButtonsWork: DispatchWorkItem?
    private static let historyLimit = 100
    /// Scrolling within this long of a jump is the jump's own (or settling after it).
    private static let historyScrollGrace: TimeInterval = 5
    private static let historyButtonsTimeout: TimeInterval = 45

    /// Called before a jump to `target`: the page being left becomes a step back.
    func recordJump(to target: PDFPage?) {
        guard let target, let from = pdfView?.currentPage, from != target else { return }
        if backPages.last != from { backPages.append(from) }
        if backPages.count > Self.historyLimit { backPages.removeFirst(backPages.count - Self.historyLimit) }
        forwardPages.removeAll()
        historyDidStep()
    }

    func goBack() {
        guard let page = Self.popPage(of: document, from: &backPages) else { return refreshHistoryState() }
        if let current = pdfView?.currentPage, current != page { forwardPages.append(current) }
        pdfView?.go(to: page)
        historyDidStep()
    }

    func goForward() {
        guard let page = Self.popPage(of: document, from: &forwardPages) else { return refreshHistoryState() }
        if let current = pdfView?.currentPage, current != page { backPages.append(current) }
        pdfView?.go(to: page)
        historyDidStep()
    }

    /// The last page of `pages` still in `document` (deleted pages are skipped).
    private static func popPage(of document: PDFDocument, from pages: inout [PDFPage]) -> PDFPage? {
        while let page = pages.popLast() {
            if page.document === document, document.index(for: page) < document.pageCount { return page }
        }
        return nil
    }

    private func refreshHistoryState() {
        let isInDocument: (PDFPage) -> Bool = { [document] in $0.document === document }
        backPages.removeAll { !isInDocument($0) }
        forwardPages.removeAll { !isInDocument($0) }
        if canGoBack != !backPages.isEmpty { canGoBack = !backPages.isEmpty }
        if canGoForward != !forwardPages.isEmpty { canGoForward = !forwardPages.isEmpty }
        if !canGoBack && !canGoForward { setShowsHistoryButtons(false) }
    }

    private func historyDidStep() {
        refreshHistoryState()
        lastHistoryStep = Date()
        setShowsHistoryButtons(canGoBack || canGoForward)
        hideHistoryButtonsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setShowsHistoryButtons(false) }
        hideHistoryButtonsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.historyButtonsTimeout, execute: work)
    }

    /// Reading goes on after a jump: the buttons step aside.
    private func historyNoteScroll() {
        guard showsHistoryButtons, Date().timeIntervalSince(lastHistoryStep) > Self.historyScrollGrace else { return }
        setShowsHistoryButtons(false)
    }

    private func setShowsHistoryButtons(_ shows: Bool) {
        guard showsHistoryButtons != shows else { return }
        // They fade in and out rather than pop.
        withAnimation(.easeInOut(duration: shows ? 0.25 : 0.8)) { showsHistoryButtons = shows }
    }

    // MARK: - Reading position

    /// Called by the view as it lays out: the first time it can scroll, it goes to where
    /// the file was last read.
    func viewDidLayout() {
        guard !positionShown, let view = pdfView, view.window != nil,
              view.bounds.width > 0, view.bounds.height > 0 else { return }
        positionShown = true
        guard let url = readingURL, let position = ReadingPositions.position(for: url),
              position.page > 0 || position.fromTop > 0 else { return }
        // After PDFKit's own scroll to the top on load.
        DispatchQueue.main.async { [weak self] in self?.pdfView?.show(position) }
    }

    /// Keeps where the reading is, once scrolling has settled.
    private func scheduleReadingPositionSave() {
        guard positionShown, readingURL != nil else { return }
        pendingPositionSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveReadingPosition() }
        pendingPositionSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Writes the reading position now (also when the document is closed).
    func saveReadingPosition() {
        pendingPositionSave?.cancel()
        pendingPositionSave = nil
        guard positionShown, let url = readingURL, let position = pdfView?.readingPosition else { return }
        ReadingPositions.set(position, for: url)
    }

    private func didScroll() {
        syncPagesUnderPagePill()
        scheduleReadingPositionSave()
        historyNoteScroll()
        pdfView?.refreshLoupe()
        if previewLink != nil {
            pdfView?.cancelLinkHover()
            previewLink = nil
        }
        refreshOverlays()
    }

    private var overlayRefreshGeneration = 0

    /// Refreshes after PDFKit has laid out and drawn the pages a notification is about.
    /// Notifications arrive before that, and a page's annotations (and PDFKit's own note
    /// bubbles, which we hide) only appear once it's drawn, so refresh again shortly after.
    /// A newer request supersedes pending ones.
    private func refreshOverlaysAfterLayout() {
        overlayRefreshGeneration += 1
        let generation = overlayRefreshGeneration
        for delay in [0.0, 0.2, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.overlayRefreshGeneration else { return }
                self.refreshOverlays()
            }
        }
    }

    func refreshOverlays() {
        guard let view = pdfView else { return overlay.update(annotation: nil, text: nil, lines: [], link: nil) }

        var linkState: LinkPreviewState?
        if let (link, content) = previewLink, let page = link.page {
            linkState = LinkPreviewState(content: content, anchor: view.swiftUIRect(fromPage: link.bounds, on: page))
        }

        var annotationFrame: CGRect?
        var markupEnds: MarkupEnds?
        if let annotation = selectedAnnotation, let page = annotation.page {
            annotationFrame = view.swiftUIRect(fromPage: annotation.bounds, on: page)
            // Handles at the start and end of selected text markup, to change its range.
            let lines = annotation.lineRects
            if annotation.isTextMarkup, let first = lines.first, let last = lines.last {
                markupEnds = MarkupEnds(start: view.swiftUIRect(fromPage: first, on: page),
                                        end: view.swiftUIRect(fromPage: last, on: page))
            }
        }
        overlay.updateMarkupEnds(markupEnds)
        overlay.updateLinePoints(view.linePointHandles())

        var lines: [CGRect] = []
        if let selection = view.currentSelection,
           !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for page in selection.pages {
                let rects = AnnotationFactory.selectionBands(TextLineGeometry.lineRects(for: selection, on: page))
                lines += rects.map { view.swiftUIRect(fromPage: $0, on: page) }
            }
        }

        var textFrame: CGRect?
        if overlay.showsTextBar, let first = lines.first {
            textFrame = lines.dropFirst().reduce(first) { $0.union($1) }
        }
        overlay.update(annotation: annotationFrame, text: textFrame, lines: lines, link: linkState)
        // PDFKit lays pages out lazily (and may add its own note bubbles then).
        view.hideBuiltInNoteBubbles()
        // PDFKit makes annotation layers as pages appear and redraws them on zoom.
        view.sharpenAnnotationLayers()
        view.layoutTextEditor()
        view.layoutFieldEditor()
        let markers = noteMarkers(in: view)
        overlay.updateNotes(markers)
        overlay.updateSignHere(signHereFlags(in: view))
        overlay.updateFieldTints(fieldTints(in: view))
        overlay.updateNoteCard(noteCardAnchor(in: view, markers: markers))
    }

    /// Note markers for annotations that carry a note (sticky notes already show their
    /// own icon on the page): in the page margin on the side nearer the annotation, level
    /// with its first line. Only visible pages are considered.
    private func noteMarkers(in view: AnnotatingPDFView) -> [NoteMarker] {
        var markers: [NoteMarker] = []
        for page in view.visiblePages {
            let noted = page.annotations
                // A Replace mark's note is its caret's: its strikeout's own (another app may
                // write one) isn't shown, as the standard has a group show only its caret's.
                .filter { $0.isListed && $0.subtypeName != "Text" && !$0.isTextBox && !note(of: $0).isEmpty }
                .map { (annotation: $0, center: markerCenter(for: $0, on: page, in: view)) }
                .sorted { $0.center.y < $1.center.y }
            // Each side stacks markers that would overlap (several notes on one line).
            var nextFreeY: [CGFloat: CGFloat] = [:]
            for item in noted {
                let y = max(item.center.y, nextFreeY[item.center.x] ?? -.infinity)
                markers.append(NoteMarker(annotation: item.annotation, center: CGPoint(x: item.center.x, y: y),
                                          size: NoteMarker.size))
                nextFreeY[item.center.x] = y + NoteMarker.size.height + 4
            }
        }
        return markers
    }

    /// Whether `pages` have a field to fill in or an empty signature field.
    private static func hasFormFields(on pages: [PDFPage]) -> Bool {
        pages.contains { page in
            page.annotations.contains { $0.isFillableField || ($0.isSignatureField && !$0.isSignedField) }
        }
    }

    /// A faint tint on the visible pages' fields that can be filled in (and signature
    /// fields not yet signed), so a form shows where to click. None while form fields
    /// are off.
    private func fieldTints(in view: AnnotatingPDFView) -> [FieldTint] {
        guard formFieldsEnabled else { return [] }
        return view.visiblePages.flatMap { page in
            page.annotations
                .filter { ($0.isFillableField || ($0.isSignatureField && !$0.isSignedField)) && $0.shouldDisplay }
                .map { FieldTint(field: $0, frame: view.swiftUIRect(fromPage: $0.bounds, on: page)) }
        }
    }

    /// "Sign here" on the visible pages' empty signature fields, at their top-left corner
    /// (while form fields are on).
    private func signHereFlags(in view: AnnotatingPDFView) -> [SignHereFlag] {
        guard formFieldsEnabled else { return [] }
        return view.visiblePages.flatMap { page in
            page.annotations
                .filter { $0.isSignatureField && $0.shouldDisplay && !$0.isSignedField }
                .map { SignHereFlag(field: $0, frame: view.swiftUIRect(fromPage: $0.bounds, on: page)) }
        }
    }

    /// What the open note card is attached to: the annotation's post-it (or where it
    /// would be, for a note not written yet); a sticky note's own icon.
    private func noteCardAnchor(in view: AnnotatingPDFView, markers: [NoteMarker]) -> CGRect? {
        guard let annotation = noteEditingAnnotation, let page = annotation.page else { return nil }
        if annotation.subtypeName == "Text" {
            return view.swiftUIRect(fromPage: annotation.bounds, on: page)
        }
        let size = NoteMarker.size
        let center = markers.first { $0.annotation === annotation }?.center
            ?? markerCenter(for: annotation, on: page, in: view)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Where an annotation's note marker goes: in the page margin beside the text, on the
    /// side nearer the annotation, level with its first line; never off the page.
    func markerCenter(for annotation: PDFAnnotation, on page: PDFPage, in view: AnnotatingPDFView) -> CGPoint {
        let size = NoteMarker.size
        let firstLine = annotation.lineRects.max { $0.maxY < $1.maxY } ?? annotation.bounds
        let line = view.swiftUIRect(fromPage: firstLine, on: page)
        let box = page.bounds(for: view.displayBox)
        let pageFrame = view.swiftUIRect(fromPage: box, on: page)
        let edges = textEdges(of: page)
        let text = view.swiftUIRect(fromPage: CGRect(x: edges.left, y: firstLine.minY,
                                                     width: edges.right - edges.left, height: 1), on: page)
        let onLeft = annotation.bounds.midX < box.midX
        let x = onLeft
            ? max(text.minX - 10 - size.width / 2, pageFrame.minX + size.width / 2 + 4)
            : min(text.maxX + 10 + size.width / 2, pageFrame.maxX - size.width / 2 - 4)
        return CGPoint(x: x, y: line.midY)
    }

    /// The left and right edges of a page's text (line numbers included), cached per page.
    private var textEdgeCache: [ObjectIdentifier: (left: CGFloat, right: CGFloat)] = [:]

    private func textEdges(of page: PDFPage) -> (left: CGFloat, right: CGFloat) {
        let key = ObjectIdentifier(page)
        if let cached = textEdgeCache[key] { return cached }
        let box = page.bounds(for: .cropBox)
        let lines = (page.selection(for: box)?.selectionsByLine() ?? [])
            .map { $0.bounds(for: page) }
            .filter { $0.width > 0.5 && $0.height > 0.5 }
        // Default: an inch in from each side, if the page has no text.
        let edges = (left: lines.map(\.minX).min() ?? box.minX + 72,
                     right: lines.map(\.maxX).max() ?? box.maxX - 72)
        textEdgeCache[key] = edges
        return edges
    }

    /// Applies a markup to the current text selection (floating bar, menus): `subtype`,
    /// or the one the tool makes now.
    func markupSelection(_ markupTool: AnnotationTool, subtype: PDFAnnotationSubtype? = nil,
                         color: MarkupColor? = nil) {
        guard let selection = pdfView?.currentSelection,
              let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        applyMarkup(markupTool, subtype: subtype ?? markupSubtype(for: markupTool), to: selection, color: color)
        pdfView?.clearSelection()
        hideTextBar()
    }

    func copySelection() {
        guard let text = pdfView?.currentSelection?.string else { return }
        copyToPasteboard(text)
        hideTextBar()
    }

    // MARK: - Creating annotations

    /// Marks a selection with a markup tool: `subtype`, or as the tool is set now (the Text
    /// Edits tool set to Replace strikes the text out and asks for the new text).
    func applyMarkup(_ markupTool: AnnotationTool, subtype: PDFAnnotationSubtype? = nil, to selection: PDFSelection,
                     color: MarkupColor? = nil) {
        if subtype == nil, markupTool == .strikeOut, textEdit != .strikeOut {
            if textEdit == .replace { replaceText(selection) }
            return
        }
        guard let subtype = subtype ?? markupSubtype(for: markupTool) else { return }
        let actionName = Self.markupTitle(subtype)
        var style = style(for: markupTool)
        if let color { style.color = color.platformColor }
        let items = AnnotationFactory.markup(subtype, for: selection, color: style.platformColor)
        items.forEach { style.apply(to: $0.1) }
        // Marks that overlap or touch one of the same kind and colour join it, so marking
        // past the end of a highlight extends it instead of stacking a second one on top.
        var added: [(PDFPage, PDFAnnotation)] = []
        for (page, annotation) in items {
            let joining = page.annotations.filter {
                AnnotationFactory.canMerge($0, with: annotation)
            }
            guard let keeper = joining.first else {
                added.append((page, annotation))
                continue
            }
            // The new text plus every line of the marks it joins, as one selection.
            let combined = selection.copy() as! PDFSelection
            for existing in joining {
                for line in existing.lineRects {
                    if let piece = page.selection(for: line.insetBy(dx: 0.5, dy: line.height * 0.3)) {
                        combined.add(piece)
                    }
                }
            }
            let rects = TextLineGeometry.lineRects(for: combined, on: page)
            let notes = joining.map { note(of: $0) }.filter { !$0.isEmpty }
            var edits: [AnnotationEdit] = [.lines(rects)]
            // Its own note stays as it is, unless another joins it.
            if joining.count > 1, !notes.isEmpty { edits.append(.note(notes.joined(separator: "\n\n"))) }
            edit(keeper, actionName: actionName, edits)
            let others = joining.dropFirst().map { (page, $0) }
            if !others.isEmpty { remove(others, actionName: actionName) }
            if let view = pdfView { view.annotationsChanged(on: page) }
        }
        add(added, actionName: actionName)
        refreshOverlays()
    }

    private static func markupTitle(_ subtype: PDFAnnotationSubtype) -> String {
        switch subtype {
        case .underline: UnderlineStyle.straight.title
        case .squiggly: UnderlineStyle.squiggly.title
        case .strikeOut: TextEdit.strikeOut.title
        default: AnnotationTool.highlight.title
        }
    }

    /// Replace Text: strikes the selection out and opens the note of a caret at its end,
    /// for the text that replaces it.
    func replaceText(_ selection: PDFSelection) {
        let style = style(for: .strikeOut)
        let strikes = AnnotationFactory.markup(.strikeOut, for: selection, color: style.platformColor)
        guard let (page, last) = strikes.last, let bounds = AnnotationFactory.replaceCaretBounds(after: last, on: page)
        else { return }
        strikes.forEach { style.apply(to: $0.1) }
        let caret = AnnotationFactory.caret(bounds: bounds, replace: true, color: style.platformColor)
        style.apply(to: caret)
        // A selection over several pages: the strikeout beside the caret is its partner.
        AnnotationFactory.link(last, to: caret)
        let shown = add(strikes + [(page, caret)], actionName: TextEdit.replace.title).last ?? caret
        selectedAnnotation = shown
        noteEditingAnnotation = shown
    }

    /// Insert Text: a caret between the characters nearest `point` (page space), its note
    /// open for the text to insert. False if there's no text there.
    @discardableResult
    func insertText(at point: CGPoint, on page: PDFPage) -> Bool {
        guard let spot = AnnotationFactory.insertionPoint(near: point, on: page) else { return false }
        let style = style(for: .insertText)
        let caret = AnnotationFactory.caret(bounds: AnnotationFactory.caretBounds(at: spot.x, line: spot.line),
                                            replace: false, color: style.platformColor)
        style.apply(to: caret)
        let shown = add([(page, caret)], actionName: TextEdit.insert.title).first ?? caret
        selectedAnnotation = shown
        noteEditingAnnotation = shown
        return true
    }

    func addNote(at point: CGPoint, on page: PDFPage) {
        let note = AnnotationFactory.note(at: point, color: style(for: .note).platformColor)
        style(for: .note).apply(to: note)
        let shown = add([(page, note)], actionName: "Add Note").first ?? note
        selectedAnnotation = shown
        noteEditingAnnotation = shown
    }

    func addInk(points: [CGPoint], on page: PDFPage) {
        let style = style(for: .ink)
        guard points.count > 1,
              let ink = AnnotationFactory.ink(points: points, color: style.platformColor, width: style.width)
        else { return }
        style.apply(to: ink)
        add([(page, ink)], actionName: "Draw")
    }

    /// Adds a smooth line through `points` (page coordinates) and selects it, so its
    /// points can be moved straight away.
    func addLine(through points: [CGPoint], closed: Bool = false, on page: PDFPage) {
        let style = style(for: .ink)
        guard points.count > 1,
              let line = AnnotationFactory.line(through: points, closed: closed, arrows: style.lineArrows,
                                                color: style.platformColor, width: style.width)
        else { return }
        style.apply(to: line)
        if storeOwns(line, on: page) {
            selectedAnnotation = addToStore([(page, line)], actionName: "Draw Line").first
            return
        }
        add([(page, line)], actionName: "Draw Line")
        selectedAnnotation = line
    }

    /// Marks an area of the page (page coordinates) with an outlined rectangle.
    func addArea(_ rect: CGRect, on page: PDFPage) {
        let style = style(for: .area)
        let area = AnnotationFactory.area(rect, color: style.platformColor, width: style.width)
        style.apply(to: area)
        if storeOwns(area, on: page) {
            selectedAnnotation = addToStore([(page, area)], actionName: "Mark Area").first
            return
        }
        add([(page, area)], actionName: "Mark Area")
        selectedAnnotation = area
    }

    // MARK: - Text boxes

    /// The text box being typed in, as it was before (nil: new).
    private var textEditBefore: AnnotationSnapshot?
    /// Its style's changes while it's typed in, for a box the file keeps.
    private var textStyleEdits: [AnnotationEdit] = []

    /// Adds an empty text box in the Text tool's style, its top-left corner on screen at
    /// `topLeft` (page coordinates), `width` wide there or growing with its text, and
    /// starts typing in it. It becomes an undoable addition once it has text.
    func addTextBox(topLeft: CGPoint, width: CGFloat?, text: String? = nil, on page: PDFPage) {
        let style = style(for: .text)
        let box = AnnotationFactory.textBox(topLeft: topLeft, width: width, turns: page.quarterTurns, font: style.textFont,
                                            color: style.color, alignment: style.alignment,
                                            background: style.background)
        // Kept on the page.
        let pageBox = page.bounds(for: .cropBox)
        var frame = box.bounds
        frame.origin.x = min(max(frame.minX, pageBox.minX), max(pageBox.maxX - frame.width, pageBox.minX))
        frame.origin.y = min(max(frame.minY, pageBox.minY), max(pageBox.maxY - frame.height, pageBox.minY))
        box.bounds = frame
        if let text {
            box.contents = text
            box.fitText()
        }
        page.addAnnotation(box)
        pdfView?.annotationsChanged(on: page)
        beginTextEditing(box, isNew: true)
    }

    /// Starts typing in a text box.
    func beginTextEditing(_ annotation: PDFAnnotation, isNew: Bool = false) {
        guard annotation.isTextBox, annotation.page != nil else { return }
        if let current = textEditingAnnotation, current !== annotation { endTextEditing() }
        noteEditingAnnotation = nil
        textEditBefore = isNew ? nil : AnnotationSnapshot(annotation)
        textStyleEdits = []
        textEditingAnnotation = annotation
        selectedAnnotation = annotation
        pdfView?.showTextEditor(for: annotation)
    }

    /// While typing: the box's text, the box fitted to it.
    func textEditorChanged(_ text: String) {
        guard let annotation = textEditingAnnotation else { return }
        annotation.contents = text
        annotation.fitText()
        // Its drawing is the new text's (and Postilla's, see TextBoxDrawing).
        annotation.refreshAppearance()
        annotation.markEdited()
        if let page = annotation.page { pdfView?.annotationsChanged(on: page) }
        refreshOverlays()
    }

    /// Changes a text box's style. While typing in it, the change is part of the typing's
    /// undo step (a box being typed in for the first time isn't in the document yet).
    func styleTextBox(_ annotation: PDFAnnotation, actionName: String, _ edits: AnnotationEdit...) {
        styleTextBox(annotation, actionName: actionName, edits)
    }

    func styleTextBox(_ annotation: PDFAnnotation, actionName: String, _ edits: [AnnotationEdit]) {
        guard annotation === textEditingAnnotation else {
            edit(annotation, actionName: actionName, edits)
            return
        }
        for edit in edits { edit.apply(to: annotation) }
        textStyleEdits += edits
        annotation.markEdited()
        annotation.refreshAppearance()
        if let page = annotation.page { pdfView?.annotationsChanged(on: page) }
        revision += 1
        refreshOverlays()
    }

    /// The text box the toolbar's text settings apply to: the one being typed in, or the
    /// selected one.
    var styledTextBox: PDFAnnotation? {
        if let textEditingAnnotation { return textEditingAnnotation }
        if let selectedAnnotation, selectedAnnotation.isTextBox { return selectedAnnotation }
        return nil
    }

    /// Stops typing: a box left empty goes; otherwise the typing is one undo step. `select`:
    /// the box stays selected, for its bar.
    func endTextEditing(select: Bool = true) {
        guard let annotation = textEditingAnnotation else { return }
        let before = textEditBefore, styleEdits = textStyleEdits
        textStyleEdits = []
        textEditingAnnotation = nil
        textEditBefore = nil
        pdfView?.hideTextEditor()
        guard let page = annotation.page else { return }
        let isEmpty = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if before == nil {
            // New: added only now, with its text, or not at all.
            page.removeAnnotation(annotation)
            if isEmpty {
                if selectedAnnotation === annotation { selectedAnnotation = nil }
                pdfView?.annotationsChanged(on: page)
                refreshOverlays()
            } else {
                annotation.modificationDate = Date()
                let shown = add([(page, annotation)], actionName: "Add Text Box").first ?? annotation
                if select { selectedAnnotation = shown }
            }
        } else if let before {
            if isEmpty {
                // Back as it was, then deleted: undo brings back the old text.
                before.apply(to: annotation)
                delete(annotation)
            } else if let standIn = annotation as? StoreAnnotation {
                // The file's: the typing (or nothing) becomes a change to it.
                commitStore(standIn, styleEdits + [.text(annotation.contents ?? "")], actionName: "Edit Text")
            } else if before != AnnotationSnapshot(annotation) {
                annotation.modificationDate = Date()
                annotation.markEdited()
                registerRestore(before, of: annotation, actionName: "Edit Text")
            } else {
                before.stamp.value.apply(to: annotation)
                pdfView?.annotationsChanged(on: page)
                refreshOverlays()
            }
        }
    }

    // MARK: - Undoable annotation changes

    /// Adds annotations; returns them as they are shown: those the file keeps (the trial
    /// setting) as their stand-ins.
    @discardableResult
    func add(_ items: [(PDFPage, PDFAnnotation)], actionName: String) -> [PDFAnnotation] {
        let isOwned = items.map { storeOwns($0.1, on: $0.0) }
        let owned = zip(items, isOwned).filter(\.1).map(\.0)
        var shown: [ObjectIdentifier: PDFAnnotation] = [:]
        if !owned.isEmpty {
            let standIns = addToStore(owned, actionName: actionName)
            if standIns.count == owned.count {
                for (item, standIn) in zip(owned, standIns) { shown[ObjectIdentifier(item.1)] = standIn }
            }
        }
        let rest = zip(items, isOwned).filter { !$0.1 }.map(\.0)
        if !rest.isEmpty {
            for (page, annotation) in rest { page.addAnnotation(annotation) }
            undoManager?.registerUndo(withTarget: self) { target in
                target.remove(rest, actionName: actionName)
            }
            undoManager?.setActionName(actionName)
            didChange(pages: rest.map(\.0))
        }
        return items.map { shown[ObjectIdentifier($0.1)] ?? $0.1 }
    }

    func remove(_ items: [(PDFPage, PDFAnnotation)], actionName: String) {
        removeFromStore(items.compactMap { $0.1 as? StoreAnnotation }, actionName: actionName)
        let items = items.filter { !($0.1 is StoreAnnotation) }
        guard !items.isEmpty else { return }
        for (page, annotation) in items { page.removeAnnotation(annotation) }
        if let selected = selectedAnnotation, items.contains(where: { $0.1 === selected }) {
            selectedAnnotation = nil
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.add(items, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        didChange(pages: items.map(\.0))
    }

    // MARK: - Notes

    func note(of annotation: PDFAnnotation) -> String {
        annotation.contents?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func setNote(_ text: String, of annotation: PDFAnnotation) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A text box's text is the box itself: emptied, it goes.
        if annotation.isTextBox {
            if trimmed.isEmpty { return delete(annotation) }
            return edit(annotation, actionName: "Edit Text", .text(text))
        }
        edit(annotation, actionName: trimmed.isEmpty ? "Delete Note" : "Edit Note", .note(trimmed.isEmpty ? nil : text))
    }

    /// A sticky note or a caret left empty when its editor closes (e.g. placed, then
    /// cancelled) is removed; so is the strikeout of an empty Replace.
    func noteEditorClosed(for annotation: PDFAnnotation) {
        if annotation.subtypeName == "Text" || annotation.isCaret, note(of: annotation).isEmpty, annotation.page != nil {
            delete(annotation)
        }
    }

    /// Deletes an annotation; both halves of a Replace mark go together.
    func delete(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        var items = [(page, annotation)]
        if let partner = annotation.textEditPartner, let partnerPage = partner.page {
            items.append((partnerPage, partner))
        }
        remove(items, actionName: "Delete \(annotation.displayName)")
    }

    /// A one-shot, undoable change.
    func edit(_ annotation: PDFAnnotation, actionName: String, _ edits: AnnotationEdit...) {
        edit(annotation, actionName: actionName, edits)
    }

    func edit(_ annotation: PDFAnnotation, actionName: String, _ edits: [AnnotationEdit]) {
        if let standIn = annotation as? StoreAnnotation { return commitStore(standIn, edits, actionName: actionName) }
        changeProperties(of: annotation, actionName: actionName) { annotation in
            for edit in edits { edit.apply(to: annotation) }
            annotation.applyStoredStyle()
        }
    }

    /// A one-shot, undoable change to the properties of an annotation PDFKit keeps.
    func changeProperties(of annotation: PDFAnnotation, actionName: String, change: (PDFAnnotation) -> Void) {
        let before = AnnotationSnapshot(annotation)
        change(annotation)
        Self.showAsDrawn(annotation, colorBefore: before.color)
        annotation.refreshAppearance()
        guard before != AnnotationSnapshot(annotation) else { return }
        annotation.modificationDate = Date()
        annotation.markEdited()
        registerRestore(before, of: annotation, actionName: actionName)
    }

    /// Another app's caret takes the size, place and colour it's shown with, so the
    /// drawing saved for it is the one on screen.
    private static func showAsDrawn(_ annotation: PDFAnnotation, colorBefore: PlatformColor) {
        guard annotation.isCaret, let page = annotation.page else { return }
        annotation.bounds = AnnotationFactory.displayBounds(of: annotation, on: page)
        // A recolour gives both halves the new colour itself.
        if annotation.color == colorBefore { annotation.color = annotation.caretColor }
    }

    /// Continuous changes (dragging, sliders): one undo step for the whole gesture.
    func beginLiveEdit(_ annotation: PDFAnnotation) {
        liveEdit = (annotation, AnnotationSnapshot(annotation))
        lastLiveEdit = nil
    }

    func liveEdit(_ annotation: PDFAnnotation, _ edit: AnnotationEdit) {
        edit.apply(to: annotation)
        lastLiveEdit = edit
        // The file's (the trial setting): drawn from what changes until the change is made
        // and drawn (but stamps, whose drawing only the file has).
        if let standIn = annotation as? StoreAnnotation, !standIn.isStamp { standIn.isBeingEdited = true }
        annotation.markEdited()
        annotation.refreshAppearance()
        if let page = annotation.page { pdfView?.annotationsChanged(on: page) }
        refreshOverlays()
    }

    func endLiveEdit(actionName: String) {
        guard let (annotation, before) = liveEdit else { return }
        liveEdit = nil
        if let standIn = annotation as? StoreAnnotation {
            if let lastLiveEdit { commitStore(standIn, [lastLiveEdit], actionName: actionName) }
            lastLiveEdit = nil
            standIn.isBeingEdited = false
            if let page = standIn.page { pdfView?.annotationsChanged(on: page) }
            return
        }
        // Back where it started: the state it had, which a save needn't write.
        guard before != AnnotationSnapshot(annotation) else { return before.stamp.value.apply(to: annotation) }
        annotation.modificationDate = Date()
        annotation.markEdited()
        registerRestore(before, of: annotation, actionName: actionName)
    }

    private func restore(_ snapshot: AnnotationSnapshot, of annotation: PDFAnnotation, actionName: String) {
        let current = AnnotationSnapshot(annotation)
        snapshot.apply(to: annotation)
        registerRestore(current, of: annotation, actionName: actionName)
    }

    private func registerRestore(_ snapshot: AnnotationSnapshot, of annotation: PDFAnnotation, actionName: String) {
        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(snapshot, of: annotation, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        didChange(pages: [annotation.page].compactMap { $0 })
    }

    private func didChange(pages: [PDFPage]) {
        var seen: Set<ObjectIdentifier> = []
        for page in pages where seen.insert(ObjectIdentifier(page)).inserted {
            pdfView?.annotationsChanged(on: page)
        }
        didChangeAnnotations()
    }

    /// After a change to annotations (the pages redrawn).
    func didChangeAnnotations() {
        revision += 1
        onChange?()
        refreshOverlays()
    }

    // MARK: - Undoable page changes

    func rotatePages(_ indices: [Int], by degrees: Int) {
        let pages = indices.compactMap { document.page(at: $0) }
        guard !pages.isEmpty else { return }
        if changePagesInStore(pages, actionName: pages.count == 1 ? "Rotate Page" : "Rotate Pages", { file in
            for index in Set(indices) { try file.setRotation(try file.page(at: index).rotation + degrees, ofPage: index) }
        }) { return }
        // Annotations turn with their page (but notes, whose icons stay upright).
        for page in pages { page.rotation = ((page.rotation + degrees) % 360 + 360) % 360 }
        undoManager?.registerUndo(withTarget: self) { target in
            target.rotatePages(indices, by: -degrees)
        }
        undoManager?.setActionName(pages.count == 1 ? "Rotate Page" : "Rotate Pages")
        pagesDidChange()
    }

    func deletePages(_ indices: [Int]) {
        let sorted = Array(Set(indices)).sorted()
        guard !sorted.isEmpty, sorted.count < document.pageCount else { return }
        let removed = sorted.compactMap { index in document.page(at: index).map { (index, $0) } }
        if changePagesInStore(removed.map(\.1), actionName: removed.count == 1 ? "Delete Page" : "Delete Pages", {
            try $0.takeOutPages(at: IndexSet(sorted))
        }) { return }
        for (index, _) in removed.reversed() { document.removePage(at: index) }
        selectedAnnotation = nil
        undoManager?.registerUndo(withTarget: self) { target in
            target.insertPages(removed)
        }
        undoManager?.setActionName(removed.count == 1 ? "Delete Page" : "Delete Pages")
        pagesDidChange()
    }

    private func insertPages(_ items: [(Int, PDFPage)], actionName: String? = nil) {
        for (index, page) in items.sorted(by: { $0.0 < $1.0 }) { document.insertPage(page, at: index) }
        let name = actionName ?? (items.count == 1 ? "Delete Page" : "Delete Pages")
        undoManager?.registerUndo(withTarget: self) { target in
            target.removePages(items.map(\.1), actionName: name)
        }
        undoManager?.setActionName(name)
        pagesDidChange()
    }

    /// Takes these pages out again (undoing an insert), wherever they are now.
    private func removePages(_ pages: [PDFPage], actionName: String) {
        let removed = pages.compactMap { page -> (Int, PDFPage)? in
            let index = document.index(for: page)
            return index < document.pageCount ? (index, page) : nil
        }
        .sorted { $0.0 < $1.0 }
        guard !removed.isEmpty, removed.count < document.pageCount else { return }
        for (index, _) in removed.reversed() { document.removePage(at: index) }
        if let annotation = selectedAnnotation, let page = annotation.page, pages.contains(page) {
            selectedAnnotation = nil
        }
        undoManager?.registerUndo(withTarget: self) { target in
            target.insertPages(removed, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        pagesDidChange()
    }

    /// Moves pages, in their order, to sit before the page now at `destination`
    /// (`pageCount` for the end). Returns the pages' new indices.
    @discardableResult
    func movePages(_ indices: [Int], to destination: Int) -> [Int] {
        let moving = Set(indices.filter { (0..<document.pageCount).contains($0) })
        guard !moving.isEmpty else { return [] }
        let order = (0..<document.pageCount).compactMap { document.page(at: $0) }
        let moved = moving.sorted().map { order[$0] }
        var rest = order.enumerated().filter { !moving.contains($0.offset) }.map(\.element)
        let at = (0..<min(destination, order.count)).filter { !moving.contains($0) }.count
        rest.insert(contentsOf: moved, at: at)
        guard rest.map(ObjectIdentifier.init) != order.map(ObjectIdentifier.init) else {
            return Array(at..<at + moved.count)
        }
        setPageOrder(rest, actionName: moved.count == 1 ? "Move Page" : "Move Pages")
        return Array(at..<at + moved.count)
    }

    /// Puts the document's pages in this order (the same pages, rearranged), one undo step.
    private func setPageOrder(_ pages: [PDFPage], actionName: String) {
        let before = (0..<document.pageCount).compactMap { document.page(at: $0) }
        guard pages.count == before.count else { return }
        let action = actionName
        if changePagesInStore(pages, actionName: action, { try $0.setPageOrder(pages.map { page in before.firstIndex { $0 === page }! }) }) { return }
        document.setPages(pages)
        undoManager?.registerUndo(withTarget: self) { target in
            target.setPageOrder(before, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        pagesDidChange()
    }

    /// Inserts a blank page the size of the page at `index` (or the one before it, at the
    /// end), one undo step. Returns its index.
    @discardableResult
    func insertBlankPage(at index: Int) -> Int? {
        let at = max(0, min(index, document.pageCount))
        let model = document.page(at: min(at, document.pageCount - 1))
        guard let data = Self.blankPage(like: model), let page = PDFDocument(data: data)?.page(at: 0) else { return nil }
        let turn = model?.rotation ?? 0
        if store != nil, let source = try? PageSource(data: data), let copy = page.copy() as? PDFPage,
           insertInStore([(copy, source, 0)], at: at, turned: turn, actionName: "Insert Blank Page") { return at }
        page.rotation = turn
        insertPages([(at, page)], actionName: "Insert Blank Page")
        return at
    }

    /// Copies pages of the PDFs at `urls`, in order, into the document at `index`
    /// (`pageCount` appends them: a merge), one undo step. Their annotations come along.
    /// `pages` (0-based) picks some pages of a single file; nil takes them all. Returns the
    /// inserted indices; throws for a file that isn't a readable, unlocked PDF.
    @discardableResult
    func insertPages(fromFiles urls: [URL], pages: [Int]? = nil, at index: Int) throws -> Range<Int> {
        var sources: [PDFDocument] = []
        for url in urls { sources.append(try Self.openSource(url)) }
        return insertPages(from: sources, pages: urls.count == 1 ? pages : nil, at: index,
                           actionName: "Insert")
    }

    /// Pastes a PDF's pages (copied pages, from here or another app) at `index`.
    @discardableResult
    func insertPages(fromData data: Data, at index: Int) throws -> Range<Int> {
        guard let source = PDFDocument(data: data) else { throw PageInsertError.notPDF }
        guard !source.isLocked else { throw PageInsertError.lockedData }
        source.notePageSource(data)
        ReplaceLinks.linkPairs(in: source)
        return insertPages(from: [source], pages: nil, at: index, actionName: "Paste")
    }

    /// Copies `pages` (nil: all) of an opened source PDF to `index`, one undo step.
    @discardableResult
    func insertPages(from source: PDFDocument, pages: [Int]?, at index: Int) -> Range<Int> {
        insertPages(from: [source], pages: pages, at: index, actionName: "Insert")
    }

    private func insertPages(from sources: [PDFDocument], pages: [Int]?, at index: Int,
                             actionName verb: String) -> Range<Int> {
        var copies: [PDFPage] = [], fromEach: [[PDFPage]] = []
        var origins: [(PDFPage, PageSource, Int)] = []
        for source in sources {
            let before = copies.count
            defer { fromEach.append(Array(copies[before...])) }
            // Copies of links as they came, not with actions PDFKit has given them.
            LinkTargets.keepDestinations(in: source)
            for i in pages ?? Array(0..<source.pageCount) {
                guard let page = source.page(at: i)?.copy() as? PDFPage else { continue }
                copies.append(page)
                if let file = source.pageSource { origins.append((page, file, i)) }
            }
        }
        let at = max(0, min(index, document.pageCount))
        guard !copies.isEmpty else { return at..<at }
        if store != nil {
            // In the file, as their files have them (or as PDFKit writes a file Palimpsest
            // can't take pages from: an encrypted one, say).
            var items: [(page: PDFPage, source: PageSource, index: Int)] = []
            for source in sources {
                guard let file = source.pageSource ?? ReplaceLinks.standardData(of: source).flatMap({ try? PageSource(data: $0) }) else { break }
                for i in pages ?? Array(0..<source.pageCount) {
                    if let page = source.page(at: i)?.copy() as? PDFPage { items.append((page, file, i)) }
                }
            }
            if items.count == copies.count {
                LinkTargets.noteDestinationLinks(on: items.map(\.page))
                ButtonAppearances.noteSources(on: items.map(\.page))
                if insertInStore(items, at: at, actionName: copies.count == 1 ? "\(verb) Page" : "\(verb) Pages") {
                    if !hasFormFields { hasFormFields = Self.hasFormFields(on: items.map(\.page)) }
                    return at..<at + items.count
                }
            }
        }
        // Pages copied within the document bring their carets' names along.
        ReplaceLinks.renameCarets(on: copies, joining: document)
        // And a form's fields stay their own, not this document's fields of the name.
        for pages in fromEach { document.separateFields(on: pages) }
        LinkTargets.noteDestinationLinks(on: copies)
        ButtonAppearances.noteSources(on: copies)
        if !hasFormFields { hasFormFields = Self.hasFormFields(on: copies) }
        let items = copies.enumerated().map { (at + $0.offset, $0.element) }
        insertPages(items, actionName: copies.count == 1 ? "\(verb) Page" : "\(verb) Pages")
        for (page, file, i) in origins { noteInserted?(page, file, i) }
        return at..<at + copies.count
    }

    /// A PDF file to take pages from, opened (and checked) without changing anything.
    static func openSource(_ url: URL) throws -> PDFDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let source = PDFDocument(data: data) else { throw PageInsertError.unreadable(url) }
        guard !source.isLocked else { throw PageInsertError.locked(url) }
        source.notePageSource(data)
        ReplaceLinks.linkPairs(in: source)
        return source
    }

    /// These pages (with their annotations) as a PDF of their own: for copying them.
    func pdfData(ofPages indices: [Int]) -> Data? {
        if let writePages {
            do {
                return try writePages(indices)
            } catch {
                FileBridge.log.error("Pages couldn't be written by Palimpsest: \(error.localizedDescription, privacy: .public)")
            }
        }
        // PDFKit, when the file couldn't be matched; never with a store, whose stand-ins
        // PDFKit writes without their drawings.
        if store != nil { return nil }
        let copy = PDFDocument()
        LinkTargets.keepDestinations(in: document)
        for index in Array(Set(indices)).sorted() {
            guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
            copy.insert(page, at: copy.pageCount)
        }
        return copy.pageCount > 0 ? ReplaceLinks.standardData(of: copy) : nil
    }

    /// These pages, with their annotations, as a new document of their own.
    func newDocument(fromPages indices: [Int]) -> PDFDocument? {
        pdfData(ofPages: indices).flatMap { PDFDocument(data: $0) }
    }

    enum PageInsertError: LocalizedError {
        case unreadable(URL), locked(URL), notPDF, lockedData
        var errorDescription: String? {
            switch self {
            case .unreadable(let url): "“\(url.lastPathComponent)” couldn’t be read as a PDF."
            case .locked(let url): "“\(url.lastPathComponent)” is password-protected. Open it and save an unlocked copy to insert its pages."
            case .notPDF: "What’s on the clipboard isn’t a PDF."
            case .lockedData: "The PDF on the clipboard is password-protected."
            }
        }
    }

    /// A PDF of one empty page of `model`'s size (US Letter without one).
    private static func blankPage(like model: PDFPage?) -> Data? {
        var box = model?.bounds(for: .cropBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        box.origin = .zero
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Reads the pages' numbers again (`PDFDocument.pageLabel(at:)`): the file's numbering
    /// (/PageLabels), which a change to the pages' order takes out of it (see
    /// `Document.pageLabels`) and undoing it puts back; by place without one. Without a
    /// file (a new document, or one PDFKit saves whole), PDFKit's numbers while the pages
    /// are in the order they were read in.
    func refreshPageLabels() {
        if let numberingFile {
            document.setPageLabels(numberingFile.pageLabels(of: document))
        } else {
            document.setPageLabels(Self.pageOrder(of: document) == readNumbering.pages ? readNumbering.labels : nil)
        }
    }

    private static func pageOrder(of document: PDFDocument) -> [ObjectIdentifier] {
        (0..<document.pageCount).compactMap { document.page(at: $0).map(ObjectIdentifier.init) }
    }

    func pagesDidChange() {
        refreshPageLabels()
        pdfView?.layoutDocumentView()
        revision += 1
        onChange?()
        syncCurrentPage()
        refreshOverlays()
    }

    // MARK: - Listing

    struct AnnotationItem: Identifiable {
        let annotation: PDFAnnotation
        let pageIndex: Int
        let text: String
        var id: ObjectIdentifier { ObjectIdentifier(annotation) }
    }

    /// User annotations grouped by page, in reading order.
    func annotationsByPage() -> [(pageIndex: Int, items: [AnnotationItem])] {
        var groups: [(Int, [AnnotationItem])] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let items = page.annotations
                .filter(\.isListed)
                .sorted { $0.bounds.maxY > $1.bounds.maxY }
                .map { annotation in
                    AnnotationItem(annotation: annotation, pageIndex: index, text: Self.text(for: annotation, on: page))
                }
            if !items.isEmpty { groups.append((index, items)) }
        }
        return groups
    }

    var annotationCount: Int {
        (0..<document.pageCount).reduce(0) { count, index in
            count + (document.page(at: index)?.annotations.filter(\.isListed).count ?? 0)
        }
    }

    static func text(for annotation: PDFAnnotation, on page: PDFPage) -> String {
        // A Replace: the text it replaces (the new text is its note).
        if let struck = annotation.replacedText { return text(for: struck, on: page) }
        if annotation.isTextMarkup {
            // Read each marked line separately, so text outside the marked
            // part of the first and last lines isn't included.
            return annotation.lineRects
                .compactMap { rect -> String? in
                    let inset = rect.insetBy(dx: 0, dy: rect.height * 0.25)
                    return page.selection(for: inset)?.string?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        // Other kinds have no text of their own; their comment is shown separately.
        return ""
    }
}

/// The editable properties of an annotation, for undo.
struct AnnotationSnapshot: Equatable {
    let bounds: CGRect
    let color: PlatformColor
    let contents: String?
    let lineWidth: CGFloat
    /// Text markup's quad points: the marked range.
    let quadPoints: [CGPoint]?
    /// The points a Line passes through, and whether it closes.
    let splinePoints: [CGPoint]?
    let splineClosed: Bool
    let arrows: LineArrows
    let opacity: CGFloat
    let filled: Bool
    let fillOpacity: CGFloat
    let fillColor: PlatformColor?
    let outlined: Bool
    let dash: LineDash
    /// A text box's font (PostScript name and size), text colour, alignment and whether it
    /// grows with its text.
    let fontName: String?
    let fontSize: CGFloat
    let fontColor: PlatformColor?
    let alignment: NSTextAlignment
    let growsWithText: Bool
    /// An ink annotation's strokes.
    let strokes: InkStrokes?
    /// Which edit this state is (see `EditStamp`): not compared, two snapshots with the
    /// same properties are the same state.
    let stamp: Uncompared<EditStamp>

    init(_ annotation: PDFAnnotation) {
        stamp = Uncompared(EditStamp(annotation))
        strokes = annotation.subtypeName == "Ink" ? InkStrokes(annotation) : nil
        bounds = annotation.bounds
        color = annotation.colorOrClear
        contents = annotation.contents
        lineWidth = annotation.lineWidth
        quadPoints = annotation.isTextMarkup ? annotation.quadrilateralPoints?.map(\.pdfPoint) : nil
        splinePoints = annotation.splinePoints
        splineClosed = annotation.splineIsClosed
        arrows = annotation.lineArrows
        opacity = annotation.opacity
        filled = annotation.isFilled
        fillOpacity = annotation.fillOpacity
        fillColor = annotation.fillColor
        outlined = annotation.hasOutline
        dash = annotation.lineDash
        let isTextBox = annotation.isTextBox
        fontName = isTextBox ? annotation.font?.fontName : nil
        fontSize = isTextBox ? annotation.font?.pointSize ?? 0 : 0
        fontColor = isTextBox ? annotation.fontColor : nil
        alignment = isTextBox ? annotation.alignment : .left
        growsWithText = isTextBox && annotation.growsWithText
    }

    func apply(to annotation: PDFAnnotation) {
        strokes?.apply(to: annotation)
        annotation.bounds = bounds
        if let quadPoints { annotation.quadrilateralPoints = quadPoints.map { NSValue(pdfPoint: $0) } }
        annotation.color = color
        annotation.contents = contents
        annotation.restoreStyle(opacity: opacity, filled: filled, fillOpacity: fillOpacity, outlined: outlined,
                                fillColor: fillColor)
        if annotation.supportsWidth && outlined { annotation.setLineWidth(lineWidth, dash: dash) }
        if let splinePoints {
            AnnotationFactory.setSpline(splinePoints, closed: splineClosed, arrows: arrows, of: annotation)
        }
        annotation.applyStoredStyle()
        if annotation.isArea { annotation.bounds = bounds }
        if annotation.isTextBox {
            if let fontName, let font = PlatformFont(name: fontName, size: fontSize) { annotation.font = font }
            annotation.fontColor = fontColor
            annotation.alignment = alignment
            annotation.growsWithText = growsWithText
            annotation.bounds = bounds
        }
        annotation.refreshAppearance()
        stamp.value.apply(to: annotation)
    }
}

/// Positions (in the PDF view's SwiftUI coordinates) of things drawn over the page.
final class OverlayState: ObservableObject {
    @Published private(set) var annotationFrame: CGRect?
    @Published private(set) var textSelectionFrame: CGRect?
    /// One band per selected line, drawn instead of PDFKit's per-character selection.
    @Published private(set) var selectionLines: [CGRect] = []
    @Published private(set) var linkPreview: LinkPreviewState?
    /// Markers beside the text for annotations with notes.
    @Published private(set) var noteMarkers: [NoteMarker] = []
    /// What the open note card is attached to, if a card is open.
    @Published private(set) var noteCardAnchor: CGRect?

    /// The first and last line of selected text markup, where its range handles sit.
    @Published private(set) var markupEnds: MarkupEnds?

    func updateMarkupEnds(_ ends: MarkupEnds?) {
        if ends != markupEnds { markupEnds = ends }
    }

    /// The points of the selected Line, or of the line being drawn, and its colour.
    @Published private(set) var linePoints: LinePoints?

    func updateLinePoints(_ points: LinePoints?) {
        if points != linePoints { linePoints = points }
    }

    func updateNoteCard(_ anchor: CGRect?) {
        if anchor != noteCardAnchor { noteCardAnchor = anchor }
    }

    func updateNotes(_ markers: [NoteMarker]) {
        if markers != noteMarkers { noteMarkers = markers }
    }

    /// Flags on empty signature fields.
    @Published private(set) var signHere: [SignHereFlag] = []

    func updateSignHere(_ flags: [SignHereFlag]) {
        if flags != signHere { signHere = flags }
    }

    /// Tints on the fields to fill in.
    @Published private(set) var fieldTints: [FieldTint] = []

    func updateFieldTints(_ tints: [FieldTint]) {
        if tints != fieldTints { fieldTints = tints }
    }
    var showsTextBar = false

    /// The magnifying lens, if shown.
    @Published private(set) var loupe: LoupeState?

    func updateLoupe(_ newValue: LoupeState?) {
        if loupe != nil || newValue != nil { loupe = newValue }
    }

    func update(annotation: CGRect?, text: CGRect?, lines: [CGRect], link: LinkPreviewState?) {
        if annotationFrame != annotation { annotationFrame = annotation }
        if textSelectionFrame != text { textSelectionFrame = text }
        if selectionLines != lines { selectionLines = lines }
        if linkPreview != link { linkPreview = link }
    }
}

/// The first and last marked line of selected text markup (overlay coordinates).
struct MarkupEnds: Equatable {
    let start: CGRect
    let end: CGRect
}

/// Handles on the points of a Line (overlay coordinates).
struct LinePoints: Equatable {
    let points: [CGPoint]
    /// Halfway between consecutive points, on the selected Line: dragging one adds a point.
    var midpoints: [CGPoint] = []
    let color: PlatformColor
}

/// A post-it beside the page for an annotation that has a note.
/// The tint on a field to fill in: the field and its frame (SwiftUI coordinates).
struct FieldTint: Identifiable, Equatable {
    let field: PDFAnnotation
    let frame: CGRect

    var id: ObjectIdentifier { ObjectIdentifier(field) }
    /// Radio buttons are round.
    var isRound: Bool { field.isRadioButton }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.field === rhs.field && lhs.frame == rhs.frame }
}

/// A "Sign here" flag: an empty signature field and its frame (SwiftUI coordinates).
struct SignHereFlag: Identifiable, Equatable {
    let field: PDFAnnotation
    let frame: CGRect

    var id: ObjectIdentifier { ObjectIdentifier(field) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.field === rhs.field && lhs.frame == rhs.frame }
}

struct NoteMarker: Identifiable, Equatable {
    let annotation: PDFAnnotation
    /// In the PDF view's SwiftUI coordinates.
    let center: CGPoint
    let size: CGSize

    static let size = CGSize(width: 18, height: 18)

    var id: ObjectIdentifier { ObjectIdentifier(annotation) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.annotation === rhs.annotation && lhs.center == rhs.center
            && lhs.annotation.color == rhs.annotation.color
    }
}

/// The loupe: a magnified render of the page around the pointer.
struct LoupeState {
    let image: CGImage
    /// Pointer position, in the PDF view's SwiftUI coordinates.
    let center: CGPoint
    let size: CGSize
    let cornerRadius: CGFloat
    /// The lens is rendered separately from the page view, so it's recoloured to match.
    let appearance: PageAppearance
}

/// A link preview and where its link is on screen.
struct LinkPreviewState: Equatable {
    let content: LinkPreviewContent
    let anchor: CGRect

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content.id == rhs.content.id && lhs.anchor == rhs.anchor
    }
}

/// An ink annotation's strokes, copied: equal when every point is.
struct InkStrokes: Equatable {
    private let paths: [PlatformBezierPath]
    private let points: [[CGPoint]]

    init(_ annotation: PDFAnnotation) {
        paths = (annotation.paths ?? []).map { $0.copy() as! PlatformBezierPath }
        points = paths.map { path in
            var points: [CGPoint] = []
            path.cgPath.applyWithBlock { element in
                let count: Int
                switch element.pointee.type {
                case .moveToPoint, .addLineToPoint: count = 1
                case .addQuadCurveToPoint: count = 2
                case .addCurveToPoint: count = 3
                default: count = 0
                }
                for k in 0..<count { points.append(element.pointee.points[k]) }
            }
            return points
        }
    }

    func apply(to annotation: PDFAnnotation) {
        for old in annotation.paths ?? [] { annotation.remove(old) }
        for path in paths { annotation.add(path.copy() as! PlatformBezierPath) }
    }

    static func == (a: InkStrokes, b: InkStrokes) -> Bool { a.points == b.points }
}

/// A value that equality leaves out: any two are equal.
struct Uncompared<Value>: Equatable {
    let value: Value
    init(_ value: Value) { self.value = value }
    static func == (_: Uncompared, _: Uncompared) -> Bool { true }
}
