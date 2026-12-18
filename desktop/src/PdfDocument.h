// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "OutlineModel.h"
#include "SearchModel.h"

#include <QObject>
#include <QColor>
#include <QDateTime>
#include <QFileSystemWatcher>
#include <QPair>
#include <QHash>
#include <QPointF>
#include <QRectF>
#include <QSizeF>
#include <QTimer>
#include <QUrl>
#include <QVariantList>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

#include <memory>

class MuDocument;
class LinkPreviewer;

/// A PDF opened for QML. Pages are drawn by the "pages" image provider:
/// `image://pages/<docId>/<page index>`.
class PdfDocument : public QObject
{
    Q_OBJECT
    QML_ELEMENT

    Q_PROPERTY(QUrl source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(Status status READ status NOTIFY statusChanged)
    Q_PROPERTY(QString errorString READ errorString NOTIFY statusChanged)
    Q_PROPERTY(int docId READ docId NOTIFY layoutChanged)
    Q_PROPERTY(int pageCount READ pageCount NOTIFY layoutChanged)
    Q_PROPERTY(qreal maxPageWidth READ maxPageWidth NOTIFY layoutChanged)
    /// Changes when pages are added, removed, turned or the file is read again: pass it
    /// to pageSize() so bindings follow.
    Q_PROPERTY(int layoutRevision READ layoutRevision NOTIFY layoutChanged)
    /// The file changed on disk and wasn't read again on its own: reload() takes the
    /// file's version, keepChanges() this one. Until then nothing is saved automatically.
    Q_PROPERTY(bool changedOnDisk READ changedOnDisk NOTIFY changedOnDiskChanged)
    /// Save changes shortly after they're made. Off: only save() writes.
    Q_PROPERTY(bool autosave READ autosave WRITE setAutosave NOTIFY autosaveChanged)
    /// Read the file again when another app changes it, unless there are unsaved changes
    /// here. Off: a change on disk sets changedOnDisk.
    Q_PROPERTY(bool autoReload READ autoReload WRITE setAutoReload NOTIFY autoReloadChanged)
    /// The file is digitally signed and no save of ours has broken the signatures yet.
    /// Saving rewrites the file, which invalidates them, so it's never done automatically.
    Q_PROPERTY(bool protectsSignatures READ protectsSignatures NOTIFY protectsSignaturesChanged)
    Q_PROPERTY(QString title READ title NOTIFY statusChanged)
    Q_PROPERTY(QString fileName READ fileName NOTIFY sourceChanged)
    Q_PROPERTY(QString filePath READ filePath NOTIFY sourceChanged)
    /// No file yet (pages taken from another document): Save asks where to put it.
    Q_PROPERTY(bool untitled READ isUntitled NOTIFY sourceChanged)
    Q_PROPERTY(OutlineModel *outline READ outline CONSTANT)
    /// The document has form fields to fill in or sign (see MuDocument::hasFormFields).
    /// Such a document opens as a static page: its fields show what they hold but take no
    /// clicks, until they're turned on (formFieldsEnabled).
    Q_PROPERTY(bool hasFormFields READ hasFormFields NOTIFY formFieldsChanged)
    /// Form fields take clicks (and are tinted, and empty signature fields flagged "Sign
    /// here"). Off for each document opened; on for the document once turned on.
    Q_PROPERTY(bool formFieldsEnabled READ formFieldsEnabled WRITE setFormFieldsEnabled NOTIFY formFieldsChanged)
    Q_PROPERTY(SearchModel *search READ search CONSTANT)

    // Annotations (see "Annotations" below)
    Q_PROPERTY(bool canAnnotate READ canAnnotate NOTIFY statusChanged)
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)
    Q_PROPERTY(bool canUndo READ canUndo NOTIFY historyChanged)
    Q_PROPERTY(bool canRedo READ canRedo NOTIFY historyChanged)
    Q_PROPERTY(QString undoName READ undoName NOTIFY historyChanged)
    Q_PROPERTY(QString redoName READ redoName NOTIFY historyChanged)
    /// There's something to save: changes made here, or a version kept after another app
    /// changed the file (differsFromDisk).
    Q_PROPERTY(bool modified READ isModified NOTIFY historyChanged)
    /// Changes made here since the file was read or saved.
    Q_PROPERTY(bool edited READ isEdited NOTIFY historyChanged)
    /// The version shown was kept (keepChanges()) after another app changed the file, so
    /// it isn't the one on disk even without changes made here.
    Q_PROPERTY(bool differsFromDisk READ differsFromDisk NOTIFY historyChanged)

public:
    enum Status { Null, Ready, NeedsPassword, Error };
    Q_ENUM(Status)

    explicit PdfDocument(QObject *parent = nullptr);
    ~PdfDocument() override;

    QUrl source() const { return m_source; }
    void setSource(const QUrl &source);

    Status status() const { return m_status; }
    QString errorString() const { return m_error; }
    int docId() const { return m_docId; }
    int layoutRevision() const { return m_layoutRevision; }
    bool changedOnDisk() const { return m_changedOnDisk; }
    bool autosave() const { return m_autosaveEnabled; }
    void setAutosave(bool autosave);
    bool autoReload() const { return m_autoReload; }
    void setAutoReload(bool autoReload);
    bool protectsSignatures() const { return m_protectsSignatures; }
    /// Whether the file holds a digital signature (a signature dictionary's /ByteRange).
    static bool isSignedFile(const QString &path);
    int pageCount() const;
    qreal maxPageWidth() const;
    /// The document's title, or its file name when it has none.
    QString title() const;
    /// The file name without its extension.
    QString fileName() const;
    QString filePath() const { return m_source.toLocalFile(); }
    bool isUntitled() const { return m_untitled; }
    /// Shows `pdf` (from MuDocument::pagesAsPdf) as an untitled document called `name`,
    /// unsaved until Save As gives it a file.
    bool openUntitled(const QByteArray &pdf, const QString &name);
    OutlineModel *outline() { return &m_outline; }
    bool hasFormFields() const { return m_hasFormFields; }
    bool formFieldsEnabled() const { return m_formFieldsEnabled; }
    void setFormFieldsEnabled(bool enabled);
    SearchModel *search() { return &m_search; }

    /// Page size in points, turned as the page is shown. `layoutRevision` is only there
    /// so that a binding calling this is re-evaluated when the pages change.
    Q_INVOKABLE QSizeF pageSize(int index, int layoutRevision = 0) const;
    /// What the document calls the page: its label ("iii", "A-1"), or its place counted
    /// from 1. `layoutRevision` as for pageSize.
    Q_INVOKABLE QString pageLabel(int index, int layoutRevision = 0) const;
    /// "Page iii (3 of 40)", or "Page 3 of 40" where the label is the place.
    Q_INVOKABLE QString pageDescription(int index, int layoutRevision = 0) const;
    /// The page someone typed: a label first, as printed on the page ("iv", "A-2", or "1"
    /// for the page numbered 1 after a roman preface), case aside; else a place from 1.
    /// -1 when it is neither.
    Q_INVOKABLE int pageForLabel(const QString &text) const;
    /// Unlocks a password-protected document. Returns false for a wrong password.
    Q_INVOKABLE bool unlock(const QString &password);

    /// The page's links: { x, y, width, height, uri, page, targetY } with page -1 for
    /// links out of the document and targetY -1 when the link names no point.
    Q_INVOKABLE QVariantList links(int page) const;
    /// What to show when hovering link `link` of `page`: { caption, uri } for web links;
    /// { caption, page, x, y, width, height (the region in points), displayWidth,
    /// displayHeight } for the rest. Empty if there's nothing to show.
    Q_INVOKABLE QVariantMap linkPreview(int page, int link);

    /// File and PDF properties for Document Info: a list of sections { title, rows }, each
    /// row { label, value }. Rows without a value are left out.
    Q_INVOKABLE QVariantList info() const;

    // ---- Annotations ----
    //
    // Pages and annotations use points from the page's top-left corner. Annotations are
    // identified by `id` within their page. Every change can be undone. With autosave, it
    // is saved to the file shortly after (and when the document closes).

    bool canAnnotate() const;
    /// Changes whenever a page's drawing changes. Page images add
    /// pageRevision(page) to their URL, which bindings re-read when this changes.
    int revision() const { return m_revision; }
    Q_INVOKABLE QString pageRevision(int page) const;

    /// The page's annotations, in drawing order: { id, kind ("highlight", "underline",
    /// "strikeout", "note", "ink", "area" or "other"), subtype (the PDF's name),
    /// x, y, width, height, lines: [rect], strokes: [[point]], color, lineWidth, opacity,
    /// filled, fillOpacity, contents, modified (a date, or undefined) }.
    Q_INVOKABLE QVariantList annotations(int page) const;
    /// Every page's annotations for the Annotations panel: [{ page, items }] for the pages
    /// that have any, items as annotations() gives them, top to bottom, each with `text`:
    /// the text a mark covers.
    Q_INVOKABLE QVariantList annotationList() const;

    /// Each returns the new annotation's id, or 0 if nothing was made. `kind` is
    /// "highlight", "underline" or "strikeout"; `lines` are rectangles, one per line.
    /// `opacity` is the annotation's, 0–1.
    Q_INVOKABLE int addMarkup(int page, const QString &kind, const QVariantList &lines, const QColor &color,
                              qreal opacity = 1);
    /// Insert Text: a caret at the nearer edge of the character at page point (x, y), for
    /// the text to insert (its contents). 0 when there's no text there.
    Q_INVOKABLE int insertText(int page, qreal x, qreal y, const QColor &color, qreal opacity = 1);
    /// Replace Text: a strikeout over `lines` and a caret at their end, as one mark (see
    /// MuDocument::replaceText). Returns the caret's id.
    Q_INVOKABLE int replaceText(int page, const QVariantList &lines, const QColor &color, qreal opacity = 1);
    Q_INVOKABLE int addNote(int page, QPointF centre, const QColor &color, const QString &text = {},
                            qreal opacity = 1);
    /// `strokes`: a list of lists of points.
    /// `dash`: "solid", "dashed" or "dotted".
    Q_INVOKABLE int addInk(int page, const QVariantList &strokes, const QColor &color, qreal lineWidth,
                           qreal opacity = 1, const QString &dash = {});
    /// A filled area is filled with `fillColor` (invalid: its colour) at `fillOpacity`;
    /// `opacity` is the outline's.
    Q_INVOKABLE int addArea(int page, QRectF rect, const QColor &color, qreal lineWidth, qreal opacity = 1,
                            bool filled = false, qreal fillOpacity = 0.5, const QString &dash = {},
                            const QColor &fillColor = {});
    /// A Line: a smooth curve through `points` (two or more), closed into a loop or not.
    /// `arrows`: "none", "end", "start" or "both" (an open Line only).
    Q_INVOKABLE int addLine(int page, const QVariantList &points, bool closed, const QColor &color, qreal lineWidth,
                            qreal opacity = 1, const QString &dash = {}, const QString &arrows = {});
    /// Redraws a Line through new points. `name` names the undo step ("Move Point"…).
    Q_INVOKABLE bool setLinePoints(int page, int id, const QVariantList &points, bool closed, const QString &name);
    /// An open Line's arrowheads: "none", "end", "start" or "both".
    Q_INVOKABLE bool setLineArrows(int page, int id, const QString &arrows);
    /// What a Line through `points` draws, as polylines: the curve, then its arrowheads.
    Q_INVOKABLE QVariantList lineStrokes(const QVariantList &points, bool closed, const QString &arrows,
                                         qreal lineWidth) const;
    /// The curve through `points` as a polyline to draw, and the middle of each of its
    /// spans (where a point can be pulled out to bend it): see Spline.h.
    Q_INVOKABLE QVariantList splineSamples(const QVariantList &points, bool closed) const;
    Q_INVOKABLE QVariantList splineMidpoints(const QVariantList &points, bool closed) const;

    /// Text boxes. A style is a map: family ("sans", "serif", "mono"), size, bold, italic,
    /// color, align ("left", "center", "right"), background (a colour, or none) and
    /// fontName (a font from another app, kept while the style stands for it).
    /// `width` 0: the box grows with its text.
    Q_INVOKABLE int addTextBox(int page, QPointF topLeft, qreal width, const QVariantMap &style, const QString &text);
    Q_INVOKABLE bool setTextBoxText(int page, int id, const QString &text);
    Q_INVOKABLE bool setTextBoxStyle(int page, int id, const QVariantMap &style);
    Q_INVOKABLE bool setTextBoxWidth(int page, int id, qreal left, qreal width);
    /// The size a text box needs for `text` (`width` 0: growing with it), in points.
    Q_INVOKABLE QSizeF textBoxSize(const QString &text, const QVariantMap &style, qreal width) const;
    /// A line's height and its baseline's distance from its top, in points; and where
    /// text sits in a box ({ side, top }); and `family`, the Qt font family it is drawn in.
    Q_INVOKABLE QVariantMap textMetrics(const QVariantMap &style) const;
    /// The installed font families text boxes can be in.
    Q_INVOKABLE QStringList fontFamilies() const;
    /// `color` as pages show it with `appearance` (see PageAppearance), for things drawn
    /// over a page: the text being typed in a text box.
    Q_INVOKABLE QColor shownColor(const QColor &color, const QString &appearance) const;
    /// Leaves a text box out of the page's drawing while it's typed in (id 0: none).
    Q_INVOKABLE void setHiddenFromDrawing(int page, int id);
    Q_INVOKABLE bool setAnnotationColor(int page, int id, const QColor &color);
    Q_INVOKABLE bool setAnnotationLineWidth(int page, int id, qreal lineWidth);
    Q_INVOKABLE bool setAnnotationOpacity(int page, int id, qreal opacity);
    Q_INVOKABLE bool setAnnotationDash(int page, int id, const QString &dash);
    /// Fills an area at `fillOpacity`, or takes the fill away. A new fill is `fillColor`
    /// (invalid: the area's colour); an existing one keeps its colour.
    Q_INVOKABLE bool setAreaFill(int page, int id, bool filled, qreal fillOpacity, const QColor &fillColor = {});
    /// A filled area's fill colour; invalid: the same as its outline.
    Q_INVOKABLE bool setAreaFillColor(int page, int id, const QColor &fillColor);
    Q_INVOKABLE bool setAnnotationContents(int page, int id, const QString &text);
    Q_INVOKABLE bool moveAnnotation(int page, int id, qreal dx, qreal dy);
    Q_INVOKABLE bool setAreaRect(int page, int id, QRectF rect);
    /// Changes the text that markup covers: `lines` as markupLines() gives them.
    Q_INVOKABLE bool setMarkupLines(int page, int id, const QVariantList &lines);
    /// Leaves an annotation out of the page's drawing, e.g. while a preview stands in for
    /// it during a drag. Within beginChanges(), so it is never saved hidden.
    Q_INVOKABLE bool setAnnotationHidden(int page, int id, bool hidden);
    Q_INVOKABLE bool removeAnnotation(int page, int id);

    /// The page's form fields: [{ id, type ("text", "checkbox", "radio", "combo", "list",
    /// "signature" or "button"), name, x, y, width, height, value, on, readOnly,
    /// multiline, maxLength, options, fontSize, align, signed }].
    Q_INVOKABLE QVariantList fields(int page) const;
    /// The page's blanks to write in (rows of underscores or dots, lines, empty boxes)
    /// not yet covered by a form field or a text box: [{ x, y, width, height, baseline,
    /// fontSize }] (see MuDocument::blanks). Fill & Sign offers a click on one to type there.
    Q_INVOKABLE QVariantList blanks(int page) const;
    /// Every fillable text field of the document in Tab order: [{ page, id }].
    Q_INVOKABLE QVariantList textFieldOrder() const;
    Q_INVOKABLE bool setFieldValue(int page, int id, const QString &value);
    Q_INVOKABLE bool toggleField(int page, int id);
    /// Places a stamp or signature from StampLibrary (`choice`, e.g. "standard:Approved",
    /// "mark:Check") filling `rect`, in `ink` if given and it can be recoloured. Returns
    /// its id, or 0.
    Q_INVOKABLE int addStamp(int page, QRectF rect, const QString &choice, const QColor &ink = QColor());
    Q_INVOKABLE bool setStampRect(int page, int id, QRectF rect);
    /// Redraws a recolourable stamp (see annotations(): "recolourable") in `color`.
    Q_INVOKABLE bool setStampColor(int page, int id, const QColor &color);

    /// The text between `from` and `to` on `page` (in reading order), as markup lines:
    /// one { x, y, width, height, direction } per line. Empty when there's no text between them.
    Q_INVOKABLE QVariantList markupLines(int page, QPointF from, QPointF to) const;
    /// Where the page's text starts and ends across the page: { left, right } in points.
    Q_INVOKABLE QVariantMap textEdges(int page) const;

    /// Text rectangles joined into one per line, trimmed so lines don't overlap.
    static QList<QRectF> joinLines(QList<QRectF> rects);
    /// The same for text on `page` of `document`, which may run up or down.
    static QList<QRectF> joinLines(const MuDocument &document, int page, const QList<QRectF> &rects);

    /// Changes between these two calls undo as one step called `name` (a drag, say).
    Q_INVOKABLE void beginChanges(const QString &name);
    Q_INVOKABLE void endChanges();

    bool canUndo() const;
    bool canRedo() const;
    QString undoName() const;
    QString redoName() const;
    bool isModified() const;
    bool isEdited() const;
    bool differsFromDisk() const { return m_differsFromDisk; }
    /// Whether the file on disk isn't the one last read, saved or kept here (checked now,
    /// without waiting for the file watcher). Before closing, so nothing is written over
    /// a version another app has just saved.
    Q_INVOKABLE bool fileChangedSinceRead() const;
    Q_INVOKABLE bool undo();
    Q_INVOKABLE bool redo();

    // ---- Pages ----

    /// Turns pages by `degrees` (±90), one undo step.
    Q_INVOKABLE bool rotatePages(const QVariantList &pages, int degrees);
    /// Removes pages, one undo step. The last page can't be removed.
    Q_INVOKABLE bool deletePages(const QVariantList &pages);
    /// Moves pages, in their order, before the page now at `destination` (pageCount for
    /// the end), one undo step. Returns their new indices (empty when nothing moved).
    Q_INVOKABLE QVariantList movePages(const QVariantList &pages, int destination);
    /// Inserts an empty page at `index`, the size of its neighbour, one undo step.
    Q_INVOKABLE bool insertBlankPage(int index);
    /// Copies the pages of the PDFs at `urls` to `index` (pageCount: a merge), one undo
    /// step: all of them, or for a single file the `pages` given (0-based). Returns how many
    /// were inserted; on failure 0, and the reason in lastError.
    Q_INVOKABLE int insertPages(const QList<QUrl> &urls, int index, const QVariantList &pages = {});
    /// Why the last insertPages() or pastePages() failed.
    Q_INVOKABLE QString lastError() const { return m_lastError; }
    /// The page count of the PDF at `url`: -1 when it can't be read, -2 when it's locked.
    Q_INVOKABLE static int pageCountOfFile(const QUrl &url);
    /// Pages typed as in a print dialog ("1–3, 7"; 1-based) as 0-based indices in that
    /// order; empty when the text isn't a list of pages within 1…`pageCount`.
    Q_INVOKABLE static QVariantList parsePageRange(const QString &text, int pageCount);
    /// Puts these pages, with their annotations, on the clipboard as a PDF.
    Q_INVOKABLE bool copyPages(const QVariantList &pages);
    /// Whether the clipboard has a PDF (copied pages) to paste.
    Q_INVOKABLE static bool canPastePages();
    /// Inserts the PDF on the clipboard at `index`, one undo step. Returns how many pages;
    /// on failure 0, and the reason in lastError.
    Q_INVOKABLE int pastePages(int index);

    // ---- The file ----

    /// Reads the file again, dropping unsaved changes and the undo history.
    Q_INVOKABLE bool reload();
    /// After the file changed on disk: keeps the version here, which counts as unsaved
    /// until save() writes it over the file's (autosave doesn't).
    Q_INVOKABLE void keepChanges();
    /// Saves now, also over a version changed on disk (the user asked). Returns false and
    /// emits saveFailed if the file can't be written.
    Q_INVOKABLE bool save();
    /// Saves to another file, which the document then belongs to (later saves go there).
    Q_INVOKABLE bool saveAs(const QUrl &url);
    /// Writes a copy to another file. The document stays with its own file, unsaved
    /// changes included.
    Q_INVOKABLE bool saveCopy(const QUrl &url);

    /// File ▸ Export Annotations: the annotations written to a new file, `format`
    /// "markdown" (a numbered list) or "pdf" (a proof: each page beside a margin where
    /// they're written out; see AnnotationExport.h). The document isn't changed.
    Q_INVOKABLE bool exportAnnotations(const QUrl &url, const QString &format);

    /// File ▸ Print, as chosen in the app's print dialog (PrintDialog.qml). `options`:
    /// printer (its name), copies, side (two-sided: "none", "long" or "short" edge),
    /// grayscale, paper (a paper name the printer lists), devMode (Windows: the driver's
    /// own settings, from Printers::driverSettings), cupsOptions (Linux: { PPD option:
    /// choice }, from Printers::driverOptions), pages (0-based; none for all),
    /// annotations, notesInMargin (the proof Export Annotations makes, of those pages). With file (a URL) it writes a PDF instead: a
    /// flattened copy of the pages (the annotations drawn in, the text kept as text), or
    /// the proof. Emits saveFailed, and is false, if it can't.
    Q_INVOKABLE bool print(const QVariantMap &options);

    /// The engine document, once it is ready (for C++ helpers like TextSelection).
    std::shared_ptr<MuDocument> engine() const { return m_status == Ready ? m_doc : nullptr; }

signals:
    void sourceChanged();
    void statusChanged();
    /// Pages were drawn differently: `page`, or every page when -1.
    void pagesChanged(int page);
    void revisionChanged();
    /// `page`'s annotations changed, or every page's when -1.
    void annotationsChanged(int page);
    void historyChanged();
    void layoutChanged();
    void changedOnDiskChanged();
    void autosaveChanged();
    void autoReloadChanged();
    void protectsSignaturesChanged();
    void formFieldsChanged();
    /// The file was read again after it changed on disk.
    void reloaded();
    void saveFailed(const QString &error);

private:
    void close();
    void setStatus(Status status, const QString &error = {});
    /// After an edit of `page` (-1: any page) that succeeded.
    void edited(int page);
    /// After a change that may have added, removed or turned pages.
    void pagesRearranged(bool force);
    /// What depends on the engine document, set up again (after opening or reloading).
    void engineReplaced();
    /// Saves if autosave may: not a signed file, nor over a version changed on disk (only
    /// Save writes over another app's version).
    void autosaveNow();
    bool canAutosave() const
    {
        return m_autosaveEnabled && !m_untitled && !m_protectsSignatures && !m_changedOnDisk && !m_differsFromDisk;
    }
    void setChangedOnDisk(bool changed);
    void setDiffersFromDisk(bool differs);
    void setProtectsSignatures(bool protects);
    /// Looks for form fields again (after opening, or a change of pages).
    void findFormFields();
    void watchFile();
    void checkFile();
    QPair<QDateTime, qint64> fileStamp() const;

    QUrl m_source;
    bool m_untitled = false;
    QString m_untitledName;
    Status m_status = Null;
    QString m_error;
    int m_docId = 0;
    std::shared_ptr<MuDocument> m_doc;
    OutlineModel m_outline;
    SearchModel m_search;
    std::unique_ptr<LinkPreviewer> m_previewer;
    int m_revision = 0;
    int m_openChanges = 0;
    QTimer m_autosave;
    mutable QHash<int, QVariantMap> m_textEdges;
    /// annotationList()'s pages, with the page revision they were read at.
    mutable QHash<int, QPair<QString, QVariantList>> m_annotationLists;
    int m_layoutRevision = 0;
    /// pageLabels() as of m_pageLabelsRevision.
    mutable QStringList m_pageLabels;
    mutable int m_pageLabelsRevision = -1;
    const QStringList &pageLabels() const;
    quint64 m_engineLayout = 0;
    QFileSystemWatcher m_watcher;
    QTimer m_fileCheck;
    int m_fileRetries = 0;
    /// The file as last read or written here.
    QPair<QDateTime, qint64> m_fileStamp;
    bool m_changedOnDisk = false;
    bool m_autosaveEnabled = false;
    bool m_autoReload = false;
    bool m_differsFromDisk = false;
    bool m_protectsSignatures = false;
    bool m_hasFormFields = false;
    bool m_formFieldsEnabled = false;
    QString m_lastError;
};
