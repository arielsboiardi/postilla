// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QColor>
#include <QDateTime>
#include <QImage>
#include <QPainterPath>
#include <QList>
#include <QtNumeric>
#include <QMutex>
#include <QPointF>
#include <QRectF>
#include <QSizeF>
#include <QString>
#include <QStringList>

#include <functional>
#include <list>
#include <optional>
#include <map>
#include <memory>
#include <utility>
#include <vector>

struct fz_context;
struct fz_document;
struct fz_display_list;
struct fz_device;
struct fz_outline;

/// Owns MuPDF's root context. Every thread gets its own clone of it, which is what
/// MuPDF requires for multithreaded use.
namespace MuContext {
fz_context *forThisThread();
}

/// One open document. All MuPDF calls go through here and are wrapped in fz_try, so a
/// MuPDF error never unwinds through C++ code.
///
/// Thread-safe: the document is only touched under `m_mutex`; rendering a page from its
/// cached display list happens outside the lock, so several pages render in parallel.
class MuDocument
{
public:
    static std::shared_ptr<MuDocument> open(const QString &path, QString *error);
    /// A PDF in memory (pages taken from another document), with no file yet.
    static std::shared_ptr<MuDocument> openData(const QByteArray &data, QString *error);
    ~MuDocument();

    MuDocument(const MuDocument &) = delete;
    MuDocument &operator=(const MuDocument &) = delete;

    bool needsPassword() const;
    /// Unlocks an encrypted document. Returns false for a wrong password.
    bool authenticate(const QString &password);

    int pageCount() const;
    /// Page size in PDF points (1/72 inch), with the page's rotation applied.
    QSizeF pageSize(int index) const;
    /// What the document calls each page (its /PageLabels): "i", "ii", "A-1"..., or the
    /// page's place counted from 1 where it says nothing.
    QStringList pageLabels() const;
    /// The widest page, in points.
    qreal maxPageWidth() const { return m_maxPageWidth; }
    QString title() const;
    /// A metadata entry, by MuPDF's key: "format" ("PDF 1.7"), "encryption", "info:Title",
    /// "info:Author", "info:CreationDate"… Empty when missing.
    QString metadata(const char *key) const;

    /// Renders a page at `scale` pixels per point. Returns a null image on failure.
    /// `annotations: false` leaves out the annotations (form fields are still drawn).
    QImage render(int index, double scale, QString *error, bool annotations = true) const;
    /// Draws a page, annotations included, as render() does, onto `device` (a PDF writer's
    /// page, say): in page points, the page's top-left corner at the origin. False, with
    /// `error` set, on failure.
    bool drawPage(int index, fz_device *device, QString *error) const;

    // ---- Text ------------------------------------------------------------------
    // Points are in page coordinates: points from the page's top-left corner.

    enum class Snap { Characters, Words, Lines };

    /// Whether there is text at `point` (within `tolerance` points).
    bool hasTextAt(int index, QPointF point, qreal tolerance = 2) const;
    /// Where text would be inserted for a click at `point`: the nearer edge (x) of the
    /// character under it (spaces too), or nearest to it on its line, and that
    /// character's box, as tall as its line. False
    /// when there's no line of text there (within `tolerance` points).
    bool insertionPoint(int index, QPointF point, qreal *x, QRectF *character, qreal tolerance = 2) const;
    /// `point` moved onto the middle of the nearest line of text, or unchanged when the
    /// page has none. MuPDF can find a far-off character for a point between lines,
    /// beside a column or near a line's bottom, which made a dragged selection flick to
    /// most of the page.
    QPointF nearestTextPoint(int index, QPointF point) const;
    /// The text between `a` and `b` in reading order, as one rectangle per run of
    /// characters on a line.
    QList<QRectF> selectionRects(int index, QPointF a, QPointF b) const;
    QString selectionText(int index, QPointF a, QPointF b) const;
    /// Widens the selection between `a` and `b` to whole words or lines.
    void snapSelection(int index, QPointF *a, QPointF *b, Snap snap) const;

    // ---- Outline and search ----------------------------------------------------

    struct OutlineItem
    {
        QString title;
        int page = -1;   ///< -1 when the entry points outside the document
        qreal y = -1;    ///< target in page points from the top, or -1 for the page top
        int depth = 0;
        bool hasChildren = false;
    };
    /// The table of contents in display order (parents before their children).
    std::vector<OutlineItem> outline() const;

    struct SearchHit
    {
        QList<QRectF> rects;  ///< one per line the match covers
        QString context;      ///< the line the match is on
        int matchStart = -1;  ///< where the match is in `context`, -1 if unknown
        int matchLength = 0;
    };
    /// Case-insensitive search of one page.
    QList<SearchHit> search(int index, const QString &needle) const;

    // ---- Links and text lines -------------------------------------------------

    struct Link
    {
        QRectF rect;         ///< on the link's page
        QString uri;         ///< set for links out of the document (web, mail…)
        int page = -1;       ///< target page for links within the document
        qreal x = qQNaN();   ///< target point on that page; NaN where the link leaves it open
        qreal y = qQNaN();
    };
    QList<Link> links(int index) const;

    struct TextLine
    {
        QString text;
        QRectF bounds;
    };
    /// Which way the text in a marked line's box runs, as seen (a page shown rotated is
    /// seen rotated): right, or up or down for text turned a quarter, such as an axis label
    /// in a chart. Text at another angle counts as the nearest of these.
    enum class TextDirection { Right, Up, Down };
    TextDirection textDirection(int index, QRectF line) const;
    /// The part of a marked line's box sure to hit only its own text (the box may reach into
    /// the lines beside it), `inset` in from its ends.
    QRectF lineCore(int index, QRectF line, qreal inset = 0) const;

    /// The page's text, line by line (a line may be part of a visual line).
    QList<TextLine> textLines(int index) const;
    /// The text inside `rect`.
    QString textInRect(int index, QRectF rect) const;

    /// A blank to write in: a row of underscores ("Name: ________") or dots ("Name:
    /// ........"), a line drawn under empty space, or an empty box outlined. Its box (the blank's width, a line of
    /// text tall), the baseline to write on, and the size of the form's text there (0 when
    /// there is none to go by).
    struct Blank
    {
        QRectF rect;
        qreal baseline = 0;
        qreal fontSize = 0;
    };
    /// A level line a page draws (a rule), or a box outlined (`box`): see blanks.
    struct Rule
    {
        QRectF rect;
        bool box = false;
    };
    /// The page's blanks: on level text, runs of three underscores or more and of five
    /// dots or more (an ellipsis counting three); level lines drawn, 30 points long or
    /// more, with no text on them; and empty boxes outlined, a line or two of text tall.
    QList<Blank> blanks(int index) const;

    // ---- Annotations -------------------------------------------------------------
    // Standard PDF annotations, as the Apple app writes them (see AnnotationFactory.swift).
    // Every change is one undo step; changes are saved with save().

    enum class AnnotationKind { Highlight, Underline, Squiggly, StrikeOut, Caret, Note, Ink, Area, TextBox, Stamp, Other };
    /// How a line is drawn: dashes in proportion to its width (/BS /D), as in the Apple app.
    enum class LineDash { Solid, Dashed, Dotted };

    /// A text box's look (see "Text boxes" in MuDocument.cpp): one of the three standard
    /// PDF families, written by name so every reader has it, as the Apple app does.
    enum class TextFamily { Sans, Serif, Mono };
    enum class TextAlign { Left, Center, Right };
    struct TextStyle
    {
        TextFamily family = TextFamily::Sans;
        qreal size = 14;
        bool bold = false;
        bool italic = false;
        QColor color = Qt::black;
        TextAlign align = TextAlign::Left;
        QColor background; ///< invalid: none
        /// The font named in the file when it isn't a standard one ("AvenirNext-Bold",
        /// from the Apple app): kept in the file while family, bold and italic stay the
        /// same, though the text is drawn here in the standard font they stand for.
        QString fontName;
    };

    struct Annotation
    {
        /// The annotation's PDF object number: stays the same through edits, undo and
        /// saving, so the interface can keep hold of an annotation by it.
        int id = 0;
        AnnotationKind kind = AnnotationKind::Other;
        QString subtype;               ///< the PDF subtype, e.g. "Highlight", "FreeText"
        QRectF rect;
        QList<QRectF> lines;           ///< text markup: the marked part of each line
        QList<TextDirection> directions; ///< which way each of `lines` runs
        QList<QList<QPointF>> strokes; ///< ink
        /// A Line (ink drawn with the Pen's Line stroke): the points it passes through,
        /// following its drawing if another app changed it since (see Spline.h).
        QList<QPointF> linePoints;
        bool lineClosed = false;       ///< a Line that loops back to its first point
        /// An open Line's arrowheads: a straight Line's line endings (/LE), a curve's drawn
        /// into its ink and kept in /PostillaLineEndings.
        bool startArrow = false;
        bool endArrow = false;
        QColor color;
        qreal width = 0;               ///< border or pen width, in points
        LineDash dash = LineDash::Solid;
        qreal opacity = 1;             ///< the annotation's (an area's outline), 0–1
        bool filled = false;           ///< an area with a fill
        qreal fillOpacity = 1;         ///< the fill's own, 0–1
        QColor fillColor;              ///< a filled area's fill colour (often its colour)
        QString contents;              ///< a note's or a text box's text, or a comment on any annotation
        TextStyle text;                ///< a text box's
        /// A text box that grows with its text (placed with a click) rather than wrapping
        /// it to its width.
        bool growsWithText = false;
        QDateTime modified;
        bool hidden = false;           ///< left out of the page's drawing
        /// A stamp's /PostillaStamp: "Signature", "Text", "Image" or a standard stamp's
        /// name (see "Stamps" in MuDocument.cpp); empty for stamps from other apps.
        QString stampKind;
        /// The other half of a Replace Text mark (its strikeout, or its caret), 0: none.
        int partner = 0;
        /// A caret that replaces text (as opposed to inserting it).
        bool replaces = false;
    };

    /// A stamp's or signature's picture, in its own space (points, y down, from the
    /// top-left of a box `size` big): filled shapes (text as outlines), stroked lines
    /// and an image, in that order under one another.
    struct StampDrawing
    {
        QString kind;          ///< written as /PostillaStamp
        QString standardName;  ///< a standard stamp's /Name, e.g. "Approved"
        QSizeF size;
        QPainterPath fill;
        QPainterPath stroke;
        qreal strokeWidth = 1;
        QColor color = Qt::black;
        QImage image;          ///< drawn over the whole box
        /// A signature from a picture: grey levels (white is ink) drawn in `color`
        /// over the whole box, through a soft mask.
        QImage mask;
        /// A signature from a vector file: a one-page PDF, drawn over the whole box in
        /// its own colours.
        QByteArray vectorPdf;
        /// Whether it can be drawn in another colour (written as /C; see setStampColor()).
        bool recolourable = false;
    };

    // ---- Form fields ----
    enum class FieldType { Text, Checkbox, Radio, Combo, List, Signature, Button };
    /// A form field's widget (one of possibly several of the same field).
    struct Field
    {
        int id = 0;            ///< the widget's PDF object number
        FieldType type = FieldType::Text;
        QString name;          ///< the field's full name
        QRectF rect;
        QString value;         ///< a text or choice field's value
        bool on = false;       ///< a checkbox or radio button that is on
        bool readOnly = false;
        bool multiline = false;
        int maxLength = 0;     ///< 0: no limit
        QStringList options;   ///< a choice field's
        qreal fontSize = 0;    ///< 0: fits the field
        int align = 0;         ///< 0 left, 1 centre, 2 right
        bool signedField = false; ///< a signature field that is already signed
        int firstRow = 0;      ///< a list box's first option shown (/TI)
        qreal border = 1;      ///< its border's width
    };
    /// The page's form field widgets, hidden ones left out.
    QList<Field> fields(int index) const;
    /// Whether a page has a form field to fill in: a field that isn't read-only or a push
    /// button (a text field, checkbox, radio button or choice), or a signature field not
    /// yet signed, shown on the page. Reads the pages' /Annots without loading the pages.
    bool hasFormFields() const;
    /// Sets a text or choice field's value (every widget of the field shows it).
    bool setFieldValue(int index, int id, const QString &value);
    /// Ticks or unticks a checkbox, or turns a radio button on (the others of its group off).
    bool toggleField(int index, int id);

    /// A stamp or signature in `rect` (page coordinates), drawn from `drawing`, which
    /// is scaled to fill it. Returns its id, or 0.
    int addStamp(int index, QRectF rect, const StampDrawing &drawing);
    /// Moves and sizes a stamp: its picture is scaled to the new rectangle.
    bool setStampRect(int index, int id, QRectF rect);
    /// Redraws a recolourable stamp (one with /C) in `color`. False for others.
    bool setStampColor(int index, int id, const QColor &color);
    /// The first page of a PDF or SVG file as a PDF of its own, in vectors, and its size
    /// in points; empty when the file can't be read.
    static QByteArray vectorArt(const QString &path, QSizeF *size);
    /// A one-page PDF's page drawn `height` pixels tall; null on failure.
    static QImage renderVectorArt(const QByteArray &pdf, int height);

    /// Whether annotations can be added (PDFs only, not other formats MuPDF opens).
    bool canAnnotate() const;
    /// The page's annotations, in drawing order. Links, form fields and popups are left out.
    QList<Annotation> annotations(int index) const;

    /// Text markup over `lines` (one rectangle per line, as for a text selection).
    /// These return the new annotation's id, or 0 on failure.
    /// `opacity` is the whole annotation's, 0–1.
    int addMarkup(int index, AnnotationKind kind, const QList<QRectF> &lines, const QColor &color,
                  qreal opacity = 1);
    /// Proofreading marks, stored as Acrobat stores them (see "Proofreading" in
    /// MuDocument.cpp). Insert Text: a caret in `rect`, whose /Contents is the text to
    /// insert. Returns its id.
    int addCaret(int index, QRectF rect, const QColor &color, qreal opacity = 1);
    /// Replace Text: a strikeout over `lines` and a caret at the end of the last one,
    /// linked as one mark, one undo step. Returns the caret's id (its /Contents is the new
    /// text).
    int replaceText(int index, const QList<QRectF> &lines, const QColor &color, qreal opacity = 1);
    /// Where a caret goes for an insertion at `x` on a line of text (`line`, page points):
    /// its point at about the baseline, the caret below it, as in the Apple app.
    static QRectF caretRect(qreal x, const QRectF &line);
    /// Where a Replace caret goes for a strikeout over `lines` (page points, reading order).
    QRectF replaceCaretRect(int index, const QList<QRectF> &lines) const;
    /// A sticky note centred on `centre`.
    int addNote(int index, QPointF centre, const QColor &color, const QString &text = {}, qreal opacity = 1);
    int addInk(int index, const QList<QList<QPointF>> &strokes, const QColor &color, qreal width,
               qreal opacity = 1, LineDash dash = LineDash::Solid);
    /// An outlined rectangle; the line is centred on `rect`. A filled one is filled with
    /// `fillColor` (invalid: its colour) at `fillOpacity`.
    int addArea(int index, QRectF rect, const QColor &color, qreal width, qreal opacity = 1,
                bool filled = false, qreal fillOpacity = 0.5, LineDash dash = LineDash::Solid,
                const QColor &fillColor = {});
    /// A Line: a smooth curve through `points` (two or more), closed into a loop or not,
    /// with arrowheads at its ends if open. Two points make it straight: a standard PDF Line
    /// annotation; more, an Ink annotation (see "Lines" in MuDocument.cpp).
    int addLine(int index, const QList<QPointF> &points, bool closed, const QColor &color, qreal width,
                qreal opacity = 1, LineDash dash = LineDash::Solid, bool startArrow = false,
                bool endArrow = false);
    /// A text box whose top-left corner is at `topLeft`: `width` wide (its text wraps), or
    /// with `width` 0, growing with its text. Its height always fits its text.
    int addTextBox(int index, QPointF topLeft, qreal width, const TextStyle &style, const QString &text = {});
    /// A text box's text; the box fits it. `name` names the undo step.
    bool setTextBoxText(int index, int id, const QString &text, const char *name = "Edit Text");
    bool setTextBoxStyle(int index, int id, const TextStyle &style);
    /// Gives a text box a width (it then wraps its text): `left` and `width` in points.
    bool setTextBoxWidth(int index, int id, qreal left, qreal width);
    /// The size a text box needs for `text`, as addTextBox() makes it (`width` 0: growing).
    static QSizeF textBoxSize(const QString &text, const TextStyle &style, qreal width);
    /// A text box's line height and the baseline's distance from the line's top, for the
    /// family and size alone (lines with CJK text are taller).
    static qreal textLineHeight(const TextStyle &style);
    static qreal textBaseline(const TextStyle &style);
    /// MuPDF's copies of the standard fonts text boxes are drawn in (Helvetica, Times and
    /// Courier, each regular, bold, italic and bold italic), as font files: for showing
    /// text as it will be drawn.
    static QList<QByteArray> standardFontFiles();
    /// How text boxes in fonts of their own find those fonts, by PostScript name: the data
    /// of a font file holding that one font, or nothing (see TextLayout.h).
    static void setFontFinder(std::function<QByteArray(const QString &postScriptName)> finder);
    /// Where text sits in a text box: in from the sides and down from the top, in points.
    static constexpr qreal kTextSideInset = 2;
    static constexpr qreal kTextTopInset = 3;
    /// Leaves annotation `id` on page `index` out of the page's drawing (id 0: none), not
    /// as a change to the document: the text box being typed in, which the editor shows.
    void setHiddenFromDrawing(int index, int id);
    /// Redraws a Line through new points, closed or open (a closed Line needs three),
    /// keeping its arrows. It turns into a straight Line or a curve as its points need.
    bool setLinePoints(int index, int id, const QList<QPointF> &points, bool closed, const char *name = "Move Point");
    /// An open Line's arrowheads.
    bool setLineArrows(int index, int id, bool startArrow, bool endArrow);

    bool setAnnotationColor(int index, int id, const QColor &color);
    bool setAnnotationWidth(int index, int id, qreal width);
    bool setAnnotationOpacity(int index, int id, qreal opacity);
    bool setAnnotationDash(int index, int id, LineDash dash);
    /// Fills an area at `fillOpacity`, or takes the fill away. A new fill is `fillColor`
    /// (invalid: the area's colour); an existing one keeps its colour.
    bool setAreaFill(int index, int id, bool filled, qreal fillOpacity, const QColor &fillColor = {});
    /// A filled area's fill colour; invalid: the same as its outline.
    bool setAreaFillColor(int index, int id, const QColor &fillColor);
    bool setAnnotationContents(int index, int id, const QString &text);
    /// Moves a note, ink or area annotation.
    bool moveAnnotation(int index, int id, QPointF delta);
    /// Resizes an area (the rectangle the line is centred on).
    bool setAreaRect(int index, int id, QRectF rect);
    /// Changes the text that markup covers: one rectangle per line. `name` names the undo step.
    bool setMarkupLines(int index, int id, const QList<QRectF> &lines, const char *name = "Change Range");
    /// Hides an annotation from the page's drawing (its Hidden flag), or shows it again.
    bool setAnnotationHidden(int index, int id, bool hidden);
    /// Removes an annotation; both halves of a Replace Text mark go together.
    bool removeAnnotation(int index, int id, const char *name = "Delete");

    /// Turns pages by `degrees` (a multiple of 90), one undo step.
    bool rotatePages(const QList<int> &indices, int degrees);
    /// Removes pages, one undo step. At least one page always stays.
    bool deletePages(const QList<int> &indices);
    /// Moves pages, in their order, to sit before the page now at `destination`
    /// (pageCount() for the end), one undo step. Returns their new indices; empty when
    /// nothing moved.
    QList<int> movePages(const QList<int> &indices, int destination);
    /// Inserts an empty page at `index`, the size of the page there (or the last), one
    /// undo step.
    bool insertBlankPage(int index);
    /// Where inserted pages come from: a PDF file, or a PDF in memory (pasted pages).
    struct PageSource
    {
        QString path;
        QByteArray data;       ///< used when `path` is empty
        QList<int> pages;      ///< which pages (0-based), in this order; empty: all
    };
    /// Copies pages of other PDFs, in order, to `index` (pageCount() appends them: a merge),
    /// with their annotations, one undo step, named "<verb> Page(s)". Returns how many; 0
    /// with `error` set when a source can't be read or is password-protected (nothing
    /// changes).
    int insertPages(const QList<PageSource> &sources, int index, QString *error,
                    const char *verb = "Insert");
    /// These pages, with their annotations, as a PDF of their own (for copying them);
    /// empty on failure.
    QByteArray pagesAsPdf(const QList<int> &indices) const;
    /// The page count of the PDF at `path`, without keeping it open: -1 when it can't be
    /// read, -2 when it's password-protected.
    static int countPages(const QString &path);
    /// Counts changes to the page count or sizes (rotating, deleting, undoing those).
    quint64 layoutRevision() const;

    /// Groups the changes until endChanges() into one undo step named `name` (e.g. a
    /// drag that moves an annotation in many small steps).
    void beginChanges(const QString &name);
    void endChanges();

    bool canUndo() const;
    bool canRedo() const;
    /// The names of the steps undo() and redo() would take, e.g. "Highlight".
    QString undoName() const;
    QString redoName() const;
    bool undo();
    bool redo();

    /// Counts changes to the page's annotations, for redrawing what changed.
    quint64 pageRevision(int index) const;
    /// Whether there are changes since opening or the last save.
    bool isModified() const;
    /// Writes the document to `path`, replacing the file safely (a full rewrite to a
    /// temporary file, then renamed over it). `markSaved: false` writes a copy: the
    /// document still counts as modified afterwards.
    bool save(const QString &path, QString *error, bool markSaved = true);
    /// Writes a flattened copy to `path`: the annotations and form fields drawn into the
    /// pages, which have none left. The document itself is unchanged.
    /// `annotations: false` removes them instead: the pages as they were printed.
    bool saveFlattened(const QString &path, QString *error, bool annotations = true) const;

private:
    MuDocument() = default;
    /// Reads the page count and sizes. Called once the document is unlocked.
    bool loadLayout(QString *error);
    /// The same, with `m_mutex` held. Bumps the layout revision if anything changed.
    bool readLayout(fz_context *ctx, QString *error);
    /// A change to the document as a whole (its pages), as one undo step.
    template<typename Edit>
    bool editDocument(const char *name, Edit &&edit);
    /// A kept reference to the page's display list (created and cached on first use),
    /// or nullptr on failure. The caller drops it.
    fz_display_list *keepDisplayList(fz_context *ctx, int index, QString *error) const;
    /// A new display list of the page without its annotations (not cached), or nullptr.
    fz_display_list *bareDisplayList(fz_context *ctx, int index, QString *error) const;
    /// The page's structured text (an fz_stext_page), created and cached on first use.
    /// Call with `m_textMutex` held; the result stays valid until the mutex is released.
    void *textPage(fz_context *ctx, int index) const;
    QPointF origin(int index) const;
    /// The annotation `id` on page `index` as annotations() lists it, if it's there.
    std::optional<Annotation> annotation(int index, int id) const;

    fz_document *m_doc = nullptr;
    std::vector<QSizeF> m_sizes;
    /// Top-left corner of each page's bounds in MuPDF's page space (usually 0, 0).
    std::vector<QPointF> m_origins;
    /// Each page's /Rotate, to notice a page turned without changing its size.
    std::vector<int> m_rotations;
    /// Each page's object number, to notice pages rearranged without changing any size.
    std::vector<int> m_pageObjects;
    qreal m_maxPageWidth = 0;
    bool m_locked = false;

    mutable QMutex m_mutex;
    /// Most recently used first.
    mutable std::list<std::pair<int, fz_display_list *>> m_lists;
    static constexpr std::size_t kMaxCachedLists = 48;

    /// Structured text pages (fz_stext_page, which MuPDF declares as an anonymous struct,
    /// so it can't be named here). They are not reference counted, so all
    /// use of them happens under this lock. Lock order: m_textMutex before m_mutex.
    mutable QMutex m_textMutex;
    mutable std::list<std::pair<int, void *>> m_texts;

    /// Links per page, read on first use. Guarded by m_mutex.
    mutable std::map<int, QList<Link>> m_links;
    /// The rules and boxes each page draws, found on first use. Guarded by m_mutex.
    mutable std::map<int, QList<Rule>> m_rules;
    QList<Rule> rules(int index) const;

    // Editing, all under m_textMutex then m_mutex (they drop cached text and lists).
    template<typename Edit>
    bool editPage(int index, const char *name, Edit &&edit);
    template<typename Edit>
    bool editAnnotation(int index, int id, const char *name, Edit &&edit);
    /// Drops what was drawn or read from page `index` (-1: every page).
    void pageChanged(int index);
    /// The position in the undo history, and the one at the last save (-1: none matches).
    int undoPosition() const;
    /// The annotation left out of its page's drawing (see setHiddenFromDrawing()).
    std::pair<int, int> m_hiddenFromDrawing{-1, 0};
    int m_savedPosition = 0;
    int m_openChanges = 0;
    QByteArray m_changesName;
    std::map<int, quint64> m_pageRevisions;
    quint64 m_allPagesRevision = 0;
    quint64 m_layoutRevision = 0;
    static constexpr std::size_t kMaxCachedTexts = 24;
};
