// SPDX-License-Identifier: GPL-3.0-or-later
// Making and editing annotations in the real interface (offscreen): each tool with the
// mouse, the markup bar, notes, selecting, moving, resizing, joining, undo and saving.
// Works on a copy of the test PDF.

#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "PageImageProvider.h"
#include "PdfDocument.h"
#include "Stamps.h"
#include "Platform.h"
#include "TextSelection.h"
#include "Workspace.h"
#include "engine/MuDocument.h"

#include <QFontMetricsF>
#include <QGuiApplication>
#include <functional>
#include <QQmlApplicationEngine>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QPointer>
#include <QSettings>
#include <QStandardPaths>
#include <QStyleHints>
#include <QTemporaryDir>
#include <QtQml/qqmlextensionplugin.h>
#include <QJSValue>
#include <QtTest>

Q_IMPORT_QML_PLUGIN(PostillaPlugin)

namespace {

const QString kText = QStringLiteral(POSTILLA_TEST_DATA "/text.pdf");
// In text.pdf, line L has its baseline (187 + 17 (L - 1)) points from the top and starts
// 72 points from the left.
constexpr qreal kLeft = 72;
qreal lineY(int line) { return 187 + 17 * (line - 1) - 4; }

/// The item called `name` under `root` in the visual tree (Repeater items aren't
/// QObject children, so findChild misses them).
QQuickItem *findItem(QQuickItem *root, const QString &name)
{
    if (!root)
        return nullptr;
    if (root->objectName() == name)
        return root;
    for (QQuickItem *child : root->childItems()) {
        if (QQuickItem *found = findItem(child, name))
            return found;
    }
    return nullptr;
}

} // namespace

class AnnotatingTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void cleanupTestCase();

    void pagesScrollClearOfOpenToolbar();
    void markupBarHighlightsSelection();
    void highlightToolMarksDraggedText();
    void penDraws();
    void areaToolDragsBox();
    void tinyAreaIsIgnored();
    void notePlacedAndTyped();
    void emptyNoteGoes();
    void undoAndRedoFromKeyboard();
    void selectToolSelects();
    void handSelectsAnnotations();
    void dragMovesDrawing();
    void gripResizesArea();
    void barRecolours();
    void markColourCarriesOpacity();
    void formatBarStylesArea();
    void formatBarColoursFill();
    void areaToolFills();
    void deleteKeyDeletes();
    void touchingHighlightsJoin();
    void rangeHandleChangesText();
    void noteOnMark();
    void penPlacesLine();
    void linePointsMoveAndBend();
    void lineCloses();
    void toolClickSelectsItsOwn();
    void penDrawsDashed();
    void textToolPlacesAndTypes();
    void emptyTextBoxGoes();
    void textToolDragsWidth();
    void textBoxEditedInOneStep();
    void formatBarStylesText();
    void formatBarChoosesAnyFont();
    void textBoxResizesAndRecolours();
    void savesToFile();
    void annotationsPanelLists();
    void underlineToolDrawsSquiggly();
    void textEditsReplaceAndInsert();
    void overviewRotatesAndDeletes();
    void overviewMovesAndInsertsPages();
    void rangeHandlesFollowTurnedText();
    void readsFileChangedOnDisk();
    void asksWhenBothChanged();
    void preferencesChangeSaving();
    // Closes the document: keep it last.
    void asksBeforeClosingUnsaved();

private:
    QPointF windowPoint(int page, qreal x, qreal y);
    void selectTool(const QString &tool);
    void drag(const QList<QPointF> &points);
    void click(QQuickItem *item);
    QVariantList annotations(int page) { return m_document->annotations(page); }
    QVariantMap annotation(int id);
    int selectedId();
    void clickAt(qreal x, qreal y);
    QList<QPointF> linePoints(int id);
    void setPenStroke(const QString &stroke);
    void setSetting(const char *name, const QString &value);
    QQuickItem *formatBar() { return findItem(m_window->contentItem(), QStringLiteral("formatBar")); }
    /// Back to the tools' standard styles (the format bar changes them with a selected annotation).
    void resetToolStyles();
    /// Types `text` into whatever has the focus.
    void type(const QString &text);
    QQuickItem *textEditor() { return m_pages->findChild<QQuickItem *>(QStringLiteral("textEditor")); }
    QQuickItem *textInput() { return findItem(textEditor(), QStringLiteral("textEditorInput")); }
    /// The text boxes on page 0, in the order they were added.
    QVariantList textBoxes();
    void waitBetweenClicks() { QTest::qWait(QGuiApplication::styleHints()->mouseDoubleClickInterval() + 50); }

    QTemporaryDir m_dir;
    QString m_path;
    std::unique_ptr<QQmlApplicationEngine> m_engine;
    QQuickWindow *m_window = nullptr;
    QQuickItem *m_pane = nullptr;
    QQuickItem *m_pages = nullptr;
    PdfDocument *m_document = nullptr;
    int m_line = 0;
};

void AnnotatingTest::initTestCase()
{
    QStandardPaths::setTestModeEnabled(true);
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("arielsboiardi.github.io"));
    QCoreApplication::setApplicationName(QStringLiteral("PostillaTests"));
    QVERIFY(m_dir.isValid());
    // Keep the tests' settings away from the app's own.
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_dir.filePath(QStringLiteral("settings")));

    // A copy: the fixture is never written.
    m_path = m_dir.filePath(QStringLiteral("text.pdf"));
    QVERIFY(QFile::copy(kText, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);

    // These tests expect changes to be saved and files read again on their own.
    QSettings().setValue(QStringLiteral("autosave"), true);
    QSettings().setValue(QStringLiteral("autoReload"), true);

    m_engine = std::make_unique<QQmlApplicationEngine>();
    m_engine->addImageProvider(QStringLiteral("pages"), new PageImageProvider);
    m_engine->addImageProvider(QStringLiteral("icon"), new IconProvider);
    m_engine->addImageProvider(QStringLiteral("filethumb"), new FileThumbnailProvider);
    m_engine->addImageProvider(QStringLiteral("stamps"), new StampImageProvider);
    m_engine->setInitialProperties({{QStringLiteral("initialFile"), QUrl::fromLocalFile(m_path)}});
    m_engine->loadFromModule("Postilla", "Main");
    QVERIFY(!m_engine->rootObjects().isEmpty());
    m_window = qobject_cast<QQuickWindow *>(m_engine->rootObjects().constFirst());
    QVERIFY(m_window);
    QVERIFY(QTest::qWaitForWindowExposed(m_window));
    QTRY_VERIFY(m_window->property("currentPane").value<QQuickItem *>());
    m_pane = m_window->property("currentPane").value<QQuickItem *>();
    m_pages = m_pane->property("view").value<QQuickItem *>();
    m_document = m_pane->property("document").value<PdfDocument *>();
    QVERIFY(m_pages && m_document);
    QTRY_VERIFY(windowPoint(0, kLeft, lineY(1)).x() >= 0);
    QVERIFY(m_document->canAnnotate());
}

void AnnotatingTest::cleanupTestCase()
{
    m_engine.reset();
}

QPointF AnnotatingTest::windowPoint(int page, qreal x, qreal y)
{
    QVariant result;
    QMetaObject::invokeMethod(m_pages, "viewPoint", Q_RETURN_ARG(QVariant, result),
                              Q_ARG(QVariant, page), Q_ARG(QVariant, x), Q_ARG(QVariant, y));
    if (!result.isValid() || result.isNull())
        return QPointF(-1, -1);
    return m_pages->mapToScene(result.toPointF());
}

void AnnotatingTest::selectTool(const QString &tool)
{
    QMetaObject::invokeMethod(m_pane, "selectTool", Q_ARG(QVariant, tool));
    QCOMPARE(m_pane->property("tool").toString(), tool);
}

/// A drag through page-0 points.
void AnnotatingTest::drag(const QList<QPointF> &points)
{
    waitBetweenClicks();
    const QPoint first = windowPoint(0, points.first().x(), points.first().y()).toPoint();
    QTest::mousePress(m_window, Qt::LeftButton, {}, first);
    QPoint last = first;
    for (const QPointF &p : points.mid(1)) {
        last = windowPoint(0, p.x(), p.y()).toPoint();
        QTest::mouseMove(m_window, last);
    }
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, last);
}

void AnnotatingTest::click(QQuickItem *item)
{
    QVERIFY(item);
    QVERIFY(item->isVisible());
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, item->mapToScene(QPointF(item->width() / 2, item->height() / 2)).toPoint());
}

QVariantMap AnnotatingTest::annotation(int id)
{
    for (const QVariant &a : annotations(0)) {
        if (a.toMap()["id"].toInt() == id)
            return a.toMap();
    }
    return {};
}

int AnnotatingTest::selectedId()
{
    const QJSValue selected = m_pages->property("selectedAnnotation").value<QJSValue>();
    return selected.isObject() ? selected.property("id").toInt() : 0;
}

/// A click at a page-0 point.
void AnnotatingTest::clickAt(qreal x, qreal y)
{
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, x, y).toPoint());
}

/// With a mode open the pages stay where they are, but scroll clear of the taller toolbar
/// and the format bar.
void AnnotatingTest::pagesScrollClearOfOpenToolbar()
{
    selectTool(QStringLiteral("hand"));
    const auto minY = [this] {
        return m_pages->property("originY").toReal() - m_pages->property("topMargin").toReal();
    };
    const qreal resting = minY();
    m_pages->setProperty("contentY", resting);

    selectTool(QStringLiteral("underline"));
    QTRY_VERIFY(formatBar()->isVisible());
    QTest::qWait(400); // the toolbar has grown
    QCOMPARE(m_pages->property("contentY").toReal(), resting);

    QVERIFY(minY() < resting);
    m_pages->setProperty("contentY", minY());
    const qreal barBottom = formatBar()->mapToScene(QPointF(0, formatBar()->height())).y();
    QVERIFY(windowPoint(0, 0, 0).y() > barBottom);

    // Closing takes the room away again.
    QVERIFY(m_pane->setProperty("mode", QStringLiteral("view")));
    selectTool(QStringLiteral("hand"));
    QTRY_COMPARE(m_pages->property("contentY").toReal(), resting);
}

void AnnotatingTest::markupBarHighlightsSelection()
{
    selectTool(QStringLiteral("hand"));
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("markupBar"));
    QVERIFY(bar);
    QVERIFY(!bar->isVisible());

    drag({{kLeft + 1, lineY(1)}, {120, lineY(1)}, {200, lineY(1)}});
    auto *selection = m_pages->property("selection").value<TextSelection *>();
    QVERIFY(selection->hasSelection());
    QTRY_VERIFY(bar->isVisible());

    click(findItem(bar, QStringLiteral("markup-green")));
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), 1);
    const QVariantMap a = list[0].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("highlight"));
    QCOMPARE(a["lines"].toList().size(), 1);
    QCOMPARE(a["color"].value<QColor>().name(), QStringLiteral("#4dcc59"));
    QVERIFY(!selection->hasSelection());
    QVERIFY(!bar->isVisible());
}

void AnnotatingTest::highlightToolMarksDraggedText()
{
    selectTool(QStringLiteral("underline"));
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("annotate"));
    // Two lines: one underline, a rectangle per line.
    drag({{kLeft + 1, lineY(3)}, {200, lineY(4)}, {250, lineY(4)}});
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), 2);
    const QVariantMap a = list[1].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("underline"));
    QCOMPARE(a["lines"].toList().size(), 2);
    // Lines meet without overlapping, so the colour is even.
    const QVariantMap first = a["lines"].toList()[0].toMap(), second = a["lines"].toList()[1].toMap();
    QVERIFY(first["y"].toReal() + first["height"].toReal() <= second["y"].toReal() + 0.01);
    QVERIFY(!m_pages->property("selection").value<TextSelection *>()->hasSelection());
    // The bar is for the reading tools.
    QVERIFY(!m_pages->findChild<QQuickItem *>(QStringLiteral("markupBar"))->isVisible());
}

void AnnotatingTest::penDraws()
{
    selectTool(QStringLiteral("ink"));
    // Over the text too: the pen draws, it doesn't select.
    drag({{100, lineY(6)}, {150, lineY(8)}, {200, lineY(6)}, {250, lineY(8)}});
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), 3);
    const QVariantMap a = list[2].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("ink"));
    QCOMPARE(a["strokes"].toList().size(), 1);
    QVERIFY(a["strokes"].toList()[0].toList().size() >= 4);
    QCOMPARE(a["lineWidth"].toReal(), 2.0);
    QVERIFY(!m_pages->property("selection").value<TextSelection *>()->hasSelection());
}

void AnnotatingTest::areaToolDragsBox()
{
    selectTool(QStringLiteral("area"));
    drag({{100, lineY(12)}, {200, lineY(14)}, {300, lineY(16)}});
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), 4);
    const QVariantMap a = list[3].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("area"));
    // The box plus half the line width each side; the mouse moves in whole pixels.
    QVERIFY(qAbs(a["width"].toReal() - 202) < 3);
    QVERIFY(qAbs(a["height"].toReal() - (lineY(16) - lineY(12) + 2)) < 3);
}

void AnnotatingTest::tinyAreaIsIgnored()
{
    drag({{400, lineY(20)}, {401, lineY(20)}});
    QCOMPARE(annotations(0).size(), 4);
}

void AnnotatingTest::notePlacedAndTyped()
{
    selectTool(QStringLiteral("note"));
    auto *card = m_pages->findChild<QQuickItem *>(QStringLiteral("noteCard"));
    QVERIFY(card);
    QVERIFY(!card->isVisible());
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, 560, lineY(18)).toPoint());
    QCOMPARE(annotations(0).size(), 5);
    QTRY_VERIFY(card->isVisible());
    QTRY_VERIFY(card->findChild<QQuickItem *>(QStringLiteral("noteText"))->hasActiveFocus());
    for (const QChar c : QStringLiteral("Read this")) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!card->isVisible());
    const QVariantMap a = annotations(0)[4].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("note"));
    QCOMPARE(a["contents"].toString(), QStringLiteral("Read this"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Edit Note"));
}

void AnnotatingTest::emptyNoteGoes()
{
    auto *card = m_pages->findChild<QQuickItem *>(QStringLiteral("noteCard"));
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, 560, lineY(10)).toPoint());
    QCOMPARE(annotations(0).size(), 6);
    QTRY_VERIFY(card->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), 5);
    // Taken back, not deleted: nothing to undo about it.
    QCOMPARE(m_document->undoName(), QStringLiteral("Edit Note"));
}

void AnnotatingTest::undoAndRedoFromKeyboard()
{
    selectTool(QStringLiteral("hand"));
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier); // the note's text
    QCOMPARE(annotations(0)[4].toMap()["contents"].toString(), QString());
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier); // the note
    QCOMPARE(annotations(0).size(), 4);
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier | Qt::ShiftModifier);
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier | Qt::ShiftModifier);
    QCOMPARE(annotations(0).size(), 5);
    QCOMPARE(annotations(0)[4].toMap()["contents"].toString(), QStringLiteral("Read this"));
}

void AnnotatingTest::selectToolSelects()
{
    selectTool(QStringLiteral("select"));
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QVERIFY(bar);
    QVERIFY(!bar->isVisible());

    // On the drawing's stroke (through (150, line 8)).
    clickAt(150, lineY(8));
    const int ink = annotations(0)[2].toMap()["id"].toInt();
    QCOMPARE(selectedId(), ink);
    QTRY_VERIFY(bar->isVisible());
    // Its line's settings, in the format bar.
    QQuickItem *format = formatBar();
    QVERIFY(format && format->isVisible());
    QCOMPARE(format->property("title").toString(), QStringLiteral("Selected Drawing"));
    QVERIFY(findItem(format, QStringLiteral("formatWidth"))->isVisible());
    QVERIFY(!findItem(format, QStringLiteral("formatOutline"))->isVisible());
    QVERIFY(!findItem(format, QStringLiteral("formatArrows"))->isVisible());

    // Off it: nothing.
    clickAt(500, lineY(10));
    QCOMPARE(selectedId(), 0);
    QVERIFY(!bar->isVisible());
    QVERIFY(!format->isVisible());
}

void AnnotatingTest::handSelectsAnnotations()
{
    selectTool(QStringLiteral("hand"));
    const int ink = annotations(0)[2].toMap()["id"].toInt();

    // Off (the default): a click on the drawing goes through.
    clickAt(150, lineY(8));
    QCOMPARE(selectedId(), 0);

    // On: it selects it, and leaves it where it was.
    const QVariantMap before = annotation(ink);
    m_pages->setProperty("handSelectsAnnotations", true);
    clickAt(150, lineY(8));
    QCOMPARE(selectedId(), ink);
    QCOMPARE(annotation(ink)["x"], before["x"]);
    QTRY_VERIFY(m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"))->isVisible());

    m_pages->setProperty("handSelectsAnnotations", false);
    selectTool(QStringLiteral("select"));
    clickAt(500, lineY(10));
    QCOMPARE(selectedId(), 0);
}

void AnnotatingTest::dragMovesDrawing()
{
    const int ink = annotations(0)[2].toMap()["id"].toInt();
    const QVariantMap before = annotation(ink);
    drag({{200, lineY(6)}, {210, lineY(6) + 10}, {220, lineY(6) + 15}, {230, lineY(6) + 20}});
    QCOMPARE(selectedId(), ink);
    const QVariantMap after = annotation(ink);
    QVERIFY(qAbs(after["x"].toReal() - before["x"].toReal() - 30) < 2);
    QVERIFY(qAbs(after["y"].toReal() - before["y"].toReal() - 20) < 2);
    // The whole drag is one step.
    QCOMPARE(m_document->undoName(), QStringLiteral("Move"));
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QVERIFY(qAbs(annotation(ink)["x"].toReal() - before["x"].toReal()) < 0.01);
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier | Qt::ShiftModifier);
    QVERIFY(qAbs(annotation(ink)["x"].toReal() - after["x"].toReal()) < 0.01);
}

void AnnotatingTest::gripResizesArea()
{
    const int area = annotations(0)[3].toMap()["id"].toInt();
    // Inside an area is the page's text: only its outline picks it.
    clickAt(200, lineY(14));
    QCOMPARE(selectedId(), 0);
    clickAt(100, lineY(14));
    QCOMPARE(selectedId(), area);

    const QVariantMap before = annotation(area);
    const qreal right = before["x"].toReal() + before["width"].toReal();
    const qreal bottom = before["y"].toReal() + before["height"].toReal();
    drag({{right, bottom}, {right + 20, bottom + 10}, {right + 40, bottom + 20}});
    const QVariantMap after = annotation(area);
    QVERIFY(qAbs(after["x"].toReal() - before["x"].toReal()) < 0.01);
    QVERIFY(qAbs(after["width"].toReal() - before["width"].toReal() - 40) < 2);
    QVERIFY(qAbs(after["height"].toReal() - before["height"].toReal() - 20) < 2);
    QCOMPARE(m_document->undoName(), QStringLiteral("Resize"));
    QCOMPARE(selectedId(), area);
}

void AnnotatingTest::barRecolours()
{
    const int area = selectedId();
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    click(findItem(bar, QStringLiteral("annotationColor-blue")));
    QCOMPARE(annotation(area)["color"].value<QColor>().name(), QStringLiteral("#3385fa"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Colour"));
}

void AnnotatingTest::markColourCarriesOpacity()
{
    const int area = selectedId();
    int mark = 0;
    for (const QVariant &v : annotations(0))
        if (v.toMap()["kind"].toString() == QStringLiteral("highlight")) {
            mark = v.toMap()["id"].toInt();
            break;
        }
    QVERIFY(mark > 0);
    QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, mark));
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    // A mark has no line style (no format bar): its opacity comes with its colour.
    QVERIFY(!formatBar()->isVisible());
    QQuickItem *well = findItem(bar, QStringLiteral("annotationCustomColour"));
    QVERIFY(well && well->property("allowsOpacity").toBool());
    QMetaObject::invokeMethod(well, "chosen", Q_ARG(QColor, QColor(255, 0, 0, 128)));
    QCOMPARE(annotation(mark)["color"].value<QColor>().name(), QStringLiteral("#ff0000"));
    QVERIFY(qAbs(annotation(mark)["opacity"].toReal() - 0.5) < 0.01);
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Colour"));
    QVERIFY(well->property("isSelected").toBool());
    // A preset is opaque.
    click(findItem(bar, QStringLiteral("annotationColor-blue")));
    QVERIFY(qAbs(annotation(mark)["opacity"].toReal() - 1) < 0.01);
    QVERIFY(!well->property("isSelected").toBool());

    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QVERIFY(qAbs(annotation(mark)["opacity"].toReal() - 1) < 0.01);
    QVERIFY(annotation(mark)["color"].value<QColor>().name() != QStringLiteral("#ff0000"));
    QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, area));
    QCOMPARE(selectedId(), area);
}

namespace {

/// Opens a panel button's panel; its contents.
QQuickItem *openPanel(QQuickItem *button, const QString &panelName, std::function<void(QQuickItem *)> click)
{
    click(button);
    auto *panel = button->findChild<QObject *>(panelName);
    if (!panel || !QTest::qWaitFor([&] { return panel->property("opened").toBool(); }))
        return nullptr;
    return panel->property("contentItem").value<QQuickItem *>();
}

void closePanel(QQuickItem *button, const QString &panelName)
{
    if (auto *panel = button->findChild<QObject *>(panelName))
        panel->setProperty("visible", false);
}

} // namespace

void AnnotatingTest::formatBarStylesArea()
{
    const int area = selectedId();
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    QCOMPARE(format->property("title").toString(), QStringLiteral("Selected Area"));
    const auto clicker = [this](QQuickItem *item) { click(item); };
    QQuickItem *outlineButton = findItem(format, QStringLiteral("formatOutline"));
    QQuickItem *fillButton = findItem(format, QStringLiteral("formatFill"));
    QVERIFY(outlineButton->property("active").toBool());
    QVERIFY(!fillButton->property("active").toBool());
    QVERIFY(!findItem(format, QStringLiteral("formatFillOpacity"))->isVisible());

    // Filled, at the Area tool's 50%; the Area tool fills from now on too.
    click(fillButton);
    QTRY_VERIFY(annotation(area)["filled"].toBool());
    QVERIFY(qAbs(annotation(area)["fillOpacity"].toReal() - 0.5) < 0.01);
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Fill"));
    QVERIFY(fillButton->property("active").toBool());
    QVERIFY(findItem(format, QStringLiteral("formatFillOpacity"))->isVisible());
    QQuickItem *modeSwitch = findItem(m_window->contentItem(), QStringLiteral("modeSwitch"));
    QCOMPARE(findItem(modeSwitch, QStringLiteral("areaButton"))->property("iconName").toString(),
             QStringLiteral("square-dashed-filled"));

    // No outline, then the outline back at the Area tool's thickness.
    click(outlineButton);
    QTRY_COMPARE(annotation(area)["lineWidth"].toReal(), 0.0);
    QVERIFY(!outlineButton->property("active").toBool());
    QVERIFY(!findItem(format, QStringLiteral("formatWidth"))->isVisible());
    // The fill can't go too: an area keeps one of them.
    click(fillButton);
    QVERIFY(annotation(area)["filled"].toBool());
    click(outlineButton);
    QTRY_COMPARE(annotation(area)["lineWidth"].toReal(), 2.0);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Outline"));

    // Any thickness, typed.
    QQuickItem *widthButton = findItem(format, QStringLiteral("formatWidth"));
    QQuickItem *widths = openPanel(widthButton, QStringLiteral("formatWidthPanel"), clicker);
    QVERIFY(widths);
    QQuickItem *field = findItem(widths, QStringLiteral("customWidth"));
    QVERIFY(field && field->isVisible());
    field->setProperty("text", QStringLiteral("3.5"));
    QMetaObject::invokeMethod(field, "commit");
    QVERIFY(qAbs(annotation(area)["lineWidth"].toReal() - 3.5) < 0.01);
    closePanel(widthButton, QStringLiteral("formatWidthPanel"));

    // Dotted, staying dotted at another thickness.
    QQuickItem *dashButton = findItem(format, QStringLiteral("formatDash"));
    QQuickItem *dashes = openPanel(dashButton, QStringLiteral("formatDashPanel"), clicker);
    QVERIFY(dashes);
    click(findItem(dashes, QStringLiteral("dash-dotted")));
    QCOMPARE(annotation(area)["dash"].toString(), QStringLiteral("dotted"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Line Style"));
    closePanel(dashButton, QStringLiteral("formatDashPanel"));
    widths = openPanel(widthButton, QStringLiteral("formatWidthPanel"), clicker);
    click(findItem(widths, QStringLiteral("width-4")));
    QCOMPARE(annotation(area)["lineWidth"].toReal(), 4.0);
    QCOMPARE(annotation(area)["dash"].toString(), QStringLiteral("dotted"));
    closePanel(widthButton, QStringLiteral("formatWidthPanel"));

    // The outline's opacity and the fill's, each its own (as the sliders report them when let go).
    QMetaObject::invokeMethod(findItem(format, QStringLiteral("formatOpacity")), "chosen", Q_ARG(double, 0.6));
    QMetaObject::invokeMethod(findItem(format, QStringLiteral("formatFillOpacity")), "chosen", Q_ARG(double, 0.3));
    QVERIFY(qAbs(annotation(area)["opacity"].toReal() - 0.6) < 0.01);
    QVERIFY(qAbs(annotation(area)["fillOpacity"].toReal() - 0.3) < 0.01);

    // POSTILLA_TEST_SNAPSHOT6=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT6"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }

    m_pages->forceActiveFocus();
    for (int i = 0; i < 8; ++i)
        QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QVERIFY(!annotation(area)["filled"].toBool());
    QVERIFY(qAbs(annotation(area)["opacity"].toReal() - 1) < 0.01);
    QCOMPARE(annotation(area)["dash"].toString(), QStringLiteral("solid"));
    QCOMPARE(annotation(area)["lineWidth"].toReal(), 2.0);
    resetToolStyles();
}

void AnnotatingTest::formatBarColoursFill()
{
    const int area = selectedId();
    QVERIFY(area > 0);
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    const auto clicker = [this](QQuickItem *item) { click(item); };

    // Filled: the fill's colour, linked to the outline.
    QQuickItem *colourButton = findItem(format, QStringLiteral("formatFillColour"));
    QVERIFY(!colourButton->isVisible());
    click(findItem(format, QStringLiteral("formatFill")));
    QTRY_VERIFY(annotation(area)["filled"].toBool());
    QVERIFY(!annotation(area)["fillColor"].isValid());
    QQuickItem *colours = openPanel(colourButton, QStringLiteral("formatFillColourPanel"), clicker);
    QVERIFY(colours);
    QQuickItem *same = findItem(colours, QStringLiteral("fillSameAsOutline"));
    QTRY_VERIFY(same->isVisible());
    QVERIFY(same->property("active").toBool());

    // A fill of its own colour, kept when the outline's changes.
    click(findItem(colours, QStringLiteral("fill-yellow")));
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Fill Colour"));
    QCOMPARE(annotation(area)["fillColor"].value<QColor>().name(), QStringLiteral("#ffd11a"));
    QVERIFY(!same->property("active").toBool());
    closePanel(colourButton, QStringLiteral("formatFillColourPanel"));
    click(findItem(bar, QStringLiteral("annotationColor-green")));
    QVERIFY(qAbs(annotation(area)["color"].value<QColor>().greenF() - QColor(QStringLiteral("#4dcc59")).greenF()) < 0.01);
    QCOMPARE(annotation(area)["fillColor"].value<QColor>().name(), QStringLiteral("#ffd11a"));

    // Linked again.
    colours = openPanel(colourButton, QStringLiteral("formatFillColourPanel"), clicker);
    click(findItem(colours, QStringLiteral("fillSameAsOutline")));
    QVERIFY(!annotation(area)["fillColor"].isValid());
    closePanel(colourButton, QStringLiteral("formatFillColourPanel"));

    m_pages->forceActiveFocus();
    for (int i = 0; i < 4; ++i)
        QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QVERIFY(!annotation(area)["filled"].toBool());
    resetToolStyles();
}

void AnnotatingTest::areaToolFills()
{
    const int area = selectedId();
    // The Area tool's outline and fill, in the format bar as for a selected area.
    selectTool(QStringLiteral("area"));
    QCOMPARE(selectedId(), 0);
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    QCOMPARE(format->property("title").toString(), QStringLiteral("Area"));
    QQuickItem *fillButton = findItem(format, QStringLiteral("formatFill"));
    click(fillButton);
    QTRY_VERIFY(fillButton->property("active").toBool());
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("area"));
    QVERIFY(findItem(format, QStringLiteral("formatFillOpacity"))->isVisible());

    drag({{400, lineY(12)}, {450, lineY(14)}, {500, lineY(16)}});
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), 6);
    const QVariantMap a = list[5].toMap();
    QCOMPARE(a["kind"].toString(), QStringLiteral("area"));
    QVERIFY(a["filled"].toBool());
    QVERIFY(qAbs(a["fillOpacity"].toReal() - 0.5) < 0.01);
    QVERIFY(qAbs(a["opacity"].toReal() - 1) < 0.01);

    // POSTILLA_TEST_SNAPSHOT7=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT7"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QCOMPARE(annotations(0).size(), 5);

    // Fill only: no outline.
    QQuickItem *outlineButton = findItem(format, QStringLiteral("formatOutline"));
    click(outlineButton);
    QTRY_VERIFY(!outlineButton->property("active").toBool());
    // The fill can't go too: an area keeps one of them.
    click(fillButton);
    QVERIFY(fillButton->property("active").toBool());
    drag({{520, lineY(2)}, {540, lineY(3)}, {560, lineY(4)}});
    QCOMPARE(annotations(0).size(), 6);
    QVERIFY(annotations(0)[5].toMap()["filled"].toBool());
    QCOMPARE(annotations(0)[5].toMap()["lineWidth"].toReal(), 0.0);
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QCOMPARE(annotations(0).size(), 5);
    // Back as it was: outline only, the first area picked.
    resetToolStyles();
    clickAt(100, lineY(14));
    QCOMPARE(selectedId(), area);
}

void AnnotatingTest::penDrawsDashed()
{
    // The Pen's line style, from the format bar: a dashed drawing.
    selectTool(QStringLiteral("ink"));
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    QCOMPARE(format->property("title").toString(), QStringLiteral("Pen"));
    QQuickItem *button = findItem(format, QStringLiteral("formatDash"));
    QVERIFY(button && button->isVisible());
    const auto clicker = [this](QQuickItem *item) { click(item); };
    QQuickItem *controls = openPanel(button, QStringLiteral("formatDashPanel"), clicker);
    QVERIFY(controls);
    click(findItem(controls, QStringLiteral("dash-dashed")));
    closePanel(button, QStringLiteral("formatDashPanel"));
    const int count = annotations(0).size();
    drag({{400, lineY(16)}, {450, lineY(17)}, {500, lineY(18)}});
    QCOMPARE(annotations(0).size(), count + 1);
    QCOMPARE(annotations(0)[count].toMap()["dash"].toString(), QStringLiteral("dashed"));
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QCOMPARE(annotations(0).size(), count);
    // Back to solid, and the Select tool.
    openPanel(button, QStringLiteral("formatDashPanel"), clicker);
    click(findItem(controls, QStringLiteral("dash-solid")));
    closePanel(button, QStringLiteral("formatDashPanel"));
    selectTool(QStringLiteral("select"));
    QVERIFY(!format->isVisible());
}

void AnnotatingTest::deleteKeyDeletes()
{
    QVERIFY(selectedId() > 0);
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Delete);
    QCOMPARE(annotations(0).size(), 4);
    QCOMPARE(selectedId(), 0);
    QCOMPARE(m_document->undoName(), QStringLiteral("Delete Area"));
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QCOMPARE(annotations(0).size(), 5);
}

void AnnotatingTest::touchingHighlightsJoin()
{
    // Green from inside line 1's green highlight to further along: it grows.
    selectTool(QStringLiteral("hand"));
    drag({{180, lineY(1)}, {220, lineY(1)}, {260, lineY(1)}});
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("markupBar"));
    QTRY_VERIFY(bar->isVisible());
    click(findItem(bar, QStringLiteral("markup-green")));
    QCOMPARE(annotations(0).size(), 5);
    const QVariantList lines = annotations(0)[0].toMap()["lines"].toList();
    QCOMPARE(lines.size(), 1);
    const QVariantMap line = lines[0].toMap();
    QVERIFY(line["x"].toReal() < kLeft + 1);
    QVERIFY(line["x"].toReal() + line["width"].toReal() > 255);
}

void AnnotatingTest::rangeHandleChangesText()
{
    // A click on a mark with a markup tool picks it rather than marking anything.
    selectTool(QStringLiteral("highlight"));
    const int mark = annotations(0)[0].toMap()["id"].toInt();
    clickAt(120, lineY(1));
    QCOMPARE(selectedId(), mark);
    QCOMPARE(annotations(0).size(), 5);

    // Its end handle, dragged further along the line.
    const QVariantMap line = annotation(mark)["lines"].toList()[0].toMap();
    const qreal end = line["x"].toReal() + line["width"].toReal();
    const qreal y = line["y"].toReal() + line["height"].toReal() / 2;
    // While dragged, the page leaves the mark out and a preview follows the pointer.
    waitBetweenClicks();
    QTest::mousePress(m_window, Qt::LeftButton, {}, windowPoint(0, end, y).toPoint());
    QTest::mouseMove(m_window, windowPoint(0, end + 30, y).toPoint());
    QTest::mouseMove(m_window, windowPoint(0, end + 60, y).toPoint());
    QTRY_VERIFY(annotation(mark)["hidden"].toBool());
    QCOMPARE(annotation(mark)["lines"].toList()[0].toMap(), line);
    QObject *pointer = findItem(m_pages, QStringLiteral("pagePointer"));
    QVERIFY(pointer);
    QTRY_VERIFY(!pointer->property("rangeLines").toList().isEmpty());
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, windowPoint(0, end + 60, y).toPoint());
    QVERIFY(!annotation(mark)["hidden"].toBool());
    QVERIFY(pointer->property("rangeLines").isNull() || pointer->property("rangeLines").toList().isEmpty());
    const QVariantMap after = annotation(mark)["lines"].toList()[0].toMap();
    QVERIFY(after["x"].toReal() + after["width"].toReal() > end + 40);
    QVERIFY(qAbs(after["x"].toReal() - line["x"].toReal()) < 0.5);
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Range"));
}

void AnnotatingTest::noteOnMark()
{
    selectTool(QStringLiteral("select"));
    const int mark = annotations(0)[0].toMap()["id"].toInt();
    clickAt(120, lineY(1));
    QCOMPARE(selectedId(), mark);
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    QVERIFY(!findItem(m_pages, QStringLiteral("noteMarker")));
    click(findItem(bar, QStringLiteral("annotationNote")));

    auto *card = m_pages->findChild<QQuickItem *>(QStringLiteral("noteCard"));
    QTRY_VERIFY(card->isVisible());
    QTRY_VERIFY(card->findChild<QQuickItem *>(QStringLiteral("noteText"))->hasActiveFocus());
    for (const QChar c : QStringLiteral("Why")) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotation(mark)["contents"].toString(), QStringLiteral("Why"));
    // A post-it in the margin shows it, and opens it.
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("noteMarker")));
    click(findItem(m_pages, QStringLiteral("noteMarker")));
    QTRY_VERIFY(card->isVisible());

    // Emptied, the note goes and the mark stays.
    QTRY_VERIFY(card->findChild<QQuickItem *>(QStringLiteral("noteText"))->hasActiveFocus());
    card->setProperty("text", QString());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), 5);
    QCOMPARE(annotation(mark)["contents"].toString(), QString());
    QTRY_VERIFY(!findItem(m_pages, QStringLiteral("noteMarker")));
}

QList<QPointF> AnnotatingTest::linePoints(int id)
{
    QList<QPointF> points;
    for (const QVariant &p : annotation(id)["linePoints"].toList())
        points.append(p.toPointF());
    return points;
}

void AnnotatingTest::setPenStroke(const QString &stroke)
{
    QObject *settings = m_engine->singletonInstance<QObject *>("Postilla", "AppSettings");
    QVERIFY(settings);
    settings->setProperty("penStroke", stroke);
}

void AnnotatingTest::setSetting(const char *name, const QString &value)
{
    QObject *settings = m_engine->singletonInstance<QObject *>("Postilla", "AppSettings");
    QVERIFY(settings);
    settings->setProperty(name, value);
}

void AnnotatingTest::resetToolStyles()
{
    QObject *settings = m_engine->singletonInstance<QObject *>("Postilla", "AppSettings");
    QVERIFY(settings);
    settings->setProperty("toolStylesJson", QStringLiteral("{}"));
}

/// The Pen's Line stroke: a click for each point, a double click on the last.
void AnnotatingTest::penPlacesLine()
{
    setPenStroke(QStringLiteral("line"));
    selectTool(QStringLiteral("ink"));
    // The format bar names it a Line, with its arrows.
    QTRY_COMPARE(formatBar()->property("title").toString(), QStringLiteral("Line"));
    QVERIFY(findItem(formatBar(), QStringLiteral("formatArrows"))->isVisible());
    const int before = annotations(0).size();
    clickAt(380, lineY(4));
    clickAt(440, lineY(2));
    clickAt(500, lineY(6));
    QCOMPARE(annotations(0).size(), before); // still being drawn
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, 500, lineY(6)).toPoint());
    QCOMPARE(annotations(0).size(), before + 1);
    const QVariantMap line = annotations(0).last().toMap();
    QCOMPARE(line["kind"].toString(), QStringLiteral("ink"));
    QCOMPARE(line["lineClosed"].toBool(), false);
    QCOMPARE(m_document->undoName(), QStringLiteral("Draw Line"));
    m_line = line["id"].toInt();
    // Selected, with its points shown.
    QCOMPARE(selectedId(), m_line);
    const QList<QPointF> points = linePoints(m_line);
    QCOMPARE(points.size(), 3);
    QVERIFY(QLineF(points[1], QPointF(440, lineY(2))).length() < 1.5);
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("linePoint")));
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("lineMidpoint")));
}

void AnnotatingTest::linePointsMoveAndBend()
{
    // Its middle point dragged down.
    const QPointF middle = linePoints(m_line)[1];
    drag({middle, middle + QPointF(0, 10), middle + QPointF(0, 20)});
    QVERIFY(QLineF(linePoints(m_line)[1], middle + QPointF(0, 20)).length() < 1.5);
    QCOMPARE(linePoints(m_line).size(), 3);
    QCOMPARE(m_document->undoName(), QStringLiteral("Move Point"));

    // The handle halfway along the first span pulled out: a new point there.
    QVariantList points;
    for (const QPointF &p : linePoints(m_line))
        points.append(p);
    const QPointF half = m_document->splineMidpoints(points, false).first().toPointF();
    drag({half, half + QPointF(0, -10), half + QPointF(0, -25)});
    QCOMPARE(linePoints(m_line).size(), 4);
    QVERIFY(QLineF(linePoints(m_line)[1], half + QPointF(0, -25)).length() < 1.5);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Point"));

    // A double click on that point takes it away again.
    const QPoint added = windowPoint(0, linePoints(m_line)[1].x(), linePoints(m_line)[1].y()).toPoint();
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, added);
    QTest::mouseClick(m_window, Qt::LeftButton, {}, added);
    QCOMPARE(linePoints(m_line).size(), 3);
    QCOMPARE(m_document->undoName(), QStringLiteral("Remove Point"));
}

/// A click on the first point closes the line into a loop.
void AnnotatingTest::lineCloses()
{
    const int before = annotations(0).size();
    clickAt(380, lineY(9));
    clickAt(460, lineY(9));
    clickAt(420, lineY(13));
    clickAt(380, lineY(9));
    QCOMPARE(annotations(0).size(), before + 1);
    const QVariantMap loop = annotations(0).last().toMap();
    QVERIFY(loop["lineClosed"].toBool());
    QCOMPARE(loop["linePoints"].toList().size(), 3);
    QVERIFY(m_document->removeAnnotation(0, loop["id"].toInt()));

    // Return finishes an open one; Escape with a single point drops it.
    clickAt(380, lineY(9));
    clickAt(460, lineY(9));
    m_pages->forceActiveFocus();
    QTest::keyClick(m_window, Qt::Key_Return);
    QCOMPARE(annotations(0).size(), before + 1);
    QCOMPARE(annotations(0).last().toMap()["linePoints"].toList().size(), 2);
    QVERIFY(m_document->removeAnnotation(0, annotations(0).last().toMap()["id"].toInt()));
    clickAt(380, lineY(9));
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), before);
}

/// With a drawing tool, a click on something it made selects it instead of drawing.
void AnnotatingTest::toolClickSelectsItsOwn()
{
    setPenStroke(QStringLiteral("freehand"));
    waitBetweenClicks();
    m_pages->setProperty("selectedAnnotation", QVariant());
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("ink"));
    const int before = annotations(0).size();
    const QPointF end = linePoints(m_line).last();
    clickAt(end.x(), end.y());
    QCOMPARE(annotations(0).size(), before);
    QCOMPARE(selectedId(), m_line);

    // The note tool opens a note that's there instead of adding one.
    int note = 0;
    QRectF rect;
    for (const QVariant &a : annotations(0)) {
        if (a.toMap()["kind"].toString() == QLatin1String("note")) {
            note = a.toMap()["id"].toInt();
            rect = QRectF(a.toMap()["x"].toReal(), a.toMap()["y"].toReal(),
                          a.toMap()["width"].toReal(), a.toMap()["height"].toReal());
        }
    }
    QVERIFY(note);
    selectTool(QStringLiteral("note"));
    clickAt(rect.center().x(), rect.center().y());
    QCOMPARE(annotations(0).size(), before);
    QCOMPARE(selectedId(), note);
    auto *card = m_pages->findChild<QQuickItem *>(QStringLiteral("noteCard"));
    QTRY_VERIFY(card->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QTRY_VERIFY(!card->isVisible());

    QVERIFY(m_document->removeAnnotation(0, m_line));
    selectTool(QStringLiteral("select"));
}

// ---- Text boxes --------------------------------------------------------------------
// In the blank strip between the page's heading and its first line (y 125 to 165).

void AnnotatingTest::type(const QString &text)
{
    for (const QChar c : text) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
}

QVariantList AnnotatingTest::textBoxes()
{
    QVariantList boxes;
    for (const QVariant &a : annotations(0))
        if (a.toMap()["kind"].toString() == QLatin1String("text"))
            boxes.append(a);
    return boxes;
}

void AnnotatingTest::textToolPlacesAndTypes()
{
    // The editor's fonts have the widths the boxes are drawn with, in each family, bold
    // and italic too: typed text wraps where the box will.
    const QString sample = QStringLiteral("Hamburgefonstiv WAVY quiz 0123");
    for (const QString &family : {QStringLiteral("sans"), QStringLiteral("serif"), QStringLiteral("mono")}) {
        for (int styled = 0; styled < 2; ++styled) {
            const QVariantMap style{{"family", family}, {"size", 100}, {"bold", styled == 1}, {"italic", styled == 1}};
            QFont font(m_document->textMetrics(style)["family"].toString());
            font.setPixelSize(100);
            font.setBold(styled == 1);
            font.setItalic(styled == 1);
            font.setKerning(false);
            font.setHintingPreference(QFont::PreferNoHinting);
            const qreal expected = m_document->textBoxSize(sample, style, 0).width() - 6;
            const qreal shown = QFontMetricsF(font).horizontalAdvance(sample);
            QVERIFY2(qAbs(shown - expected) <= 3,
                     qPrintable(QStringLiteral("%1 %2: %3, not %4").arg(family).arg(styled).arg(shown).arg(expected)));
        }
    }

    resetToolStyles();
    selectTool(QStringLiteral("text"));
    const int before = annotations(0).size();
    const QString undoBefore = m_document->undoName();
    QQuickItem *editor = textEditor();
    QVERIFY(editor && !editor->isVisible());

    // A click: a box growing with its text, its first line's middle at the click.
    clickAt(120, 140);
    QTRY_VERIFY(editor->isVisible());
    QTRY_VERIFY(textInput()->hasActiveFocus());
    const qreal emptyWidth = editor->width();
    type(QStringLiteral("Hello"));
    QCOMPARE(textInput()->property("text").toString(), QStringLiteral("Hello"));
    QVERIFY(editor->width() > emptyWidth - 1);
    // Not in the document until typing ends.
    QCOMPARE(annotations(0).size(), before);
    QCOMPARE(m_document->undoName(), undoBefore);
    // The format bar shows the text's settings.
    QTRY_VERIFY(formatBar()->isVisible());
    QVERIFY(findItem(formatBar(), QStringLiteral("formatBold"))->isVisible());

    // POSTILLA_TEST_SNAPSHOT8=out.png saves what typing looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT8"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }

    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!editor->isVisible());
    QCOMPARE(annotations(0).size(), before + 1);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Text Box"));
    const QVariantMap box = textBoxes().last().toMap();
    QCOMPARE(box["contents"].toString(), QStringLiteral("Hello"));
    QVERIFY(box["growsWithText"].toBool());
    QCOMPARE(box["color"].value<QColor>().name(), QStringLiteral("#000000"));
    // Its first line's middle where it was clicked (to a pixel).
    QVERIFY(qAbs(box["x"].toReal() - 118) < 1.5);
    QVERIFY(qAbs(box["y"].toReal() + 3 + 7.5 - 140) < 1.5);
    const QSizeF size = m_document->textBoxSize(QStringLiteral("Hello"), box["textStyle"].toMap(), 0);
    QVERIFY(qAbs(box["width"].toReal() - size.width()) < 0.01);
    // Selected, for its bar.
    QCOMPARE(selectedId(), box["id"].toInt());
}

void AnnotatingTest::emptyTextBoxGoes()
{
    const int before = annotations(0).size();
    const QString undoBefore = m_document->undoName();
    clickAt(250, 140);
    QTRY_VERIFY(textEditor()->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!textEditor()->isVisible());
    QCOMPARE(annotations(0).size(), before);
    QCOMPARE(m_document->undoName(), undoBefore);
}

void AnnotatingTest::textToolDragsWidth()
{
    const int before = annotations(0).size();
    // Dragged out: as wide as the drag, the text wrapping to it.
    drag({{300, 128}, {360, 134}, {420, 140}});
    QTRY_VERIFY(textEditor()->isVisible());
    QTRY_VERIFY(textInput()->hasActiveFocus());
    type(QStringLiteral("The quick brown fox jumps over"));
    // A click elsewhere ends it (and starts another box there, left empty).
    clickAt(500, 150);
    QTRY_COMPARE(annotations(0).size(), before + 1);
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), before + 1);
    const QVariantMap box = textBoxes().last().toMap();
    QVERIFY(!box["growsWithText"].toBool());
    QVERIFY(qAbs(box["width"].toReal() - 120) < 1.5);
    QVERIFY(qAbs(box["x"].toReal() - 300) < 1.5);
    // Two lines of 15 points or more.
    QVERIFY(box["height"].toReal() >= 3 + 30 + 3 - 0.01);
}

void AnnotatingTest::textBoxEditedInOneStep()
{
    QVariantMap hello = textBoxes().first().toMap();
    const int id = hello["id"].toInt();
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT10"); !path.isEmpty()) {
        QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
        QTest::qWait(600);
        m_window->grabWindow().save(path + QStringLiteral(".drawn.png"));
    }
    // With the text tool, a click on a box types in it, the cursor at the end of its text.
    clickAt(hello["x"].toReal() + 10, hello["y"].toReal() + 10);
    QTRY_VERIFY(textEditor()->isVisible());
    QTRY_VERIFY(textInput()->hasActiveFocus());
    QCOMPARE(textInput()->property("text").toString(), QStringLiteral("Hello"));
    // POSTILLA_TEST_SNAPSHOT10=out.png saves the editor over the box, to compare with the
    // box as drawn (in POSTILLA_TEST_SNAPSHOT8's folder, drawn.png).
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT10"); !path.isEmpty()) {
        QTest::qWait(600);
        m_window->grabWindow().save(path);
    }
    // Left out of the page's drawing meanwhile, but still there.
    QCOMPARE(annotation(id)["contents"].toString(), QStringLiteral("Hello"));
    type(QStringLiteral(" world"));
    // A style change while typing is part of the same step.
    click(findItem(formatBar(), QStringLiteral("formatBold")));
    QVERIFY(textInput()->hasActiveFocus());
    QCOMPARE(annotation(id)["contents"].toString(), QStringLiteral("Hello"));
    QTest::keyClick(m_window, Qt::Key_Return, Qt::ControlModifier);
    QVERIFY(!textEditor()->isVisible());
    hello = annotation(id);
    QCOMPARE(hello["contents"].toString(), QStringLiteral("Hello world"));
    QVERIFY(hello["textStyle"].toMap()["bold"].toBool());
    QCOMPARE(m_document->undoName(), QStringLiteral("Edit Text"));
    // The text tool draws bold from now on.
    QVariant tool;
    QMetaObject::invokeMethod(m_pages, "toolTextStyle", Q_RETURN_ARG(QVariant, tool));
    QVERIFY(tool.toMap()["bold"].toBool());

    // One step back: as it was.
    QVERIFY(m_document->undo());
    QCOMPARE(annotation(id)["contents"].toString(), QStringLiteral("Hello"));
    QVERIFY(!annotation(id)["textStyle"].toMap()["bold"].toBool());
    QVERIFY(m_document->redo());
    QCOMPARE(annotation(id)["contents"].toString(), QStringLiteral("Hello world"));

    // Emptied, it goes; undo brings it back.
    const int count = annotations(0).size();
    QMetaObject::invokeMethod(m_pages, "beginTextEdit", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
    QTRY_VERIFY(textInput()->hasActiveFocus());
    QTest::keyClick(m_window, Qt::Key_A, Qt::ControlModifier);
    QTest::keyClick(m_window, Qt::Key_Backspace);
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), count - 1);
    QVERIFY(m_document->undo());
    QCOMPARE(annotation(id)["contents"].toString(), QStringLiteral("Hello world"));
}

void AnnotatingTest::formatBarStylesText()
{
    const int id = textBoxes().first().toMap()["id"].toInt();
    selectTool(QStringLiteral("select"));
    QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    QCOMPARE(format->property("title").toString(), QStringLiteral("Selected Text Box"));
    const auto clicker = [this](QQuickItem *item) { click(item); };

    // Serif, through the family panel.
    QQuickItem *familyButton = findItem(format, QStringLiteral("formatFamily"));
    QQuickItem *families = openPanel(familyButton, QStringLiteral("formatFamilyPanel"), clicker);
    QVERIFY(families);
    click(findItem(families, QStringLiteral("family-serif")));
    QCOMPARE(annotation(id)["textStyle"].toMap()["family"].toString(), QStringLiteral("serif"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Text Style"));
    closePanel(familyButton, QStringLiteral("formatFamilyPanel"));

    // A point bigger, then 24 from the list: the box fitted to it.
    const qreal height = annotation(id)["height"].toReal();
    click(findItem(format, QStringLiteral("formatBigger")));
    QCOMPARE(annotation(id)["textStyle"].toMap()["size"].toReal(), 15.0);
    QQuickItem *sizesButton = findItem(format, QStringLiteral("formatSizes"));
    QQuickItem *sizes = openPanel(sizesButton, QStringLiteral("formatSizesPanel"), clicker);
    QVERIFY(sizes);
    click(findItem(sizes, QStringLiteral("size-24")));
    closePanel(sizesButton, QStringLiteral("formatSizesPanel"));
    QCOMPARE(annotation(id)["textStyle"].toMap()["size"].toReal(), 24.0);
    QVERIFY(annotation(id)["height"].toReal() > height + 8);

    // Centred, on a yellow background; italic.
    QQuickItem *alignButton = findItem(format, QStringLiteral("formatAlignment"));
    QQuickItem *aligns = openPanel(alignButton, QStringLiteral("formatAlignmentPanel"), clicker);
    click(findItem(aligns, QStringLiteral("align-center")));
    closePanel(alignButton, QStringLiteral("formatAlignmentPanel"));
    QCOMPARE(annotation(id)["textStyle"].toMap()["align"].toString(), QStringLiteral("center"));
    QQuickItem *backgroundButton = findItem(format, QStringLiteral("formatBackground"));
    QQuickItem *backgrounds = openPanel(backgroundButton, QStringLiteral("formatBackgroundPanel"), clicker);
    click(findItem(backgrounds, QStringLiteral("background-yellow")));
    closePanel(backgroundButton, QStringLiteral("formatBackgroundPanel"));
    QCOMPARE(annotation(id)["textStyle"].toMap()["background"].value<QColor>().name(), QStringLiteral("#fff29e"));
    click(findItem(format, QStringLiteral("formatItalic")));
    QVERIFY(annotation(id)["textStyle"].toMap()["italic"].toBool());

    // The text tool takes the changes, for the next box.
    QVariant tool;
    QMetaObject::invokeMethod(m_pages, "toolTextStyle", Q_RETURN_ARG(QVariant, tool));
    const QVariantMap toolStyle = tool.toMap();
    QCOMPARE(toolStyle["family"].toString(), QStringLiteral("serif"));
    QCOMPARE(toolStyle["size"].toReal(), 24.0);
    QVERIFY(toolStyle["italic"].toBool());

    // POSTILLA_TEST_SNAPSHOT9=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT9"); !path.isEmpty()) {
        QTest::qWait(600);
        m_window->grabWindow().save(path);
    }
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT9"); !path.isEmpty()) {
        QMetaObject::invokeMethod(m_pages, "beginTextEdit", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
        QTest::qWait(600);
        m_window->grabWindow().save(path + QStringLiteral(".edit.png"));
        QTest::keyClick(m_window, Qt::Key_Escape);
        QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
    }
}

void AnnotatingTest::formatBarChoosesAnyFont()
{
    const int id = textBoxes().first().toMap()["id"].toInt();
    QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
    QQuickItem *format = formatBar();
    QTRY_VERIFY(format->isVisible());
    const auto clicker = [this](QQuickItem *item) { click(item); };
    QQuickItem *familyButton = findItem(format, QStringLiteral("formatFamily"));
    QQuickItem *families = openPanel(familyButton, QStringLiteral("formatFamilyPanel"), clicker);
    QVERIFY(families);

    // All Fonts…: the installed families, found by name.
    click(findItem(families, QStringLiteral("allFonts")));
    QQuickItem *search = findItem(families, QStringLiteral("fontSearch"));
    QTRY_VERIFY(search->isVisible());
    auto *list = findItem(families, QStringLiteral("fontList"));
    QTRY_VERIFY(list->property("count").toInt() > 0);
    search->setProperty("text", QStringLiteral("avenir next"));
    QQuickItem *avenir = nullptr;
    QTRY_VERIFY((avenir = findItem(list, QStringLiteral("font-Avenir Next"))) != nullptr
                || list->property("count").toInt() == 0);
    if (!avenir) {
        closePanel(familyButton, QStringLiteral("formatFamilyPanel"));
        QSKIP("Avenir Next isn't installed here");
    }
    QTRY_VERIFY(avenir->isVisible());
    click(avenir);
    QVariantMap style = annotation(id)["textStyle"].toMap();
    QCOMPARE(style["fontFamily"].toString(), QStringLiteral("Avenir Next"));
    // As bold and italic as before: Avenir Next's style of them.
    const bool bold = style["bold"].toBool();
    QCOMPARE(style["fontName"].toString(),
             bold ? QStringLiteral("AvenirNext-BoldItalic") : QStringLiteral("AvenirNext-Italic"));
    QVERIFY(style["italic"].toBool());
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Text Style"));
    QVERIFY(findItem(families, QStringLiteral("family-own"))->isVisible());
    // The text tool takes it.
    QVariant tool;
    QMetaObject::invokeMethod(m_pages, "toolTextStyle", Q_RETURN_ARG(QVariant, tool));
    QCOMPARE(tool.toMap()["fontFamily"].toString(), QStringLiteral("Avenir Next"));
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT11"); !path.isEmpty()) {
        search->setProperty("text", QString());
        QTest::qWait(600);
        m_window->grabWindow().save(path + QStringLiteral(".list.png"));
    }

    closePanel(familyButton, QStringLiteral("formatFamilyPanel"));

    // Bold toggled: Avenir Next's other italic.
    click(findItem(format, QStringLiteral("formatBold")));
    style = annotation(id)["textStyle"].toMap();
    QCOMPARE(style["bold"].toBool(), !bold);
    QCOMPARE(style["fontName"].toString(),
             bold ? QStringLiteral("AvenirNext-Italic") : QStringLiteral("AvenirNext-BoldItalic"));
    QCOMPARE(style["fontFamily"].toString(), QStringLiteral("Avenir Next"));

    // POSTILLA_TEST_SNAPSHOT11=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT11"); !path.isEmpty()) {
        QTest::qWait(600);
        m_window->grabWindow().save(path);
        QMetaObject::invokeMethod(m_pages, "beginTextEdit", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
        QTest::qWait(600);
        m_window->grabWindow().save(path + QStringLiteral(".edit.png"));
        QTest::keyClick(m_window, Qt::Key_Escape);
        QMetaObject::invokeMethod(m_pages, "select", Q_ARG(QVariant, 0), Q_ARG(QVariant, id));
        QTRY_VERIFY(format->isVisible());
    }

    // Back to a standard family, as bold as before.
    families = openPanel(familyButton, QStringLiteral("formatFamilyPanel"), clicker);
    click(findItem(families, QStringLiteral("family-serif")));
    closePanel(familyButton, QStringLiteral("formatFamilyPanel"));
    click(findItem(format, QStringLiteral("formatBold")));
    style = annotation(id)["textStyle"].toMap();
    QCOMPARE(style["family"].toString(), QStringLiteral("serif"));
    QCOMPARE(style["bold"].toBool(), bold);
    QVERIFY(style["fontName"].toString().isEmpty());
    QVERIFY(style["fontFamily"].toString().isEmpty());
    QMetaObject::invokeMethod(m_pages, "toolTextStyle", Q_RETURN_ARG(QVariant, tool));
    QVERIFY(tool.toMap()["fontFamily"].toString().isEmpty());
}

void AnnotatingTest::textBoxResizesAndRecolours()
{
    const int id = textBoxes().first().toMap()["id"].toInt();
    QCOMPARE(selectedId(), id);
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    // Text colours, no note: its text is its own.
    QVERIFY(!findItem(bar, QStringLiteral("annotationNote"))->isVisible());
    QVERIFY(findItem(bar, QStringLiteral("annotationEditText"))->isVisible());
    click(findItem(bar, QStringLiteral("annotationColor-blue")));
    QCOMPARE(annotation(id)["color"].value<QColor>().name(), QStringLiteral("#1a52d9"));

    // The right grip sets a width: the text wraps to it.
    QVariantMap box = annotation(id);
    const qreal right = box["x"].toReal() + box["width"].toReal();
    const qreal middle = box["y"].toReal() + box["height"].toReal() / 2;
    drag({{right, middle}, {right - 20, middle}, {box["x"].toReal() + 60, middle}});
    box = annotation(id);
    QVERIFY(!box["growsWithText"].toBool());
    QVERIFY(qAbs(box["width"].toReal() - 60) < 1.5);
    QCOMPARE(m_document->undoName(), QStringLiteral("Resize"));
    // "Hello world" on two lines now.
    const qreal line = m_document->textMetrics(box["textStyle"].toMap())["lineHeight"].toReal();
    QVERIFY(box["height"].toReal() >= 3 + 2 * line + 3 - 0.01);

    // With the select tool, a double click types in it.
    waitBetweenClicks();
    const QPoint inside = windowPoint(0, box["x"].toReal() + 20, box["y"].toReal() + 10).toPoint();
    QTest::mouseDClick(m_window, Qt::LeftButton, {}, inside);
    QTRY_VERIFY(textEditor()->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!textEditor()->isVisible());
    QCOMPARE(m_document->undoName(), QStringLiteral("Resize"));
    resetToolStyles();
}

void AnnotatingTest::savesToFile()
{
    QTRY_VERIFY_WITH_TIMEOUT(!m_document->isModified(), 5000);
    QString error;
    const auto saved = MuDocument::open(m_path, &error);
    QVERIFY2(saved, qPrintable(error));
    // The marks, drawings and notes, and two text boxes.
    QCOMPARE(saved->annotations(0).size(), 7);

    // POSTILLA_TEST_SNAPSHOT=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT"); !path.isEmpty()) {
        QTest::qWait(800);
        m_window->grabWindow().save(path);
    }
}

/// The Underline tool set to Squiggly marks dragged text with a PDF Squiggly.
void AnnotatingTest::underlineToolDrawsSquiggly()
{
    setSetting("underlineStyle", QStringLiteral("squiggly"));
    selectTool(QStringLiteral("underline"));
    // The format bar shows the tool's ways of working, the one in use active.
    QTRY_VERIFY(formatBar()->isVisible());
    QQuickItem *straight = findItem(formatBar(), QStringLiteral("formatMode-straight"));
    QQuickItem *squiggly = findItem(formatBar(), QStringLiteral("formatMode-squiggly"));
    QVERIFY(straight && squiggly);
    QVERIFY(squiggly->property("active").toBool());
    QVERIFY(!findItem(formatBar(), QStringLiteral("formatWidth"))->isVisible());
    QMetaObject::invokeMethod(straight, "clicked");
    QTRY_VERIFY(straight->property("active").toBool());
    QMetaObject::invokeMethod(squiggly, "clicked");
    QTRY_VERIFY(squiggly->property("active").toBool());
    const int before = annotations(0).size();
    drag({{kLeft + 1, lineY(22)}, {200, lineY(22)}, {250, lineY(22)}});
    const QVariantList list = annotations(0);
    QCOMPARE(list.size(), before + 1);
    QCOMPARE(list.last().toMap()["kind"].toString(), QStringLiteral("squiggly"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Squiggly"));
    setSetting("underlineStyle", QStringLiteral("straight"));
}

/// Proofreading: Replace strikes out dragged text and asks for the new text; Insert puts a
/// caret where it's clicked and asks for the text to insert; either, left empty, goes.
void AnnotatingTest::textEditsReplaceAndInsert()
{
    auto *card = m_pages->findChild<QQuickItem *>(QStringLiteral("noteCard"));
    setSetting("textEdit", QStringLiteral("replace"));
    selectTool(QStringLiteral("strikeOut"));
    const int before = annotations(0).size();
    waitBetweenClicks();
    drag({{kLeft + 1, lineY(15)}, {200, lineY(15)}, {250, lineY(15)}});
    QCOMPARE(annotations(0).size(), before + 2);
    QTRY_VERIFY(card->isVisible());
    QTRY_VERIFY(card->findChild<QQuickItem *>(QStringLiteral("noteText"))->hasActiveFocus());
    type(QStringLiteral("new"));
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!card->isVisible());
    QVariantMap caret, strike;
    for (const QVariant &item : annotations(0)) {
        const QVariantMap a = item.toMap();
        if (a["kind"] == QLatin1String("caret"))
            caret = a;
    }
    QVERIFY(caret["replaces"].toBool());
    QCOMPARE(caret["contents"].toString(), QStringLiteral("new"));
    strike = annotation(caret["partner"].toInt());
    QCOMPARE(strike["kind"].toString(), QStringLiteral("strikeout"));

    // Insert: placed with a click; left empty, it's taken back.
    setSetting("textEdit", QStringLiteral("insert"));
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, 150, lineY(5)).toPoint());
    QCOMPARE(annotations(0).size(), before + 3);
    QTRY_VERIFY(card->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(annotations(0).size(), before + 2);
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, 150, lineY(5)).toPoint());
    QTRY_VERIFY(card->isVisible());
    QTRY_VERIFY(card->findChild<QQuickItem *>(QStringLiteral("noteText"))->hasActiveFocus());
    type(QStringLiteral("more"));
    QTest::keyClick(m_window, Qt::Key_Escape);
    const QVariantMap inserted = annotations(0).last().toMap();
    QCOMPARE(inserted["kind"].toString(), QStringLiteral("caret"));
    QVERIFY(!inserted["replaces"].toBool());
    QCOMPARE(inserted["contents"].toString(), QStringLiteral("more"));
    // In Insert Text's own colour (blue), not the strikeout's red.
    QCOMPARE(inserted["color"].value<QColor>().name(), QStringLiteral("#3385fa"));
    QVERIFY(caret["color"].value<QColor>().red() > 200);
    // Its marker is a tile with a caret, its tip the text to insert.
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("noteMarker")));

    // The Replace mark goes as one.
    QVERIFY(m_document->removeAnnotation(0, caret["id"].toInt()));
    QCOMPARE(annotations(0).size(), before + 1);
    QVERIFY(m_document->undo());
    QCOMPARE(annotations(0).size(), before + 3);
    setSetting("textEdit", QStringLiteral("strikeOut"));
    selectTool(QStringLiteral("select"));
}

void AnnotatingTest::annotationsPanelLists()
{
    m_pane->setProperty("sidebarVisible", true);
    m_pane->setProperty("sidebarTab", QStringLiteral("annotations"));
    QQuickItem *root = m_window->contentItem();
    QTRY_VERIFY(findItem(root, QStringLiteral("annotationRow")));
    int count = 0;
    for (const QVariant &group : m_document->annotationList())
        count += group.toMap()["items"].toList().size();
    QVERIFY(count >= 5);

    // A click selects it on the page; its note is then edited in place.
    QQuickItem *row = findItem(root, QStringLiteral("annotationRow"));
    click(row);
    const int id = row->property("item").toMap()["id"].toInt();
    QTRY_COMPARE(selectedId(), id);
    QQuickItem *field = findItem(row, QStringLiteral("annotationComment"));
    QTRY_VERIFY(field && field->isVisible());
    click(field);
    QTRY_VERIFY(field->hasActiveFocus());
    QTest::keyClick(m_window, Qt::Key_A, Qt::ControlModifier);
    for (const QChar c : QStringLiteral("Side")) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
    QTest::keyClick(m_window, Qt::Key_Return);
    QTRY_COMPARE(annotation(id)["contents"].toString().right(4), QStringLiteral("Side"));
    m_pane->setProperty("sidebarTab", QStringLiteral("pages"));
}

void AnnotatingTest::overviewRotatesAndDeletes()
{
    const int count = m_document->pageCount();
    const QSizeF size = m_document->pageSize(0);
    m_pane->setProperty("overviewVisible", true);
    QQuickItem *overview = findItem(m_window->contentItem(), QStringLiteral("overview"));
    QTRY_VERIFY(overview && overview->isVisible());
    overview->setProperty("selection", QVariantList{0});

    click(findItem(overview, QStringLiteral("rotateRight")));
    QCOMPARE(m_document->pageSize(0), size.transposed());
    QCOMPARE(m_document->undoName(), QStringLiteral("Rotate Page"));
    QVERIFY(m_document->undo());
    QCOMPARE(m_document->pageSize(0), size);

    overview->setProperty("selection", QVariantList{1, 2});
    click(findItem(overview, QStringLiteral("deletePages")));
    QCOMPARE(m_document->pageCount(), count - 2);
    QCOMPARE(m_document->undoName(), QStringLiteral("Delete Pages"));
    QTest::keyClick(m_window, Qt::Key_Z, Qt::ControlModifier);
    QTRY_COMPARE(m_document->pageCount(), count);

    QTest::keyClick(m_window, Qt::Key_Escape);
    QTRY_VERIFY(!overview->isVisible());
}

void AnnotatingTest::overviewMovesAndInsertsPages()
{
    const int count = m_document->pageCount();
    const auto title = [this](int page) { return m_document->engine()->textLines(page).first().text; };
    QVERIFY(title(0).startsWith(QStringLiteral("Page 1")));
    m_pane->setProperty("overviewVisible", true);
    QQuickItem *overview = findItem(m_window->contentItem(), QStringLiteral("overview"));
    QTRY_VERIFY(overview && overview->isVisible());
    QQuickItem *first = findItem(overview, QStringLiteral("overviewPage0"));
    QQuickItem *third = findItem(overview, QStringLiteral("overviewPage2"));
    QTRY_VERIFY(first && third && third->isVisible());

    // Clicks select; Ctrl/⌘ adds; Shift extends.
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, third->mapToScene(QPointF(third->width() / 2, third->height() / 3)).toPoint());
    QTRY_COMPARE(overview->property("selection").toList(), QVariantList{2});
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, Qt::ControlModifier, first->mapToScene(QPointF(first->width() / 2, first->height() / 3)).toPoint());
    QTRY_COMPARE(overview->property("selection").toList(), (QVariantList{0, 2}));
    QQuickItem *fifth = findItem(overview, QStringLiteral("overviewPage4"));
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, Qt::ShiftModifier, fifth->mapToScene(QPointF(fifth->width() / 2, fifth->height() / 3)).toPoint());
    QTRY_COMPARE(overview->property("selection").toList(), (QVariantList{0, 1, 2, 3, 4}));

    // The first page dragged onto the right half of the third: after it.
    overview->setProperty("selection", QVariantList{});
    waitBetweenClicks();
    const QPoint from = first->mapToScene(QPointF(first->width() / 2, first->height() / 3)).toPoint();
    const QPoint to = third->mapToScene(QPointF(third->width() * 0.75, third->height() / 3)).toPoint();
    QTest::mousePress(m_window, Qt::LeftButton, {}, from);
    for (int step = 1; step <= 10; ++step)
        QTest::mouseMove(m_window, from + (to - from) * step / 10);
    QTRY_COMPARE(overview->property("dropIndex").toInt(), 3);
    // POSTILLA_TEST_SNAPSHOT_PAGES=out.png saves what the drag looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT_PAGES"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, to);
    QTRY_COMPARE(m_document->undoName(), QStringLiteral("Move Page"));
    QVERIFY(title(0).startsWith(QStringLiteral("Page 2")));
    QVERIFY(title(2).startsWith(QStringLiteral("Page 1")));
    QCOMPARE(overview->property("selection").toList(), QVariantList{2});
    QCOMPARE(overview->property("dropIndex").toInt(), -1);
    QVERIFY(m_document->undo());
    QVERIFY(title(0).startsWith(QStringLiteral("Page 1")));

    // A blank page after the selection, from the header's Insert menu.
    overview->setProperty("selection", QVariantList{1});
    click(findItem(overview, QStringLiteral("insertPages")));
    QQuickItem *blank = overview->findChild<QQuickItem *>(QStringLiteral("insertBlankPage"));
    QVERIFY(blank);
    QTRY_VERIFY(blank->isVisible());
    click(blank);
    QTRY_COMPARE(m_document->pageCount(), count + 1);
    QCOMPARE(m_document->undoName(), QStringLiteral("Insert Blank Page"));
    QVERIFY(m_document->engine()->textLines(2).isEmpty());
    QCOMPARE(overview->property("selection").toList(), QVariantList{2});
    QVERIFY(m_document->undo());
    QCOMPARE(m_document->pageCount(), count);

    // Copy two pages and paste them after the last: ⌘/Ctrl+C, ⌘/Ctrl+V.
    overview->setProperty("selection", QVariantList{0, 1});
    QTest::keyClick(m_window, Qt::Key_C, Qt::ControlModifier);
    QTest::keyClick(m_window, Qt::Key_V, Qt::ControlModifier);
    QTRY_COMPARE(m_document->pageCount(), count + 2);
    QCOMPARE(m_document->undoName(), QStringLiteral("Paste Pages"));
    QVERIFY(title(2).startsWith(QStringLiteral("Page 1")));
    QCOMPARE(overview->property("selection").toList(), (QVariantList{2, 3}));
    QVERIFY(m_document->undo());
    // Select All picks every page.
    QTest::keyClick(m_window, Qt::Key_A, Qt::ControlModifier);
    QTRY_COMPARE(overview->property("selection").toList().size(), count);

    // Some pages of a file: the dialog asks which.
    const QUrl source = QUrl::fromLocalFile(QStringLiteral(POSTILLA_TEST_DATA "/text.pdf"));
    QMetaObject::invokeMethod(overview, "chooseRange", Q_ARG(QVariant, QVariant(source)), Q_ARG(QVariant, 0));
    QObject *dialog = overview->findChild<QObject *>(QStringLiteral("pageRangeDialog"));
    QVERIFY(dialog);
    QTRY_VERIFY(dialog->property("opened").toBool());
    QQuickItem *field = findItem(dialog->property("contentItem").value<QQuickItem *>(), QStringLiteral("pageRange"));
    QVERIFY(field);
    QTRY_VERIFY(field->hasActiveFocus());
    for (const char c : {'2', '-', '3', ',', ' ', '9'})
        QTest::keyClick(m_window, c);
    QCOMPARE(dialog->property("pages").toList(), (QVariantList{1, 2, 8}));
    QTest::keyClick(m_window, Qt::Key_Return);
    QTRY_COMPARE(m_document->pageCount(), count + 3);
    QCOMPARE(m_document->undoName(), QStringLiteral("Insert Pages"));
    QVERIFY(title(0).startsWith(QStringLiteral("Page 2")));
    QVERIFY(title(2).startsWith(QStringLiteral("Page 9")));
    QVERIFY(m_document->undo());

    // A new document of two pages: an untitled tab, in its own Page Overview.
    auto *workspace = m_window->findChild<Workspace *>();
    QVERIFY(workspace);
    const int tabs = workspace->rowCount();
    overview->setProperty("selection", QVariantList{2, 4});
    click(findItem(overview, QStringLiteral("newDocument")));
    QTRY_COMPARE(workspace->rowCount(), tabs + 1);
    PdfDocument *pages = workspace->currentDocument();
    QVERIFY(pages->isUntitled());
    QCOMPARE(pages->pageCount(), 2);
    QTRY_VERIFY(m_window->property("currentPane").value<QObject *>()->property("overviewVisible").toBool());
    if (Platform::nativeAlerts()) {
        // The system's alert would block the test: closed without asking.
        workspace->close(workspace->indexOfDocument(pages));
    } else {
        // Closing asks Save… / Don't Save / Cancel: Cancel keeps it, Don't Save closes it.
        QObject *alert = m_window->findChild<QObject *>(QStringLiteral("alertDialog"));
        QVERIFY(alert);
        QMetaObject::invokeMethod(m_window, "closeTab", Q_ARG(QVariant, workspace->indexOfDocument(pages)));
        QTRY_VERIFY(alert->property("opened").toBool());
        QCOMPARE(alert->property("buttons").toStringList().first(), QStringLiteral("Save…"));
        auto *content = alert->property("contentItem").value<QQuickItem *>();
        click(findItem(content, QStringLiteral("alertButton2")));
        QTRY_VERIFY(!alert->property("visible").toBool());
        QCOMPARE(workspace->rowCount(), tabs + 1);
        QMetaObject::invokeMethod(m_window, "closeTab", Q_ARG(QVariant, workspace->indexOfDocument(pages)));
        QTRY_VERIFY(alert->property("opened").toBool());
        click(findItem(content, QStringLiteral("alertButton1")));
    }
    QTRY_COMPARE(workspace->rowCount(), tabs);
    workspace->setCurrentIndex(workspace->indexOfDocument(m_document));
    QTRY_VERIFY(overview->isVisible());

    QTest::keyClick(m_window, Qt::Key_Escape);
    QTRY_VERIFY(!overview->isVisible());
}

void AnnotatingTest::rangeHandlesFollowTurnedText()
{
    // A page of text running up from (200, 492) and down from (400, 192).
    const int page = m_document->pageCount();
    QCOMPARE(m_document->insertPages({QUrl::fromLocalFile(QStringLiteral(POSTILLA_TEST_DATA "/turned.pdf"))}, page), 1);
    selectTool(QStringLiteral("select"));
    QMetaObject::invokeMethod(m_pages, "jumpTo", Q_ARG(QVariant, page), Q_ARG(QVariant, 150));
    struct { qreal x, from, to, further; } const cases[] = {{ 196, 491, 440, 400 }, { 404, 193, 244, 284 }};
    for (const auto &c : cases) {
        const int id = m_document->addMarkup(page, QStringLiteral("highlight"),
                                             m_document->markupLines(page, QPointF(c.x, c.from), QPointF(c.x, c.to)),
                                             QColor(255, 120, 190));
        QVERIFY(id > 0);
        const auto line = [&] {
            for (const QVariant &a : annotations(page))
                if (a.toMap()["id"].toInt() == id)
                    return a.toMap()["lines"].toList()[0].toMap();
            return QVariantMap();
        };
        const bool up = c.to < c.from;
        QCOMPARE(line()["direction"].toString(), up ? QStringLiteral("up") : QStringLiteral("down"));
        const auto at = [&](qreal y) { return windowPoint(page, c.x, y).toPoint(); };
        const auto edges = [&] {
            const QVariantMap l = line();
            const qreal top = l["y"].toReal(), bottom = top + l["height"].toReal();
            return up ? std::pair(bottom, top) : std::pair(top, bottom); // start, end
        };
        QTRY_VERIFY(at(c.from).y() > 0 && at(c.from).y() < m_window->height());
        waitBetweenClicks();
        QTest::mouseClick(m_window, Qt::LeftButton, {}, at((c.from + c.to) / 2));
        QTRY_COMPARE(selectedId(), id);
        if (const QByteArray to = qgetenv("POSTILLA_TEST_GRAB"); !to.isEmpty()) {
            QTest::qWait(1000);
            m_window->grabWindow().save(QString::fromLocal8Bit(to) + (up ? "-up.png" : "-down.png"));
        }

        // The end's handle is across the end of the text, and moves along it.
        const auto [start, end] = edges();
        waitBetweenClicks();
        QTest::mousePress(m_window, Qt::LeftButton, {}, at(end));
        QTest::mouseMove(m_window, at((end + c.further) / 2));
        QTest::mouseMove(m_window, at(c.further));
        QTest::mouseRelease(m_window, Qt::LeftButton, {}, at(c.further));
        const auto [sameStart, newEnd] = edges();
        QVERIFY(qAbs(sameStart - start) < 0.5);
        QVERIFY2(qAbs(newEnd - c.further) < 10, qPrintable(QStringLiteral("%1").arg(newEnd)));
        QCOMPARE(m_document->undoName(), QStringLiteral("Change Range"));
        QVERIFY(m_document->undo());
        QVERIFY(m_document->undo()); // the highlight
    }
    QVERIFY(m_document->undo()); // the page
    QCOMPARE(m_document->pageCount(), page);
    QMetaObject::invokeMethod(m_pages, "jumpTo", Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
}

void AnnotatingTest::readsFileChangedOnDisk()
{
    QTRY_VERIFY_WITH_TIMEOUT(!m_document->isModified(), 5000);
    const int before = annotations(3).size();
    {
        QString error;
        auto other = MuDocument::open(m_path, &error);
        QVERIFY2(other, qPrintable(error));
        QVERIFY(other->addArea(3, QRectF(100, 400, 100, 50), Qt::red, 2) > 0);
        QVERIFY(other->save(m_path, &error));
    }
    QTRY_COMPARE_WITH_TIMEOUT(annotations(3).size(), before + 1, 5000);
    QVERIFY(!m_document->changedOnDisk());
}

void AnnotatingTest::asksWhenBothChanged()
{
    const int before = annotations(4).size();
    QVERIFY(m_document->addArea(4, QRectF(100, 400, 100, 50), Qt::blue, 2) > 0);
    {
        QString error;
        auto other = MuDocument::open(m_path, &error);
        QVERIFY2(other, qPrintable(error));
        QVERIFY(other->addArea(5, QRectF(100, 400, 100, 50), Qt::red, 2) > 0);
        QVERIFY(other->save(m_path, &error));
    }
    QQuickItem *banner = findItem(m_window->contentItem(), QStringLiteral("changedOnDisk"));
    QVERIFY(banner);
    QTRY_VERIFY_WITH_TIMEOUT(banner->isVisible(), 5000);

    // POSTILLA_TEST_SNAPSHOT2=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT2"); !path.isEmpty()) {
        QTest::qWait(500);
        m_window->grabWindow().save(path);
    }

    // Theirs: the change made here goes, theirs comes in.
    click(findItem(banner, QStringLiteral("useFileVersion")));
    QTRY_VERIFY(!banner->isVisible());
    QCOMPARE(annotations(4).size(), before);
    QCOMPARE(annotations(5).size(), 1);
    QVERIFY(!m_document->isModified());
}

void AnnotatingTest::preferencesChangeSaving()
{
    QVERIFY(QMetaObject::invokeMethod(m_window, "showPreferences"));
    auto *preferences = m_window->findChild<QQuickWindow *>(QStringLiteral("preferences"));
    QVERIFY(preferences);
    QTRY_VERIFY(preferences->isVisible());
    QQuickItem *reload = findItem(preferences->contentItem(), QStringLiteral("reloadAutomatically"));
    QVERIFY(reload);
    QVERIFY(reload->property("checked").toBool());
    QVERIFY(m_document->autoReload());

    // POSTILLA_TEST_SNAPSHOT3=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT3"); !path.isEmpty()) {
        QTest::qWait(300);
        preferences->grabWindow().save(path);
    }

    QTest::mouseClick(preferences, Qt::LeftButton, {},
                      reload->mapToScene(QPointF(reload->width() - 10, reload->height() / 2)).toPoint());
    QTRY_VERIFY(!m_document->autoReload());
    QVERIFY(m_document->autosave()); // the other setting is its own
    QTest::mouseClick(preferences, Qt::LeftButton, {},
                      reload->mapToScene(QPointF(reload->width() - 10, reload->height() / 2)).toPoint());
    QTRY_VERIFY(m_document->autoReload());
    preferences->close();
}

void AnnotatingTest::asksBeforeClosingUnsaved()
{
    QTRY_VERIFY_WITH_TIMEOUT(!m_document->isModified(), 5000);
    m_document->setAutosave(false);
    const int before = annotations(6).size();
    int before7 = annotations(7).size();
    QVERIFY(m_document->addArea(6, QRectF(100, 400, 100, 50), Qt::blue, 2) > 0);
    QObject *alert = m_window->findChild<QObject *>(QStringLiteral("alertDialog"));
    QVERIFY(alert);

    QVERIFY(QMetaObject::invokeMethod(m_window, "closeTab", Q_ARG(QVariant, 0)));
    QTRY_VERIFY(alert->property("opened").toBool());
    auto *content = alert->property("contentItem").value<QQuickItem *>();

    // POSTILLA_TEST_SNAPSHOT4=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT4"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }

    // Cancel: the tab stays, with its changes.
    click(findItem(content, QStringLiteral("alertButton2")));
    QTRY_VERIFY(!alert->property("visible").toBool());
    QVERIFY(m_document->isModified());
    QCOMPARE(m_window->property("currentPane").value<QQuickItem *>() != nullptr, true);
    QCOMPARE(alert->property("buttons").toList().size(), 3);

    // Another app changes the file too: a copy is offered, to keep both versions.
    QTest::qWait(1100); // a newer modification time
    {
        QString error;
        auto other = MuDocument::open(m_path, &error);
        QVERIFY2(other, qPrintable(error));
        QVERIFY(other->addArea(7, QRectF(100, 400, 100, 50), Qt::red, 2) > 0);
        QVERIFY(other->save(m_path, &error));
        ++before7;
    }
    QTRY_VERIFY_WITH_TIMEOUT(m_document->changedOnDisk(), 5000);
    QVERIFY(QMetaObject::invokeMethod(m_window, "closeTab", Q_ARG(QVariant, 0)));
    QTRY_VERIFY(alert->property("opened").toBool());
    const QVariantList buttons = alert->property("buttons").toList();
    QCOMPARE(buttons.size(), 4);
    QCOMPARE(buttons.at(1).toString(), QStringLiteral("Save a Copy…"));

    // POSTILLA_TEST_SNAPSHOT5=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT5"); !path.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(path);
    }

    // Don't Save: the tab closes and the file keeps what the other app saved.
    QPointer<PdfDocument> document = m_document;
    click(findItem(content, QStringLiteral("alertButton2")));
    QTRY_VERIFY(document.isNull());
    QString error;
    auto saved = MuDocument::open(m_path, &error);
    QCOMPARE(saved->annotations(6).size(), before);
    QCOMPARE(saved->annotations(7).size(), before7);
}

QTEST_MAIN(AnnotatingTest)
#include "tst_annotating.moc"
