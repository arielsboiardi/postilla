// SPDX-License-Identifier: GPL-3.0-or-later
// Tabs, recents, outline and search: the models, then the interface wired to them.

#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "OutlineModel.h"
#include "PageImageProvider.h"
#include "PdfDocument.h"
#include "Platform.h"
#include "RecentFiles.h"
#include "SearchModel.h"
#include "Workspace.h"
#include "PageAppearance.h"
#include "Printing.h"
#include "engine/MuDocument.h"

#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSettings>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>
#include <QPointingDevice>
#include <QPrinter>

Q_IMPORT_QML_PLUGIN(PostillaPlugin)

namespace {
QString fixture(const char *name) { return QStringLiteral(POSTILLA_TEST_DATA "/") + QLatin1String(name); }
QUrl fixtureUrl(const char *name) { return QUrl::fromLocalFile(fixture(name)); }

QQuickItem *findItem(QQuickItem *root, const QString &name)
{
    if (!root)
        return nullptr;
    if (root->objectName() == name)
        return root;
    for (QQuickItem *child : root->childItems())
        if (QQuickItem *found = findItem(child, name))
            return found;
    return nullptr;
}
}

class WorkspaceTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void init();

    // Models
    void opensSelectsAndCloses();
    void cyclesThroughTabs();
    void reportsMissingFiles();
    void restoresSession();
    void opensPagesAsUntitledDocument();
    void recentsFilterAndLimit();
    void outlineTree();
    void pageLabels();
    void searchFindsAllPages();

    // Interface
    void interfaceShowsHomeThenDocument();
    void outlineClickJumps();
    void reopensWhereItWasRead();
    void backAndForward();
    void searchFromKeyboard();
    void modeAndToolSwitching();
    void pageColours();
    void twoPageLayouts();
    void pageOverview();
    void linksAndPreviews();
    void linkHoverAndClick();
    void loupeFollowsPointer();
    void documentInfo();
    void menus();
    void printDialog();
    void printerSettings();
    void wheelZoom();
    void windowButtons();
    void menuBarSetting();
    void presentationKeys();
    void presentationPointer();

private:
    QQuickItem *pane() const;
    QQuickItem *view() const;
    Workspace *workspace() const { return m_window ? m_window->findChild<Workspace *>() : nullptr; }
    void loadInterface(const QUrl &file);
    QQuickWindow *startPresentation();

    QTemporaryDir m_settingsDir;
    std::unique_ptr<QQmlApplicationEngine> m_engine;
    QQuickWindow *m_window = nullptr;
};

void WorkspaceTest::initTestCase()
{
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("arielsboiardi.github.io"));
    QCoreApplication::setApplicationName(QStringLiteral("PostillaTests"));
    QVERIFY(m_settingsDir.isValid());
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_settingsDir.path());
}

void WorkspaceTest::init()
{
    // Every test starts with no recents and no saved session.
    m_engine.reset();
    m_window = nullptr;
    QSettings().clear();
}

// ---- Models -------------------------------------------------------------------

void WorkspaceTest::opensSelectsAndCloses()
{
    Workspace workspace;
    QCOMPARE(workspace.currentIndex(), -1);

    workspace.open(fixtureUrl("text.pdf"));
    workspace.open(fixtureUrl("outline.pdf"));
    QCOMPARE(workspace.rowCount(), 2);
    QCOMPARE(workspace.currentIndex(), 1);

    // Opening an open file selects its tab instead of adding another.
    workspace.open(fixtureUrl("text.pdf"));
    QCOMPARE(workspace.rowCount(), 2);
    QCOMPARE(workspace.currentIndex(), 0);

    // Closing the selected tab selects the one that takes its place.
    workspace.close(0);
    QCOMPARE(workspace.rowCount(), 1);
    QCOMPARE(workspace.currentIndex(), 0);
    QCOMPARE(workspace.currentDocument()->fileName(), QStringLiteral("outline"));

    workspace.close(0);
    QCOMPARE(workspace.currentIndex(), -1);
    QCOMPARE(workspace.recents()->totalCount(), 2);
}

void WorkspaceTest::cyclesThroughTabs()
{
    Workspace workspace;
    workspace.open(fixtureUrl("text.pdf"));
    workspace.open(fixtureUrl("outline.pdf"));
    workspace.showHome();
    workspace.selectNext();
    QCOMPARE(workspace.currentIndex(), 0);
    workspace.selectNext();
    QCOMPARE(workspace.currentIndex(), 1);
    workspace.selectNext();
    QCOMPARE(workspace.currentIndex(), -1); // wraps to Home
    workspace.selectPrevious();
    QCOMPARE(workspace.currentIndex(), 1);
}

void WorkspaceTest::reportsMissingFiles()
{
    Workspace workspace;
    QSignalSpy failed(&workspace, &Workspace::openFailed);
    workspace.open(QUrl::fromLocalFile(m_settingsDir.filePath(QStringLiteral("gone.pdf"))));
    QCOMPARE(failed.count(), 1);
    QVERIFY(failed.at(0).at(1).toString().contains(QStringLiteral("can't be found")));
    QCOMPARE(workspace.rowCount(), 0);

    RecentFiles *recents = workspace.recents();
    QCOMPARE(recents->rowCount(), 1);
    QVERIFY(recents->data(recents->index(0), RecentFiles::MissingRole).toBool());
}

void WorkspaceTest::restoresSession()
{
    {
        Workspace workspace;
        workspace.open(fixtureUrl("text.pdf"));
        workspace.open(fixtureUrl("outline.pdf"));
        workspace.setCurrentIndex(0);
    }
    Workspace restored;
    restored.restoreSession();
    QCOMPARE(restored.rowCount(), 2);
    QCOMPARE(restored.currentIndex(), 0);
    QCOMPARE(restored.currentDocument()->fileName(), QStringLiteral("text"));
}

void WorkspaceTest::opensPagesAsUntitledDocument()
{
    Workspace workspace;
    workspace.open(fixtureUrl("text.pdf"));
    PdfDocument *source = workspace.currentDocument();
    const int count = source->pageCount();

    QVERIFY(workspace.openPages(source, {4, 1}));
    QCOMPARE(workspace.rowCount(), 2);
    QCOMPARE(workspace.currentIndex(), 1);
    PdfDocument *pages = workspace.currentDocument();
    QVERIFY(pages->isUntitled());
    QCOMPARE(pages->fileName(), QStringLiteral("Untitled"));
    QCOMPARE(workspace.data(workspace.index(1), Workspace::TitleRole).toString(), QStringLiteral("Untitled"));
    QCOMPARE(pages->pageCount(), 2);
    // In document order.
    QVERIFY(pages->engine()->textLines(0).first().text.startsWith(QStringLiteral("Page 2")));
    QVERIFY(pages->engine()->textLines(1).first().text.startsWith(QStringLiteral("Page 5")));
    QCOMPARE(source->pageCount(), count);
    // Unsaved until it has a file; Save alone can't give it one, and autosave doesn't.
    QVERIFY(pages->isModified());
    QVERIFY(!pages->save());
    QVERIFY(pages->isModified());
    // A second one gets a name of its own.
    QVERIFY(workspace.openPages(source, {0}));
    QCOMPARE(workspace.currentDocument()->fileName(), QStringLiteral("Untitled 2"));
    workspace.close(2);
    // Not in the session: there's no file to reopen.
    workspace.setCurrentIndex(1);
    QCOMPARE(QSettings().value(QStringLiteral("openTabs")).toStringList(), QStringList{fixture("text.pdf")});

    // Save As gives it a file: a tab like any other.
    const QString path = m_settingsDir.filePath(QStringLiteral("Some pages.pdf"));
    QVERIFY(pages->saveAs(QUrl::fromLocalFile(path)));
    QVERIFY(!pages->isUntitled());
    QVERIFY(!pages->isModified());
    QCOMPARE(pages->fileName(), QStringLiteral("Some pages"));
    QCOMPARE(QSettings().value(QStringLiteral("openTabs")).toStringList().size(), 2);
    QString error;
    auto saved = MuDocument::open(path, &error);
    QVERIFY(saved);
    QCOMPARE(saved->pageCount(), 2);
}

void WorkspaceTest::recentsFilterAndLimit()
{
    RecentFiles recents;
    for (int i = 0; i < RecentFiles::kLimit + 5; ++i)
        recents.add(m_settingsDir.filePath(QStringLiteral("report %1.pdf").arg(i)));
    recents.add(fixture("text.pdf"));
    QCOMPARE(recents.totalCount(), RecentFiles::kLimit);
    // Most recent first.
    QCOMPARE(recents.data(recents.index(0), RecentFiles::NameRole).toString(), QStringLiteral("text"));

    // Every word must match the name or folder.
    recents.setFilter(QStringLiteral("report 6"));
    QVERIFY(recents.rowCount() > 0);
    for (int row = 0; row < recents.rowCount(); ++row)
        QVERIFY(recents.data(recents.index(row), RecentFiles::NameRole).toString().contains(QLatin1Char('6')));
    recents.setFilter(QStringLiteral("data text"));
    QCOMPARE(recents.rowCount(), 1);

    // Persisted.
    RecentFiles reloaded;
    QCOMPARE(reloaded.totalCount(), RecentFiles::kLimit);
}

void WorkspaceTest::outlineTree()
{
    PdfDocument document;
    document.setSource(fixtureUrl("outline.pdf"));
    QCOMPARE(document.status(), PdfDocument::Ready);
    OutlineModel *outline = document.outline();
    QCOMPARE(outline->rowCount(), 2); // collapsed: the two chapters
    QCOMPARE(outline->data(outline->index(0), OutlineModel::TitleRole).toString(), QStringLiteral("Chapter 1"));
    QVERIFY(outline->data(outline->index(0), OutlineModel::HasChildrenRole).toBool());

    outline->toggle(0);
    QCOMPARE(outline->rowCount(), 3);
    QCOMPARE(outline->data(outline->index(1), OutlineModel::TitleRole).toString(), QStringLiteral("Section 1.1"));
    QCOMPARE(outline->data(outline->index(1), OutlineModel::PageRole).toInt(), 1);
    QCOMPARE(outline->data(outline->index(1), OutlineModel::DepthRole).toInt(), 1);
    QCOMPARE(outline->data(outline->index(1), OutlineModel::YRole).toReal(), 292.0);
    QCOMPARE(outline->data(outline->index(2), OutlineModel::PageRole).toInt(), 2);

    outline->toggle(0);
    QCOMPARE(outline->rowCount(), 2);
}

void WorkspaceTest::pageLabels()
{
    PdfDocument document;
    document.setSource(fixtureUrl("labels.pdf"));
    QCOMPARE(document.status(), PdfDocument::Ready);
    const QStringList expected = {"i", "ii", "iii", "1", "2", "A-1"};
    for (int page = 0; page < expected.size(); ++page)
        QCOMPARE(document.pageLabel(page), expected[page]);
    QCOMPARE(document.pageDescription(1), QStringLiteral("Page ii (2 of 6)"));

    // A label wins over a place; case aside.
    QCOMPARE(document.pageForLabel(QStringLiteral("III")), 2);
    QCOMPARE(document.pageForLabel(QStringLiteral(" 1 ")), 3);
    QCOMPARE(document.pageForLabel(QStringLiteral("a-1")), 5);
    QCOMPARE(document.pageForLabel(QStringLiteral("6")), 5); // no such label: the place
    QCOMPARE(document.pageForLabel(QStringLiteral("7")), -1);
    QCOMPARE(document.pageForLabel(QStringLiteral("iv")), -1);

    // Moved, a page would take its new place's number (the labels go by place, not with
    // the page): numbered by place instead, until the move is undone. On a copy, as the
    // document may be saved on closing.
    QTemporaryDir dir;
    const QString copy = dir.filePath(QStringLiteral("labels.pdf"));
    QVERIFY(QFile::copy(fixture("labels.pdf"), copy));
    PdfDocument moved;
    moved.setSource(QUrl::fromLocalFile(copy));
    QCOMPARE(moved.status(), PdfDocument::Ready);
    QVERIFY(!moved.movePages({5}, 0).isEmpty());
    for (int page = 0; page < 6; ++page)
        QCOMPARE(moved.pageLabel(page, moved.layoutRevision()), QString::number(page + 1));
    QCOMPARE(moved.pageForLabel(QStringLiteral("ii")), -1);
    QVERIFY(moved.undo());
    QCOMPARE(moved.pageLabel(5, moved.layoutRevision()), QStringLiteral("A-1"));
    QVERIFY(moved.insertBlankPage(1));
    QCOMPARE(moved.pageLabel(0, moved.layoutRevision()), QStringLiteral("1"));
    QVERIFY(moved.undo());
    QCOMPARE(moved.pageLabel(0, moved.layoutRevision()), QStringLiteral("i"));

    // The numbering is dropped from the file too: saved and opened again, the pages are
    // numbered by place.
    QVERIFY(moved.deletePages({0}));
    QVERIFY(moved.save());
    PdfDocument reopened;
    reopened.setSource(QUrl::fromLocalFile(copy));
    QCOMPARE(reopened.status(), PdfDocument::Ready);
    QCOMPARE(reopened.pageCount(), 5);
    for (int page = 0; page < 5; ++page)
        QCOMPARE(reopened.pageLabel(page), QString::number(page + 1));

    // A document without labels counts from 1.
    PdfDocument plain;
    plain.setSource(fixtureUrl("outline.pdf"));
    QCOMPARE(plain.pageLabel(0), QStringLiteral("1"));
    QCOMPARE(plain.pageDescription(0), QStringLiteral("Page 1 of %1").arg(plain.pageCount()));
}

void WorkspaceTest::searchFindsAllPages()
{
    PdfDocument document;
    document.setSource(fixtureUrl("text.pdf"));
    SearchModel *search = document.search();

    search->setQuery(QStringLiteral("x")); // too short: no search
    QCOMPARE(search->rowCount(), 0);
    QVERIFY(!search->searching());

    search->setQuery(QStringLiteral("LINE 7 OF"));
    QTRY_VERIFY(!search->searching());
    QCOMPARE(search->rowCount(), 12); // once per page, case-insensitive
    QCOMPARE(search->data(search->index(0), SearchModel::PageRole).toInt(), 0);
    const QString context = search->data(search->index(0), SearchModel::ContextRole).toString();
    QVERIFY2(context.startsWith(QStringLiteral("<b>Line 7 of</b> page 1:")), qPrintable(context));
    QCOMPARE(search->rectsOnPage(3).size(), 1);

    search->setCurrentIndex(4);
    QCOMPARE(search->location(4).value(QStringLiteral("page")).toInt(), 4);
    QVERIFY(search->rectsOnPage(4).first().toMap().value(QStringLiteral("current")).toBool());

    search->setQuery(QStringLiteral("no such words"));
    QTRY_VERIFY(!search->searching());
    QCOMPARE(search->rowCount(), 0);
}

// ---- Interface ----------------------------------------------------------------

void WorkspaceTest::loadInterface(const QUrl &file)
{
    m_engine = std::make_unique<QQmlApplicationEngine>();
    m_engine->addImageProvider(QStringLiteral("pages"), new PageImageProvider);
    m_engine->addImageProvider(QStringLiteral("icon"), new IconProvider);
    m_engine->addImageProvider(QStringLiteral("filethumb"), new FileThumbnailProvider);
    m_engine->setInitialProperties({{QStringLiteral("initialFile"), file}});
    m_engine->loadFromModule("Postilla", "Main");
    QVERIFY(!m_engine->rootObjects().isEmpty());
    m_window = qobject_cast<QQuickWindow *>(m_engine->rootObjects().constFirst());
    QVERIFY(m_window);
    QVERIFY(QTest::qWaitForWindowExposed(m_window));
}

QQuickItem *WorkspaceTest::pane() const
{
    return m_window ? m_window->property("currentPane").value<QQuickItem *>() : nullptr;
}

QQuickItem *WorkspaceTest::view() const
{
    QQuickItem *p = pane();
    return p ? p->property("view").value<QQuickItem *>() : nullptr;
}

void WorkspaceTest::interfaceShowsHomeThenDocument()
{
    loadInterface({});
    QCOMPARE(pane(), nullptr); // Home

    auto *workspace = m_window->findChild<Workspace *>();
    QVERIFY(workspace);
    workspace->open(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane());
    QTRY_VERIFY(pane()->property("ready").toBool());
    QCOMPARE(m_window->title(), QStringLiteral("text"));

    // Ctrl+Shift+H goes Home, Ctrl+W on a document closes it.
    QTest::keyClick(m_window, Qt::Key_H, Qt::ControlModifier | Qt::ShiftModifier);
    QCOMPARE(workspace->currentIndex(), -1);
    workspace->setCurrentIndex(0);
    QTest::keyClick(m_window, Qt::Key_W, Qt::ControlModifier);
    QCOMPARE(workspace->rowCount(), 0);
}

void WorkspaceTest::outlineClickJumps()
{
    loadInterface(fixtureUrl("outline.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    pane()->setProperty("sidebarTab", QStringLiteral("outline"));

    // Expand Chapter 1 and jump to Section 1.1 (page 2) the way a click does.
    auto *document = pane()->property("document").value<PdfDocument *>();
    document->outline()->toggle(0);
    QMetaObject::invokeMethod(view(), "goTo", Q_ARG(QVariant, 1), Q_ARG(QVariant, 292.0));
    QTRY_COMPARE(view()->property("currentPage").toInt(), 1);
}

void WorkspaceTest::reopensWhereItWasRead()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QTRY_VERIFY(pane()->property("positionShown").toBool());
    QCOMPARE(view()->property("currentPage").toInt(), 0); // never read: from the start

    // Read down to page 6; once the scrolling settles, the position is kept.
    QMetaObject::invokeMethod(view(), "goTo", Q_ARG(QVariant, 5), Q_ARG(QVariant, 300.0));
    QTRY_VERIFY_WITH_TIMEOUT(QSettings().contains(QStringLiteral("readingPositions")), 3000);

    // Opened again, it is back on page 6, with the same point under the toolbar.
    m_engine.reset();
    m_window = nullptr;
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("positionShown").toBool());
    QTRY_COMPARE(view()->property("currentPage").toInt(), 5);
    QVariant position;
    QMetaObject::invokeMethod(view(), "readingPosition", Q_RETURN_ARG(QVariant, position));
    const QVariantMap map = position.toMap();
    QCOMPARE(map.value(QStringLiteral("page")).toInt(), 5);
    QVERIFY2(qAbs(map.value(QStringLiteral("y")).toDouble() - 300) < 2, qPrintable(map.value(QStringLiteral("y")).toString()));
}

void WorkspaceTest::backAndForward()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("positionShown").toBool());
    QQuickItem *pages = view();
    // Laid out by a Repeater: search the item tree, not the window's object children.
    const std::function<QQuickItem *(QQuickItem *)> find = [&find](QQuickItem *item) -> QQuickItem * {
        if (item->objectName() == QLatin1String("backButton"))
            return item;
        for (QQuickItem *child : item->childItems()) {
            if (QQuickItem *found = find(child))
                return found;
        }
        return nullptr;
    };
    QQuickItem *back = find(m_window->contentItem());
    QVERIFY(back);
    QVERIFY(!pages->property("canGoBack").toBool());
    QVERIFY(!back->isVisible());

    // Jumps are steps; Back and Forward walk them, and the buttons show.
    QMetaObject::invokeMethod(pages, "jumpTo", Q_ARG(QVariant, 7), Q_ARG(QVariant, QVariant()));
    QTRY_COMPARE(pages->property("currentPage").toInt(), 7);
    QVERIFY(pages->property("canGoBack").toBool());
    QTRY_VERIFY(back->isVisible());
    QMetaObject::invokeMethod(pages, "jumpTo", Q_ARG(QVariant, 3), Q_ARG(QVariant, QVariant()));
    QTRY_COMPARE(pages->property("currentPage").toInt(), 3);
    QMetaObject::invokeMethod(pages, "goBack");
    QTRY_COMPARE(pages->property("currentPage").toInt(), 7);
    QVERIFY(pages->property("canGoForward").toBool());
    QMetaObject::invokeMethod(pages, "goForward");
    QTRY_COMPARE(pages->property("currentPage").toInt(), 3);

    // Plain scrolling isn't a step: Back goes to the page before the last jump.
    pages->setProperty("contentY", pages->property("contentY").toReal() + 30);
    QVERIFY(back->isVisible()); // just after the jump
    pages->setProperty("lastHistoryStep", 0); // as if a while ago
    pages->setProperty("contentY", pages->property("contentY").toReal() + 30);
    QTRY_VERIFY(!back->isVisible());

    // The shortcut still works with the buttons hidden.
    pages->forceActiveFocus();
    QTest::keyClick(m_window, Platform::isMac() ? Qt::Key_BracketLeft : Qt::Key_Left,
                    Platform::isMac() ? Qt::ControlModifier : Qt::AltModifier);
    QTRY_COMPARE(pages->property("currentPage").toInt(), 7);
}

void WorkspaceTest::searchFromKeyboard()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());

    // Ctrl+F opens the sidebar on Search with the field focused; typing searches.
    pane()->setProperty("sidebarVisible", false);
    QTest::keyClick(m_window, Qt::Key_F, Qt::ControlModifier);
    QCOMPARE(pane()->property("sidebarVisible").toBool(), true);
    QCOMPARE(pane()->property("sidebarTab").toString(), QStringLiteral("search"));
    QTRY_VERIFY(m_window->activeFocusItem() && m_window->activeFocusItem()->inherits("QQuickTextInput"));
    for (const char c : QByteArrayLiteral("line 30 of page 9"))
        QTest::keyClick(m_window, c);

    auto *document = pane()->property("document").value<PdfDocument *>();
    QTRY_COMPARE(document->search()->rowCount(), 1);
    QTRY_VERIFY(!document->search()->searching());

    // Enter goes to the (next) result: page 9, with the match just under the toolbar.
    QTest::keyClick(m_window, Qt::Key_Return);
    QCOMPARE(document->search()->currentIndex(), 0);
    const auto pageUnderBar = [this] {
        int index = -1;
        const qreal y = view()->property("contentY").toReal() + view()->property("chromeInset").toReal() + 10;
        QMetaObject::invokeMethod(view(), "indexAt", Q_RETURN_ARG(int, index),
                                  Q_ARG(qreal, view()->width() / 2), Q_ARG(qreal, y));
        return index;
    };
    QTRY_COMPARE(pageUnderBar(), 8);
}

void WorkspaceTest::modeAndToolSwitching()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QQuickItem *p = pane();
    QCOMPARE(p->property("mode").toString(), QStringLiteral("view"));
    // The arrow to start with, as in the Apple app.
    QCOMPARE(p->property("tool").toString(), QStringLiteral("select"));
    QMetaObject::invokeMethod(p, "selectTool", Q_ARG(QVariant, QStringLiteral("hand")));
    QCOMPARE(p->property("tool").toString(), QStringLiteral("hand"));

    // ⌃⌘1 / Ctrl+Shift+1: highlight, in Annotate mode; again: back to Select.
    const auto toolKey = Platform::isMac() ? (Qt::ControlModifier | Qt::MetaModifier) : (Qt::ControlModifier | Qt::ShiftModifier);
    QTest::keyClick(m_window, Qt::Key_1, toolKey);
    QCOMPARE(p->property("mode").toString(), QStringLiteral("annotate"));
    QCOMPARE(p->property("tool").toString(), QStringLiteral("highlight"));
    QTest::keyClick(m_window, Qt::Key_1, toolKey);
    QCOMPARE(p->property("tool").toString(), QStringLiteral("select"));

    // Leaving Annotate restores the last View tool.
    QTest::keyClick(m_window, Qt::Key_A, Qt::ControlModifier | Qt::ShiftModifier);
    QCOMPARE(p->property("mode").toString(), QStringLiteral("view"));
    QCOMPARE(p->property("tool").toString(), QStringLiteral("hand"));
}

void WorkspaceTest::pageColours()
{
    // The filter: white paper and black text become each style's paper and ink, and the
    // dark styles keep hues (yellow stays yellowish) while inverting brightness.
    QImage image(3, 1, QImage::Format_RGB888);
    image.setPixelColor(0, 0, Qt::white);
    image.setPixelColor(1, 0, Qt::black);
    image.setPixelColor(2, 0, QColor(255, 220, 0));
    QImage sepia = image;
    PageAppearance::apply(sepia, QStringLiteral("sepia"));
    QCOMPARE(sepia.pixelColor(0, 0).name(), QStringLiteral("#f5e8cc"));
    QCOMPARE(sepia.pixelColor(1, 0).name(), QStringLiteral("#4d3824"));
    QImage night = image;
    PageAppearance::apply(night, QStringLiteral("night"));
    QCOMPARE(night.pixelColor(0, 0).name(), QStringLiteral("#1c1a17"));
    QCOMPARE(night.pixelColor(1, 0).name(), QStringLiteral("#e6dcc8"));
    const QColor yellow = night.pixelColor(2, 0);
    QVERIFY2(yellow.red() > yellow.blue() + 40 && yellow.green() > yellow.blue() + 40, qPrintable(yellow.name()));
    QImage normal = image;
    PageAppearance::apply(normal, QStringLiteral("normal"));
    QCOMPARE(normal, image);

    // The interface: the button toggles, the shortcut toggles back, the menu lists all.
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QObject *button = pane()->findChild<QObject *>(QStringLiteral("pageColoursButton"));
    QVERIFY(button);
    QCOMPARE(button->property("menu").value<QObject *>()->property("count").toInt(), 6);
    QMetaObject::invokeMethod(button, "clicked");
    QObject *settings = m_engine->singletonInstance<QObject *>("Postilla", "AppSettings");
    QCOMPARE(settings->property("pageAppearance").toString(), QStringLiteral("dark"));
    const auto colourKey = Platform::isMac() ? (Qt::ControlModifier | Qt::MetaModifier) : (Qt::ControlModifier | Qt::ShiftModifier);
    QTest::keyClick(m_window, Qt::Key_I, colourKey);
    QCOMPARE(settings->property("pageAppearance").toString(), QStringLiteral("normal"));
}

void WorkspaceTest::twoPageLayouts()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QQuickItem *v = view();
    QObject *settings = m_engine->singletonInstance<QObject *>("Postilla", "AppSettings");
    const auto rows = [v] { return v->property("count").toInt(); };
    const auto pointOf = [v](int page) {
        QVariant point;
        QMetaObject::invokeMethod(v, "viewPoint", Q_RETURN_ARG(QVariant, point),
                                  Q_ARG(QVariant, page), Q_ARG(QVariant, 0.0), Q_ARG(QVariant, 0.0));
        return point.toPointF();
    };
    QCOMPARE(rows(), 12);
    QMetaObject::invokeMethod(v, "goTo", Q_ARG(QVariant, 6), Q_ARG(QVariant, QVariant()));
    QTRY_COMPARE(v->property("currentPage").toInt(), 6);

    // ⌥⌘2 / Ctrl+Alt+2: two pages per row, 6 and 7 side by side; the page stays in view.
    QTest::keyClick(m_window, Qt::Key_2, Qt::ControlModifier | Qt::AltModifier);
    QCOMPARE(settings->property("pageLayout").toString(), QStringLiteral("twoUp"));
    QTRY_COMPARE(rows(), 6);
    QTRY_COMPARE(v->property("currentPage").toInt(), 6);
    QTRY_VERIFY(!pointOf(7).isNull());
    QCOMPARE(pointOf(7).y(), pointOf(6).y());
    QVERIFY(pointOf(7).x() > pointOf(6).x());

    // With the cover, page 1 is alone on the right and 6 pairs with 5.
    QTest::keyClick(m_window, Qt::Key_3, Qt::ControlModifier | Qt::AltModifier);
    QTRY_COMPARE(rows(), 7);
    QTRY_VERIFY(!pointOf(5).isNull());
    QCOMPARE(pointOf(5).y(), pointOf(6).y());
    QVERIFY(pointOf(6).x() > pointOf(5).x());
    QMetaObject::invokeMethod(v, "goTo", Q_ARG(QVariant, 0), Q_ARG(QVariant, QVariant()));
    QTRY_VERIFY(!pointOf(0).isNull());
    QVERIFY(pointOf(0).x() > v->width() / 2 - 40);

    // Selecting text still works on the right-hand page.
    auto *selection = v->property("selection").value<QObject *>();
    QMetaObject::invokeMethod(selection, "selectAll");
    QVERIFY(selection->property("hasSelection").toBool());

    QTest::keyClick(m_window, Qt::Key_1, Qt::ControlModifier | Qt::AltModifier);
    QTRY_COMPARE(rows(), 12);
}

void WorkspaceTest::pageOverview()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    auto *overview = pane()->findChild<QQuickItem *>(QStringLiteral("overview"));
    QVERIFY(overview);

    // ⌥⌘G / Ctrl+Alt+G opens it with the page being read selected.
    QTest::keyClick(m_window, Qt::Key_G, Qt::ControlModifier | Qt::AltModifier);
    QTRY_VERIFY(overview->isVisible());
    QCOMPARE(overview->property("selection").toList(), QVariantList{0});

    // Ctrl-click adds, Shift-click extends from the anchor.
    QMetaObject::invokeMethod(overview, "click", Q_ARG(QVariant, 3), Q_ARG(QVariant, int(Qt::ControlModifier)));
    QCOMPARE(overview->property("selection").toList(), (QVariantList{0, 3}));
    QMetaObject::invokeMethod(overview, "click", Q_ARG(QVariant, 5), Q_ARG(QVariant, int(Qt::ShiftModifier)));
    QCOMPARE(overview->property("selection").toList(), (QVariantList{3, 4, 5}));
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(1500);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-overview.png"));
    }

    // Right arrow selects the next page; Enter opens it.
    QTest::keyClick(m_window, Qt::Key_Right);
    QCOMPARE(overview->property("selection").toList(), QVariantList{6});
    QTest::keyClick(m_window, Qt::Key_Return);
    QTRY_VERIFY(!overview->isVisible());
    QTRY_COMPARE(view()->property("currentPage").toInt(), 6);
}

void WorkspaceTest::linksAndPreviews()
{
    PdfDocument document;
    document.setSource(fixtureUrl("links.pdf"));
    QCOMPARE(document.status(), PdfDocument::Ready);
    const QVariantList links = document.links(0);
    QCOMPARE(links.size(), 3);
    const auto link = [&](int i) { return links.at(i).toMap(); };
    // Within the document, to a point: page 3, 300 pt from the top.
    QCOMPARE(link(0).value("page").toInt(), 2);
    QCOMPARE(link(0).value("targetY").toReal(), 300.0);
    QCOMPARE(link(0).value("y").toReal(), 792.0 - 712);
    // To a page with no position.
    QCOMPARE(link(1).value("page").toInt(), 1);
    QCOMPARE(link(1).value("targetY").toReal(), -1.0);
    // Out of the document.
    QCOMPARE(link(2).value("uri").toString(), QStringLiteral("https://example.org"));
    QCOMPARE(link(2).value("page").toInt(), -1);

    // A point: a strip from just above it.
    QVariantMap preview = document.linkPreview(0, 0);
    QCOMPARE(preview.value("caption").toString(), QStringLiteral("Page 3"));
    QCOMPARE(preview.value("y").toReal(), 292.0);
    QCOMPARE(preview.value("height").toReal(), 150.0);

    // A citation to a page of numbered references: just entry 2, both of its lines.
    preview = document.linkPreview(0, 1);
    QCOMPARE(preview.value("caption").toString(), QStringLiteral("Reference 2 · page 2"));
    const QRectF entry(preview.value("x").toReal(), preview.value("y").toReal(),
                       preview.value("width").toReal(), preview.value("height").toReal());
    QVERIFY2(entry.top() < 98.6 && entry.top() > 90, qPrintable(QString::number(entry.top())));
    QVERIFY2(entry.bottom() > 122 && entry.bottom() < 126.5, qPrintable(QString::number(entry.bottom())));
    QVERIFY(entry.right() > 297);

    preview = document.linkPreview(0, 2);
    QCOMPARE(preview.value("uri").toString(), QStringLiteral("https://example.org"));
    QVERIFY(!preview.contains("page"));
}

void WorkspaceTest::linkHoverAndClick()
{
    loadInterface(fixtureUrl("links.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QQuickItem *v = view();
    const auto windowPoint = [v](int page, qreal x, qreal y) {
        QVariant point;
        QMetaObject::invokeMethod(v, "viewPoint", Q_RETURN_ARG(QVariant, point),
                                  Q_ARG(QVariant, page), Q_ARG(QVariant, x), Q_ARG(QVariant, y));
        return v->mapToScene(point.toPointF()).toPoint();
    };
    QTRY_VERIFY(windowPoint(0, 0, 0).y() > 0);
    auto *preview = v->findChild<QQuickItem *>(QStringLiteral("linkPreview"));
    QVERIFY(preview);

    // Hovering the citation shows its reference after a pause.
    QTest::mouseMove(m_window, windowPoint(0, 205, 792 - 663));
    QVERIFY(!preview->isVisible());
    QTRY_VERIFY(preview->isVisible());
    QCOMPARE(preview->property("preview").toMap().value("caption").toString(), QStringLiteral("Reference 2 · page 2"));
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(800);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-link.png"));
    }

    // Clicking "See Section 3" goes there and hides the preview.
    const QPoint section = windowPoint(0, 100, 792 - 703);
    QTest::mouseMove(m_window, section);
    QTest::mouseClick(m_window, Qt::LeftButton, {}, section);
    QTRY_COMPARE(v->property("currentPage").toInt(), 2);
    QVERIFY(!preview->isVisible());
}

void WorkspaceTest::loupeFollowsPointer()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QQuickItem *v = view();
    auto *loupe = v->findChild<QQuickItem *>(QStringLiteral("loupe"));
    QVERIFY(loupe);
    QVariant point;
    QMetaObject::invokeMethod(v, "viewPoint", Q_RETURN_ARG(QVariant, point),
                              Q_ARG(QVariant, 0), Q_ARG(QVariant, 200.0), Q_ARG(QVariant, 300.0));
    const QPoint target = v->mapToScene(point.toPointF()).toPoint();

    QTest::mouseMove(m_window, target);
    QVERIFY(!loupe->isVisible());
    const auto loupeKey = Platform::isMac() ? (Qt::ControlModifier | Qt::MetaModifier) : (Qt::ControlModifier | Qt::ShiftModifier);
    QTest::keyClick(m_window, Qt::Key_L, loupeKey);
    QVERIFY(pane()->property("loupeVisible").toBool());
    QTest::mouseMove(m_window, target + QPoint(1, 0));
    QTRY_VERIFY(loupe->isVisible());
    // Centred on the pointer.
    const QPointF centre = loupe->mapToScene(QPointF(loupe->width() / 2, loupe->height() / 2));
    QVERIFY2(qAbs(centre.x() - target.x() - 1) < 1.5 && qAbs(centre.y() - target.y()) < 1.5,
             qPrintable(QStringLiteral("%1,%2").arg(centre.x()).arg(centre.y())));
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(800);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-loupe.png"));
    }
    QTest::keyClick(m_window, Qt::Key_L, loupeKey);
    QVERIFY(!loupe->isVisible());

    // Esc hides it, before clearing a text selection.
    QTest::keyClick(m_window, Qt::Key_L, loupeKey);
    auto *selection = v->property("selection").value<QObject *>();
    QMetaObject::invokeMethod(selection, "selectAll");
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!pane()->property("loupeVisible").toBool());
    QVERIFY(selection->property("hasSelection").toBool());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!selection->property("hasSelection").toBool());
}

void WorkspaceTest::documentInfo()
{
    PdfDocument document;
    document.setSource(fixtureUrl("text.pdf"));
    QMap<QString, QString> rows;
    for (const QVariant &section : document.info()) {
        for (const QVariant &row : section.toMap().value("rows").toList())
            rows.insert(row.toMap().value("label").toString(), row.toMap().value("value").toString());
    }
    QCOMPARE(rows.value("Name"), QStringLiteral("text.pdf"));
    QCOMPARE(rows.value("Pages"), QStringLiteral("12"));
    QCOMPARE(rows.value("Page size"), QStringLiteral("Letter · 216 × 279 mm"));
    QVERIFY2(rows.value("PDF version").startsWith(QLatin1Char('1')), qPrintable(rows.value("PDF version")));
    QCOMPARE(rows.value("Encrypted"), QStringLiteral("No"));

    // Ctrl+I / ⌘I opens the window on the selected tab's document.
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    auto *info = m_window->findChild<QQuickWindow *>(QStringLiteral("documentInfo"));
    QVERIFY(info);
    QTest::keyClick(m_window, Qt::Key_I, Qt::ControlModifier);
    QTRY_VERIFY(info->isVisible());
    QCOMPARE(info->property("sections").toList().size(), 3);
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(300);
        info->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-info.png"));
    }
    info->close();
}

void WorkspaceTest::menus()
{
    // Five menus, wherever they live; their actions follow the selected document.
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QObject *actions = m_window->findChild<QObject *>(QStringLiteral("actions"));
    QVERIFY(actions);
    QObject *annotate = actions->property("annotate").value<QObject *>();
    QCOMPARE(annotate->property("text").toString(), QStringLiteral("Start Annotating"));
    QMetaObject::invokeMethod(annotate, "trigger");
    QCOMPARE(pane()->property("mode").toString(), QStringLiteral("annotate"));
    QCOMPARE(annotate->property("text").toString(), QStringLiteral("Stop Annotating"));

    // Shortcuts work with every menu closed, once each.
    QTest::keyClick(m_window, Qt::Key_H, Qt::ControlModifier | Qt::ShiftModifier);
    QCOMPARE(workspace()->currentIndex(), -1);
    QObject *find = actions->property("find").value<QObject *>();
    QVERIFY(!find->property("enabled").toBool()); // Home: no document

    // Elsewhere than macOS, the ≡ button opens the menus.
    auto *menuButton = m_window->findChild<QQuickItem *>(QStringLiteral("appMenuButton"));
    QVERIFY(menuButton);
    QCOMPARE(menuButton->isVisible(), !Platform::isMac());
    if (!Platform::isMac()) {
        workspace()->setCurrentIndex(0);
        QTRY_VERIFY(pane() && pane()->property("ready").toBool());
        QTest::mouseClick(m_window, Qt::LeftButton, {}, menuButton->mapToScene(QPointF(menuButton->width() / 2, menuButton->height() / 2)).toPoint());
        // Open View, to see the rows with shortcuts and check marks.
        QTest::keyClick(m_window, Qt::Key_Down);
        QTest::keyClick(m_window, Qt::Key_Down);
        QTest::keyClick(m_window, Qt::Key_Down);
        QTest::keyClick(m_window, Qt::Key_Right);
        if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
            QTest::qWait(500);
            m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-menu.png"));
        }
        QTest::keyClick(m_window, Qt::Key_Escape);
        QTest::keyClick(m_window, Qt::Key_Escape);
    }
}

void WorkspaceTest::printDialog()
{
    // File ▸ Print opens the app's own dialog, with a preview and the annotation options.
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    PdfDocument *document = workspace()->currentDocument();
    QVERIFY(document);
    QVERIFY(document->addNote(0, QPointF(100, 100), QColor(255, 209, 26), QStringLiteral("Printed note")) > 0);

    QObject *dialog = m_window->findChild<QObject *>(QStringLiteral("printDialog"));
    QVERIFY(dialog);
    QTest::keyClick(m_window, Qt::Key_P, Qt::ControlModifier);
    QTRY_VERIFY(dialog->property("opened").toBool());
    QQuickItem *root = m_window->contentItem();
    auto *preview = findItem(root, QStringLiteral("printPreview"));
    QVERIFY(preview);
    QTRY_COMPARE(preview->property("status").toInt(), 1); // Image.Ready
    QVERIFY(preview->property("source").toString().contains(QStringLiteral("print=annotated")));

    // Notes in margin: the preview is the proof's page, wider than the page.
    auto *margin = findItem(root, QStringLiteral("printNotesInMargin"));
    auto *annotations = findItem(root, QStringLiteral("printAnnotations"));
    QVERIFY(margin && annotations);
    QVERIFY(margin->isEnabled());
    const auto click = [&](QQuickItem *item) {
        QTest::mouseClick(m_window, Qt::LeftButton, {}, item->mapToScene(QPointF(item->width() - 10, item->height() / 2)).toPoint());
    };
    click(margin);
    QTRY_VERIFY(preview->property("source").toString().contains(QStringLiteral("print=margin")));
    QTRY_COMPARE(preview->property("status").toInt(), 1);
    const QSizeF painted(preview->property("paintedWidth").toReal(), preview->property("paintedHeight").toReal());
    QVERIFY2(painted.width() > painted.height(), qPrintable(QStringLiteral("%1×%2").arg(painted.width()).arg(painted.height())));
    // Without annotations, Notes in margin can't be chosen.
    click(annotations);
    QTRY_VERIFY(!margin->isEnabled());
    QVERIFY(preview->property("source").toString().contains(QStringLiteral("print=plain")));
    click(annotations);
    QTRY_VERIFY(margin->isEnabled());

    // Some pages: the preview steps through those.
    auto *pages = findItem(root, QStringLiteral("printPages"));
    QVERIFY(pages);
    click(pages);
    QTRY_VERIFY(pages->hasActiveFocus());
    for (const char c : { '2', '-', '3' })
        QTest::keyClick(m_window, c);
    QCOMPARE(dialog->property("pages").toList(), (QVariantList { 1, 2 }));
    auto *next = findItem(root, QStringLiteral("printNextPage"));
    QVERIFY(next);
    QTRY_VERIFY(next->isEnabled());
    QTest::mouseClick(m_window, Qt::LeftButton, {}, next->mapToScene(QPointF(next->width() / 2, next->height() / 2)).toPoint());
    QTRY_COMPARE(dialog->property("previewIndex").toInt(), 1);
    QVERIFY(!next->isEnabled());
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(500);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-print.png"));
    }
    QTest::keyClick(m_window, Qt::Key_Escape);
    QTRY_VERIFY(!dialog->property("opened").toBool());

    // Save as PDF: the chosen pages, flattened, the text kept as text; or their proof.
    QTemporaryDir dir;
    QString error;
    const QString flat = dir.filePath(QStringLiteral("flat.pdf"));
    QVERIFY(document->print({ { "file", QUrl::fromLocalFile(flat) }, { "pages", QVariantList { 0, 2 } },
                              { "annotations", true }, { "notesInMargin", false } }));
    auto saved = MuDocument::open(flat, &error);
    QVERIFY2(saved, qPrintable(error));
    QCOMPARE(saved->pageCount(), 2);
    QVERIFY(saved->annotations(0).isEmpty()); // drawn into the page
    QVERIFY(!saved->textInRect(1, QRectF(QPointF(), saved->pageSize(1))).isEmpty());

    const QString proof = dir.filePath(QStringLiteral("proof.pdf"));
    QVERIFY(document->print({ { "file", QUrl::fromLocalFile(proof) }, { "pages", QVariantList { 0 } },
                              { "annotations", true }, { "notesInMargin", true } }));
    saved = MuDocument::open(proof, &error);
    QVERIFY2(saved, qPrintable(error));
    QVERIFY(saved->pageSize(0).width() > document->pageSize(0).width());
    QVERIFY(saved->textInRect(0, QRectF(QPointF(), saved->pageSize(0))).contains(QStringLiteral("Printed note")));

    // Black & white: the pages are drawn in grey, whatever the driver does with colour.
    // (The page's heading is blue.)
    const auto heading = [&](bool grayscale) -> QColor {
        const QString path = dir.filePath(grayscale ? QStringLiteral("grey.pdf") : QStringLiteral("colour.pdf"));
        {
            QPrinter printer(QPrinter::HighResolution);
            printer.setOutputFormat(QPrinter::PdfFormat);
            printer.setOutputFileName(path);
            printer.setColorMode(grayscale ? QPrinter::GrayScale : QPrinter::Color);
            if (!Printing::printPages(*document->engine(), printer, { 0 }, &error))
                return {};
        }
        const auto printed = MuDocument::open(path, &error);
        if (!printed)
            return {};
        const QImage image = printed->render(0, 1, &error);
        // The darkest pixel of the top quarter: the heading's.
        QColor darkest = Qt::white;
        for (int y = 0; y < image.height() / 4; ++y)
            for (int x = 0; x < image.width(); ++x)
                if (qGray(image.pixel(x, y)) < qGray(darkest.rgb()))
                    darkest = image.pixelColor(x, y);
        return darkest;
    };
    const QColor colour = heading(false);
    QVERIFY2(colour.isValid() && colour.blue() > colour.red() + 60, qPrintable(colour.name()));
    const QColor grey = heading(true);
    QVERIFY2(grey.isValid() && std::abs(grey.red() - grey.blue()) < 6 && grey.blue() < 200, qPrintable(grey.name()));
}

void WorkspaceTest::printerSettings()
{
#ifdef POSTILLA_HAS_CUPS
    // Linux: the driver's options as its PPD lists them, but for what the dialog has
    // controls of its own for (paper, two-sided, colour) and the installed hardware.
    QVariantMap options = Printing::ppdOptions(fixture("printer.ppd"));
    QStringList keys;
    for (const QVariant &group : options.value("groups").toList())
        for (const QVariant &option : group.toMap().value("options").toList())
            keys << option.toMap().value("key").toString();
    QCOMPARE(keys, (QStringList { "InputSlot", "cupsPrintQuality", "Staple" }));
    QCOMPARE(options.value("grayModel").toString(), QStringLiteral("Gray"));
    const QVariantMap tray = options.value("groups").toList().at(0).toMap().value("options").toList().at(0).toMap();
    QCOMPARE(tray.value("title").toString(), QStringLiteral("Paper Source"));
    QCOMPARE(tray.value("default").toString(), QStringLiteral("Auto"));
    QCOMPARE(tray.value("choices").toList().size(), 3);
    // The user's own defaults (lpoptions) are the defaults shown.
    options = Printing::ppdOptions(fixture("printer.ppd"), { { "InputSlot", "Manual" } });
    QCOMPARE(options.value("groups").toList().at(0).toMap().value("options").toList().at(0).toMap()
                 .value("default").toString(), QStringLiteral("Manual"));
#endif

    // The window drawn from them: what's chosen there, other than the defaults, goes with
    // the job, the driver's grey colour model too for Black & white.
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QObject *dialog = m_window->findChild<QObject *>(QStringLiteral("printDialog"));
    QVERIFY(dialog);
    QTest::keyClick(m_window, Qt::Key_P, Qt::ControlModifier);
    QTRY_VERIFY(dialog->property("opened").toBool());
    if (Platform::isMac() && qEnvironmentVariableIsEmpty("POSTILLA_PLATFORM"))
        return; // (The Windows and Linux dialog is what's tested here.)
    const auto choice = [](const char *key, const char *title) {
        return QVariantMap { { "key", key }, { "title", title } };
    };
    const QVariantMap driver {
        { "groups", QVariantList {
            QVariantMap { { "title", "General" }, { "options", QVariantList {
                QVariantMap { { "key", "InputSlot" }, { "title", "Paper Source" }, { "boolean", false }, { "default", "Auto" },
                              { "choices", QVariantList { choice("Auto", "Automatic"), choice("Tray1", "Tray 1") } } } } } },
            QVariantMap { { "title", "Finishing" }, { "options", QVariantList {
                QVariantMap { { "key", "Staple" }, { "title", "Staple" }, { "boolean", true }, { "default", "False" },
                              { "choices", QVariantList { choice("True", "Yes"), choice("False", "No") } } } } } } } },
        { "grayModel", "Gray" } };
    dialog->setProperty("printer", QStringLiteral("Test Printer"));
    dialog->setProperty("driverOptions", driver);
    QTRY_VERIFY(dialog->property("hasDriverSettings").toBool());
    QQuickItem *root = m_window->contentItem();
    QQuickItem *button = findItem(root, QStringLiteral("printerSettings"));
    QVERIFY(button);
    QTRY_VERIFY(button->isVisible());
    const auto click = [&](QQuickItem *item) {
        QTest::mouseClick(m_window, Qt::LeftButton, {}, item->mapToScene(QPointF(item->width() / 2, item->height() / 2)).toPoint());
    };
    // Windows: the button opens the driver's own window instead (for a real printer).
    if (Printers::hasDriverWindow()) {
        QTest::keyClick(m_window, Qt::Key_Escape);
        return;
    }
    // (Its button has only just appeared, and the column moves to make room.)
    QMetaObject::invokeMethod(dialog, "showDriverSettings");
    QObject *panel = m_window->findChild<QObject *>(QStringLiteral("printerSettingsPanel"));
    QVERIFY(panel);
    QTRY_VERIFY(panel->property("opened").toBool());
    QQuickItem *staple = nullptr;
    QTRY_VERIFY((staple = findItem(root, QStringLiteral("driver:Staple"))) && staple->width() > 0);
    click(staple);
    QTRY_COMPARE(panel->property("edits").toMap().value("Staple").toString(), QStringLiteral("True"));
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(300);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-printer-settings.png"));
    }
    click(findItem(root, QStringLiteral("printerSettingsDone")));
    QTRY_VERIFY(!panel->property("opened").toBool());
    QCOMPARE(dialog->property("cupsChoices").toMap(), (QVariantMap { { "Staple", "True" } }));

    // What the dialog hands to print().
    dialog->setProperty("grayscale", true);
    QVariant sent;
    QMetaObject::invokeMethod(dialog, "printOptions", Q_RETURN_ARG(QVariant, sent));
    QCOMPARE(sent.toMap().value("cupsOptions").toMap(), (QVariantMap { { "Staple", "True" }, { "ColorModel", "Gray" } }));
    QTest::keyClick(m_window, Qt::Key_Escape);
}

void WorkspaceTest::wheelZoom()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());
    QQuickItem *v = view();
    const qreal before = v->property("zoom").toReal();
    const QPointF at = v->mapToScene(QPointF(v->width() / 2, v->height() / 2));
    // A trackpad, as macOS reports Magic Mouse and trackpad scrolling.
    static QPointingDevice *trackpad = [] {
        auto *device = new QPointingDevice(QStringLiteral("test trackpad"), 4242, QInputDevice::DeviceType::TouchPad,
                                           QPointingDevice::PointerType::Finger,
                                           QInputDevice::Capability::Position | QInputDevice::Capability::Scroll
                                               | QInputDevice::Capability::PixelScroll,
                                           5, 3);
        return device;
    }();
    const auto wheel = [&](QPoint angle, QPoint pixels, Qt::KeyboardModifiers modifiers,
                           Qt::ScrollPhase phase = Qt::NoScrollPhase) {
        QWheelEvent event(at, m_window->mapToGlobal(at), pixels, angle, Qt::NoButton, modifiers,
                          phase, false, Qt::MouseEventNotSynthesized,
                          phase == Qt::NoScrollPhase ? QPointingDevice::primaryPointingDevice() : trackpad);
        QGuiApplication::sendEvent(m_window, &event);
    };
    // The page point under the pointer stays under it while zooming.
    const auto pageAtPointer = [&] {
        QVariant result;
        QMetaObject::invokeMethod(v, "pagePoint", Q_RETURN_ARG(QVariant, result),
                                  Q_ARG(QVariant, v->mapFromScene(at)));
        const QVariantMap map = result.toMap();
        return QPointF(map.value("x").toReal(), map.value("y").toReal() + 10000 * map.value("page").toInt());
    };
    const auto settle = [&] { QTest::qWait(400); };
    QPointF anchor = pageAtPointer();

    // A mouse wheel notch.
    wheel(QPoint(0, 120), QPoint(), Qt::ControlModifier);
    settle();
    QVERIFY2(QLineF(pageAtPointer(), anchor).length() < 1.5,
             qPrintable(QStringLiteral("(%1,%2) -> (%3,%4)").arg(anchor.x()).arg(anchor.y())
                            .arg(pageAtPointer().x()).arg(pageAtPointer().y())));
    QVERIFY2(v->property("zoom").toReal() > before * 1.05,
             qPrintable(QStringLiteral("%1 -> %2").arg(before).arg(v->property("zoom").toReal())));
    // A trackpad: small steps with pixel deltas.
    const qreal mid = v->property("zoom").toReal();
    // macOS sends these as a gesture: begin, updates, end.
    wheel(QPoint(), QPoint(), Qt::ControlModifier, Qt::ScrollBegin);
    for (int i = 0; i < 10; ++i)
        wheel(QPoint(0, 24), QPoint(0, 12), Qt::ControlModifier, Qt::ScrollUpdate);
    wheel(QPoint(), QPoint(), Qt::ControlModifier, Qt::ScrollEnd);
    settle();
    QVERIFY2(QLineF(pageAtPointer(), anchor).length() < 1.5,
             qPrintable(QStringLiteral("trackpad: (%1,%2) -> (%3,%4)").arg(anchor.x()).arg(anchor.y())
                            .arg(pageAtPointer().x()).arg(pageAtPointer().y())));
    QVERIFY2(v->property("zoom").toReal() > mid * 1.1,
             qPrintable(QStringLiteral("%1 -> %2").arg(mid).arg(v->property("zoom").toReal())));
    // Zooming out works too (near the top the view can't keep the point exactly).
    const qreal zoomedIn = v->property("zoom").toReal();
    for (int i = 0; i < 10; ++i)
        wheel(QPoint(0, -24), QPoint(0, -12), Qt::ControlModifier);
    QVERIFY(v->property("zoom").toReal() < zoomedIn * 0.9);
    // Trying the Windows/Linux behaviour on a Mac, the Mac's Ctrl key (Meta) zooms too.
    if (!Platform::isMac() && QSysInfo::productType() == QLatin1String("macos")) {
        const qreal z = v->property("zoom").toReal();
        wheel(QPoint(0, 120), QPoint(), Qt::MetaModifier);
        QVERIFY(v->property("zoom").toReal() > z * 1.05);
    }

    // Without the modifier, the wheel scrolls.
    const qreal zoom = v->property("zoom").toReal();
    const qreal y = v->property("contentY").toReal();
    wheel(QPoint(0, -120), QPoint(), Qt::NoModifier);
    QCOMPARE(v->property("zoom").toReal(), zoom);
    QTRY_VERIFY(v->property("contentY").toReal() > y);
}

// ---- Title bar ------------------------------------------------------------------

void WorkspaceTest::windowButtons()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());

    // On macOS the system draws them; elsewhere the app does, at the end of the tabs.
    auto *buttons = m_window->findChild<QQuickItem *>(QStringLiteral("windowButtons"));
    QVERIFY(buttons);
    QCOMPARE(buttons->isVisible(), !Platform::isMac());
    if (Platform::isMac())
        return;

    const auto sceneRect = [](QQuickItem *item) {
        return item->mapRectToScene(QRectF(0, 0, item->width(), item->height()));
    };
    auto *minimize = m_window->findChild<QQuickItem *>(QStringLiteral("minimizeButton"));
    auto *maximize = m_window->findChild<QQuickItem *>(QStringLiteral("maximizeButton"));
    auto *close = m_window->findChild<QQuickItem *>(QStringLiteral("closeButton"));
    QVERIFY(minimize && maximize && close);
    QVERIFY(sceneRect(minimize).right() <= sceneRect(maximize).left());
    QVERIFY(sceneRect(maximize).right() <= sceneRect(close).left());
    QVERIFY(sceneRect(close).right() <= m_window->width());
    QVERIFY(sceneRect(close).right() >= m_window->width() - 10);

    // The ≡ button sits just before them, and the tabs make room for both.
    auto *menuButton = m_window->findChild<QQuickItem *>(QStringLiteral("appMenuButton"));
    QVERIFY(menuButton);
    QVERIFY(sceneRect(menuButton).right() <= sceneRect(minimize).left());
    QTemporaryDir copies;
    for (int i = 0; i < 6; ++i) {
        const QString path = copies.filePath(QStringLiteral("copy %1.pdf").arg(i));
        QVERIFY(QFile::copy(fixture("text.pdf"), path));
        workspace()->open(QUrl::fromLocalFile(path));
    }
    QTRY_COMPARE(workspace()->rowCount(), 7);
    auto *tabBar = m_window->findChild<QQuickItem *>(QStringLiteral("tabBar"));
    QVERIFY(tabBar);
    const qreal tabsEnd = tabBar->property("tabsEnd").toReal();
    QVERIFY2(tabsEnd <= sceneRect(menuButton).left(), qPrintable(QString::number(tabsEnd)));

    // Maximise, then restore.
    const auto centre = [&](QQuickItem *item) { return sceneRect(item).center().toPoint(); };
    QTest::mouseClick(m_window, Qt::LeftButton, {}, centre(maximize));
    QTRY_COMPARE(m_window->visibility(), QWindow::Maximized);
    QTest::mouseClick(m_window, Qt::LeftButton, {}, centre(maximize));
    QTRY_COMPARE(m_window->visibility(), QWindow::Windowed);

    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::mouseMove(m_window, centre(close));
        QTest::qWait(500);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-titlebar.png"));
    }
}

void WorkspaceTest::menuBarSetting()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("ready").toBool());

    auto *actions = m_window->findChild<QObject *>(QStringLiteral("actions"));
    QVERIFY(actions);
    auto *toggle = actions->property("menuBar").value<QObject *>();
    QVERIFY(toggle);
    auto *tabBar = m_window->findChild<QQuickItem *>(QStringLiteral("tabBar"));
    auto *menuBar = m_window->findChild<QQuickItem *>(QStringLiteral("menuBar"));
    auto *menuButton = m_window->findChild<QQuickItem *>(QStringLiteral("appMenuButton"));
    auto *closeButton = m_window->findChild<QQuickItem *>(QStringLiteral("closeButton"));
    QVERIFY(tabBar && menuBar && menuButton && closeButton);
    QVERIFY(!menuBar->isVisible());
    const qreal plainHeight = tabBar->height();

    if (Platform::isMac()) {
        // The system's menu bar is always there: no setting, and no menu bar in the tabs.
        QMetaObject::invokeMethod(toggle, "trigger");
        QVERIFY(!menuBar->isVisible());
        QCOMPARE(tabBar->height(), plainHeight);
        QMetaObject::invokeMethod(toggle, "trigger");
        return;
    }

    // On: File, Edit, View, Annotate and Window in a row above the tabs, the window
    // buttons up in that row, and no ≡ button.
    QMetaObject::invokeMethod(toggle, "trigger");
    QVERIFY(toggle->property("checked").toBool());
    QTRY_VERIFY(menuBar->isVisible());
    QCOMPARE(menuBar->property("count").toInt(), 5);
    QVERIFY(!menuButton->isVisible());
    QVERIFY(tabBar->height() > plainHeight);
    const qreal rowHeight = tabBar->property("menuRowHeight").toReal();
    QVERIFY(closeButton->mapToScene(QPointF(0, closeButton->height())).y() <= rowHeight + 0.5);
    QVERIFY(pane()->property("topInset").toReal() >= tabBar->height());

    // Clicking a title opens its menu.
    const QPointF file = menuBar->mapToScene(QPointF(20, rowHeight / 2));
    QTest::mouseClick(m_window, Qt::LeftButton, {}, file.toPoint());
    // The File menu, and only that one, opens.
    QTRY_VERIFY(menuBar->property("currentItem").value<QQuickItem *>() != nullptr);
    auto *current = menuBar->property("currentItem").value<QQuickItem *>();
    QCOMPARE(current->property("text").toString(), QStringLiteral("&File"));
    for (auto *item : menuBar->findChildren<QQuickItem *>()) {
        if (!QByteArray(item->metaObject()->className()).contains("MenuBarItem"))
            continue;
        auto *menu = item->property("menu").value<QObject *>();
        QVERIFY(menu);
        QTRY_COMPARE(menu->property("visible").toBool(), item == current);
        // Wide enough for its rows (they were cut short once).
        if (item == current)
            QVERIFY(menu->property("widestItem").toReal() > 0);
    }
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        QTest::qWait(400);
        m_window->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-menubar.png"));
    }
    QTest::keyClick(m_window, Qt::Key_Escape);

    // Off again: back to the ≡ menu.
    QMetaObject::invokeMethod(toggle, "trigger");
    QTRY_VERIFY(!menuBar->isVisible());
    QVERIFY(menuButton->isVisible());
    QCOMPARE(tabBar->height(), plainHeight);
    QTest::mouseClick(m_window, Qt::LeftButton, {}, menuButton->mapToScene(QPointF(menuButton->width() / 2, menuButton->height() / 2)).toPoint());
    QTest::keyClick(m_window, Qt::Key_Down);
    QTest::keyClick(m_window, Qt::Key_Escape);
}

// ---- Presentation ---------------------------------------------------------------

namespace {
/// Types `text` into `window` (QTest::keyClicks takes widgets only).
void type(QWindow *window, const char *text)
{
    for (; *text; ++text)
        QTest::keyClick(window, *text);
}
}

/// Starts the presentation with its shortcut (Ctrl+Alt+P, ⌥⌘P on macOS) and waits for it.
QQuickWindow *WorkspaceTest::startPresentation()
{
    auto *presentation = m_window->findChild<QQuickWindow *>(QStringLiteral("presentation"));
    if (!presentation)
        return nullptr;
    QTest::keyClick(m_window, Qt::Key_P, Qt::ControlModifier | Qt::AltModifier);
    if (!QTest::qWaitFor([presentation] { return presentation->isVisible(); }))
        return nullptr;
    if (!QTest::qWaitForWindowActive(presentation))
        return nullptr;
    return presentation;
}

void WorkspaceTest::presentationKeys()
{
    loadInterface(fixtureUrl("text.pdf"));
    QTRY_VERIFY(pane() && pane()->property("positionShown").toBool());
    QQuickItem *pages = view();
    QMetaObject::invokeMethod(pages, "goTo", Q_ARG(QVariant, 3), Q_ARG(QVariant, QVariant()));
    QTRY_COMPARE(pages->property("currentPage").toInt(), 3);
    QVERIFY(!pages->property("canGoBack").toBool());

    // It starts full screen on the current page.
    QQuickWindow *presentation = startPresentation();
    QVERIFY(presentation);
    QCOMPARE(presentation->windowState(), Qt::WindowFullScreen);
    QVERIFY(presentation->property("active").toBool());
    const auto page = [presentation] { return presentation->property("page").toInt(); };
    QCOMPARE(page(), 3);
    QCOMPARE(presentation->property("pageCount").toInt(), 12);
    QVERIFY(presentation->property("pointerHidden").toBool());

    // Next and previous.
    for (const Qt::Key key : {Qt::Key_Right, Qt::Key_Down, Qt::Key_Space, Qt::Key_Return, Qt::Key_PageDown})
        QTest::keyClick(presentation, key);
    QCOMPARE(page(), 8);
    for (const Qt::Key key : {Qt::Key_Left, Qt::Key_Up, Qt::Key_Backspace, Qt::Key_PageUp})
        QTest::keyClick(presentation, key);
    QCOMPARE(page(), 4);
    QTest::keyClick(presentation, Qt::Key_Space, Qt::ShiftModifier);
    QCOMPARE(page(), 3);

    // First and last; nothing past either end.
    QTest::keyClick(presentation, Qt::Key_End);
    QCOMPARE(page(), 11);
    QTest::keyClick(presentation, Qt::Key_Right);
    QCOMPARE(page(), 11);
    QTest::keyClick(presentation, Qt::Key_Home);
    QCOMPARE(page(), 0);
    QTest::keyClick(presentation, Qt::Key_Left);
    QCOMPARE(page(), 0);

    // A page number: shown as it is typed, Return goes there, clamped to the document.
    auto *badge = presentation->findChild<QQuickItem *>(QStringLiteral("presentationNumber"));
    auto *badgeText = presentation->findChild<QQuickItem *>(QStringLiteral("presentationNumberText"));
    QVERIFY(badge && badgeText);
    QVERIFY(!badge->isVisible());
    type(presentation, "7");
    QVERIFY(badge->isVisible());
    QCOMPARE(badgeText->property("text").toString(), QStringLiteral("Page 7 of 12"));
    QTest::keyClick(presentation, Qt::Key_Return);
    QCOMPARE(page(), 6);
    QVERIFY(!badge->isVisible());
    type(presentation, "99");
    QTest::keyClick(presentation, Qt::Key_Return);
    QCOMPARE(page(), 11);
    type(presentation, "0");
    QTest::keyClick(presentation, Qt::Key_Return);
    QCOMPARE(page(), 0);
    // Backspace takes back a digit; Esc drops the number (and doesn't end).
    type(presentation, "45");
    QTest::keyClick(presentation, Qt::Key_Backspace);
    QCOMPARE(presentation->property("typedNumber").toString(), QStringLiteral("4"));
    QCOMPARE(page(), 0);
    QTest::keyClick(presentation, Qt::Key_Escape);
    QCOMPARE(presentation->property("typedNumber").toString(), QString());
    QVERIFY(!badge->isVisible());
    QVERIFY(presentation->isVisible());
    QCOMPARE(page(), 0);

    // Blacking and whiting out: the same key or any other brings the page back without
    // moving; the other colour's key switches.
    const auto blank = [presentation] { return presentation->property("blank").toString(); };
    QTest::keyClick(presentation, Qt::Key_B);
    QCOMPARE(blank(), QStringLiteral("black"));
    QTest::keyClick(presentation, Qt::Key_Right);
    QCOMPARE(blank(), QString());
    QCOMPARE(page(), 0);
    QTest::keyClick(presentation, Qt::Key_Period);
    QCOMPARE(blank(), QStringLiteral("black"));
    QTest::keyClick(presentation, Qt::Key_W);
    QCOMPARE(blank(), QStringLiteral("white"));
    QTest::keyClick(presentation, Qt::Key_W);
    QCOMPARE(blank(), QString());
    QTest::keyClick(presentation, Qt::Key_Comma);
    QCOMPARE(blank(), QStringLiteral("white"));
    QTest::keyClick(presentation, Qt::Key_Escape); // brings the page back, doesn't end
    QCOMPARE(blank(), QString());
    QVERIFY(presentation->isVisible());
    QCOMPARE(page(), 0);

    // The editor's shortcuts don't reach the document behind it.
    QTest::keyClick(presentation, Qt::Key_A, Qt::ControlModifier | Qt::ShiftModifier);
    QCOMPARE(pane()->property("mode").toString(), QStringLiteral("view"));

    // Esc ends it, and the editor shows the page shown last, as a jump Back can undo.
    QSignalSpy ended(presentation, SIGNAL(ended(int)));
    type(presentation, "6");
    QTest::keyClick(presentation, Qt::Key_Return);
    QTest::keyClick(presentation, Qt::Key_Escape);
    QCOMPARE(ended.count(), 1);
    QCOMPARE(ended.at(0).at(0).toInt(), 5);
    QTRY_VERIFY(!presentation->isVisible());
    QVERIFY(!presentation->property("active").toBool());
    QTRY_COMPARE(pages->property("currentPage").toInt(), 5);
    QVERIFY(pages->property("canGoBack").toBool());
    QMetaObject::invokeMethod(pages, "goBack");
    QTRY_COMPARE(pages->property("currentPage").toInt(), 3);

    // Ctrl+W (⌘W) ends it too, without closing the tab; on the page it started on,
    // nothing is recorded.
    presentation = startPresentation();
    QVERIFY(presentation);
    QCOMPARE(page(), 3);
    const QVariant backBefore = pages->property("backPages");
    QTest::keyClick(presentation, Qt::Key_W, Qt::ControlModifier);
    QTRY_VERIFY(!presentation->isVisible());
    QCOMPARE(ended.count(), 2);
    QCOMPARE(ended.at(1).at(0).toInt(), 3);
    QCOMPARE(workspace()->rowCount(), 1);
    QCOMPARE(pages->property("currentPage").toInt(), 3);
    QCOMPARE(pages->property("backPages").toList().size(), backBefore.toList().size());
}

void WorkspaceTest::presentationPointer()
{
    loadInterface(fixtureUrl("links.pdf"));
    QTRY_VERIFY(pane() && pane()->property("positionShown").toBool());
    QQuickWindow *presentation = startPresentation();
    QVERIFY(presentation);
    const auto page = [presentation] { return presentation->property("page").toInt(); };
    QCOMPARE(page(), 0);
    const auto windowPoint = [presentation](qreal x, qreal y) {
        QVariant point;
        QMetaObject::invokeMethod(presentation, "windowPoint", Q_RETURN_ARG(QVariant, point),
                                  Q_ARG(QVariant, x), Q_ARG(QVariant, y));
        return point.toPointF().toPoint();
    };

    // The page is drawn, and fits the screen, centred.
    auto *image = presentation->findChild<QQuickItem *>(QStringLiteral("presentationPage"));
    QVERIFY(image);
    QTRY_COMPARE(image->property("status").toInt(), 1); // Image.Ready
    if (const QByteArray out = qgetenv("POSTILLA_TEST_SNAPSHOT"); !out.isEmpty()) {
        type(presentation, "2");
        presentation->grabWindow().save(QString::fromLocal8Bit(out) + QStringLiteral("-presentation.png"));
        QTest::keyClick(presentation, Qt::Key_Escape);
    }
    const QRectF rect = presentation->property("pageRect").toRectF();
    QVERIFY(rect.width() > 0 && rect.height() > 0);
    QVERIFY(qAbs(rect.height() - presentation->height()) < 1 || qAbs(rect.width() - presentation->width()) < 1);
    QVERIFY(qAbs(rect.center().x() - presentation->width() / 2.0) < 1);

    // The pointer shows when it moves, and hides again after a while.
    QVERIFY(presentation->property("pointerHidden").toBool());
    QTest::mouseMove(presentation, windowPoint(400, 400));
    QTest::mouseMove(presentation, windowPoint(420, 420));
    QVERIFY(!presentation->property("pointerHidden").toBool());
    QTRY_VERIFY_WITH_TIMEOUT(presentation->property("pointerHidden").toBool(), 4000);

    // A click on a link follows it ("See Section 3", to page 3).
    QTest::mouseClick(presentation, Qt::LeftButton, {}, windowPoint(100, 792 - 703));
    QCOMPARE(page(), 2);
    // Elsewhere a click goes on, a right click back.
    QTest::mouseClick(presentation, Qt::RightButton, {}, windowPoint(400, 400));
    QCOMPARE(page(), 1);
    QTest::mouseClick(presentation, Qt::LeftButton, {}, windowPoint(400, 400));
    QCOMPARE(page(), 2);
    // With the screen blacked out, a click only brings the page back.
    QTest::keyClick(presentation, Qt::Key_B);
    QTest::mouseClick(presentation, Qt::LeftButton, {}, windowPoint(400, 400));
    QCOMPARE(presentation->property("blank").toString(), QString());
    QCOMPARE(page(), 2);

    QTest::keyClick(presentation, Qt::Key_Escape);
    QTRY_VERIFY(!presentation->isVisible());
    QTRY_COMPARE(view()->property("currentPage").toInt(), 2);
}

QTEST_MAIN(WorkspaceTest)
#include "tst_workspace.moc"
