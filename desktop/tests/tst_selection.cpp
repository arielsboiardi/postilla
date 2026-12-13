// SPDX-License-Identifier: GPL-3.0-or-later
// Text selection: the engine functions on a known PDF, then mouse selection in the
// real interface (offscreen).

#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "PageImageProvider.h"
#include "TextSelection.h"
#include "engine/MuDocument.h"

#include <QClipboard>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSettings>
#include <QTemporaryDir>
#include <QStyleHints>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>

Q_IMPORT_QML_PLUGIN(PostillaPlugin)

namespace {

const QString kText = QStringLiteral(POSTILLA_TEST_DATA "/text.pdf");
const QString kColumns = QStringLiteral(POSTILLA_TEST_DATA "/columns.pdf");

// In text.pdf, line L of every page has its baseline (187 + 17 (L - 1)) points from the
// top and starts 72 points from the left, in 13 pt Times.
constexpr qreal kLeft = 72;
qreal lineY(int line) { return 187 + 17 * (line - 1) - 4; } // a little above the baseline

} // namespace

class SelectionTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();

    // Engine
    void opensAndMeasures();
    void hasTextAtFindsLinesOnly();
    void selectsTextBetweenPoints();
    void snapsToWords();
    void dragBesideColumnStaysPut();
    void unlocksWithPassword();

    // Interface
    void dragSelectsText();
    void doubleClickSelectsWord();
    void dragAcrossPages();
    void clickOffTextClears();

private:
    QPointF windowPoint(int page, qreal x, qreal y);
    TextSelection *selection();

    QTemporaryDir m_settingsDir;
    std::unique_ptr<QQmlApplicationEngine> m_engine;
    QQuickWindow *m_window = nullptr;
    QQuickItem *m_pages = nullptr;
};

void SelectionTest::initTestCase()
{
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("arielsboiardi.github.io"));
    QCoreApplication::setApplicationName(QStringLiteral("PostillaTests"));
    // Keep the tests' settings (recents, open tabs) away from the app's own.
    QVERIFY(m_settingsDir.isValid());
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_settingsDir.path());
}

// ---- Engine -----------------------------------------------------------------

void SelectionTest::opensAndMeasures()
{
    QString error;
    const auto doc = MuDocument::open(kText, &error);
    QVERIFY2(doc, qPrintable(error));
    QCOMPARE(doc->pageCount(), 12);
    QCOMPARE(doc->pageSize(0), QSizeF(612, 792));
    QCOMPARE(doc->pageSize(4), QSizeF(792, 612));
    QCOMPARE(doc->maxPageWidth(), 792.0);
}

void SelectionTest::hasTextAtFindsLinesOnly()
{
    QString error;
    const auto doc = MuDocument::open(kText, &error);
    QVERIFY(doc);
    QVERIFY(doc->hasTextAt(0, QPointF(100, lineY(1))));
    QVERIFY(doc->hasTextAt(0, QPointF(300, lineY(30))));
    QVERIFY(!doc->hasTextAt(0, QPointF(300, 140)));  // between title and text
    QVERIFY(!doc->hasTextAt(0, QPointF(20, lineY(1)))); // left margin
    QVERIFY(!doc->hasTextAt(0, QPointF(300, 690)));  // the red line is a path, not text
}

void SelectionTest::selectsTextBetweenPoints()
{
    QString error;
    const auto doc = MuDocument::open(kText, &error);
    QVERIFY(doc);

    const QString first = doc->selectionText(0, QPointF(kLeft, lineY(1)), QPointF(160, lineY(1)));
    QVERIFY2(first.startsWith(QStringLiteral("Line 1 of page 1")), qPrintable(first));

    const QString twoLines = doc->selectionText(0, QPointF(kLeft, lineY(1)), QPointF(160, lineY(2)));
    QVERIFY2(twoLines.contains(QStringLiteral("again and again.")), qPrintable(twoLines));
    QVERIFY2(twoLines.contains(QStringLiteral("Line 2")), qPrintable(twoLines));

    const QList<QRectF> rects = doc->selectionRects(0, QPointF(kLeft, lineY(1)), QPointF(160, lineY(2)));
    QCOMPARE(rects.size(), 2);
    QVERIFY(rects[0].top() < rects[1].top());
    QVERIFY(qAbs(rects[0].left() - kLeft) < 2);
}

// Dragging up the left margin of a two-column page: MuPDF alone picked a far-off
// character between lines and near a line's bottom, so the selection flicked between
// the right lines and most of the page.
void SelectionTest::dragBesideColumnStaysPut()
{
    QString error;
    const auto doc = MuDocument::open(kColumns, &error);
    QVERIFY2(doc, qPrintable(error));

    const QPointF anchor = doc->nearestTextPoint(0, QPointF(100, 200));
    int previous = -1;
    for (qreal y = 200; y >= 80; y -= 0.5) {
        const QPointF focus = doc->nearestTextPoint(0, QPointF(10, y));
        const QString text = doc->selectionText(0, anchor, focus);
        QVERIFY2(!text.contains(QStringLiteral("Right line")), qPrintable(QStringLiteral("y %1: %2").arg(y).arg(text)));
        // Upwards, it only grows, a line at a time.
        QVERIFY2(text.size() >= previous, qPrintable(QStringLiteral("y %1").arg(y)));
        previous = int(text.size());
    }
    QVERIFY(previous > 0);
}

void SelectionTest::snapsToWords()
{
    QString error;
    const auto doc = MuDocument::open(kText, &error);
    QVERIFY(doc);

    // Find "quick" on line 3 by scanning: select from the line start to each x until
    // the text ends in "the q", then snap a point a little further on.
    qreal x = kLeft;
    while (x < 540 && !doc->selectionText(2, QPointF(kLeft, lineY(3)), QPointF(x, lineY(3))).endsWith(QStringLiteral("the q")))
        x += 1;
    QVERIFY(x < 540);

    QPointF a(x + 3, lineY(3)), b(x + 3, lineY(3));
    doc->snapSelection(2, &a, &b, MuDocument::Snap::Words);
    QCOMPARE(doc->selectionText(2, a, b).trimmed(), QStringLiteral("quick"));

    a = b = QPointF(x + 3, lineY(3));
    doc->snapSelection(2, &a, &b, MuDocument::Snap::Lines);
    QCOMPARE(doc->selectionText(2, a, b).trimmed(),
             QStringLiteral("Line 3 of page 3: the quick brown fox jumps over the lazy dog, again and again."));
}

void SelectionTest::unlocksWithPassword()
{
    QString error;
    const auto doc = MuDocument::open(QStringLiteral(POSTILLA_TEST_DATA "/locked.pdf"), &error);
    QVERIFY2(doc, qPrintable(error));
    QVERIFY(doc->needsPassword());
    QCOMPARE(doc->pageCount(), 0);
    QVERIFY(!doc->authenticate(QStringLiteral("wrong")));
    QVERIFY(doc->needsPassword());
    QVERIFY(doc->authenticate(QStringLiteral("secret")));
    QVERIFY(!doc->needsPassword());
    QCOMPARE(doc->pageCount(), 12);
    QVERIFY(doc->hasTextAt(0, QPointF(100, lineY(1))));
}

// ---- Interface ----------------------------------------------------------------

TextSelection *SelectionTest::selection()
{
    return m_pages ? m_pages->property("selection").value<TextSelection *>() : nullptr;
}

QPointF SelectionTest::windowPoint(int page, qreal x, qreal y)
{
    QVariant result;
    QMetaObject::invokeMethod(m_pages, "viewPoint", Q_RETURN_ARG(QVariant, result),
                              Q_ARG(QVariant, page), Q_ARG(QVariant, x), Q_ARG(QVariant, y));
    if (!result.isValid() || result.isNull())
        return QPointF(-1, -1);
    return m_pages->mapToScene(result.toPointF());
}

void SelectionTest::dragSelectsText()
{
    m_engine = std::make_unique<QQmlApplicationEngine>();
    m_engine->addImageProvider(QStringLiteral("pages"), new PageImageProvider);
    m_engine->addImageProvider(QStringLiteral("icon"), new IconProvider);
    m_engine->addImageProvider(QStringLiteral("filethumb"), new FileThumbnailProvider);
    m_engine->setInitialProperties({{QStringLiteral("initialFile"), QUrl::fromLocalFile(kText)}});
    m_engine->loadFromModule("Postilla", "Main");
    QVERIFY(!m_engine->rootObjects().isEmpty());
    m_window = qobject_cast<QQuickWindow *>(m_engine->rootObjects().constFirst());
    QVERIFY(m_window);
    QVERIFY(QTest::qWaitForWindowExposed(m_window));
    // The document's pane is made by a Repeater, so it isn't a QObject child of the window.
    QTRY_VERIFY(m_window->property("currentPane").value<QQuickItem *>());
    m_pages = m_window->property("currentPane").value<QQuickItem *>()->property("view").value<QQuickItem *>();
    QVERIFY(m_pages);
    QTRY_VERIFY(windowPoint(0, kLeft, lineY(1)).x() >= 0);
    QVERIFY(selection());

    const QPoint start = windowPoint(0, kLeft + 1, lineY(1)).toPoint();
    const QPoint middle = windowPoint(0, 120, lineY(2)).toPoint();
    const QPoint end = windowPoint(0, 160, lineY(2)).toPoint();
    QTest::mousePress(m_window, Qt::LeftButton, {}, start);
    QTest::mouseMove(m_window, middle);
    QTest::mouseMove(m_window, end);
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, end);

    QVERIFY(selection()->hasSelection());
    const QString text = selection()->text();
    QVERIFY2(text.startsWith(QStringLiteral("Line 1 of page 1")), qPrintable(text));
    QVERIFY2(text.contains(QStringLiteral("Line 2")), qPrintable(text));
    QCOMPARE(selection()->rectsOnPage(0).size(), 2);

    selection()->copy();
    QCOMPARE(QGuiApplication::clipboard()->text(), text);
}

void SelectionTest::doubleClickSelectsWord()
{
    QVERIFY(m_window);
    // "Line" at the start of line 5.
    const QPoint word = windowPoint(0, kLeft + 6, lineY(5)).toPoint();
    QTest::mouseDClick(m_window, Qt::LeftButton, {}, word);
    QTRY_COMPARE(selection()->text(), QStringLiteral("Line"));
}

void SelectionTest::dragAcrossPages()
{
    QVERIFY(m_window);
    // From line 30 of page 1 to the second line of page 2: scroll so both are visible.
    QMetaObject::invokeMethod(m_pages, "zoomAt", Q_ARG(QVariant, 0.5), Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
    QTRY_VERIFY(windowPoint(1, kLeft, lineY(2)).x() >= 0);
    const QPoint start = windowPoint(0, kLeft + 1, lineY(30)).toPoint();
    const QPoint end = windowPoint(1, 100, lineY(2)).toPoint();
    QVERIFY(end.y() < m_window->height());

    QTest::mousePress(m_window, Qt::LeftButton, {}, start);
    QTest::qWait(QGuiApplication::styleHints()->mouseDoubleClickInterval() + 50);
    QTest::mouseMove(m_window, (start + end) / 2);
    QTest::mouseMove(m_window, end);
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, end);

    const QString text = selection()->text();
    QVERIFY2(text.startsWith(QStringLiteral("Line 30 of page 1")), qPrintable(text));
    QVERIFY2(text.contains(QStringLiteral("Page 2")), qPrintable(text));
    QVERIFY2(text.contains(QStringLiteral("Line 1 of page 2")), qPrintable(text));
    QVERIFY(!selection()->rectsOnPage(0).isEmpty());
    QVERIFY(!selection()->rectsOnPage(1).isEmpty());

    // POSTILLA_TEST_SNAPSHOT=out.png saves what this looks like.
    if (const QString path = qEnvironmentVariable("POSTILLA_TEST_SNAPSHOT"); !path.isEmpty()) {
        QTest::qWait(800); // let the pages render
        m_window->grabWindow().save(path);
    }
}

void SelectionTest::clickOffTextClears()
{
    QVERIFY(m_window);
    QVERIFY(selection()->hasSelection());
    QTest::qWait(QGuiApplication::styleHints()->mouseDoubleClickInterval() + 50);
    const QPoint margin = windowPoint(0, 20, lineY(10)).toPoint();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, margin);
    QVERIFY(!selection()->hasSelection());
}

QTEST_MAIN(SelectionTest)
#include "tst_selection.moc"
