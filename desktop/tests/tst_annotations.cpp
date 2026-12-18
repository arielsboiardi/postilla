// SPDX-License-Identifier: GPL-3.0-or-later
// Annotations in the engine: creating, editing, undo and redo, and saving; every file
// is reopened to check what was written.

#include "PdfDocument.h"
#include "Printing.h"
#include "SystemFonts.h"
#include "engine/MuDocument.h"
#include "engine/Spline.h"

#include <mupdf/fitz.h>
#include <mupdf/pdf.h>

#include <QFile>
#include <QImage>
#include <QPrinter>
#include <QRegularExpression>
#include <QTemporaryDir>
#include <QtTest>

namespace {

const QString kText = QStringLiteral(POSTILLA_TEST_DATA "/text.pdf");
// Two Lines as the Apple app saves them (made with PDFKit): an open one through (100, 192),
// (200, 92), (300, 172) and a closed one through (100, 492), (250, 472), (220, 342),
// (120, 372), in points from the top-left of a 612 × 792 page.
const QString kAppleLines = QStringLiteral(POSTILLA_TEST_DATA "/apple-lines.pdf");
// Lines with arrows as the Apple app saves them: a straight one (a Line annotation) from
// (100, 192) to (300, 152) with an arrow at its end, and a curve through (100, 392),
// (200, 492), (300, 412) with arrows at both (an Ink annotation, the heads drawn in).
const QString kAppleArrows = QStringLiteral(POSTILLA_TEST_DATA "/apple-arrows.pdf");
// As the Apple app saves opacity (PDFKit keeps it only in the drawing, so Postilla's keys
// carry it): an area filled red from (100, 128) to (300, 168), at 60% with its fill at
// 50% of that, a highlight at 40% from (100, 240) to (300, 260), and an area filled blue
// at 50% with no outline from (100, 300) to (300, 340).
const QString kAppleOpacity = QStringLiteral(POSTILLA_TEST_DATA "/apple-opacity.pdf");
// Six text boxes as the Apple app saves them (see make-fixtures.sh), their top-left
// corners at x = 100 and y = 100, 160, 300, 380, 440 and 500.
const QString kAppleTextBoxes = QStringLiteral(POSTILLA_TEST_DATA "/apple-textboxes.pdf");
// A form (see make-fixtures.sh): text fields "name" (on both pages), "address"
// (multiline), "zip" (at most 5 characters) and "id" (read-only), a checkbox "subscribe",
// radio buttons "size" (S, M, L), a combo box "country", a list "colour" and an empty
// signature field "signature".
const QString kForm = QStringLiteral(POSTILLA_TEST_DATA "/form.pdf");
// Blanks (see make-fixtures.sh). Page 1, in 12 pt Helvetica: "Name: " and 20 underscores on
// the baseline 92 points from the top, "Date: " and 10, "Place: " and 10 on the one 30
// points under it, underscores in words, and a turned blank. Page 2, in 10 pt: dots, lines
// drawn, a box, an underline and a rule across the page.
const QString kBlanks = QStringLiteral(POSTILLA_TEST_DATA "/blanks.pdf");
// Replace marks that are easy to read wrongly (see make-fixtures.sh), shared with the
// Apple app's tests.
const QString kReplaceEdgeCases = QStringLiteral(POSTILLA_TEST_DATA "/replace-edge-cases.pdf");
const QColor kYellow = QColor::fromRgbF(1, 0.82f, 0.10f);
const QColor kBlue = QColor::fromRgbF(0.20f, 0.52f, 0.98f);

// Line 1 of text.pdf: baseline 187 points from the top, starting 72 from the left.
const QRectF kLine1(72, 175, 200, 15);
const QRectF kLine2(72, 192, 150, 15);

bool near(qreal a, qreal b, qreal tolerance = 0.6) { return std::abs(a - b) <= tolerance; }

bool near(const QRectF &a, const QRectF &b, qreal tolerance = 0.6)
{
    return near(a.left(), b.left(), tolerance) && near(a.top(), b.top(), tolerance)
        && near(a.right(), b.right(), tolerance) && near(a.bottom(), b.bottom(), tolerance);
}

bool near(QPointF a, QPointF b, qreal tolerance = 0.05)
{
    return near(a.x(), b.x(), tolerance) && near(a.y(), b.y(), tolerance);
}

bool near(const QList<QPointF> &a, const QList<QPointF> &b, qreal tolerance = 0.05)
{
    if (a.size() != b.size())
        return false;
    for (int i = 0; i < a.size(); ++i)
        if (!near(a[i], b[i], tolerance))
            return false;
    return true;
}

/// What's stored for the first Ink annotation on the first page of a saved file, read
/// straight from the PDF: /Rect, the Line's points (relative to /Rect's corner, in PDF
/// space, y up) and its keys.
struct StoredLine
{
    fz_rect rect = fz_empty_rect;
    QList<QPointF> points;
    bool closed = false;
    bool absoluteLeft = false;
};

StoredLine storedLine(const QString &path)
{
    StoredLine result;
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *doc = nullptr;
    pdf_page *page = nullptr;
    std::vector<float> values(64);
    int count = 0;
    fz_var(doc);
    fz_var(page);
    fz_try(ctx)
    {
        doc = pdf_open_document(ctx, path.toUtf8().constData());
        page = pdf_load_page(ctx, doc, 0);
        for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
            if (pdf_annot_type(ctx, a) != PDF_ANNOT_INK)
                continue;
            pdf_obj *obj = pdf_annot_obj(ctx, a);
            result.rect = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
            pdf_obj *array = pdf_dict_gets(ctx, obj, "PostillaSpline");
            count = std::min(pdf_array_len(ctx, array), int(values.size()));
            for (int i = 0; i < count; ++i)
                values[std::size_t(i)] = pdf_array_get_real(ctx, array, i);
            result.closed = pdf_to_bool(ctx, pdf_dict_gets(ctx, obj, "PostillaSplineClosed"));
            result.absoluteLeft = pdf_dict_gets(ctx, obj, "PostillaSplineAbsolute") != nullptr;
            break;
        }
    }
    fz_always(ctx)
    {
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
        pdf_drop_document(ctx, doc);
    }
    fz_catch(ctx)
        count = 0;
    for (int i = 0; i + 1 < count; i += 2)
        result.points.append(QPointF(values[std::size_t(i)], values[std::size_t(i + 1)]));
    return result;
}

/// A Line's points as stored, in page points from the top-left of a page `height` tall.
QList<QPointF> fromStored(const StoredLine &line, qreal height)
{
    QList<QPointF> result;
    for (const QPointF &p : line.points)
        result.append(QPointF(line.rect.x0 + p.x(), height - (line.rect.y0 + p.y())));
    return result;
}

/// Opens `path` from a copy in memory, so it can be saved over: Windows doesn't let a file
/// that is open be replaced.
pdf_document *openToSaveOver(fz_context *ctx, const QString &path)
{
    fz_buffer *buffer = fz_read_file(ctx, path.toUtf8().constData());
    fz_stream *stream = nullptr;
    pdf_document *doc = nullptr;
    fz_var(stream);
    fz_try(ctx)
    {
        stream = fz_open_buffer(ctx, buffer);
        doc = pdf_open_document_with_stream(ctx, stream);
    }
    fz_always(ctx)
    {
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return doc;
}

/// Another app changes the first Ink annotation's drawing (and nothing else), as Acrobat
/// does when it reshapes one: every point of its stroke goes through `change`.
bool reshapeElsewhere(const QString &path, const std::function<QPointF(QPointF)> &change)
{
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *doc = nullptr;
    pdf_page *page = nullptr;
    std::vector<fz_point> points(4096);
    bool ok = false;
    fz_var(doc);
    fz_var(page);
    fz_var(ok);
    fz_try(ctx)
    {
        doc = openToSaveOver(ctx, path);
        page = pdf_load_page(ctx, doc, 0);
        fz_matrix ctm;
        pdf_page_transform(ctx, page, nullptr, &ctm);
        for (pdf_annot *a = pdf_first_annot(ctx, page); a && !ok; a = pdf_next_annot(ctx, a)) {
            if (pdf_annot_type(ctx, a) != PDF_ANNOT_INK)
                continue;
            int n = std::min(pdf_annot_ink_list_stroke_count(ctx, a, 0), int(points.size()));
            for (int k = 0; k < n; ++k) {
                const fz_point p = pdf_annot_ink_list_stroke_vertex(ctx, a, 0, k);
                const QPointF q = change(QPointF(p.x, p.y));
                points[std::size_t(k)] = fz_make_point(float(q.x()), float(q.y()));
            }
            pdf_set_annot_ink_list(ctx, a, 1, &n, points.data());
            ok = true;
        }
        pdf_update_page(ctx, page);
        pdf_save_document(ctx, doc, path.toUtf8().constData(), nullptr);
    }
    fz_always(ctx)
    {
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
        pdf_drop_document(ctx, doc);
    }
    fz_catch(ctx)
        ok = false;
    return ok;
}

/// What a Replace Text mark wrote, read straight from the file: the strikeout's /IRT
/// (the caret's object number), /RT and /IT, and the caret's /IT and /NM. `replacedBy` is
/// the private key earlier builds wrote; nothing should write it now.
struct StoredReplace
{
    int irt = 0;
    int caret = 0;
    QByteArray rt, strikeIntent, replacedBy, caretIntent, caretName;
};

StoredReplace storedReplace(const QString &path)
{
    StoredReplace result;
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *doc = nullptr;
    pdf_page *page = nullptr;
    char rt[64] = {}, strikeIntent[64] = {}, replacedBy[64] = {}, caretIntent[64] = {}, caretName[64] = {};
    fz_var(doc);
    fz_var(page);
    fz_try(ctx)
    {
        doc = pdf_open_document(ctx, path.toUtf8().constData());
        page = pdf_load_page(ctx, doc, 0);
        for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
            pdf_obj *obj = pdf_annot_obj(ctx, a);
            if (pdf_annot_type(ctx, a) == PDF_ANNOT_STRIKE_OUT) {
                result.irt = pdf_to_num(ctx, pdf_dict_get(ctx, obj, PDF_NAME(IRT)));
                fz_strlcpy(rt, pdf_to_name(ctx, pdf_dict_get(ctx, obj, PDF_NAME(RT))), sizeof rt);
                fz_strlcpy(strikeIntent, pdf_to_name(ctx, pdf_dict_get(ctx, obj, PDF_NAME(IT))), sizeof strikeIntent);
                fz_strlcpy(replacedBy, pdf_to_text_string(ctx, pdf_dict_gets(ctx, obj, "PostillaReplacedBy")),
                           sizeof replacedBy);
            } else if (pdf_annot_type(ctx, a) == PDF_ANNOT_CARET) {
                result.caret = pdf_to_num(ctx, obj);
                fz_strlcpy(caretIntent, pdf_to_name(ctx, pdf_dict_get(ctx, obj, PDF_NAME(IT))), sizeof caretIntent);
                fz_strlcpy(caretName, pdf_to_text_string(ctx, pdf_dict_get(ctx, obj, PDF_NAME(NM))), sizeof caretName);
            }
        }
    }
    fz_always(ctx)
    {
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
        pdf_drop_document(ctx, doc);
    }
    fz_catch(ctx)
        return {};
    result.rt = rt;
    result.strikeIntent = strikeIntent;
    result.replacedBy = replacedBy;
    result.caretIntent = caretIntent;
    result.caretName = caretName;
    return result;
}

bool near(const QColor &a, const QColor &b)
{
    return near(a.redF(), b.redF(), 0.01) && near(a.greenF(), b.greenF(), 0.01)
        && near(a.blueF(), b.blueF(), 0.01);
}

/// How many pixels in `rect` (points) differ from white, at 1 pixel per point.
int inked(const QImage &image, const QRectF &rect)
{
    int count = 0;
    const QRect r = rect.toAlignedRect().intersected(image.rect());
    for (int y = r.top(); y <= r.bottom(); ++y)
        for (int x = r.left(); x <= r.right(); ++x)
            if (image.pixel(x, y) != qRgb(255, 255, 255))
                ++count;
    return count;
}

} // namespace

class AnnotationsTest : public QObject
{
    Q_OBJECT

private slots:
    void init();

    void createsEachKind();
    void createsSquiggly();
    void insertsText();
    void replacesText();
    void readsReplaceFromOtherApps();
    void othersCaretsTakeOurSize();
    void caretPairsWithOneStrikeout();
    void readsReplaceEdgeCases();
    void documentMakesTextEdits();
    void savesAndReopens();
    void savedFileHasNoAuthor();
    void editsAnnotations();
    void undoesAndRedoes();
    void groupsChanges();
    void tracksModified();
    void undoesOneStepAfterSaving();
    void redrawsChangedPages();
    void lockedDocumentCantBeAnnotated();
    void drawsLines();
    void editsLines();
    void straightLinesAreLineAnnotations();
    void linesHaveArrows();
    void readsArrowsFromTheAppleApp();
    void readsLinesFromTheAppleApp();
    void linesFollowOtherApps();
    void fillsAndFades();
    void readsOpacityFromTheAppleApp();
    void fillsWithoutOutline();
    void undoesFilledAreas();
    void fillHasItsOwnColour();
    void flattenedCopyHasNoAnnotations();
    void readsTextBoxesFromTheAppleApp();
    void laysOutTextAsTheAppleApp();
    void createsTextBoxes();
    void editsTextBoxes();
    void keepsOtherAppsDrawingOfTextBoxes();
    void keepsOtherAppsFonts();
    void drawsInstalledFonts();
    void hidesTextBoxBeingTyped();
    void printsPagesWithAnnotations();
    void printsPagesWithoutAnnotations();

    // The document as QML sees it
    void documentSavesByItself();
    void documentSavesWhenClosed();
    void documentGroupsDrags();
    void documentJoinsTouchingMarks();
    void marksFollowTurnedText();
    void documentChangesMarkedText();
    void documentNamesDeletions();
    void documentRotatesPages();
    void documentDeletesPages();
    void documentMovesPages();
    void documentInsertsBlankPages();
    void documentInsertsPagesFromFiles();
    void documentCopiesAndPastesPages();
    void parsesPageRanges();
    void documentListsAnnotations();
    void documentReloadsChangedFile();
    void documentWaitsWhenBothChanged();
    void documentWithoutAutosaveWaitsForSave();
    void documentWithoutAutosaveAsksBeforeReloading();
    void signedDocumentIsNeverSavedByItself();
    void documentSavesAsAndCopies();
    void ignoredChangeCountsAsUnsaved();
    void closingDoesNotSaveOverNewerFile();
    void findsBlanks();
    void readsFormFields();
    void fillsFormFields();
    void togglesButtons();
    void addsStamps();
    void stampsKeepTheirPictureWhenMoved();

private:
    std::shared_ptr<MuDocument> openForm();
    std::shared_ptr<MuDocument> openCopy();
    std::shared_ptr<MuDocument> reopen();
    /// Each page's number in text.pdf, from its title ("Page N"); 0 for a page without one.
    static QList<int> titles(MuDocument &doc);

    QTemporaryDir m_dir;
    QString m_path;
};

void AnnotationsTest::init()
{
    // Each test works on its own copy: the fixtures are never written.
    QVERIFY(m_dir.isValid());
    m_path = m_dir.filePath(QStringLiteral("%1.pdf").arg(QTest::currentTestFunction()));
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kText, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
}

std::shared_ptr<MuDocument> AnnotationsTest::openCopy()
{
    QString error;
    auto doc = MuDocument::open(m_path, &error);
    if (!doc)
        qWarning() << error;
    return doc;
}

std::shared_ptr<MuDocument> AnnotationsTest::openForm()
{
    QFile::remove(m_path);
    if (!QFile::copy(kForm, m_path))
        return nullptr;
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    return openCopy();
}

std::shared_ptr<MuDocument> AnnotationsTest::reopen()
{
    return openCopy();
}

QList<int> AnnotationsTest::titles(MuDocument &doc)
{
    static const QRegularExpression title(QStringLiteral("^Page (\\d+)"));
    QList<int> result;
    for (int page = 0; page < doc.pageCount(); ++page) {
        const auto lines = doc.textLines(page);
        const auto match = lines.isEmpty() ? QRegularExpressionMatch() : title.match(lines.first().text);
        result.append(match.hasMatch() ? match.captured(1).toInt() : 0);
    }
    return result;
}

void AnnotationsTest::createsEachKind()
{
    auto doc = openCopy();
    QVERIFY(doc);
    QVERIFY(doc->canAnnotate());
    QVERIFY(doc->annotations(0).isEmpty());

    const int highlight = doc->addMarkup(0, MuDocument::AnnotationKind::Highlight, {kLine1, kLine2}, kYellow);
    const int underline = doc->addMarkup(0, MuDocument::AnnotationKind::Underline, {kLine1}, kBlue);
    const int strike = doc->addMarkup(0, MuDocument::AnnotationKind::StrikeOut, {kLine2}, Qt::red);
    const int note = doc->addNote(0, QPointF(400, 300), kYellow, QStringLiteral("A note"));
    const int ink = doc->addInk(0, {{QPointF(100, 400), QPointF(150, 420), QPointF(200, 400)}}, kBlue, 2);
    const int area = doc->addArea(0, QRectF(100, 500, 200, 100), Qt::red, 2);
    for (int id : {highlight, underline, strike, note, ink, area})
        QVERIFY(id > 0);

    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 6);
    QCOMPARE(list[0].kind, MuDocument::AnnotationKind::Highlight);
    QCOMPARE(list[0].subtype, QStringLiteral("Highlight"));
    QCOMPARE(list[0].lines.size(), 2);
    QVERIFY(near(list[0].lines[0], kLine1));
    QVERIFY(near(list[0].lines[1], kLine2));
    QVERIFY(near(list[0].color, kYellow));
    QCOMPARE(list[1].kind, MuDocument::AnnotationKind::Underline);
    QCOMPARE(list[2].kind, MuDocument::AnnotationKind::StrikeOut);

    QCOMPARE(list[3].kind, MuDocument::AnnotationKind::Note);
    QCOMPARE(list[3].contents, QStringLiteral("A note"));
    QVERIFY(near(list[3].rect, QRectF(390, 290, 20, 20)));

    QCOMPARE(list[4].kind, MuDocument::AnnotationKind::Ink);
    QCOMPARE(list[4].strokes.size(), 1);
    QCOMPARE(list[4].strokes[0].size(), 3);
    QVERIFY(near(list[4].strokes[0][1].x(), 150) && near(list[4].strokes[0][1].y(), 420));
    QVERIFY(near(list[4].width, 2));

    QCOMPARE(list[5].kind, MuDocument::AnnotationKind::Area);
    QVERIFY(near(list[5].rect, QRectF(99, 499, 202, 102)));
    QVERIFY(near(list[5].width, 2));
    QVERIFY(list[5].modified.isValid());

    // Other pages are untouched.
    QVERIFY(doc->annotations(1).isEmpty());

    // Saved and reopened, all six read back the same.
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    QCOMPARE(reopen()->annotations(0).size(), 6);
    // To check the file in other readers: POSTILLA_KEEP_SAVED=<path> keeps a copy.
    const QString keep = qEnvironmentVariable("POSTILLA_KEEP_SAVED");
    if (!keep.isEmpty()) {
        QFile::remove(keep);
        QVERIFY(QFile::copy(m_path, keep));
    }
    // Nothing is created from nothing.
    QCOMPARE(doc->addMarkup(0, MuDocument::AnnotationKind::Highlight, {}, kYellow), 0);
    QCOMPARE(doc->addInk(0, {{QPointF(1, 1)}}, kBlue, 2), 0);
    QCOMPARE(doc->addNote(99, QPointF(1, 1), kYellow), 0);
}

void AnnotationsTest::createsSquiggly()
{
    auto doc = openCopy();
    const int squiggly = doc->addMarkup(0, MuDocument::AnnotationKind::Squiggly, {kLine1}, kBlue);
    QVERIFY(squiggly > 0);
    auto list = doc->annotations(0);
    QCOMPARE(list.size(), 1);
    QCOMPARE(list[0].kind, MuDocument::AnnotationKind::Squiggly);
    QCOMPARE(list[0].subtype, QStringLiteral("Squiggly"));
    QVERIFY(near(list[0].lines.value(0), kLine1));
    QCOMPARE(doc->undoName(), QStringLiteral("Squiggly"));
    // MuPDF draws it: more ink along the bottom of the line than the text alone has.
    QString error;
    const QRectF bottom(2 * kLine1.left(), 2 * (kLine1.bottom() - 4), 2 * kLine1.width(), 12);
    QVERIFY(inked(doc->render(0, 2, &error), bottom) > inked(doc->render(0, 2, &error, false), bottom) + 40);

    QVERIFY(doc->save(m_path, &error));
    list = reopen()->annotations(0);
    QCOMPARE(list.size(), 1);
    QCOMPARE(list[0].kind, MuDocument::AnnotationKind::Squiggly);
}

void AnnotationsTest::insertsText()
{
    auto doc = openCopy();
    // Clicked in the left half of a character on line 1: before it.
    qreal x = 0;
    QRectF character;
    QVERIFY(doc->insertionPoint(0, QPointF(100, 183), &x, &character));
    QVERIFY(x >= character.left() - 0.01 && x <= character.right() + 0.01);
    QVERIFY(character.contains(QPointF(character.center().x(), 183)));
    QVERIFY(!doc->insertionPoint(0, QPointF(100, 700), &x, &character));

    const QRectF rect = MuDocument::caretRect(x, character);
    // Its point at about the baseline, the caret below it, as in the Apple app.
    QVERIFY(near(rect.center().x(), x, 0.01));
    QVERIFY(near(rect.top(), character.bottom() - character.height() * 0.22, 0.01));
    QVERIFY(near(rect.height(), std::max<qreal>(4, character.height() * 0.5), 0.01));

    const int caret = doc->addCaret(0, rect, Qt::red);
    QVERIFY(caret > 0);
    QCOMPARE(doc->undoName(), QStringLiteral("Insert Text"));
    QVERIFY(doc->setAnnotationContents(0, caret, QStringLiteral("new words")));
    auto list = doc->annotations(0);
    QCOMPARE(list.size(), 1);
    QCOMPARE(list[0].kind, MuDocument::AnnotationKind::Caret);
    QVERIFY(!list[0].replaces);
    QCOMPARE(list[0].partner, 0);
    QVERIFY(near(list[0].rect, rect, 0.6));
    // MuPDF draws it.
    QString error;
    const QRectF drawn(4 * rect.left(), 4 * rect.top(), 4 * rect.width(), 4 * rect.height());
    QVERIFY(inked(doc->render(0, 4, &error), drawn) > inked(doc->render(0, 4, &error, false), drawn) + 10);

    QVERIFY(doc->save(m_path, &error));
    list = reopen()->annotations(0);
    QCOMPARE(list.size(), 1);
    QCOMPARE(list[0].kind, MuDocument::AnnotationKind::Caret);
    QCOMPARE(list[0].contents, QStringLiteral("new words"));
    QVERIFY(!storedReplace(m_path).caretName.isEmpty());
    QVERIFY(storedReplace(m_path).caretIntent.isEmpty());
}

void AnnotationsTest::replacesText()
{
    auto doc = openCopy();
    const int caret = doc->replaceText(0, {kLine1, kLine2}, Qt::red, 0.8);
    QVERIFY(caret > 0);
    QCOMPARE(doc->undoName(), QStringLiteral("Replace Text"));
    auto list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    const auto strike = list[0].kind == MuDocument::AnnotationKind::StrikeOut ? list[0] : list[1];
    const auto mark = list[0].kind == MuDocument::AnnotationKind::Caret ? list[0] : list[1];
    QCOMPARE(strike.kind, MuDocument::AnnotationKind::StrikeOut);
    QCOMPARE(mark.kind, MuDocument::AnnotationKind::Caret);
    QCOMPARE(mark.id, caret);
    QCOMPARE(strike.lines.size(), 2);
    QVERIFY(mark.replaces);
    QCOMPARE(strike.partner, caret);
    QCOMPARE(mark.partner, strike.id);
    // At the end of the last line.
    QVERIFY(near(mark.rect.center().x(), kLine2.right(), 0.6));
    QVERIFY(near(mark.opacity, 0.8, 0.01));

    // Its range changed, the caret follows the strikeout's new end, undone with it.
    QRectF shorter = kLine1;
    shorter.setRight(kLine1.left() + kLine1.width() / 2);
    const auto caretRect = [&] {
        for (const auto &a : doc->annotations(0))
            if (a.id == caret)
                return a.rect;
        return QRectF();
    };
    QVERIFY(doc->setMarkupLines(0, strike.id, {shorter}));
    QVERIFY(caretRect().center().x() < kLine1.right() - 10);
    QVERIFY(caretRect().top() < kLine2.top());
    QVERIFY(doc->undo());
    QVERIFY(near(caretRect().center().x(), kLine2.right(), 0.6));

    // Written as Acrobat writes it, and as the Apple app can read it.
    QString error;
    QVERIFY(doc->setAnnotationContents(0, caret, QStringLiteral("better")));
    QVERIFY(doc->save(m_path, &error));
    const StoredReplace stored = storedReplace(m_path);
    QCOMPARE(stored.irt, stored.caret);
    QCOMPARE(stored.rt, QByteArray("Group"));
    QCOMPARE(stored.strikeIntent, QByteArray("StrikeOutTextEdit"));
    QCOMPARE(stored.caretIntent, QByteArray("Replace"));
    QVERIFY(!stored.caretName.isEmpty());
    QVERIFY(stored.replacedBy.isEmpty());

    // Reopened, still one mark; recoloured and deleted together, in one step each.
    doc = reopen();
    list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    QVERIFY(list[0].partner > 0 && list[1].partner > 0);
    QVERIFY(doc->setAnnotationColor(0, caret, kBlue));
    for (const auto &a : doc->annotations(0))
        QVERIFY(near(a.color, kBlue));
    QVERIFY(doc->setAnnotationOpacity(0, strike.id, 0.5));
    for (const auto &a : doc->annotations(0))
        QVERIFY(near(a.opacity, 0.5, 0.01));
    QVERIFY(doc->removeAnnotation(0, strike.id));
    QVERIFY(doc->annotations(0).isEmpty());
    QVERIFY(doc->undo());
    QCOMPARE(doc->annotations(0).size(), 2);
}

void AnnotationsTest::readsReplaceFromOtherApps()
{
    // A Replace mark as Acrobat or the Apple app writes it: only the standard keys link
    // the strikeout to its caret (/IRT, with /RT /Group).
    {
        auto doc = openCopy();
        doc->addMarkup(0, MuDocument::AnnotationKind::StrikeOut, {kLine1}, Qt::red);
        doc->addCaret(0, MuDocument::caretRect(kLine1.right(), kLine1), Qt::red);
        QString error;
        QVERIFY(doc->save(m_path, &error));
    }
    {
        fz_context *ctx = MuContext::forThisThread();
        pdf_document *pdf = nullptr;
        pdf_page *page = nullptr;
        bool ok = false;
        fz_var(pdf);
        fz_var(page);
        fz_var(ok);
        fz_try(ctx)
        {
            pdf = openToSaveOver(ctx, m_path);
            page = pdf_load_page(ctx, pdf, 0);
            pdf_annot *strike = nullptr, *caret = nullptr;
            for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a))
                (pdf_annot_type(ctx, a) == PDF_ANNOT_CARET ? caret : strike) = a;
            pdf_obj *s = pdf_annot_obj(ctx, strike);
            pdf_dict_put(ctx, s, PDF_NAME(IRT), pdf_annot_obj(ctx, caret));
            pdf_dict_put(ctx, s, PDF_NAME(RT), PDF_NAME(Group));
            pdf_save_document(ctx, pdf, m_path.toUtf8().constData(), nullptr);
            ok = true;
        }
        fz_always(ctx)
        {
            fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
            pdf_drop_document(ctx, pdf);
        }
        fz_catch(ctx)
            ok = false;
        QVERIFY(ok);
    }
    auto doc = reopen();
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    for (const auto &a : list) {
        QVERIFY(a.partner > 0);
        if (a.kind == MuDocument::AnnotationKind::Caret)
            QVERIFY(a.replaces);
    }
}

void AnnotationsTest::othersCaretsTakeOurSize()
{
    // Postilla's own caret, and one as another app makes it: far bigger than its line, its
    // point at the same place.
    const qreal x = kLine1.center().x();
    QRectF own;
    {
        auto doc = openCopy();
        doc->addCaret(0, MuDocument::caretRect(x, kLine1), Qt::red);
        own = doc->annotations(0).value(0).rect;
        QString error;
        QVERIFY(doc->save(m_path, &error));
    }
    {
        fz_context *ctx = MuContext::forThisThread();
        pdf_document *pdf = nullptr;
        pdf_page *page = nullptr;
        bool ok = false;
        fz_var(pdf);
        fz_var(page);
        fz_var(ok);
        fz_try(ctx)
        {
            pdf = openToSaveOver(ctx, m_path);
            page = pdf_load_page(ctx, pdf, 0);
            pdf_obj *caret = pdf_annot_obj(ctx, pdf_first_annot(ctx, page));
            pdf_obj *copy = pdf_copy_dict(ctx, caret);
            const fz_rect r = pdf_dict_get_rect(ctx, caret, PDF_NAME(Rect));
            const float mid = (r.x0 + r.x1) / 2;
            pdf_dict_put_rect(ctx, copy, PDF_NAME(Rect), fz_make_rect(mid - 11, r.y1 - 21, mid + 11, r.y1));
            // Its own drawing (the copied one, stretched): other apps always write one.
            pdf_dict_del(ctx, copy, PDF_NAME(NM));
            pdf_array_push_drop(ctx, pdf_dict_get(ctx, page->obj, PDF_NAME(Annots)),
                                pdf_add_object_drop(ctx, pdf, copy));
            pdf_save_document(ctx, pdf, m_path.toUtf8().constData(), nullptr);
            ok = true;
        }
        fz_always(ctx)
        {
            fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
            pdf_drop_document(ctx, pdf);
        }
        fz_catch(ctx)
            ok = false;
        QVERIFY(ok);
    }
    auto doc = reopen();
    QList<MuDocument::Annotation> list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    QVERIFY(list[1].rect.height() > 20);
    // Editing the page saves each caret as it's drawn: the other app's at Postilla's size,
    // where its point was; Postilla's own exactly as it was.
    QVERIFY(doc->setAnnotationContents(0, list[1].id, QStringLiteral("insert")));
    list = doc->annotations(0);
    const QRectF other = list[1].rect;
    QVERIFY2(qAbs(list[0].rect.left() - own.left()) < 0.01 && qAbs(list[0].rect.top() - own.top()) < 0.01
                 && qAbs(list[0].rect.width() - own.width()) < 0.01 && qAbs(list[0].rect.height() - own.height()) < 0.01,
             "Postilla's caret keeps its rect");
    QVERIFY(qAbs(other.width() / other.height() - 1.1) < 0.01);
    QVERIFY(qAbs(other.center().x() - own.center().x()) < 0.01);
    QVERIFY(qAbs(other.height() - own.height()) <= own.height() * 0.25);
    QVERIFY(qAbs(other.top() - own.top()) <= own.height() * 0.5);
}

void AnnotationsTest::caretPairsWithOneStrikeout()
{
    // Two strikeouts grouped with one caret (another app's file): the caret pairs with the
    // first; the second is an ordinary strikeout.
    {
        auto doc = openCopy();
        doc->addMarkup(0, MuDocument::AnnotationKind::StrikeOut, {kLine1}, Qt::red);
        doc->addMarkup(0, MuDocument::AnnotationKind::StrikeOut, {kLine1}, Qt::red);
        doc->addCaret(0, MuDocument::caretRect(kLine1.right(), kLine1), Qt::red);
        QString error;
        QVERIFY(doc->save(m_path, &error));
    }
    {
        fz_context *ctx = MuContext::forThisThread();
        pdf_document *pdf = nullptr;
        pdf_page *page = nullptr;
        bool ok = false;
        fz_var(pdf);
        fz_var(page);
        fz_var(ok);
        fz_try(ctx)
        {
            pdf = openToSaveOver(ctx, m_path);
            page = pdf_load_page(ctx, pdf, 0);
            pdf_annot *caret = nullptr;
            for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a))
                if (pdf_annot_type(ctx, a) == PDF_ANNOT_CARET)
                    caret = a;
            for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
                if (pdf_annot_type(ctx, a) != PDF_ANNOT_STRIKE_OUT)
                    continue;
                pdf_dict_put(ctx, pdf_annot_obj(ctx, a), PDF_NAME(IRT), pdf_annot_obj(ctx, caret));
                pdf_dict_put(ctx, pdf_annot_obj(ctx, a), PDF_NAME(RT), PDF_NAME(Group));
            }
            pdf_save_document(ctx, pdf, m_path.toUtf8().constData(), nullptr);
            ok = true;
        }
        fz_always(ctx)
        {
            fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
            pdf_drop_document(ctx, pdf);
        }
        fz_catch(ctx)
            ok = false;
        QVERIFY(ok);
    }
    auto doc = reopen();
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 3);
    QCOMPARE(list[0].partner, list[2].id);
    QCOMPARE(list[1].partner, 0);
    QCOMPARE(list[2].partner, list[0].id);
}

void AnnotationsTest::readsReplaceEdgeCases()
{
    QString error;
    auto doc = MuDocument::open(kReplaceEdgeCases, &error);
    QVERIFY2(doc, qPrintable(error));
    QCOMPARE(doc->pageCount(), 6);
    // Each page's marks by note, with their partner's note ("" for none).
    const QList<QMap<QString, QString>> expected = {
        {{"Strike A", "REPLACE ALPHA"}, {"REPLACE ALPHA", "Strike A"},
         {"Strike B", "REPLACE BETA"}, {"REPLACE BETA", "Strike B"}},
        {{"Strike C", "REPLACE CHARLIE"}, {"REPLACE CHARLIE", "Strike C"},
         {"Strike D", "REPLACE DELTA"}, {"REPLACE DELTA", "Strike D"}},
        {{"Strike E", "REPLACE ECHO"}, {"REPLACE ECHO", "Strike E"}},
        {{"Strike F", "REPLACE FOXTROT"}, {"REPLACE FOXTROT", "Strike F"}},
        {{"Strike G1", "REPLACE GOLF"}, {"Strike G2", ""}, {"REPLACE GOLF", "Strike G1"}},
        {{"ORPHAN INSERT", ""}, {"Ordinary strikeout", ""}, {"Wrong target type", ""},
         {"Cross-page target", ""}, {"Not a caret", ""}},
    };
    for (int page = 0; page < 6; ++page) {
        const auto list = doc->annotations(page);
        QMap<QString, QString> found;
        for (const auto &a : list) {
            QString partner;
            for (const auto &b : list)
                if (a.partner && b.id == a.partner)
                    partner = b.contents;
            found.insert(a.contents, partner);
        }
        QCOMPARE(found, expected[page]);
    }
}

void AnnotationsTest::documentMakesTextEdits()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const QVariantList lines = doc.markupLines(2, QPointF(72, 182), QPointF(600, 182));
    QVERIFY(!lines.isEmpty());
    QVERIFY(doc.addMarkup(2, QStringLiteral("squiggly"), lines, kBlue) > 0);
    QCOMPARE(doc.annotations(2).value(0).toMap()["kind"].toString(), QStringLiteral("squiggly"));
    QVERIFY(doc.removeAnnotation(2, doc.annotations(2).value(0).toMap()["id"].toInt()));

    const int caret = doc.replaceText(2, lines, Qt::red);
    QVERIFY(caret > 0);
    doc.setAnnotationContents(2, caret, QStringLiteral("Seite 3"));
    const int insert = doc.insertText(0, 100, 183, Qt::red);
    QVERIFY(insert > 0);
    QCOMPARE(doc.insertText(0, 100, 700, Qt::red), 0);

    // The Replace mark is listed once, as its caret, with the text it replaces.
    const QVariantList list = doc.annotationList();
    QCOMPARE(list.size(), 2);
    const QVariantList third = list[1].toMap()["items"].toList();
    QCOMPARE(third.size(), 1);
    const QVariantMap mark = third[0].toMap();
    QCOMPARE(mark["kind"].toString(), QStringLiteral("caret"));
    QVERIFY(mark["replaces"].toBool());
    QVERIFY(mark["text"].toString().contains(QStringLiteral("page 3")));
    QCOMPARE(mark["contents"].toString(), QStringLiteral("Seite 3"));
    const QVariantMap inserted = list[0].toMap()["items"].toList().value(0).toMap();
    QCOMPARE(inserted["kind"].toString(), QStringLiteral("caret"));
    QVERIFY(!inserted["replaces"].toBool());
}

void AnnotationsTest::savesAndReopens()
{
    {
        auto doc = openCopy();
        doc->addMarkup(0, MuDocument::AnnotationKind::Highlight, {kLine1}, kYellow);
        doc->addNote(1, QPointF(300, 300), kBlue, QStringLiteral("Ünïcode ✓ 注"));
        doc->addArea(1, QRectF(100, 500, 200, 100), Qt::red, 3);
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
        QVERIFY(!doc->isModified());
        // Still usable after saving.
        QVERIFY(doc->addMarkup(0, MuDocument::AnnotationKind::Underline, {kLine2}, kBlue) > 0);
    }
    auto doc = reopen();
    QVERIFY(doc);
    QCOMPARE(doc->pageCount(), 12);
    const auto first = doc->annotations(0);
    QCOMPARE(first.size(), 1);
    QVERIFY(near(first[0].lines.value(0), kLine1));
    QVERIFY(near(first[0].color, kYellow));
    const auto second = doc->annotations(1);
    QCOMPARE(second.size(), 2);
    QCOMPARE(second[0].contents, QStringLiteral("Ünïcode ✓ 注"));
    QVERIFY(near(second[1].width, 3));
    // The text is still there.
    QVERIFY(doc->hasTextAt(0, QPointF(80, 183)));
}

void AnnotationsTest::savedFileHasNoAuthor()
{
    auto doc = openCopy();
    doc->addMarkup(0, MuDocument::AnnotationKind::Highlight, {kLine1}, kYellow);
    doc->addNote(0, QPointF(300, 300), kBlue, QStringLiteral("x"));
    QString error;
    QVERIFY(doc->save(m_path, &error));
    QFile file(m_path);
    QVERIFY(file.open(QIODevice::ReadOnly));
    const QByteArray bytes = file.readAll();
    // Only what isn't compressed can be checked here; POSTILLA_KEEP_SAVED (above) gives a
    // file to check in other readers.
    QVERIFY(!bytes.contains("/T ("));
    QVERIFY(bytes.startsWith("%PDF-"));
}

void AnnotationsTest::editsAnnotations()
{
    auto doc = openCopy();
    const int area = doc->addArea(0, QRectF(100, 500, 200, 100), Qt::red, 2);
    const int ink = doc->addInk(0, {{QPointF(100, 400), QPointF(200, 400)}, {QPointF(100, 420), QPointF(200, 430)}}, kBlue, 2);
    const int note = doc->addNote(0, QPointF(400, 300), kYellow);

    QVERIFY(doc->setAnnotationColor(0, area, kBlue));
    QVERIFY(doc->setAnnotationWidth(0, area, 6));
    auto a = doc->annotations(0)[0];
    QVERIFY(near(a.color, kBlue));
    QVERIFY(near(a.width, 6));
    // The line stays centred on the same box.
    QVERIFY(near(a.rect, QRectF(97, 497, 206, 106)));

    QVERIFY(doc->setAreaRect(0, area, QRectF(50, 50, 100, 80)));
    QVERIFY(near(doc->annotations(0)[0].rect, QRectF(47, 47, 106, 86)));

    QVERIFY(doc->moveAnnotation(0, ink, QPointF(10, -20)));
    const auto moved = doc->annotations(0)[1];
    QCOMPARE(moved.strokes.size(), 2);
    QVERIFY(near(moved.strokes[0][0].x(), 110) && near(moved.strokes[0][0].y(), 380));
    QVERIFY(near(moved.strokes[1][1].x(), 210) && near(moved.strokes[1][1].y(), 410));

    QVERIFY(doc->moveAnnotation(0, note, QPointF(-100, 0)));
    QVERIFY(near(doc->annotations(0)[2].rect, QRectF(290, 290, 20, 20)));
    QVERIFY(doc->setAnnotationContents(0, note, QStringLiteral("Edited")));
    QCOMPARE(doc->annotations(0)[2].contents, QStringLiteral("Edited"));

    QVERIFY(doc->removeAnnotation(0, ink));
    QCOMPARE(doc->annotations(0).size(), 2);
    QVERIFY(!doc->removeAnnotation(0, ink));
    QVERIFY(!doc->setAnnotationColor(1, area, kBlue)); // wrong page
}

void AnnotationsTest::drawsLines()
{
    auto doc = openCopy();
    const QList<QPointF> open{QPointF(100, 200), QPointF(200, 100), QPointF(300, 180)};
    const QList<QPointF> loop{QPointF(100, 500), QPointF(250, 480), QPointF(220, 350), QPointF(120, 380)};
    const int first = doc->addLine(0, open, false, kBlue, 2);
    const int second = doc->addLine(1, loop, true, kBlue, 2);
    QVERIFY(first > 0 && second > 0);

    auto line = doc->annotations(0).value(0);
    QCOMPARE(line.kind, MuDocument::AnnotationKind::Ink);
    QVERIFY(near(line.linePoints, open));
    QVERIFY(!line.lineClosed);
    // The drawing is the curve, finely sampled, so any reader shows it.
    QVERIFY(near(line.strokes.value(0), Spline::samples(open), 0.01));

    auto closed = doc->annotations(1).value(0);
    QVERIFY(near(closed.linePoints, loop));
    QVERIFY(closed.lineClosed);
    QVERIFY(near(closed.strokes.value(0).first(), closed.strokes.value(0).last(), 0.01));

    // A loop needs three points; two make an open line.
    const int two = doc->addLine(0, {QPointF(50, 50), QPointF(80, 60)}, true, kBlue, 2);
    QVERIFY(!doc->annotations(0).value(1).lineClosed);
    QVERIFY(two > 0);
    QCOMPARE(doc->addLine(0, {QPointF(50, 50)}, false, kBlue, 2), 0);

    // Saved as the Apple app keeps them: relative to the corner of /Rect, in PDF space.
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    const StoredLine stored = storedLine(m_path);
    QVERIFY(!stored.absoluteLeft);
    QVERIFY(!stored.closed);
    QVERIFY(near(fromStored(stored, 792), open, 0.01));
    // To check the file in the Apple app: POSTILLA_KEEP_SAVED_LINES=<path> keeps a copy.
    const QString keep = qEnvironmentVariable("POSTILLA_KEEP_SAVED_LINES");
    if (!keep.isEmpty()) {
        QFile::remove(keep);
        QVERIFY(QFile::copy(m_path, keep));
    }
    auto reopened = reopen();
    QVERIFY(near(reopened->annotations(0).value(0).linePoints, open, 0.01));
    QVERIFY(reopened->annotations(1).value(0).lineClosed);
}

/// The subtype of annotation `id` on the first page of a saved file, and its /LE names.
/// The normal appearance stream of object `id` in the file at `path`.
QByteArray storedAppearance(const QString &path, int id)
{
    QByteArray result;
    fz_context *ctx = fz_new_context(nullptr, nullptr, FZ_STORE_DEFAULT);
    pdf_document *doc = nullptr;
    fz_buffer *buffer = nullptr;
    fz_try(ctx)
    {
        doc = pdf_open_document(ctx, path.toUtf8().constData());
        pdf_obj *obj = pdf_load_object(ctx, doc, id);
        buffer = pdf_load_stream(ctx, pdf_dict_getp(ctx, obj, "AP/N"));
        unsigned char *data = nullptr;
        const size_t size = fz_buffer_storage(ctx, buffer, &data);
        result = QByteArray(reinterpret_cast<const char *>(data), qsizetype(size));
        pdf_drop_obj(ctx, obj);
    }
    fz_always(ctx)
    {
        fz_drop_buffer(ctx, buffer);
        pdf_drop_document(ctx, doc);
    }
    fz_catch(ctx)
        result = {};
    fz_drop_context(ctx);
    return result;
}

QPair<QString, QStringList> storedSubtype(const QString &path, int id)
{
    QPair<QString, QStringList> result;
    fz_context *ctx = fz_new_context(nullptr, nullptr, FZ_STORE_DEFAULT);
    pdf_document *doc = nullptr;
    fz_try(ctx)
    {
        doc = pdf_open_document(ctx, path.toUtf8().constData());
        pdf_obj *obj = pdf_load_object(ctx, doc, id);
        result.first = QString::fromUtf8(pdf_to_name(ctx, pdf_dict_get(ctx, obj, PDF_NAME(Subtype))));
        pdf_obj *le = pdf_dict_get(ctx, obj, PDF_NAME(LE));
        for (int i = 0; i < pdf_array_len(ctx, le); ++i)
            result.second.append(QString::fromUtf8(pdf_to_name(ctx, pdf_array_get(ctx, le, i))));
        pdf_drop_obj(ctx, obj);
    }
    fz_always(ctx)
        pdf_drop_document(ctx, doc);
    fz_catch(ctx)
        result = {};
    fz_drop_context(ctx);
    return result;
}

void AnnotationsTest::straightLinesAreLineAnnotations()
{
    auto doc = openCopy();
    const QList<QPointF> points{QPointF(100, 200), QPointF(300, 240)};
    const int id = doc->addLine(0, points, false, kBlue, 2);
    auto line = doc->annotations(0).value(0);
    QCOMPARE(line.subtype, QStringLiteral("Line"));
    QCOMPARE(line.kind, MuDocument::AnnotationKind::Ink);
    QVERIFY(near(line.linePoints, points));
    QVERIFY(near(line.strokes.value(0), points));

    // A third point makes it a curve, the same annotation; taking it away, straight again.
    const QList<QPointF> bent{QPointF(100, 200), QPointF(200, 120), QPointF(300, 240)};
    QVERIFY(doc->setLinePoints(0, id, bent, false, "Add Point"));
    line = doc->annotations(0).value(0);
    QCOMPARE(line.id, id);
    QCOMPARE(line.subtype, QStringLiteral("Ink"));
    QVERIFY(near(line.linePoints, bent));
    QVERIFY(doc->undo());
    line = doc->annotations(0).value(0);
    QCOMPARE(line.subtype, QStringLiteral("Line"));
    QVERIFY(near(line.linePoints, points));
    QVERIFY(doc->redo());
    QVERIFY(doc->setLinePoints(0, id, points, false, "Remove Point"));
    QCOMPARE(doc->annotations(0).value(0).subtype, QStringLiteral("Line"));

    // Moved, both ends with it.
    QVERIFY(doc->moveAnnotation(0, id, QPointF(10, -20)));
    QVERIFY(near(doc->annotations(0).value(0).linePoints, {QPointF(110, 180), QPointF(310, 220)}));

    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    QCOMPARE(storedSubtype(m_path, id).first, QStringLiteral("Line"));
    auto reopened = MuDocument::open(m_path, &error);
    QVERIFY2(reopened, qPrintable(error));
    QVERIFY(near(reopened->annotations(0).value(0).linePoints, {QPointF(110, 180), QPointF(310, 220)}, 0.01));
}

void AnnotationsTest::linesHaveArrows()
{
    auto doc = openCopy();
    // Straight: the arrows are its line endings.
    const QList<QPointF> points{QPointF(100, 200), QPointF(300, 200)};
    const int id = doc->addLine(0, points, false, kBlue, 2, 1, MuDocument::LineDash::Solid, false, true);
    auto line = doc->annotations(0).value(0);
    QVERIFY(!line.startArrow);
    QVERIFY(line.endArrow);

    // A curve keeps them, drawn in: the curve, then one stroke per arrowhead.
    const QList<QPointF> bent{QPointF(100, 200), QPointF(200, 120), QPointF(300, 200)};
    QVERIFY(doc->setLinePoints(0, id, bent, false, "Add Point"));
    line = doc->annotations(0).value(0);
    QVERIFY(line.endArrow && !line.startArrow);
    QCOMPARE(line.strokes.size(), 2);
    QCOMPARE(line.strokes[1].size(), 3);
    QVERIFY(near(line.strokes[1][1], QPointF(300, 200), 0.01)); // the tip, on the end point

    QVERIFY(doc->setLineArrows(0, id, true, true));
    line = doc->annotations(0).value(0);
    QVERIFY(line.startArrow && line.endArrow);
    QCOMPARE(line.strokes.size(), 3);
    QCOMPARE(doc->undoName(), QStringLiteral("Change Arrows"));

    // Wider: bigger arrowheads, still there.
    const qreal before = std::hypot(line.strokes[2][0].x() - line.strokes[2][1].x(),
                                    line.strokes[2][0].y() - line.strokes[2][1].y());
    QVERIFY(doc->setAnnotationWidth(0, id, 6));
    line = doc->annotations(0).value(0);
    QCOMPARE(line.strokes.size(), 3);
    QVERIFY(std::hypot(line.strokes[2][0].x() - line.strokes[2][1].x(),
                       line.strokes[2][0].y() - line.strokes[2][1].y()) > before * 2);

    // Straight again: both ends become line endings.
    QVERIFY(doc->setLinePoints(0, id, points, false, "Remove Point"));
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    const auto stored = storedSubtype(m_path, id);
    QCOMPARE(stored.first, QStringLiteral("Line"));
    QCOMPARE(stored.second, QStringList({QStringLiteral("OpenArrow"), QStringLiteral("OpenArrow")}));
    // Drawn at the curve's (and PDFKit's) size, not MuPDF's three times bigger: at 6 pt the
    // end's wings reach back 18 pt, to x = 282, and 9 pt to each side.
    const QByteArray drawn = storedAppearance(m_path, id);
    QVERIFY2(drawn.startsWith("%Postilla line arrows\n"), drawn.constData());
    QVERIFY2(drawn.contains("\n282 ") && drawn.contains(" 300 "), drawn.constData());

    // Only a solid line has arrows: dashed, it loses them, in one step that undo takes back.
    QVERIFY(doc->setAnnotationDash(0, id, MuDocument::LineDash::Dashed));
    line = doc->annotations(0).value(0);
    QVERIFY(!line.startArrow && !line.endArrow);
    QCOMPARE(line.dash, MuDocument::LineDash::Dashed);
    QVERIFY(doc->undo());
    line = doc->annotations(0).value(0);
    QVERIFY(line.startArrow && line.endArrow);
    QCOMPARE(line.dash, MuDocument::LineDash::Solid);

    // No arrows on a loop.
    const int loop = doc->addLine(0, {QPointF(50, 50), QPointF(90, 60), QPointF(70, 90)}, true, kBlue, 2, 1,
                                  MuDocument::LineDash::Solid, true, true);
    for (const auto &a : doc->annotations(0)) {
        if (a.id == loop) {
            QVERIFY(!a.startArrow && !a.endArrow);
            QCOMPARE(a.strokes.size(), 1);
        }
    }
}

void AnnotationsTest::readsArrowsFromTheAppleApp()
{
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleArrows, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    const auto &straight = list[0];
    QCOMPARE(straight.subtype, QStringLiteral("Line"));
    QVERIFY(near(straight.linePoints, {QPointF(100, 192), QPointF(300, 152)}, 0.01));
    QVERIFY(!straight.startArrow && straight.endArrow);
    const auto &curve = list[1];
    QCOMPARE(curve.subtype, QStringLiteral("Ink"));
    QVERIFY(near(curve.linePoints, {QPointF(100, 392), QPointF(200, 492), QPointF(300, 412)}, 0.01));
    QVERIFY(curve.startArrow && curve.endArrow);
    QCOMPARE(curve.strokes.size(), 3);

    // Edited here, the Apple app's arrows stay: the straight one bent, the curve straightened.
    QVERIFY(doc->setLinePoints(0, straight.id, {QPointF(100, 192), QPointF(200, 100), QPointF(300, 152)}, false));
    QVERIFY(doc->setLinePoints(0, curve.id, {QPointF(100, 392), QPointF(300, 412)}, false));
    const auto edited = doc->annotations(0);
    QCOMPARE(edited[0].subtype, QStringLiteral("Ink"));
    QVERIFY(!edited[0].startArrow && edited[0].endArrow);
    QCOMPARE(edited[0].strokes.size(), 2);
    QCOMPARE(edited[1].subtype, QStringLiteral("Line"));
    QVERIFY(edited[1].startArrow && edited[1].endArrow);
}

void AnnotationsTest::editsLines()
{
    auto doc = openCopy();
    const QList<QPointF> points{QPointF(100, 200), QPointF(300, 200)};
    const int id = doc->addLine(0, points, false, kBlue, 2);

    // Bent: a point added in the middle and pulled up.
    const QList<QPointF> bent{QPointF(100, 200), QPointF(200, 120), QPointF(300, 200)};
    QVERIFY(doc->setLinePoints(0, id, bent, false, "Add Point"));
    QVERIFY(near(doc->annotations(0)[0].linePoints, bent));
    QCOMPARE(doc->undoName(), QStringLiteral("Add Point"));
    QVERIFY(doc->undo());
    QVERIFY(near(doc->annotations(0)[0].linePoints, points));
    QVERIFY(doc->redo());
    QVERIFY(near(doc->annotations(0)[0].linePoints, bent));

    // A thicker line: /Rect grows, the points stay where they are.
    QVERIFY(doc->setAnnotationWidth(0, id, 8));
    QVERIFY(near(doc->annotations(0)[0].linePoints, bent));
    // Moved with the drawing.
    QVERIFY(doc->moveAnnotation(0, id, QPointF(10, -20)));
    QList<QPointF> moved;
    for (const QPointF &p : bent)
        moved.append(p + QPointF(10, -20));
    QVERIFY(near(doc->annotations(0)[0].linePoints, moved));
    QVERIFY(near(doc->annotations(0)[0].strokes[0], Spline::samples(moved), 0.01));

    // Closed into a loop, then a point taken out (three left).
    QList<QPointF> loop = moved;
    loop.append(QPointF(200, 300));
    QVERIFY(doc->setLinePoints(0, id, loop, true));
    QVERIFY(doc->annotations(0)[0].lineClosed);
    loop.removeAt(1);
    QVERIFY(doc->setLinePoints(0, id, loop, true, "Remove Point"));
    QVERIFY(doc->annotations(0)[0].lineClosed);
    QCOMPARE(doc->annotations(0)[0].linePoints.size(), 3);

    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    const StoredLine stored = storedLine(m_path);
    QVERIFY(!stored.absoluteLeft);
    QVERIFY(stored.closed);
    QVERIFY(near(fromStored(stored, 792), loop, 0.01));
}

void AnnotationsTest::readsLinesFromTheAppleApp()
{
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleLines, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 2);
    QVERIFY(near(list[0].linePoints, {QPointF(100, 192), QPointF(200, 92), QPointF(300, 172)}, 0.01));
    QVERIFY(!list[0].lineClosed);
    QVERIFY(near(list[1].linePoints, {QPointF(100, 492), QPointF(250, 472), QPointF(220, 342), QPointF(120, 372)}, 0.01));
    QVERIFY(list[1].lineClosed);

    // Edited here, it stays a Line the Apple app can read: the first point moved.
    QList<QPointF> points = list[0].linePoints;
    points[0] = QPointF(80, 250);
    QVERIFY(doc->setLinePoints(0, list[0].id, points, false));
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    QVERIFY(near(fromStored(storedLine(m_path), 792), points, 0.01));
}

void AnnotationsTest::linesFollowOtherApps()
{
    const QList<QPointF> points{QPointF(100, 200), QPointF(200, 120), QPointF(300, 200)};
    {
        auto doc = openCopy();
        doc->addLine(0, points, false, kBlue, 2);
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    }
    // Another app stretches the drawing sideways (from x = 100) and knows nothing of the
    // points. They follow it.
    QVERIFY(reshapeElsewhere(m_path, [](QPointF p) { return QPointF(100 + (p.x() - 100) * 1.5, p.y()); }));
    auto doc = reopen();
    const auto line = doc->annotations(0).value(0);
    QVERIFY(near(line.linePoints, {QPointF(100, 200), QPointF(250, 120), QPointF(400, 200)}, 0.05));
    // Edited here from there, the line keeps the new shape.
    QList<QPointF> edited = line.linePoints;
    edited[1] = QPointF(250, 100);
    QVERIFY(doc->setLinePoints(0, line.id, edited, false));
    QVERIFY(near(doc->annotations(0)[0].linePoints, edited));
}

/// The annotation with `id` among `list`.
MuDocument::Annotation byId(const QList<MuDocument::Annotation> &list, int id)
{
    for (const MuDocument::Annotation &a : list)
        if (a.id == id)
            return a;
    return {};
}

void AnnotationsTest::fillsAndFades()
{
    // Above the text, below the title box: white.
    const QRectF box(100, 128, 200, 40);
    const QColor red = QColor::fromRgbF(0.92f, 0.22f, 0.20f);
    auto doc = openCopy();
    const int area = doc->addArea(0, box, red, 2, 1, true, 0.5);
    const int mark = doc->addMarkup(0, MuDocument::AnnotationKind::Highlight, {kLine1}, kYellow, 0.4);
    QVERIFY(area && mark);

    // The fill is see-through, the outline isn't.
    QString error;
    QImage image = doc->render(0, 1, &error);
    QVERIFY(near(image.pixelColor(200, 148).greenF(), 0.22 + 0.78 * 0.5, 0.05));
    QVERIFY(near(image.pixelColor(200, 128).greenF(), 0.22, 0.05));

    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    doc = reopen();
    MuDocument::Annotation a = byId(doc->annotations(0), area);
    QVERIFY(a.filled);
    QVERIFY(near(a.fillOpacity, 0.5, 0.01));
    QVERIFY(near(a.opacity, 1, 0.01));
    QVERIFY(near(byId(doc->annotations(0), mark).opacity, 0.4, 0.01));
    image = doc->render(0, 1, &error);
    QVERIFY(near(image.pixelColor(200, 148).greenF(), 0.22 + 0.78 * 0.5, 0.05));

    // A fainter outline: the fill keeps its own opacity.
    QVERIFY(doc->setAnnotationOpacity(0, area, 0.5));
    image = doc->render(0, 1, &error);
    const qreal fill = 0.22 + 0.78 * 0.5;
    QVERIFY(near(image.pixelColor(200, 148).greenF(), fill, 0.05));
    QVERIFY(near(image.pixelColor(200, 128).greenF(), 0.5 * fill + 0.5 * 0.22, 0.05));

    // No fill: white inside.
    QVERIFY(doc->setAreaFill(0, area, false, 0.5));
    QVERIFY(!byId(doc->annotations(0), area).filled);
    QCOMPARE(inked(doc->render(0, 1, &error), QRectF(110, 138, 180, 20)), 0);

    // Filled again, in a new colour: the fill follows it.
    QVERIFY(doc->setAreaFill(0, area, true, 1));
    QVERIFY(doc->setAnnotationOpacity(0, area, 1));
    QVERIFY(doc->setAnnotationColor(0, area, kBlue));
    const QColor inside = doc->render(0, 1, &error).pixelColor(200, 148);
    QVERIFY(near(inside.blueF(), 0.98, 0.05) && near(inside.redF(), 0.20, 0.05));

    // Undone back to the fill at 50%.
    for (int i = 0; i < 4; ++i)
        QVERIFY(doc->undo());
    a = byId(doc->annotations(0), area);
    QVERIFY(a.filled && near(a.fillOpacity, 0.5, 0.01));
}

void AnnotationsTest::readsOpacityFromTheAppleApp()
{
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleOpacity, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 3);
    const MuDocument::Annotation area = list[0];
    const MuDocument::Annotation mark = list[1];
    const MuDocument::Annotation fillOnly = list[2];
    QCOMPARE(area.kind, MuDocument::AnnotationKind::Area);
    QCOMPARE(fillOnly.kind, MuDocument::AnnotationKind::Area);
    QVERIFY(fillOnly.filled);
    QCOMPARE(fillOnly.width, 0.0);
    QVERIFY(near(fillOnly.rect, QRectF(100, 300, 200, 40)));
    QVERIFY(area.filled);
    QVERIFY(near(area.opacity, 0.6, 0.01));
    QVERIFY(near(area.fillOpacity, 0.5, 0.01));
    QVERIFY(near(mark.opacity, 0.4, 0.01));

    // Moved here, it's redrawn here and stays as see-through: fill at 50% of red.
    QVERIFY(doc->moveAnnotation(0, area.id, QPointF(0, 10)));
    QString error;
    QImage image = doc->render(0, 1, &error);
    QVERIFY(near(image.pixelColor(200, 158).greenF(), 0.5, 0.05));
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    doc = reopen();
    QVERIFY(near(byId(doc->annotations(0), area.id).opacity, 0.6, 0.01));

    // The area with no outline, moved here: still no outline (its edge is the fill's
    // 50% blue, not a line), and still where it was put.
    QVERIFY(doc->moveAnnotation(0, fillOnly.id, QPointF(0, 10)));
    image = doc->render(0, 1, &error);
    QVERIFY(near(image.pixelColor(200, 330).redF(), 0.5, 0.05));
    QVERIFY(near(image.pixelColor(200, 310).redF(), 0.5, 0.06));
    QVERIFY(near(image.pixelColor(200, 308).redF(), 1, 0.02));
    const MuDocument::Annotation moved = byId(doc->annotations(0), fillOnly.id);
    QCOMPARE(moved.width, 0.0);
    QVERIFY(near(moved.rect, QRectF(100, 310, 200, 40)));
}

void AnnotationsTest::fillsWithoutOutline()
{
    auto doc = openCopy();
    const QRectF box(100, 128, 200, 40);
    const int area = doc->addArea(0, box, kBlue, 0, 1, true, 0.5);
    QVERIFY(area);
    QCOMPARE(byId(doc->annotations(0), area).width, 0.0);
    QString error;
    QImage image = doc->render(0, 1, &error);
    // Just inside the edge: the fill, no line.
    QVERIFY(near(image.pixelColor(200, 128).redF(), 0.6, 0.06));
    QVERIFY(near(image.pixelColor(200, 126).redF(), 1, 0.02));
    // The outline back: a line.
    QVERIFY(doc->setAnnotationWidth(0, area, 2));
    QVERIFY(near(doc->render(0, 1, &error).pixelColor(200, 128).redF(), 0.2, 0.06));
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    doc = reopen();
    QCOMPARE(byId(doc->annotations(0), area).width, 2.0);
}

void AnnotationsTest::undoesFilledAreas()
{
    // Filled areas, drawn in between, are undone one by one.
    auto doc = openCopy();
    const int before = doc->annotations(0).size();
    QString error;
    QVERIFY(doc->addArea(0, QRectF(100, 300, 100, 60), kBlue, 2, 1, true, 0.5));
    doc->render(0, 1, &error);
    doc->annotations(0);
    QVERIFY(doc->addArea(0, QRectF(300, 100, 40, 40), kBlue, 0, 1, true, 0.5));
    doc->render(0, 1, &error);
    QCOMPARE(doc->annotations(0).size(), before + 2);
    QVERIFY(doc->undo());
    QCOMPARE(doc->annotations(0).size(), before + 1);
    QVERIFY(doc->undo());
    QCOMPARE(doc->annotations(0).size(), before);
}

void AnnotationsTest::fillHasItsOwnColour()
{
    auto doc = openCopy();
    const QColor red(Qt::red), green(Qt::green);
    // Drawn with a blue fill under a red outline.
    const int id = doc->addArea(0, QRectF(100, 300, 100, 60), red, 2, 1, true, 0.5, MuDocument::LineDash::Solid, kBlue);
    QVERIFY(id);
    auto area = [&] {
        for (const auto &a : doc->annotations(0))
            if (a.id == id)
                return a;
        return MuDocument::Annotation{};
    };
    QVERIFY(near(area().color, red));
    QVERIFY(near(area().fillColor, kBlue));

    // A new outline colour leaves a fill of its own alone.
    QVERIFY(doc->setAnnotationColor(0, id, green));
    QVERIFY(near(area().fillColor, kBlue));

    // Linked to the outline again, it follows the next colour change.
    QVERIFY(doc->setAreaFillColor(0, id, QColor()));
    QCOMPARE(doc->undoName(), QStringLiteral("Change Fill Colour"));
    QVERIFY(near(area().fillColor, green));
    QVERIFY(doc->setAnnotationColor(0, id, red));
    QVERIFY(near(area().fillColor, red));

    // Its own colour again, saved and read back.
    QVERIFY(doc->setAreaFillColor(0, id, kBlue));
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    bool found = false;
    for (const auto &a : reopen()->annotations(0)) {
        if (a.id != id)
            continue;
        found = true;
        QVERIFY(near(a.color, red));
        QVERIFY(near(a.fillColor, kBlue));
        QVERIFY(qAbs(a.fillOpacity - 0.5) < 0.01);
    }
    QVERIFY(found);

    // The fill is drawn in its own colour: the middle of the area is a blue tint.
    const QImage page = doc->render(0, 1, &error);
    const QColor middle = page.pixelColor(150, 330);
    QVERIFY2(middle.blue() > middle.red() + 40, qPrintable(middle.name()));
}

namespace {
/// How many pixels of `image` are close to `colour`.
int pixelsNear(const QImage &image, const QColor &colour)
{
    int count = 0;
    for (int y = 0; y < image.height(); ++y)
        for (int x = 0; x < image.width(); ++x) {
            const QColor c = image.pixelColor(x, y);
            if (qAbs(c.redF() - colour.redF()) < 0.08 && qAbs(c.greenF() - colour.greenF()) < 0.08
                && qAbs(c.blueF() - colour.blueF()) < 0.08)
                ++count;
        }
    return count;
}
}

namespace {

/// How much of `rect` (page points) is drawn on: the share of its pixels that aren't white.
qreal inked(const MuDocument &doc, int index, const QRectF &rect)
{
    QString error;
    const QImage image = doc.render(index, 2, &error);
    if (image.isNull())
        return -1;
    int dark = 0, total = 0;
    for (int y = int(rect.top() * 2); y < int(rect.bottom() * 2); ++y) {
        for (int x = int(rect.left() * 2); x < int(rect.right() * 2); ++x) {
            if (x < 0 || y < 0 || x >= image.width() || y >= image.height())
                continue;
            ++total;
            if (qGray(image.pixel(x, y)) < 200)
                ++dark;
        }
    }
    return total ? qreal(dark) / total : 0;
}

/// The page drawn at 2 pixels a point, cut to `rect`.
QImage drawn(const MuDocument &doc, int index, const QRectF &rect)
{
    QString error;
    return doc.render(index, 2, &error).copy(QRect(int(rect.left() * 2), int(rect.top() * 2),
                                                   int(rect.width() * 2), int(rect.height() * 2)));
}

} // namespace

void AnnotationsTest::readsTextBoxesFromTheAppleApp()
{
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleTextBoxes, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto list = doc->annotations(0);
    QCOMPARE(list.size(), 6);
    for (const auto &box : list) {
        QCOMPARE(box.kind, MuDocument::AnnotationKind::TextBox);
        QCOMPARE(box.subtype, QStringLiteral("FreeText"));
    }
    using Family = MuDocument::TextFamily;
    using Align = MuDocument::TextAlign;

    const auto &hello = list[0];
    QCOMPARE(hello.contents, QStringLiteral("Hello, world"));
    QVERIFY(near(hello.rect, QRectF(100, 100, 80, 21), 0.01));
    QCOMPARE(hello.text.family, Family::Sans);
    QVERIFY(near(hello.text.size, 14));
    QVERIFY(!hello.text.bold && !hello.text.italic);
    QCOMPARE(hello.text.align, Align::Left);
    QVERIFY(!hello.text.background.isValid());
    QVERIFY(near(hello.color, Qt::black));
    QVERIFY(hello.text.fontName.isEmpty());
    QVERIFY(hello.growsWithText);

    const auto &fox = list[1];
    QVERIFY(near(fox.rect, QRectF(100, 160, 200, 63), 0.01));
    QCOMPARE(fox.text.family, Family::Serif);
    QVERIFY(fox.text.bold && !fox.text.italic);
    QVERIFY(near(fox.text.size, 18));
    QCOMPARE(fox.text.align, Align::Center);
    QVERIFY(near(fox.text.background, QColor::fromRgbF(1, 0.95f, 0.6f)));
    QVERIFY(fox.color.red() > 200 && fox.color.green() < 60);
    QVERIFY(!fox.growsWithText);

    const auto &lines = list[2];
    QCOMPARE(lines.contents, QStringLiteral("Line one\nLine two"));
    QCOMPARE(lines.text.family, Family::Mono);
    QVERIFY(!lines.text.bold && lines.text.italic);
    QCOMPARE(lines.text.align, Align::Right);

    QCOMPARE(list[3].contents, QStringLiteral("日本語のテキスト"));

    // A font of its own: kept by name, drawn in the standard font it stands for.
    const auto &avenir = list[4];
    QCOMPARE(avenir.text.fontName, QStringLiteral("AvenirNext-Bold"));
    QCOMPARE(avenir.text.family, Family::Sans);
    QVERIFY(avenir.text.bold && !avenir.text.italic);

    const auto &greek = list[5];
    QCOMPARE(greek.contents, QStringLiteral("Ελληνικά café"));
    QVERIFY(greek.text.bold && greek.text.italic);
}

void AnnotationsTest::laysOutTextAsTheAppleApp()
{
    // The same text in the same style takes the box PDFKit made for it: the same height
    // (line heights, CJK lines taller), and the width of a growing box within a point.
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleTextBoxes, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    for (const auto &box : doc->annotations(0)) {
        if (!box.text.fontName.isEmpty())
            continue; // measured in another font
        const QSizeF size = MuDocument::textBoxSize(box.contents, box.text, box.growsWithText ? 0 : box.rect.width());
        QVERIFY2(near(size.height(), box.rect.height(), 0.01),
                 qPrintable(QStringLiteral("%1: %2, not %3").arg(box.contents).arg(size.height()).arg(box.rect.height())));
        QVERIFY2(near(size.width(), box.rect.width(), 1.01),
                 qPrintable(QStringLiteral("%1: %2 wide, not %3").arg(box.contents).arg(size.width()).arg(box.rect.width())));
    }
    MuDocument::TextStyle style;
    QCOMPARE(MuDocument::textLineHeight(style), 15.0);
    QCOMPARE(MuDocument::textBaseline(style), 11.0);
    // An empty box has room for a line, and a final empty line (after a Return) its own.
    QVERIFY(near(MuDocument::textBoxSize(QString(), style, 0).height(), 21, 0.01));
    QVERIFY(near(MuDocument::textBoxSize(QStringLiteral("a\n"), style, 0).height(), 36, 0.01));
}

void AnnotationsTest::createsTextBoxes()
{
    auto doc = openCopy();
    QVERIFY(doc);
    MuDocument::TextStyle style;
    style.family = MuDocument::TextFamily::Serif;
    style.size = 18;
    style.bold = true;
    style.italic = true;
    style.color = kBlue;
    style.align = MuDocument::TextAlign::Center;
    style.background = kYellow;
    // Growing with its text, and wrapping to a width.
    const int grows = doc->addTextBox(0, QPointF(320, 60), 0, style, QStringLiteral("Bold italic"));
    QVERIFY(grows > 0);
    QCOMPARE(doc->undoName(), QStringLiteral("Add Text Box"));
    // Below the page's text, where the page is blank.
    const int wraps = doc->addTextBox(0, QPointF(320, 725), 120, MuDocument::TextStyle(),
                                      QStringLiteral("The quick brown fox jumps over the lazy dog"));
    QVERIFY(wraps > 0);

    const auto check = [&](const QList<MuDocument::Annotation> &list) {
        QCOMPARE(list.size(), 2);
        const auto &a = list[0];
        QCOMPARE(a.kind, MuDocument::AnnotationKind::TextBox);
        QCOMPARE(a.contents, QStringLiteral("Bold italic"));
        QCOMPARE(a.text.family, MuDocument::TextFamily::Serif);
        QVERIFY(a.text.bold && a.text.italic);
        QVERIFY(near(a.text.size, 18));
        QVERIFY(near(a.color, kBlue));
        QVERIFY(near(a.text.background, kYellow));
        QCOMPARE(a.text.align, MuDocument::TextAlign::Center);
        QVERIFY(a.growsWithText);
        QCOMPARE(a.width, 0.0);
        const QSizeF size = MuDocument::textBoxSize(a.contents, a.text, 0);
        QVERIFY(near(a.rect, QRectF(QPointF(320, 60), size), 0.01));
        const auto &b = list[1];
        QVERIFY(!b.growsWithText);
        QVERIFY(near(b.rect.width(), 120, 0.01));
        // Wrapped onto three lines of 15.
        QVERIFY(near(b.rect.height(), 3 + 45 + 3, 0.01));
    };
    check(doc->annotations(0));
    // Drawn: text in the box, and the background around it.
    QVERIFY(inked(*doc, 0, QRectF(322, 726, 116, 48)) > 0.02);
    QString error;
    const QImage image = doc->render(0, 2, &error);
    QVERIFY(near(QColor(image.pixel(322 * 2, 61 * 2)), kYellow));

    // Saved and reopened, the same.
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    auto again = reopen();
    check(again->annotations(0));
    QVERIFY(inked(*again, 0, QRectF(322, 726, 116, 48)) > 0.02);
    const QString keep = qEnvironmentVariable("POSTILLA_KEEP_SAVED_TEXT");
    if (!keep.isEmpty()) {
        QFile::remove(keep);
        QVERIFY(QFile::copy(m_path, keep));
    }
}

void AnnotationsTest::editsTextBoxes()
{
    auto doc = openCopy();
    QVERIFY(doc);
    const int id = doc->addTextBox(0, QPointF(320, 60), 0, MuDocument::TextStyle(), QStringLiteral("Short"));
    const QRectF before = doc->annotations(0)[0].rect;

    // Longer text: wider, the top-left corner kept.
    QVERIFY(doc->setTextBoxText(0, id, QStringLiteral("Much longer text")));
    QCOMPARE(doc->undoName(), QStringLiteral("Edit Text"));
    auto box = doc->annotations(0)[0];
    QCOMPARE(box.contents, QStringLiteral("Much longer text"));
    QVERIFY(box.rect.width() > before.width() + 20);
    QVERIFY(near(box.rect.topLeft(), before.topLeft(), 0.01));

    // Another style: bigger, the box fitted.
    MuDocument::TextStyle style = box.text;
    style.size = 24;
    style.family = MuDocument::TextFamily::Mono;
    QVERIFY(doc->setTextBoxStyle(0, id, style));
    QCOMPARE(doc->undoName(), QStringLiteral("Change Text Style"));
    box = doc->annotations(0)[0];
    QCOMPARE(box.text.family, MuDocument::TextFamily::Mono);
    QVERIFY(near(box.rect.height(), 3 + 25 + 3, 0.01));

    // A colour is the text's, not the background's.
    QVERIFY(doc->setAnnotationColor(0, id, Qt::red));
    box = doc->annotations(0)[0];
    QVERIFY(near(box.color, Qt::red));
    QVERIFY(!box.text.background.isValid());

    // A width: it wraps, and no longer grows.
    QVERIFY(doc->setTextBoxWidth(0, id, 300, 80));
    box = doc->annotations(0)[0];
    QVERIFY(!box.growsWithText);
    QVERIFY(near(box.rect.left(), 300, 0.01) && near(box.rect.width(), 80, 0.01));
    QVERIFY(box.rect.height() > 3 + 25 + 3 + 20);

    // Moved.
    QVERIFY(doc->moveAnnotation(0, id, QPointF(10, 20)));
    QVERIFY(near(doc->annotations(0)[0].rect.topLeft(), QPointF(310, 80), 0.01));

    // Each change one step back.
    for (int i = 0; i < 5; ++i)
        QVERIFY(doc->undo());
    box = doc->annotations(0)[0];
    QCOMPARE(box.contents, QStringLiteral("Short"));
    QVERIFY(near(box.rect, before, 0.01));
    QVERIFY(box.growsWithText);
}

void AnnotationsTest::keepsOtherAppsDrawingOfTextBoxes()
{
    // The Apple app's drawing stays until a box changes: a change elsewhere on the page
    // doesn't redraw it.
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleTextBoxes, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto list = doc->annotations(0);
    const QRectF avenir = list[4].rect;
    const QImage before = drawn(*doc, 0, avenir);
    QVERIFY(inked(*doc, 0, avenir) > 0.02);
    QVERIFY(doc->setTextBoxText(0, list[0].id, QStringLiteral("Changed")));
    QCOMPARE(drawn(*doc, 0, avenir), before);
    // Its own change: drawn here, still with text in it.
    QVERIFY(doc->setTextBoxText(0, list[4].id, QStringLiteral("Avenir!")));
    QVERIFY(inked(*doc, 0, doc->annotations(0)[4].rect) > 0.02);
    // CJK and Greek text drawn here too.
    QVERIFY(doc->setTextBoxText(0, list[3].id, QStringLiteral("日本語とテキスト")));
    QVERIFY(doc->setTextBoxText(0, list[5].id, QStringLiteral("Ελληνικά καφές")));
    QVERIFY(inked(*doc, 0, doc->annotations(0)[3].rect) > 0.02);
    QVERIFY(inked(*doc, 0, doc->annotations(0)[5].rect) > 0.02);
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    const QString keep = qEnvironmentVariable("POSTILLA_KEEP_SAVED_TEXT");
    if (!keep.isEmpty()) {
        QFile::remove(keep);
        QVERIFY(QFile::copy(m_path, keep));
    }
    const auto saved = reopen()->annotations(0);
    QCOMPARE(saved[3].contents, QStringLiteral("日本語とテキスト"));
    QCOMPARE(saved[5].contents, QStringLiteral("Ελληνικά καφές"));
}

void AnnotationsTest::keepsOtherAppsFonts()
{
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleTextBoxes, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    auto doc = openCopy();
    QVERIFY(doc);
    const auto avenir = doc->annotations(0)[4];
    // Its text changed: the font stays Avenir in the file.
    QVERIFY(doc->setTextBoxText(0, avenir.id, QStringLiteral("Still Avenir")));
    QCOMPARE(doc->annotations(0)[4].text.fontName, QStringLiteral("AvenirNext-Bold"));
    // Its size changed: still Avenir.
    MuDocument::TextStyle style = doc->annotations(0)[4].text;
    style.size = 20;
    QVERIFY(doc->setTextBoxStyle(0, avenir.id, style));
    QCOMPARE(doc->annotations(0)[4].text.fontName, QStringLiteral("AvenirNext-Bold"));
    // No longer bold: the standard font.
    style.bold = false;
    QVERIFY(doc->setTextBoxStyle(0, avenir.id, style));
    const auto box = doc->annotations(0)[4];
    QVERIFY(box.text.fontName.isEmpty());
    QCOMPARE(box.text.family, MuDocument::TextFamily::Sans);
    QVERIFY(!box.text.bold);
}

void AnnotationsTest::drawsInstalledFonts()
{
    SystemFonts::install();
    if (SystemFonts::postScriptName(QStringLiteral("Avenir Next"), true, false) != QLatin1String("AvenirNext-Bold"))
        QSKIP("Avenir Next isn't installed here");
    QFile::remove(m_path);
    QVERIFY(QFile::copy(kAppleTextBoxes, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);
    const qint64 before = QFileInfo(m_path).size();
    auto doc = openCopy();
    QVERIFY(doc);
    const auto avenir = doc->annotations(0)[4];
    QCOMPARE(avenir.text.fontName, QStringLiteral("AvenirNext-Bold"));
    // Measured in Avenir Next, as the Apple app measured it.
    const QSizeF size = MuDocument::textBoxSize(avenir.contents, avenir.text, 0);
    QVERIFY2(near(size.height(), avenir.rect.height(), 0.01),
             qPrintable(QStringLiteral("%1 high, not %2").arg(size.height()).arg(avenir.rect.height())));
    QVERIFY2(near(size.width(), avenir.rect.width(), 1.01),
             qPrintable(QStringLiteral("%1 wide, not %2").arg(size.width()).arg(avenir.rect.width())));
    // Drawn in it, embedded with just the letters used.
    QVERIFY(doc->setTextBoxText(0, avenir.id, QStringLiteral("Avenir Next, bold")));
    const auto changed = doc->annotations(0)[4];
    QCOMPARE(changed.text.fontName, QStringLiteral("AvenirNext-Bold"));
    QVERIFY(inked(*doc, 0, changed.rect) > 0.02);
    QString error;
    QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    const QString keep = qEnvironmentVariable("POSTILLA_KEEP_SAVED_FONT");
    if (!keep.isEmpty()) {
        QFile::remove(keep);
        QVERIFY(QFile::copy(m_path, keep));
    }
    QVERIFY2(QFileInfo(m_path).size() - before < 40000,
             qPrintable(QStringLiteral("%1 bytes more").arg(QFileInfo(m_path).size() - before)));
    const auto saved = reopen()->annotations(0)[4];
    QCOMPARE(saved.text.fontName, QStringLiteral("AvenirNext-Bold"));
    QVERIFY(saved.text.bold);
    // Another weight of the family, and one that isn't installed: the standard font.
    MuDocument::TextStyle style = changed.text;
    style.fontName = SystemFonts::postScriptName(QStringLiteral("Avenir Next"), false, true);
    style.bold = false;
    style.italic = true;
    QVERIFY(doc->setTextBoxStyle(0, avenir.id, style));
    QCOMPARE(doc->annotations(0)[4].text.fontName, style.fontName);
    QVERIFY(doc->annotations(0)[4].text.italic);
    QVERIFY(inked(*doc, 0, doc->annotations(0)[4].rect) > 0.02);
}

void AnnotationsTest::hidesTextBoxBeingTyped()
{
    auto doc = openCopy();
    QVERIFY(doc);
    // Below the page's text, where the page is blank.
    const int id = doc->addTextBox(0, QPointF(320, 740), 0, MuDocument::TextStyle(), QStringLiteral("Typing"));
    const QRectF rect = doc->annotations(0)[0].rect;
    QVERIFY(inked(*doc, 0, rect) > 0.02);
    const quint64 revision = doc->pageRevision(0);
    doc->setHiddenFromDrawing(0, id);
    QVERIFY(doc->pageRevision(0) != revision);
    QCOMPARE(inked(*doc, 0, rect), 0.0);
    // Not a change to the document.
    QCOMPARE(doc->undoName(), QStringLiteral("Add Text Box"));
    QCOMPARE(doc->annotations(0).size(), 1);
    doc->setHiddenFromDrawing(-1, 0);
    QVERIFY(inked(*doc, 0, rect) > 0.02);
}

void AnnotationsTest::flattenedCopyHasNoAnnotations()
{
    auto doc = openCopy();
    // A blue area with no outline, from (100, 300) to (200, 360).
    QVERIFY(doc->addArea(0, QRectF(100, 300, 100, 60), kBlue, 0, 1, true, 1));
    QVERIFY(doc->isModified());

    const QString path = m_dir.filePath(QStringLiteral("flattened.pdf"));
    QString error;
    QVERIFY2(doc->saveFlattened(path, &error), qPrintable(error));
    // The open document is unchanged.
    QCOMPARE(doc->annotations(0).size(), 1);
    QVERIFY(doc->isModified());

    // The copy draws the area in the page, has no annotations, and keeps its text.
    auto flat = MuDocument::open(path, &error);
    QVERIFY2(flat, qPrintable(error));
    QCOMPARE(flat->pageCount(), doc->pageCount());
    QVERIFY(flat->annotations(0).isEmpty());
    const QColor inside = flat->render(0, 1, &error).pixelColor(150, 330);
    QVERIFY2(near(inside, kBlue), qPrintable(inside.name()));
    QVERIFY(flat->hasTextAt(0, kLine1.center()));
}

void AnnotationsTest::printsPagesWithAnnotations()
{
    auto doc = openCopy();
    QVERIFY(doc->addArea(0, QRectF(100, 300, 100, 60), kBlue, 0, 1, true, 1));

    // Printed to a PDF file, as a printer would get it.
    const QString path = m_dir.filePath(QStringLiteral("printed.pdf"));
    QPrinter printer(QPrinter::HighResolution);
    printer.setOutputFormat(QPrinter::PdfFormat);
    printer.setOutputFileName(path);
    QString error;
    QVERIFY2(Printing::printPages(*doc, printer, { 0 }, &error), qPrintable(error));

    auto printed = MuDocument::open(path, &error);
    QVERIFY2(printed, qPrintable(error));
    QCOMPARE(printed->pageCount(), 1);
    // The area is on the paper, about as big as on the page (60 × 100 points, a little
    // smaller if the page was scaled down to the printable area).
    const int blue = pixelsNear(printed->render(0, 1, &error), kBlue);
    QVERIFY2(blue > 4000 && blue < 6200, qPrintable(QString::number(blue)));
}

void AnnotationsTest::printsPagesWithoutAnnotations()
{
    auto doc = openCopy();
    QVERIFY(doc->addArea(0, QRectF(100, 300, 100, 60), kBlue, 0, 1, true, 1));
    QString error;

    // On paper (or as page images)…
    const QString printedPath = m_dir.filePath(QStringLiteral("printed-bare.pdf"));
    QPrinter printer(QPrinter::HighResolution);
    printer.setOutputFormat(QPrinter::PdfFormat);
    printer.setOutputFileName(printedPath);
    QVERIFY2(Printing::printPages(*doc, printer, { 0 }, &error, false), qPrintable(error));
    auto printed = MuDocument::open(printedPath, &error);
    QVERIFY2(printed, qPrintable(error));
    QCOMPARE(pixelsNear(printed->render(0, 1, &error), kBlue), 0);
    // …but the text is there.
    QVERIFY(pixelsNear(printed->render(0, 1, &error), Qt::black) > 50);

    // As a flattened PDF.
    const QString flatPath = m_dir.filePath(QStringLiteral("flattened-bare.pdf"));
    QVERIFY2(doc->saveFlattened(flatPath, &error, false), qPrintable(error));
    auto flat = MuDocument::open(flatPath, &error);
    QVERIFY2(flat, qPrintable(error));
    QVERIFY(flat->annotations(0).isEmpty());
    QCOMPARE(pixelsNear(flat->render(0, 1, &error), kBlue), 0);
    QVERIFY(flat->hasTextAt(0, kLine1.center()));

    // The document keeps its annotation, and still draws it.
    QCOMPARE(doc->annotations(0).size(), 1);
    QVERIFY(pixelsNear(doc->render(0, 1, &error), kBlue) > 5000);
}

void AnnotationsTest::undoesAndRedoes()
{
    auto doc = openCopy();
    QVERIFY(!doc->canUndo());
    const int id = doc->addArea(0, QRectF(100, 500, 200, 100), Qt::red, 2);
    QVERIFY(doc->canUndo());
    QCOMPARE(doc->undoName(), QStringLiteral("Mark Area"));
    QVERIFY(doc->setAnnotationColor(0, id, kBlue));
    QCOMPARE(doc->undoName(), QStringLiteral("Change Colour"));

    QVERIFY(doc->undo());
    QVERIFY(near(doc->annotations(0)[0].color, QColor(Qt::red)));
    QCOMPARE(doc->redoName(), QStringLiteral("Change Colour"));
    QVERIFY(doc->undo());
    QVERIFY(doc->annotations(0).isEmpty());
    QVERIFY(!doc->canUndo());
    QVERIFY(doc->redo());
    QCOMPARE(doc->annotations(0).size(), 1);
    QVERIFY(doc->redo());
    QVERIFY(near(doc->annotations(0)[0].color, kBlue));
    QVERIFY(!doc->canRedo());

    // A new edit after undoing drops the redo.
    QVERIFY(doc->undo());
    QVERIFY(doc->removeAnnotation(0, id));
    QVERIFY(!doc->canRedo());
    QVERIFY(doc->annotations(0).isEmpty());
}

void AnnotationsTest::groupsChanges()
{
    auto doc = openCopy();
    const int id = doc->addInk(0, {{QPointF(100, 400), QPointF(200, 400)}}, kBlue, 2);
    // A drag moves many times but undoes as one step.
    doc->beginChanges(QStringLiteral("Move"));
    for (int i = 0; i < 5; ++i)
        QVERIFY(doc->moveAnnotation(0, id, QPointF(2, 0)));
    doc->endChanges();
    QVERIFY(near(doc->annotations(0)[0].strokes[0][0].x(), 110));
    QCOMPARE(doc->undoName(), QStringLiteral("Move"));
    QVERIFY(doc->undo());
    QVERIFY(near(doc->annotations(0)[0].strokes[0][0].x(), 100));
    QVERIFY(doc->undo());
    QVERIFY(doc->annotations(0).isEmpty());
}

void AnnotationsTest::tracksModified()
{
    auto doc = openCopy();
    QVERIFY(!doc->isModified());
    doc->addNote(0, QPointF(300, 300), kYellow);
    QVERIFY(doc->isModified());
    QVERIFY(doc->undo());
    QVERIFY(!doc->isModified());
    QVERIFY(doc->redo());
    QString error;
    QVERIFY(doc->save(m_path, &error));
    QVERIFY(!doc->isModified());
    QVERIFY(doc->undo());
    QVERIFY(doc->isModified());
    QVERIFY(doc->redo());
    QVERIFY(!doc->isModified());

    // Undoing past the saved state and editing: that state can't be reached again.
    QVERIFY(doc->undo());
    doc->addArea(0, QRectF(10, 10, 50, 50), Qt::red, 2);
    QVERIFY(doc->isModified());
    QVERIFY(doc->undo());
    QVERIFY(doc->isModified());
}

void AnnotationsTest::undoesOneStepAfterSaving()
{
    // Writing the file must not add to the undo history or merge two steps.
    auto doc = openCopy();
    const QString copy = m_dir.filePath(QStringLiteral("undoesOneStepAfterSaving-copy.pdf"));
    QString error;
    const int id = doc->addArea(0, QRectF(460, 600, 40, 40), Qt::black, 1);
    QVERIFY(doc->setAnnotationColor(0, id, Qt::red));
    QVERIFY(doc->save(m_path, &error));
    QVERIFY(doc->save(copy, &error, false)); // Save a Copy, with nothing changed between.
    QVERIFY(!doc->isModified());
    QVERIFY(doc->setAnnotationColor(0, id, kBlue));
    QVERIFY(doc->save(copy, &error, false));
    QVERIFY(doc->saveFlattened(copy, &error, true)); // Export or print.
    QVERIFY(doc->isModified());
    QVERIFY(doc->save(m_path, &error));
    QVERIFY(!doc->isModified());
    QCOMPARE(doc->undoName(), QStringLiteral("Change Colour"));

    QVERIFY(doc->undo());
    QVERIFY(near(doc->annotations(0)[0].color, QColor(Qt::red)));
    QVERIFY(doc->isModified());
    QVERIFY(doc->undo());
    QVERIFY(near(doc->annotations(0)[0].color, QColor(Qt::black)));
    QVERIFY(doc->undo());
    QVERIFY(doc->annotations(0).isEmpty());
    QVERIFY(!doc->canUndo());
    QVERIFY(doc->redo());
    QVERIFY(near(doc->annotations(0)[0].color, QColor(Qt::black)));
    QVERIFY(doc->redo());
    QVERIFY(near(doc->annotations(0)[0].color, QColor(Qt::red)));
    QVERIFY(doc->isModified());
    QVERIFY(doc->redo());
    QVERIFY(near(doc->annotations(0)[0].color, kBlue));
    QVERIFY(!doc->isModified());
    QVERIFY(!doc->canRedo());

    // The saved file has the last colour.
    doc.reset();
    auto saved = openCopy();
    QVERIFY(near(saved->annotations(0)[0].color, kBlue));
}

void AnnotationsTest::redrawsChangedPages()
{
    auto doc = openCopy();
    const quint64 first = doc->pageRevision(0), second = doc->pageRevision(1);
    QString error;
    // Above the title box: blank on every page.
    const QRectF box(100, 12, 300, 36);
    QCOMPARE(inked(doc->render(0, 1, &error), box), 0);

    const int id = doc->addArea(0, box, Qt::red, 4);
    QVERIFY(doc->pageRevision(0) != first);
    QCOMPARE(doc->pageRevision(1), second);
    // The cached drawing is replaced: the new one shows the annotation.
    QVERIFY(inked(doc->render(0, 1, &error), box.adjusted(-3, -3, 3, 3)) > 500);

    const quint64 afterAdd = doc->pageRevision(0);
    QVERIFY(doc->undo());
    QVERIFY(doc->pageRevision(0) != afterAdd);
    QVERIFY(doc->pageRevision(1) != second);
    QCOMPARE(inked(doc->render(0, 1, &error), box.adjusted(-3, -3, 3, 3)), 0);
    Q_UNUSED(id);
}

void AnnotationsTest::lockedDocumentCantBeAnnotated()
{
    QString error;
    auto doc = MuDocument::open(QStringLiteral(POSTILLA_TEST_DATA "/locked.pdf"), &error);
    QVERIFY(doc);
    QVERIFY(!doc->canAnnotate());
    QCOMPARE(doc->addNote(0, QPointF(10, 10), kYellow), 0);
    QVERIFY(!doc->save(m_path, &error));
}

void AnnotationsTest::findsBlanks()
{
    // Rows of three underscores or more on level text; not those in words, nor turned ones.
    QString error;
    auto engine = MuDocument::open(kBlanks, &error);
    QVERIFY2(engine, qPrintable(error));
    const QList<MuDocument::Blank> blanks = engine->blanks(0);
    QCOMPARE(blanks.size(), 3);
    const qreal underscore = 0.556 * 12;
    QVERIFY(near(blanks[0].baseline, 92, 0.05));
    QVERIFY(near(blanks[0].rect.left(), 72 + 3.223 * 12, 0.1));
    QVERIFY(near(blanks[0].rect.width(), 20 * underscore, 0.1));
    // A line tall, the baseline in it.
    QVERIFY(blanks[0].rect.top() < 92 - 8 && blanks[0].rect.bottom() > 92 + 1);
    QVERIFY(near(blanks[1].baseline, 122, 0.05));
    QVERIFY(near(blanks[1].rect.width(), 10 * underscore, 0.1));
    QVERIFY(near(blanks[2].baseline, 122, 0.05));
    QVERIFY(blanks[2].rect.left() > blanks[1].rect.right() + 40);
    QCOMPARE(blanks[0].fontSize, 12.0);

    // Page 2, in 10 pt: dots (also spaced out, and ellipses), a line drawn by a label, an
    // empty box, and a bar with no label; not a line under text, nor a rule across the page,
    // nor the box's edges.
    const QList<MuDocument::Blank> more = engine->blanks(1);
    QCOMPARE(more.size(), 6);
    const qreal dot = 0.278 * 10;
    QVERIFY(near(more[0].baseline, 92, 0.05));
    QVERIFY(near(more[0].rect.width(), 28 * dot, 0.1));
    QCOMPARE(more[0].fontSize, 10.0);
    QVERIFY(near(more[1].baseline, 122, 0.05));
    QVERIFY(near(more[1].rect.width(), 19 * dot, 0.1));
    QVERIFY(near(more[2].baseline, 137, 0.05));
    QVERIFY(near(more[2].rect.width(), 40, 0.1));
    // The line: as long as it, written on just above it, in its label's size.
    QVERIFY(near(more[3].rect.left(), 110, 0.5) && near(more[3].rect.right(), 250, 0.5));
    QVERIFY(more[3].baseline < 154 && more[3].baseline > 150);
    QCOMPARE(more[3].fontSize, 10.0);
    // The box: inside it, a line of text in its middle.
    QVERIFY(more[4].rect.left() > 110 && more[4].rect.right() < 260);
    QVERIFY(more[4].rect.top() > 792 - 612 && more[4].rect.bottom() < 792 - 592);
    QVERIFY(more[4].baseline > 792 - 602 && more[4].baseline < 792 - 594);
    QCOMPARE(more[4].fontSize, 10.0);
    // The bar: no label to go by.
    QVERIFY(near(more[5].rect.left(), 72, 0.5) && near(more[5].rect.right(), 200, 0.5));
    QVERIFY(more[5].baseline < 792 - 561);
    QCOMPARE(more[5].fontSize, 0.0);

    // One a text box covers is filled in already.
    QTemporaryDir dir;
    const QString path = dir.filePath(QStringLiteral("blanks.pdf"));
    QVERIFY(QFile::copy(kBlanks, path));
    QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner);
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(path));
    QCOMPARE(doc.status(), PdfDocument::Ready);
    QCOMPARE(doc.blanks(0).size(), 3);
    const QVariantMap name = doc.blanks(0)[0].toMap();
    QVERIFY(near(name["baseline"].toReal(), 92, 0.05));
    const QVariantMap style{{"family", "sans"}, {"size", 12}, {"color", QColor(Qt::black)}, {"align", "left"}};
    QVERIFY(doc.addTextBox(0, QPointF(name["x"].toReal() - 2, name["y"].toReal() - 2), name["width"].toReal() + 4,
                           style, QStringLiteral("Ada Lovelace")) > 0);
    const QVariantList left = doc.blanks(0);
    QCOMPARE(left.size(), 2);
    QVERIFY(near(left[0].toMap()["baseline"].toReal(), 122, 0.05));
}

void AnnotationsTest::documentSavesByItself()
{
    PdfDocument doc;
    doc.setAutosave(true);
    doc.setSource(QUrl::fromLocalFile(m_path));
    QCOMPARE(doc.status(), PdfDocument::Ready);
    QVERIFY(doc.canAnnotate());
    QSignalSpy pages(&doc, &PdfDocument::pagesChanged);
    const int revision = doc.revision();
    const QString pageRevision = doc.pageRevision(2), otherRevision = doc.pageRevision(3);

    const QVariantList lines{QVariantMap{{"x", 72}, {"y", 175}, {"width", 200}, {"height", 15}}};
    const int id = doc.addMarkup(2, QStringLiteral("highlight"), lines, kYellow);
    QVERIFY(id > 0);
    QVERIFY(doc.revision() != revision);
    QVERIFY(doc.pageRevision(2) != pageRevision);
    QCOMPARE(doc.pageRevision(3), otherRevision);
    QCOMPARE(pages.size(), 1);
    QCOMPARE(pages[0][0].toInt(), 2);
    QVERIFY(doc.isModified());
    QCOMPARE(doc.undoName(), QStringLiteral("Highlight"));

    const QVariantList list = doc.annotations(2);
    QCOMPARE(list.size(), 1);
    const QVariantMap a = list[0].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("highlight"));
    QCOMPARE(a["id"].toInt(), id);
    QCOMPARE(a["lines"].toList().size(), 1);

    // Saved shortly after, without being asked.
    QTRY_VERIFY_WITH_TIMEOUT(!doc.isModified(), 5000);
    QString error;
    QCOMPARE(MuDocument::open(m_path, &error)->annotations(2).size(), 1);
}

void AnnotationsTest::documentSavesWhenClosed()
{
    {
        PdfDocument doc;
        doc.setAutosave(true);
        doc.setSource(QUrl::fromLocalFile(m_path));
        QVERIFY(doc.addNote(0, QPointF(300, 300), kYellow, QStringLiteral("Bye")) > 0);
        QVERIFY(doc.isModified());
    }
    QString error;
    const auto list = MuDocument::open(m_path, &error)->annotations(0);
    QCOMPARE(list.size(), 1);
    QCOMPARE(list[0].contents, QStringLiteral("Bye"));
}

void AnnotationsTest::documentGroupsDrags()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const QVariantList stroke{QPointF(100, 400), QPointF(200, 400)};
    const int id = doc.addInk(0, {QVariant(stroke)}, kBlue, 2);
    QVERIFY(id > 0);
    QVERIFY(doc.save());
    QVERIFY(!doc.isModified());

    QSignalSpy history(&doc, &PdfDocument::historyChanged);
    doc.beginChanges(QStringLiteral("Move"));
    QVERIFY(!doc.canUndo()); // not in the middle of a drag
    for (int i = 0; i < 4; ++i)
        QVERIFY(doc.moveAnnotation(0, id, 5, 5));
    QCOMPARE(history.size(), 0);
    doc.endChanges();
    QCOMPARE(history.size(), 1);
    QCOMPARE(doc.undoName(), QStringLiteral("Move"));
    QVERIFY(doc.undo());
    const QVariantList strokes = doc.annotations(0)[0].toMap()["strokes"].toList();
    QVERIFY(near(strokes[0].toList()[0].toPointF().x(), 100));
    QVERIFY(!doc.isModified()); // back where it was saved
}

void AnnotationsTest::documentJoinsTouchingMarks()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const qreal y = kLine1.center().y();
    const auto lines = [&](qreal from, qreal to) { return doc.markupLines(0, QPointF(from, y), QPointF(to, y)); };

    // Two yellow highlights apart on line 1, and a blue one that touches the first.
    const int first = doc.addMarkup(0, QStringLiteral("highlight"), lines(73, 110), kYellow);
    const int second = doc.addMarkup(0, QStringLiteral("highlight"), lines(160, 200), kYellow);
    QVERIFY(first > 0 && second > 0 && first != second);
    QVERIFY(doc.setAnnotationContents(0, first, QStringLiteral("One")));
    QVERIFY(doc.setAnnotationContents(0, second, QStringLiteral("Two")));
    QVERIFY(doc.addMarkup(0, QStringLiteral("highlight"), lines(100, 130), kBlue) > 0);
    QCOMPARE(doc.annotations(0).size(), 3);

    // Yellow from the first to the second: one highlight over all of it, both notes kept.
    QCOMPARE(doc.addMarkup(0, QStringLiteral("highlight"), lines(105, 165), kYellow), first);
    const QVariantList list = doc.annotations(0);
    QCOMPARE(list.size(), 2);
    const QVariantMap joined = list[0].toMap();
    QCOMPARE(joined["id"].toInt(), first);
    QCOMPARE(joined["lines"].toList().size(), 1);
    const QVariantMap m = joined["lines"].toList()[0].toMap();
    const QRectF line(m["x"].toReal(), m["y"].toReal(), m["width"].toReal(), m["height"].toReal());
    QVERIFY2(line.left() < 75 && line.right() > 195, qPrintable(QStringLiteral("%1..%2").arg(line.left()).arg(line.right())));
    QCOMPARE(joined["contents"].toString(), QStringLiteral("One\n\nTwo"));
    QCOMPARE(doc.undoName(), QStringLiteral("Highlight"));

    // One step undoes the whole join.
    QVERIFY(doc.undo());
    QCOMPARE(doc.annotations(0).size(), 3);

    // An underline isn't a highlight: it doesn't join.
    QVERIFY(doc.addMarkup(0, QStringLiteral("underline"), lines(73, 110), kYellow) > 0);
    QCOMPARE(doc.annotations(0).size(), 4);
}

void AnnotationsTest::marksFollowTurnedText()
{
    const QString path = m_dir.filePath(QStringLiteral("turned.pdf"));
    QFile::remove(path);
    QVERIFY(QFile::copy(QStringLiteral(POSTILLA_TEST_DATA "/turned.pdf"), path));
    QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner);
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(path));

    // Up from (200, 492) and down from (400, 192), seen from the top of the page.
    struct { qreal x, from, to, second; bool up; } const cases[] = {
        { 196, 491, 358, 17, true }, { 404, 193, 326, -17, false },
    };
    for (const auto &c : cases) {
        const qreal half = c.from + (c.to - c.from) * 0.5;
        // Two lines stay two, side by side.
        QCOMPARE(doc.markupLines(0, QPointF(c.x, c.from), QPointF(c.x + c.second, half)).size(), 2);

        const QVariantList part = doc.markupLines(0, QPointF(c.x, c.from), QPointF(c.x, half));
        QCOMPARE(part.size(), 1);
        const int id = doc.addMarkup(0, QStringLiteral("highlight"), part, kYellow);
        QVERIFY(id > 0);
        // Marking on past its end extends it along the text.
        QCOMPARE(doc.addMarkup(0, QStringLiteral("highlight"),
                               doc.markupLines(0, QPointF(c.x, half), QPointF(c.x, c.to)), kYellow), id);
        const QVariantList annotations = doc.annotations(0);
        const QVariantMap mark = annotations.last().toMap();
        QCOMPARE(mark["id"].toInt(), id);
        QCOMPARE(mark["lines"].toList().size(), 1);
        const QVariantMap line = mark["lines"].toList()[0].toMap();
        QVERIFY2(line["height"].toReal() > 120 && line["width"].toReal() < 25,
                 qPrintable(QStringLiteral("%1 x %2").arg(line["width"].toReal()).arg(line["height"].toReal())));
    }
    for (const QVariant &group : doc.annotationList()) {
        for (const QVariant &item : group.toMap()["items"].toList())
            QCOMPARE(item.toMap()["text"].toString(), QStringLiteral("Centre distance (mm)"));
    }

    // In the file: upper left, upper right, lower left, lower right as the text reads.
    QVERIFY(doc.save());
    fz_context *ctx = fz_new_context(nullptr, nullptr, FZ_STORE_DEFAULT);
    fz_register_document_handlers(ctx);
    pdf_document *pdf = pdf_open_document(ctx, path.toUtf8().constData());
    pdf_obj *annots = pdf_dict_get(ctx, pdf_lookup_page_obj(ctx, pdf, 0), PDF_NAME(Annots));
    QCOMPARE(pdf_array_len(ctx, annots), 2);
    for (int i = 0; i < 2; ++i) {
        pdf_obj *quad = pdf_dict_get(ctx, pdf_array_get(ctx, annots, i), PDF_NAME(QuadPoints));
        QCOMPARE(pdf_array_len(ctx, quad), 8);
        const auto at = [&](int k) { return pdf_array_get_real(ctx, quad, k); };
        const float along = at(3) - at(1), across = at(4) - at(0); // PDF space: y up
        QVERIFY(near(at(0), at(2)) && near(at(1), at(5)));
        QVERIFY(cases[i].up ? along > 120 && across > 0 : along < -120 && across < 0);
    }
    pdf_drop_document(ctx, pdf);
    fz_drop_context(ctx);
}

void AnnotationsTest::documentChangesMarkedText()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const qreal y = kLine1.center().y();
    const int id = doc.addMarkup(0, QStringLiteral("highlight"),
                                 doc.markupLines(0, QPointF(73, y), QPointF(110, y)), kYellow);
    QVERIFY(id > 0);
    // From the same start to line 2: two lines.
    const QVariantList lines = doc.markupLines(0, QPointF(73, y), QPointF(150, kLine2.center().y()));
    QCOMPARE(lines.size(), 2);
    QVERIFY(doc.setMarkupLines(0, id, lines));
    QCOMPARE(doc.annotations(0)[0].toMap()["lines"].toList().size(), 2);
    QCOMPARE(doc.undoName(), QStringLiteral("Change Range"));
}

void AnnotationsTest::documentNamesDeletions()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const int area = doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2);
    QVERIFY(doc.removeAnnotation(0, area));
    QCOMPARE(doc.undoName(), QStringLiteral("Delete Area"));
    QVERIFY(doc.undo());
    QCOMPARE(doc.annotations(0).size(), 1);
}

void AnnotationsTest::documentRotatesPages()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const QSizeF size = doc.pageSize(0);
    QSignalSpy layout(&doc, &PdfDocument::layoutChanged);
    QVERIFY(doc.rotatePages({0}, 90));
    QCOMPARE(doc.pageSize(0), size.transposed());
    QCOMPARE(doc.pageSize(1), size);
    QCOMPARE(layout.size(), 1);
    QCOMPARE(doc.undoName(), QStringLiteral("Rotate Page"));

    QVERIFY(doc.undo());
    QCOMPARE(doc.pageSize(0), size);
    QCOMPARE(layout.size(), 2);
    QVERIFY(doc.redo());
    QCOMPARE(doc.pageSize(0), size.transposed());

    // Twice to the left: upside down, as tall as before.
    QVERIFY(doc.rotatePages({1, 2}, -90));
    QVERIFY(doc.rotatePages({1, 2}, -90));
    QCOMPARE(doc.pageSize(2), size);
    QCOMPARE(doc.undoName(), QStringLiteral("Rotate Pages"));

    QVERIFY(doc.save());
    QCOMPARE(reopen()->pageSize(0), size.transposed());
}

void AnnotationsTest::documentDeletesPages()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const int count = doc.pageCount();
    QVERIFY(count > 3);
    QVERIFY(doc.deletePages({1, 2}));
    QCOMPARE(doc.pageCount(), count - 2);
    QCOMPARE(doc.undoName(), QStringLiteral("Delete Pages"));
    // What was the fourth page is now the second.
    QVERIFY(doc.engine()->textLines(1).first().text.contains(QStringLiteral("Page 4")));

    QVERIFY(doc.undo());
    QCOMPARE(doc.pageCount(), count);
    QVERIFY(doc.engine()->textLines(1).first().text.contains(QStringLiteral("Page 2")));

    // The last page always stays.
    QVariantList all;
    for (int page = 0; page < count; ++page)
        all.append(page);
    QVERIFY(!doc.deletePages(all));
    QCOMPARE(doc.pageCount(), count);

    QVERIFY(doc.redo());
    QVERIFY(doc.save());
    QCOMPARE(reopen()->pageCount(), count - 2);
}

void AnnotationsTest::documentMovesPages()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    MuDocument &engine = *doc.engine();
    const QList<int> original = titles(engine);
    QCOMPARE(original.mid(0, 5), QList<int>({1, 2, 3, 4, 5}));
    // Pages of one size rearranged still change the layout: text is found by page number.
    QSignalSpy layout(&doc, &PdfDocument::layoutChanged);

    // The first page before the fourth.
    QCOMPARE(doc.movePages({0}, 3), QVariantList{2});
    QCOMPARE(titles(engine).mid(0, 5), QList<int>({2, 3, 1, 4, 5}));
    QCOMPARE(doc.undoName(), QStringLiteral("Move Page"));
    QCOMPARE(layout.size(), 1);
    QVERIFY(doc.undo());
    QCOMPARE(titles(engine), original);
    QCOMPARE(layout.size(), 2);
    QVERIFY(doc.redo());
    QCOMPARE(titles(engine).mid(0, 5), QList<int>({2, 3, 1, 4, 5}));
    QVERIFY(doc.undo());

    // Several, in their order, to the front and to the end.
    QCOMPARE(doc.movePages({3, 1}, 0), (QVariantList{0, 1}));
    QCOMPARE(titles(engine).mid(0, 5), QList<int>({2, 4, 1, 3, 5}));
    QCOMPARE(doc.undoName(), QStringLiteral("Move Pages"));
    QVERIFY(doc.undo());
    const int count = doc.pageCount();
    QCOMPARE(doc.movePages({0, 2}, count), (QVariantList{count - 2, count - 1}));
    QCOMPARE(titles(engine).mid(count - 3), QList<int>({count, 1, 3}));
    QCOMPARE(doc.pageCount(), count);

    // Where they already are: no change, no undo step.
    QVERIFY(doc.movePages({count - 2, count - 1}, count).isEmpty());
    QVERIFY(doc.movePages({4}, 5).isEmpty());

    // Annotations stay on their page.
    QVERIFY(engine.addNote(0, QPointF(100, 100), kYellow, QStringLiteral("On page 2")) > 0);
    QCOMPARE(doc.movePages({0}, 4), QVariantList{3});
    QCOMPARE(engine.annotations(3).size(), 1);
    QVERIFY(engine.annotations(0).isEmpty());

    QVERIFY(doc.save());
    auto saved = reopen();
    QCOMPARE(titles(*saved).mid(0, 4), QList<int>({4, 5, 6, 2}));
    QCOMPARE(saved->annotations(3).size(), 1);
}

void AnnotationsTest::documentInsertsBlankPages()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const int count = doc.pageCount();
    // Page 5 is landscape: a blank page before it has its size.
    const QSizeF landscape = doc.pageSize(4);
    QVERIFY(doc.insertBlankPage(4));
    QCOMPARE(doc.pageCount(), count + 1);
    QCOMPARE(doc.pageSize(4), landscape);
    QVERIFY(doc.engine()->textLines(4).isEmpty());
    QCOMPARE(titles(*doc.engine()).mid(3, 3), QList<int>({4, 0, 5}));
    QCOMPARE(doc.undoName(), QStringLiteral("Insert Blank Page"));

    // At the end: the last page's size.
    QVERIFY(doc.insertBlankPage(count + 1));
    QCOMPARE(doc.pageCount(), count + 2);
    QCOMPARE(doc.pageSize(count + 1), doc.pageSize(count));

    QVERIFY(doc.undo());
    QVERIFY(doc.undo());
    QCOMPARE(doc.pageCount(), count);
    QVERIFY(doc.redo());
    QVERIFY(doc.save());
    auto saved = reopen();
    QCOMPARE(saved->pageCount(), count + 1);
    QCOMPARE(saved->pageSize(4), landscape);
}

void AnnotationsTest::documentInsertsPagesFromFiles()
{
    // Another PDF, with an annotation on its first page.
    const QString other = m_dir.filePath(QStringLiteral("other.pdf"));
    QFile::remove(other);
    QVERIFY(QFile::copy(kText, other));
    QFile::setPermissions(other, QFile::ReadOwner | QFile::WriteOwner);
    {
        QString error;
        auto source = MuDocument::open(other, &error);
        QVERIFY(source);
        QVERIFY(source->deletePages({2, 3, 4, 5, 6, 7, 8, 9, 10, 11}));
        QVERIFY(source->addNote(0, QPointF(100, 100), kYellow, QStringLiteral("Comes along")) > 0);
        QVERIFY(source->save(other, &error));
    }

    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    const int count = doc.pageCount();
    const QUrl url = QUrl::fromLocalFile(other);

    // Twice, after the first page.
    QCOMPARE(doc.insertPages({url, url}, 1), 4);
    QCOMPARE(doc.pageCount(), count + 4);
    QCOMPARE(titles(*doc.engine()).mid(0, 6), QList<int>({1, 1, 2, 1, 2, 2}));
    QCOMPARE(doc.undoName(), QStringLiteral("Insert Pages"));
    QCOMPARE(doc.engine()->annotations(1).size(), 1);
    QCOMPARE(doc.engine()->annotations(1).first().contents, QStringLiteral("Comes along"));
    QCOMPARE(doc.engine()->annotations(3).size(), 1);
    QVERIFY(doc.undo());
    QCOMPARE(doc.pageCount(), count);

    // Some pages of a file, in the order given.
    QCOMPARE(doc.insertPages({url}, 0, QVariantList{1, 0}), 2);
    QCOMPARE(titles(*doc.engine()).mid(0, 3), QList<int>({2, 1, 1}));
    QCOMPARE(doc.engine()->annotations(1).size(), 1);
    QCOMPARE(doc.insertPages({url}, 0, QVariantList{5}), 0);
    QVERIFY(doc.lastError().contains(QStringLiteral("no page 6")));
    QVERIFY(doc.undo());
    QCOMPARE(PdfDocument::pageCountOfFile(url), 2);
    QCOMPARE(PdfDocument::pageCountOfFile(QUrl::fromLocalFile(QStringLiteral(POSTILLA_TEST_DATA "/locked.pdf"))), -2);
    QCOMPARE(PdfDocument::pageCountOfFile(QUrl::fromLocalFile(m_dir.filePath(QStringLiteral("none.pdf")))), -1);

    // A merge: at the end.
    QCOMPARE(doc.insertPages({url}, count), 2);
    QCOMPARE(titles(*doc.engine()).mid(count - 1), QList<int>({count, 1, 2}));

    // A file that isn't a PDF, or is locked: nothing changes.
    const QString notPdf = m_dir.filePath(QStringLiteral("not.pdf"));
    {
        QFile file(notPdf);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("not a PDF");
    }
    QCOMPARE(doc.insertPages({url, QUrl::fromLocalFile(notPdf)}, 0), 0);
    QVERIFY(doc.lastError().contains(QStringLiteral("not.pdf")));
    QCOMPARE(doc.insertPages({QUrl::fromLocalFile(QStringLiteral(POSTILLA_TEST_DATA "/locked.pdf"))}, 0), 0);
    QVERIFY(doc.lastError().contains(QStringLiteral("password")));
    QCOMPARE(doc.pageCount(), count + 2);

    QVERIFY(doc.save());
    auto saved = reopen();
    QCOMPARE(saved->pageCount(), count + 2);
    QCOMPARE(saved->annotations(count).size(), 1);
}

void AnnotationsTest::documentCopiesAndPastesPages()
{
    // The clipboard itself is tested in tst_annotating (this test has no GUI): here, the
    // PDF that copying makes, and pasting one.
    auto doc = openCopy();
    QVERIFY(doc);
    const int count = doc->pageCount();
    QVERIFY(doc->addNote(3, QPointF(100, 100), kYellow, QStringLiteral("On page 4")) > 0);

    // Pages 2 and 4, in document order whatever the order given.
    const QByteArray pdf = doc->pagesAsPdf({3, 1});
    QVERIFY(pdf.startsWith("%PDF"));
    MuDocument::PageSource copied;
    copied.data = pdf;
    QString error;
    QCOMPARE(doc->insertPages({copied}, 0, &error, "Paste"), 2);
    QCOMPARE(doc->undoName(), QStringLiteral("Paste Pages"));
    QCOMPARE(titles(*doc).mid(0, 4), QList<int>({2, 4, 1, 2}));
    QCOMPARE(doc->annotations(1).size(), 1);
    QCOMPARE(doc->annotations(1).first().contents, QStringLiteral("On page 4"));
    // The original keeps its note (copying only reads it).
    QCOMPARE(doc->annotations(5).size(), 1);
    QCOMPARE(doc->annotations(5).first().contents, QStringLiteral("On page 4"));

    // Into another document.
    const QString other = m_dir.filePath(QStringLiteral("paste-target.pdf"));
    QFile::remove(other);
    QVERIFY(QFile::copy(kText, other));
    QFile::setPermissions(other, QFile::ReadOwner | QFile::WriteOwner);
    auto target = MuDocument::open(other, &error);
    QVERIFY(target);
    QCOMPARE(target->insertPages({copied}, count, &error, "Paste"), 2);
    QCOMPARE(titles(*target).mid(count), QList<int>({2, 4}));

    // Not a PDF: nothing changes.
    MuDocument::PageSource junk;
    junk.data = "not a PDF";
    QCOMPARE(doc->insertPages({junk}, 0, &error, "Paste"), 0);
    QVERIFY(error.contains(QStringLiteral("copied pages")));
    QCOMPARE(doc->pageCount(), count + 2);

    QVERIFY(doc->save(m_path, &error));
    auto saved = reopen();
    QCOMPARE(saved->pageCount(), count + 2);
    QCOMPARE(saved->annotations(1).size(), 1);
}

void AnnotationsTest::parsesPageRanges()
{
    QCOMPARE(PdfDocument::parsePageRange(QStringLiteral("1–3, 7"), 7), (QVariantList{0, 1, 2, 6}));
    QCOMPARE(PdfDocument::parsePageRange(QStringLiteral(" 3-1 "), 5), (QVariantList{2, 1, 0}));
    QCOMPARE(PdfDocument::parsePageRange(QStringLiteral("2, 2, 1-2"), 5), (QVariantList{1, 0}));
    for (const char *bad : {"0", "6", "2-", "a", "1-2-3", ""})
        QVERIFY2(PdfDocument::parsePageRange(QString::fromLatin1(bad), 5).isEmpty(), bad);
}

void AnnotationsTest::documentListsAnnotations()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    QVERIFY(doc.annotationList().isEmpty());
    const QVariantList lines = doc.markupLines(2, QPointF(72, 182), QPointF(600, 182));
    QVERIFY(!lines.isEmpty());
    doc.addMarkup(2, QStringLiteral("highlight"), lines, kYellow);
    doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2);
    doc.addNote(0, QPointF(300, 100), kYellow, QStringLiteral("Hello"));

    const QVariantList list = doc.annotationList();
    QCOMPARE(list.size(), 2);
    const QVariantMap first = list[0].toMap();
    QCOMPARE(first["page"].toInt(), 0);
    const QVariantList items = first["items"].toList();
    QCOMPARE(items.size(), 2);
    // Top to bottom.
    QCOMPARE(items[0].toMap()["kind"].toString(), QStringLiteral("note"));
    QCOMPARE(items[1].toMap()["kind"].toString(), QStringLiteral("area"));
    const QVariantMap mark = list[1].toMap()["items"].toList()[0].toMap();
    QVERIFY(mark["text"].toString().contains(QStringLiteral("page 3")));
    // Only the marked line, not the start of the next.
    QVERIFY(!mark["text"].toString().contains(QStringLiteral("Line 2")));
}

void AnnotationsTest::documentReloadsChangedFile()
{
    PdfDocument doc;
    doc.setAutosave(true);
    doc.setAutoReload(true);
    doc.setSource(QUrl::fromLocalFile(m_path));
    QSignalSpy reloaded(&doc, &PdfDocument::reloaded);
    const int docId = doc.docId();

    // Another app adds an area and saves.
    {
        auto other = openCopy();
        QVERIFY(other->addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
    }
    QTRY_COMPARE_WITH_TIMEOUT(reloaded.size(), 1, 5000);
    QCOMPARE(doc.annotations(0).size(), 1);
    QVERIFY(doc.docId() != docId);
    QVERIFY(!doc.isModified());
    QVERIFY(!doc.changedOnDisk());

    // Our own saves aren't changes on disk.
    doc.addArea(1, QRectF(100, 400, 100, 50), kBlue, 2);
    QVERIFY(doc.save());
    QTest::qWait(1000);
    QCOMPARE(reloaded.size(), 1);
}

void AnnotationsTest::documentWaitsWhenBothChanged()
{
    PdfDocument doc;
    doc.setAutosave(true);
    doc.setSource(QUrl::fromLocalFile(m_path));
    doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2);
    QVERIFY(doc.isModified());
    {
        auto other = openCopy();
        QVERIFY(other->addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
    }
    QTRY_VERIFY_WITH_TIMEOUT(doc.changedOnDisk(), 5000);
    // Nothing is saved over the other version meanwhile.
    QTest::qWait(2000);
    QCOMPARE(reopen()->annotations(0).size(), 0);
    QCOMPARE(reopen()->annotations(1).size(), 1);

    // Keep Mine: still unsaved, even with autosave, until Save writes it over theirs.
    doc.keepChanges();
    QVERIFY(!doc.changedOnDisk());
    QVERIFY(doc.isModified());
    QTest::qWait(2500);
    QCOMPARE(reopen()->annotations(1).size(), 1);
    QVERIFY(doc.save());
    QVERIFY(!doc.isModified());
    QCOMPARE(reopen()->annotations(0).size(), 1);
    QCOMPARE(reopen()->annotations(1).size(), 0);
}

void AnnotationsTest::documentWithoutAutosaveWaitsForSave()
{
    {
        PdfDocument doc;
        doc.setSource(QUrl::fromLocalFile(m_path));
        QVERIFY(!doc.autosave());
        QVERIFY(doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QTest::qWait(2500);
        QVERIFY(doc.isModified());
        QCOMPARE(reopen()->annotations(0).size(), 0);
        QVERIFY(doc.save());
        QVERIFY(!doc.isModified());
        QCOMPARE(reopen()->annotations(0).size(), 1);
        // Closing doesn't save either (the window asks first).
        QVERIFY(doc.addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
    }
    QCOMPARE(reopen()->annotations(1).size(), 0);

    // Turning autosave on saves what's waiting.
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    QVERIFY(doc.addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
    doc.setAutosave(true);
    QTRY_VERIFY_WITH_TIMEOUT(!doc.isModified(), 5000);
}

void AnnotationsTest::documentWithoutAutosaveAsksBeforeReloading()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    QSignalSpy reloaded(&doc, &PdfDocument::reloaded);
    {
        auto other = openCopy();
        QVERIFY(other->addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
    }
    // Not read again on its own, even without changes here.
    QTRY_VERIFY_WITH_TIMEOUT(doc.changedOnDisk(), 5000);
    QCOMPARE(reloaded.size(), 0);
    QCOMPARE(doc.annotations(0).size(), 0);

    // Ignore: nothing changes, and the same version isn't news again.
    doc.keepChanges();
    QVERIFY(!doc.changedOnDisk());
    QTest::qWait(500);
    QVERIFY(!doc.changedOnDisk());

    // Another change, then Reload.
    {
        auto other = openCopy();
        QVERIFY(other->addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
    }
    QTRY_VERIFY_WITH_TIMEOUT(doc.changedOnDisk(), 5000);
    QVERIFY(doc.reload());
    QVERIFY(!doc.changedOnDisk());
    QCOMPARE(doc.annotations(0).size(), 1);
    QCOMPARE(doc.annotations(1).size(), 1);
}

void AnnotationsTest::signedDocumentIsNeverSavedByItself()
{
    // A signature dictionary's /ByteRange is all the check looks for.
    {
        QFile file(m_path);
        QVERIFY(file.open(QIODevice::Append));
        file.write("\n%/ByteRange [0 10 20 30]\n");
    }
    QVERIFY(PdfDocument::isSignedFile(m_path));
    QVERIFY(!PdfDocument::isSignedFile(kText));
    {
        PdfDocument doc;
        doc.setAutosave(true);
        doc.setSource(QUrl::fromLocalFile(m_path));
        QCOMPARE(doc.status(), PdfDocument::Ready);
        QVERIFY(doc.protectsSignatures());
        QVERIFY(doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QTest::qWait(2500);
        QVERIFY(doc.isModified());
    }
    QCOMPARE(reopen()->annotations(0).size(), 0);

    // Saved when asked; the signatures are broken then, so autosave may go on.
    PdfDocument doc;
    doc.setAutosave(true);
    doc.setSource(QUrl::fromLocalFile(m_path));
    QVERIFY(doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
    QVERIFY(doc.save());
    QVERIFY(!doc.protectsSignatures());
    QVERIFY(doc.addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
    QTRY_VERIFY_WITH_TIMEOUT(!doc.isModified(), 5000);
}

void AnnotationsTest::documentSavesAsAndCopies()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    QSignalSpy source(&doc, &PdfDocument::sourceChanged);
    QVERIFY(doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);

    // A copy: the document stays with its file, still unsaved.
    const QString copy = m_dir.filePath(QStringLiteral("copy.pdf"));
    QVERIFY(doc.saveCopy(QUrl::fromLocalFile(copy)));
    QVERIFY(doc.isModified());
    QCOMPARE(doc.filePath(), m_path);
    QCOMPARE(source.size(), 0);
    QString error;
    QCOMPARE(MuDocument::open(copy, &error)->annotations(0).size(), 1);
    QCOMPARE(reopen()->annotations(0).size(), 0);

    // Save As: the document moves to the new file; the old one is left as it was.
    const QString other = m_dir.filePath(QStringLiteral("other.pdf"));
    QVERIFY(doc.saveAs(QUrl::fromLocalFile(other)));
    QVERIFY(!doc.isModified());
    QCOMPARE(doc.filePath(), other);
    QCOMPARE(doc.fileName(), QStringLiteral("other"));
    QCOMPARE(source.size(), 1);
    QCOMPARE(MuDocument::open(other, &error)->annotations(0).size(), 1);
    QCOMPARE(reopen()->annotations(0).size(), 0);

    // Later saves go there, and it's the new file that's watched.
    QVERIFY(doc.addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
    QVERIFY(doc.save());
    QCOMPARE(MuDocument::open(other, &error)->annotations(1).size(), 1);
    {
        auto changer = MuDocument::open(other, &error);
        QVERIFY(changer->addArea(2, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QVERIFY(changer->save(other, &error));
    }
    QTRY_VERIFY_WITH_TIMEOUT(doc.changedOnDisk(), 5000);
}

void AnnotationsTest::ignoredChangeCountsAsUnsaved()
{
    PdfDocument doc;
    doc.setSource(QUrl::fromLocalFile(m_path));
    {
        auto other = openCopy();
        QVERIFY(other->addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
    }
    QTRY_VERIFY_WITH_TIMEOUT(doc.changedOnDisk(), 5000);
    QVERIFY(!doc.isModified());

    // Ignore: nothing was edited here, but what's shown isn't the file any more.
    doc.keepChanges();
    QVERIFY(doc.isModified());
    QVERIFY(!doc.isEdited());
    QVERIFY(doc.differsFromDisk());
    QVERIFY(!doc.fileChangedSinceRead());

    // Not written by itself, even with autosave…
    doc.setAutosave(true);
    QTest::qWait(2500);
    QCOMPARE(reopen()->annotations(0).size(), 1);

    // …but Save writes the version shown over theirs.
    QVERIFY(doc.save());
    QVERIFY(!doc.isModified());
    QVERIFY(!doc.differsFromDisk());
    QCOMPARE(reopen()->annotations(0).size(), 0);
}

void AnnotationsTest::closingDoesNotSaveOverNewerFile()
{
    {
        PdfDocument doc;
        doc.setAutosave(true);
        doc.setSource(QUrl::fromLocalFile(m_path));
        QVERIFY(doc.addArea(0, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QVERIFY(!doc.fileChangedSinceRead());
        // Another app saves just before the tab closes, before the watcher reports it.
        auto other = openCopy();
        QVERIFY(other->addArea(1, QRectF(100, 400, 100, 50), kBlue, 2) > 0);
        QString error;
        QVERIFY(other->save(m_path, &error));
        QVERIFY(doc.fileChangedSinceRead());
    }
    // Theirs is kept: the window would have asked.
    QCOMPARE(reopen()->annotations(0).size(), 0);
    QCOMPARE(reopen()->annotations(1).size(), 1);
}

namespace {

MuDocument::Field field(const QList<MuDocument::Field> &fields, const QString &name, int nth = 0)
{
    for (const auto &f : fields)
        if (f.name == name && nth-- == 0)
            return f;
    return {};
}

} // namespace

void AnnotationsTest::readsFormFields()
{
    auto doc = openForm();
    QVERIFY(doc);
    const auto fields = doc->fields(0);
    using T = MuDocument::FieldType;
    QCOMPARE(field(fields, "name").type, T::Text);
    QVERIFY(near(field(fields, "name").rect, QRectF(150, 80, 250, 20)));
    QVERIFY(field(fields, "address").multiline);
    QCOMPARE(field(fields, "zip").maxLength, 5);
    QVERIFY(field(fields, "id").readOnly);
    QCOMPARE(field(fields, "id").value, QStringLiteral("A-1234"));
    QCOMPARE(field(fields, "subscribe").type, T::Checkbox);
    QVERIFY(!field(fields, "subscribe").on);
    QCOMPARE(field(fields, "size").type, T::Radio);
    QCOMPARE(field(fields, "country").type, T::Combo);
    QCOMPARE(field(fields, "country").options,
             QStringList({"Japan", "Italy", "France", "Germany"}));
    QCOMPARE(field(fields, "colour").type, T::List);
    QCOMPARE(field(fields, "signature").type, T::Signature);
    QVERIFY(!field(fields, "signature").signedField);
    // The second widget of "name", on page 2.
    QCOMPARE(field(doc->fields(1), "name").type, T::Text);
    // Fields aren't annotations.
    QVERIFY(doc->annotations(0).isEmpty());
}

void AnnotationsTest::fillsFormFields()
{
    {
        auto doc = openForm();
        const int name = field(doc->fields(0), "name").id;
        const int country = field(doc->fields(0), "country").id;
        const int id = field(doc->fields(0), "id").id;
        QVERIFY(doc->setFieldValue(0, name, QStringLiteral("Ada Lovelace")));
        QCOMPARE(doc->undoName(), QStringLiteral("Fill Field"));
        QVERIFY(doc->isModified());
        // Every widget of the field shows it.
        QCOMPARE(field(doc->fields(1), "name").value, QStringLiteral("Ada Lovelace"));
        QVERIFY(doc->setFieldValue(0, country, QStringLiteral("Italy")));
        QCOMPARE(doc->undoName(), QStringLiteral("Choose Option"));
        // A read-only field stays as it is.
        QVERIFY(!doc->setFieldValue(0, id, QStringLiteral("B")));
        QVERIFY(doc->undo());
        QCOMPARE(field(doc->fields(0), "country").value, QString());
        QVERIFY(doc->redo());
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    }
    auto doc = reopen();
    QCOMPARE(field(doc->fields(0), "name").value, QStringLiteral("Ada Lovelace"));
    QCOMPARE(field(doc->fields(1), "name").value, QStringLiteral("Ada Lovelace"));
    QCOMPARE(field(doc->fields(0), "country").value, QStringLiteral("Italy"));
    QCOMPARE(field(doc->fields(0), "id").value, QStringLiteral("A-1234"));
    // Drawn on the page.
    QString error;
    const auto rect = field(doc->fields(0), "name").rect;
    QVERIFY(inked(doc->render(0, 1, &error), rect.adjusted(2, 2, -2, -2)) > 20);
}

void AnnotationsTest::togglesButtons()
{
    {
        auto doc = openForm();
        const int box = field(doc->fields(0), "subscribe").id;
        QVERIFY(doc->toggleField(0, box));
        QCOMPARE(doc->undoName(), QStringLiteral("Tick Box"));
        QVERIFY(field(doc->fields(0), "subscribe").on);
        QVERIFY(doc->toggleField(0, box));
        QCOMPARE(doc->undoName(), QStringLiteral("Untick Box"));
        QVERIFY(!field(doc->fields(0), "subscribe").on);
        QVERIFY(doc->undo());
        QVERIFY(field(doc->fields(0), "subscribe").on);

        const int medium = field(doc->fields(0), "size", 1).id;
        const int large = field(doc->fields(0), "size", 2).id;
        QVERIFY(doc->toggleField(0, medium));
        QCOMPARE(doc->undoName(), QStringLiteral("Choose Option"));
        QVERIFY(doc->toggleField(0, large));
        QVERIFY(!field(doc->fields(0), "size", 1).on);
        QVERIFY(field(doc->fields(0), "size", 2).on);
        QVERIFY(doc->undo());
        QVERIFY(field(doc->fields(0), "size", 1).on);
        QVERIFY(!field(doc->fields(0), "size", 2).on);
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    }
    auto doc = reopen();
    const auto fields = doc->fields(0);
    QVERIFY(field(fields, "subscribe").on);
    QVERIFY(!field(fields, "size", 0).on);
    QVERIFY(field(fields, "size", 1).on);
    QVERIFY(!field(fields, "size", 2).on);
}

void AnnotationsTest::addsStamps()
{
    MuDocument::StampDrawing approved;
    approved.kind = QStringLiteral("Approved");
    approved.standardName = QStringLiteral("Approved");
    approved.size = QSizeF(150, 40);
    approved.fill.addText(QPointF(10, 30), QFont(QStringLiteral("Helvetica"), 20), QStringLiteral("APPROVED"));
    approved.stroke.addRoundedRect(QRectF(1, 1, 148, 38), 6, 6);
    approved.strokeWidth = 2;
    approved.color = QColor(20, 140, 60);

    MuDocument::StampDrawing signature;
    signature.kind = QStringLiteral("Signature");
    signature.size = QSizeF(200, 60);
    signature.stroke.moveTo(10, 50);
    signature.stroke.cubicTo(60, 0, 120, 60, 190, 10);
    signature.strokeWidth = 2;
    signature.color = QColor(20, 30, 90);

    MuDocument::StampDrawing image;
    image.kind = QStringLiteral("Image");
    image.size = QSizeF(40, 20);
    image.image = QImage(40, 20, QImage::Format_RGB32);
    image.image.fill(Qt::red);

    {
        auto doc = openCopy();
        QVERIFY(doc->addStamp(0, QRectF(300, 300, 150, 40), approved) > 0);
        QCOMPARE(doc->undoName(), QStringLiteral("Add Stamp"));
        QVERIFY(doc->addStamp(0, QRectF(300, 400, 200, 60), signature) > 0);
        QCOMPARE(doc->undoName(), QStringLiteral("Add Signature"));
        QVERIFY(doc->addStamp(0, QRectF(300, 500, 80, 40), image) > 0);
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    }
    auto doc = reopen();
    const auto stamps = doc->annotations(0);
    QCOMPARE(stamps.size(), 3);
    QCOMPARE(stamps[0].kind, MuDocument::AnnotationKind::Stamp);
    QCOMPARE(stamps[0].stampKind, QStringLiteral("Approved"));
    QCOMPARE(stamps[1].stampKind, QStringLiteral("Signature"));
    QCOMPARE(stamps[2].stampKind, QStringLiteral("Image"));
    QVERIFY(near(stamps[1].rect, QRectF(300, 400, 200, 60)));

    QString error;
    const QImage page = doc->render(0, 1, &error);
    QVERIFY(inked(page, QRectF(300, 300, 150, 40)) > 200);
    QVERIFY(inked(page, QRectF(300, 400, 200, 60)) > 100);
    const QColor red = page.pixelColor(340, 520);
    QVERIFY(red.red() > 200 && red.green() < 60 && red.blue() < 60);
}

void AnnotationsTest::stampsKeepTheirPictureWhenMoved()
{
    MuDocument::StampDrawing image;
    image.kind = QStringLiteral("Image");
    image.size = QSizeF(40, 20);
    image.image = QImage(40, 20, QImage::Format_RGB32);
    image.image.fill(Qt::blue);
    QString error;
    const int before = inked(openCopy()->render(0, 1, &error), QRectF(100, 300, 40, 20));
    {
        auto doc = openCopy();
        const int id = doc->addStamp(0, QRectF(100, 300, 40, 20), image);
        QVERIFY(doc->setStampRect(0, id, QRectF(200, 400, 120, 60)));
        QString error;
        QVERIFY2(doc->save(m_path, &error), qPrintable(error));
    }
    auto doc = reopen();
    QVERIFY(near(doc->annotations(0).value(0).rect, QRectF(200, 400, 120, 60)));
    const QImage page = doc->render(0, 1, &error);
    QCOMPARE(inked(page, QRectF(100, 300, 40, 20)), before);
    // Scaled to fill the new rectangle.
    for (const QPointF p : {QPointF(205, 405), QPointF(260, 430), QPointF(315, 455)}) {
        const QColor c = page.pixelColor(p.toPoint());
        QVERIFY2(c.blue() > 200 && c.red() < 60, qPrintable(c.name()));
    }
}

QTEST_MAIN(AnnotationsTest)
#include "tst_annotations.moc"
