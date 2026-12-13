// SPDX-License-Identifier: GPL-3.0-or-later
// Filling in forms, signing and stamping in the real interface (offscreen): a form
// opening as a static page, its fields turned on from the bar or the menu; typing in
// text fields and Tab between them, checkboxes, radio buttons and choices, signing a
// signature field, and the Signature and Stamp tools. Works on a copy of form.pdf, with
// the stamp library in Qt's test folder.

#include "DocumentRegistry.h"
#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "PageImageProvider.h"
#include "PdfDocument.h"
#include "Stamps.h"
#include "engine/MuDocument.h"

#include <QDir>
#include <QGuiApplication>
#include <QJSValue>
#include <QQmlApplicationEngine>
#include <QQmlProperty>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSettings>
#include <QStandardPaths>
#include <QStyleHints>
#include <QTemporaryDir>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>

Q_IMPORT_QML_PLUGIN(PostillaPlugin)

namespace {

// See make-fixtures.sh.
const QString kForm = QStringLiteral(POSTILLA_TEST_DATA "/form.pdf");
const QString kText = QStringLiteral(POSTILLA_TEST_DATA "/text.pdf");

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

class FormsTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void cleanupTestCase();

    void opensWithFieldsOff();
    void fieldsTakeInputOnceOn();
    void typesInTextFields();
    void tabMovesBetweenFields();
    void escapeDropsTyping();
    void ticksAndChooses();
    void choosesFromCombo();
    void choosesListRowInPlace();
    void emptySignatureFieldHasNoArrow();
    void readOnlyFieldsStay();
    void signsSignatureField();
    void stampToolClickPlaces();
    void stampToolDragSizes();
    void stampResizesInProportion();
    void signatureToolPlacesSignature();
    void savesToFile();

private:
    QPointF windowPoint(int page, qreal x, qreal y);
    QVariantMap field(const QString &name, int page = 0);
    void clickField(const QString &name, int page = 0);
    void clickAt(qreal x, qreal y);
    void drag(QPointF from, QPointF to);
    void selectTool(const QString &tool);
    void type(const QString &text);
    QVariantList stamps() { return m_document->annotations(0); }
    QImage rendered();
    int pixelsNear(const QImage &page, const QRectF &rect, const QColor &color);
    int selectedId();
    void waitBetweenClicks() { QTest::qWait(QGuiApplication::styleHints()->mouseDoubleClickInterval() + 50); }

    QTemporaryDir m_dir;
    QString m_path;
    std::unique_ptr<QQmlApplicationEngine> m_engine;
    QQuickWindow *m_window = nullptr;
    QQuickItem *m_pane = nullptr;
    QQuickItem *m_pages = nullptr;
    PdfDocument *m_document = nullptr;
};

void FormsTest::initTestCase()
{
    // The stamp library in Qt's test folder, emptied, not the user's.
    QStandardPaths::setTestModeEnabled(true);
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("postilla.org"));
    QCoreApplication::setApplicationName(QStringLiteral("PostillaFormsTests"));
    QDir(StampLibrary::folder()).removeRecursively();
    QVERIFY(m_dir.isValid());
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, m_dir.filePath(QStringLiteral("settings")));

    m_path = m_dir.filePath(QStringLiteral("form.pdf"));
    QVERIFY(QFile::copy(kForm, m_path));
    QFile::setPermissions(m_path, QFile::ReadOwner | QFile::WriteOwner);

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
    QTRY_VERIFY(windowPoint(0, 150, 90).x() >= 0);
    // The whole first page in the window.
    QMetaObject::invokeMethod(m_pages, "zoomAt", Q_ARG(QVariant, 0.75), Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
    QMetaObject::invokeMethod(m_pages, "goTo", Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
    QTRY_VERIFY(windowPoint(0, 600, 790).y() < m_window->height() && windowPoint(0, 600, 790).y() > 0);
}

void FormsTest::cleanupTestCase()
{
    m_engine.reset();
    QDir(StampLibrary::folder()).removeRecursively();
}

QPointF FormsTest::windowPoint(int page, qreal x, qreal y)
{
    QVariant result;
    QMetaObject::invokeMethod(m_pages, "viewPoint", Q_RETURN_ARG(QVariant, result),
                              Q_ARG(QVariant, page), Q_ARG(QVariant, x), Q_ARG(QVariant, y));
    if (!result.isValid() || result.isNull())
        return QPointF(-1, -1);
    return m_pages->mapToScene(result.toPointF());
}

QVariantMap FormsTest::field(const QString &name, int page)
{
    for (const QVariant &f : m_document->fields(page)) {
        if (f.toMap()[QStringLiteral("name")].toString() == name)
            return f.toMap();
    }
    return {};
}

QImage FormsTest::rendered()
{
    const auto doc = DocumentRegistry::get(m_document->docId());
    QString error;
    return doc ? doc->render(0, 1.0, &error) : QImage();
}

int FormsTest::pixelsNear(const QImage &page, const QRectF &rect, const QColor &color)
{
    int count = 0;
    const QRect r = rect.toAlignedRect().intersected(page.rect());
    for (int y = r.top(); y <= r.bottom(); ++y) {
        for (int x = r.left(); x <= r.right(); ++x) {
            const QColor c = page.pixelColor(x, y);
            if (std::abs(c.red() - color.red()) <= 12 && std::abs(c.green() - color.green()) <= 12
                && std::abs(c.blue() - color.blue()) <= 12)
                ++count;
        }
    }
    return count;
}

void FormsTest::clickField(const QString &name, int page)
{
    const QVariantMap f = field(name, page);
    QVERIFY(!f.isEmpty());
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      windowPoint(page, f["x"].toReal() + f["width"].toReal() / 2,
                                  f["y"].toReal() + f["height"].toReal() / 2).toPoint());
}

void FormsTest::clickAt(qreal x, qreal y)
{
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, x, y).toPoint());
}

void FormsTest::drag(QPointF from, QPointF to)
{
    waitBetweenClicks();
    const QPoint a = windowPoint(0, from.x(), from.y()).toPoint(), b = windowPoint(0, to.x(), to.y()).toPoint();
    QTest::mousePress(m_window, Qt::LeftButton, {}, a);
    QTest::mouseMove(m_window, (a + b) / 2);
    QTest::mouseMove(m_window, b);
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, b);
}

void FormsTest::selectTool(const QString &tool)
{
    QMetaObject::invokeMethod(m_pane, "selectTool", Q_ARG(QVariant, tool));
    QCOMPARE(m_pane->property("tool").toString(), tool);
}

void FormsTest::type(const QString &text)
{
    for (const QChar c : text) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
}

int FormsTest::selectedId()
{
    const QJSValue selected = m_pages->property("selectedAnnotation").value<QJSValue>();
    return selected.isObject() ? selected.property("id").toInt() : 0;
}

void FormsTest::opensWithFieldsOff()
{
    // A form opens as a static page, with a bar offering to turn its fields on.
    QVERIFY(m_document->hasFormFields());
    QVERIFY(!m_document->formFieldsEnabled());
    QQuickItem *bar = findItem(m_pane, QStringLiteral("formFieldsBar"));
    QVERIFY(bar);
    QTRY_VERIFY(bar->isVisible());
    QObject *actions = m_window->findChild<QObject *>(QStringLiteral("actions"));
    QVERIFY(actions);
    QObject *fillIn = actions->property("fillInFormFields").value<QObject *>();
    QVERIFY(fillIn);
    QVERIFY(fillIn->property("enabled").toBool());
    QVERIFY(!fillIn->property("checked").toBool());

    // Not tinted, and no "Sign here", even in Fill & Sign.
    QVERIFY(!findItem(m_pages, QStringLiteral("field-name")));
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("sign")));
    QTest::qWait(50);
    QVERIFY(!findItem(m_pages, QStringLiteral("signHere-signature")));

    // A click on a field is a click on the page: the Text tool starts a text box there,
    // and the field isn't typed in.
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    QVERIFY(editor);
    selectTool(QStringLiteral("formText"));
    clickField(QStringLiteral("name"));
    QTRY_VERIFY(m_pages->property("textEdit").value<QJSValue>().isObject());
    QVERIFY(!editor->isVisible());
    QMetaObject::invokeMethod(m_pages, "endTextEdit", Q_ARG(QVariant, false));
    QCOMPARE(m_document->annotationList().size(), 0);
    selectTool(QStringLiteral("select"));
    clickField(QStringLiteral("subscribe"));
    QTest::qWait(50);
    QVERIFY(!field(QStringLiteral("subscribe"))["on"].toBool());
    QVERIFY(!m_document->canUndo());
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("view")));

    // A document without fields has nothing to offer.
    PdfDocument page;
    page.setSource(QUrl::fromLocalFile(kText));
    QCOMPARE(page.status(), PdfDocument::Ready);
    QVERIFY(!page.hasFormFields());
}

void FormsTest::fieldsTakeInputOnceOn()
{
    // Fill In turns them on; the bar goes.
    QQuickItem *bar = findItem(m_pane, QStringLiteral("formFieldsBar"));
    QQuickItem *fillIn = findItem(bar, QStringLiteral("fillInFormFields"));
    QVERIFY(fillIn);
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      fillIn->mapToScene(QPointF(fillIn->width() / 2, fillIn->height() / 2)).toPoint());
    QTRY_VERIFY(m_document->formFieldsEnabled());
    QTRY_VERIFY(!bar->isVisible());
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("field-name")));
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    clickField(QStringLiteral("name"));
    QTRY_VERIFY(editor->isVisible());
    QTest::keyClick(m_window, Qt::Key_Escape);
    QTRY_VERIFY(!editor->isVisible());

    // Off again (Annotate ▸ Fill In Form Fields): the bar is back, and Not Now closes it.
    QObject *actions = m_window->findChild<QObject *>(QStringLiteral("actions"));
    QObject *action = actions->property("fillInFormFields").value<QObject *>();
    QVERIFY(action->property("checked").toBool());
    QMetaObject::invokeMethod(action, "trigger");
    QTRY_VERIFY(!m_document->formFieldsEnabled());
    QTRY_VERIFY(bar->isVisible());
    QVERIFY(!findItem(m_pages, QStringLiteral("field-name")));
    QQuickItem *notNow = findItem(bar, QStringLiteral("notNowFormFields"));
    QVERIFY(notNow);
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      notNow->mapToScene(QPointF(notNow->width() / 2, notNow->height() / 2)).toPoint());
    QTRY_VERIFY(!bar->isVisible());
    QVERIFY(!m_document->formFieldsEnabled());

    // And on from the menu, for the tests that follow.
    QMetaObject::invokeMethod(action, "trigger");
    QTRY_VERIFY(m_document->formFieldsEnabled());
    QTRY_VERIFY(action->property("checked").toBool());
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("field-name")));
}

void FormsTest::typesInTextFields()
{
    selectTool(QStringLiteral("select"));
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    QVERIFY(editor);
    QVERIFY(!editor->isVisible());
    clickField(QStringLiteral("name"));
    QTRY_VERIFY(editor->isVisible());
    QTRY_VERIFY(findItem(editor, QStringLiteral("fieldEditorLine"))->hasActiveFocus());
    type(QStringLiteral("Ada"));
    QTest::keyClick(m_window, Qt::Key_Return);
    QVERIFY(!editor->isVisible());
    QCOMPARE(field(QStringLiteral("name"))["value"].toString(), QStringLiteral("Ada"));
    // On page 2 too: the same field.
    QCOMPARE(field(QStringLiteral("name"), 1)["value"].toString(), QStringLiteral("Ada"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Fill Field"));

    // A field that takes at most 5 characters.
    clickField(QStringLiteral("zip"));
    QTRY_VERIFY(editor->isVisible());
    type(QStringLiteral("1234567"));
    // A click elsewhere keeps it.
    clickAt(500, 760);
    QVERIFY(!editor->isVisible());
    QCOMPARE(field(QStringLiteral("zip"))["value"].toString(), QStringLiteral("12345"));
}

void FormsTest::tabMovesBetweenFields()
{
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    clickField(QStringLiteral("name"));
    QTRY_VERIFY(editor->isVisible());
    QTest::keyClick(m_window, Qt::Key_Tab);
    // The next text field down: the address (multiline).
    QTRY_VERIFY(findItem(editor, QStringLiteral("fieldEditorArea"))->hasActiveFocus());
    type(QStringLiteral("1 Main St"));
    QTest::keyClick(m_window, Qt::Key_Backtab);
    QTRY_VERIFY(findItem(editor, QStringLiteral("fieldEditorLine"))->hasActiveFocus());
    QCOMPARE(field(QStringLiteral("address"))["value"].toString(), QStringLiteral("1 Main St"));
    QTest::keyClick(m_window, Qt::Key_Escape);
    QVERIFY(!editor->isVisible());
}

void FormsTest::escapeDropsTyping()
{
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    clickField(QStringLiteral("name"));
    QTRY_VERIFY(findItem(editor, QStringLiteral("fieldEditorLine"))->hasActiveFocus());
    type(QStringLiteral(" Lovelace"));
    QTest::keyClick(m_window, Qt::Key_Escape);
    QCOMPARE(field(QStringLiteral("name"))["value"].toString(), QStringLiteral("Ada"));
}

void FormsTest::ticksAndChooses()
{
    clickField(QStringLiteral("subscribe"));
    QTRY_VERIFY(field(QStringLiteral("subscribe"))["on"].toBool());
    QCOMPARE(m_document->undoName(), QStringLiteral("Tick Box"));

    // The radio buttons of "size": S, M, L; their widgets have the same name.
    QList<QVariantMap> sizes;
    for (const QVariant &f : m_document->fields(0)) {
        if (f.toMap()["name"] == QStringLiteral("size"))
            sizes.append(f.toMap());
    }
    QCOMPARE(sizes.size(), 3);
    const QVariantMap medium = sizes[1];
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      windowPoint(0, medium["x"].toReal() + medium["width"].toReal() / 2,
                                  medium["y"].toReal() + medium["height"].toReal() / 2).toPoint());
    const auto mediumOn = [&] {
        for (const QVariant &f : m_document->fields(0)) {
            if (f.toMap()["id"] == medium["id"])
                return f.toMap()["on"].toBool();
        }
        return false;
    };
    QTRY_VERIFY(mediumOn());
    QCOMPARE(m_document->undoName(), QStringLiteral("Choose Option"));
}

void FormsTest::choosesFromCombo()
{
    clickField(QStringLiteral("country"));
    auto *menu = m_pages->findChild<QObject *>(QStringLiteral("fieldMenu"));
    QVERIFY(menu);
    QTRY_VERIFY(menu->property("visible").toBool());
    // Down to the second option, Italy.
    QTest::keyClick(m_window, Qt::Key_Down);
    QTest::keyClick(m_window, Qt::Key_Down);
    QTest::keyClick(m_window, Qt::Key_Return);
    QTRY_COMPARE(field(QStringLiteral("country"))["value"].toString(), QStringLiteral("Italy"));
}

void FormsTest::choosesListRowInPlace()
{
    // A list box shows its options: a click on one chooses it, with no menu.
    const QVariantMap colour = field(QStringLiteral("colour"));
    const qreal size = colour["fontSize"].toReal() > 0 ? colour["fontSize"].toReal() : 12;
    const qreal rowTop = colour["border"].toReal() * 2 + size * 0.25;
    // The middle of the third row, Blue.
    const qreal y = colour["y"].toReal() + rowTop + size * 1.116 * 2.5;
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      windowPoint(0, colour["x"].toReal() + 20, y).toPoint());
    QTRY_COMPARE(field(QStringLiteral("colour"))["value"].toString(), QStringLiteral("Blue"));
    auto *menu = m_pages->findChild<QObject *>(QStringLiteral("fieldMenu"));
    QTest::qWait(50);
    QVERIFY(!menu->property("visible").toBool());
    QCOMPARE(m_document->undoName(), QStringLiteral("Choose Option"));
    // The chosen row is marked in the field (and in the file), as other readers do.
    const QRectF box(colour["x"].toReal(), colour["y"].toReal(), colour["width"].toReal(), colour["height"].toReal());
    const QRectF row(box.x() + 2, box.y() + rowTop + size * 1.116 * 2, box.width() - 4, size * 1.116);
    const QImage page = rendered();
    QVERIFY(pixelsNear(page, row, QColor(153, 193, 218)) > 50);
    // Only that row.
    const QRectF first(box.x() + 2, box.y() + rowTop, box.width() - 4, size * 1.116);
    QCOMPARE(pixelsNear(page, first, QColor(153, 193, 218)), 0);
    // Another click moves it.
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      windowPoint(0, colour["x"].toReal() + 20, colour["y"].toReal() + rowTop + size * 0.5).toPoint());
    QTRY_COMPARE(field(QStringLiteral("colour"))["value"].toString(), QStringLiteral("Red"));
    QTRY_VERIFY(pixelsNear(rendered(), first, QColor(153, 193, 218)) > 50);
    QCOMPARE(pixelsNear(rendered(), row, QColor(153, 193, 218)), 0);
    // Drawing it adds no undo step: an undo takes back the last choice.
    QCOMPARE(m_document->undoName(), QStringLiteral("Choose Option"));
    QVERIFY(m_document->undo());
    QTRY_COMPARE(field(QStringLiteral("colour"))["value"].toString(), QStringLiteral("Blue"));
    QTRY_VERIFY(pixelsNear(rendered(), row, QColor(153, 193, 218)) > 50);
}

void FormsTest::emptySignatureFieldHasNoArrow()
{
    // MuPDF's own orange "SIGN" arrow isn't drawn (the app has its "Sign here").
    const QVariantMap f = field(QStringLiteral("signature"));
    QVERIFY(!f.isEmpty());
    QVERIFY(!f["signed"].toBool());
    const QRectF box(f["x"].toReal(), f["y"].toReal(), f["width"].toReal(), f["height"].toReal());
    QCOMPARE(pixelsNear(rendered(), box, QColor(242, 84, 46)), 0);
}

void FormsTest::readOnlyFieldsStay()
{
    auto *editor = m_pages->findChild<QQuickItem *>(QStringLiteral("fieldEditor"));
    clickField(QStringLiteral("id"));
    QTest::qWait(50);
    QVERIFY(!editor->isVisible());
    QCOMPARE(field(QStringLiteral("id"))["value"].toString(), QStringLiteral("A-1234"));
}

void FormsTest::signsSignatureField()
{
    // No signature yet: a click opens the dialog to make one.
    clickField(QStringLiteral("signature"));
    auto *dialog = m_pages->findChild<QObject *>(QStringLiteral("signatureDialog"));
    QVERIFY(dialog);
    QTRY_VERIFY(dialog->property("opened").toBool());
    QQuickItem *pad = findItem(m_window->contentItem(), QStringLiteral("signaturePad"));
    QVERIFY(pad);
    // Overlay items: found from the window's overlay.
    const QPointF origin = pad->mapToScene(QPointF(0, 0));
    QTest::mousePress(m_window, Qt::LeftButton, {}, (origin + QPointF(40, 120)).toPoint());
    for (int i = 1; i <= 10; ++i)
        QTest::mouseMove(m_window, (origin + QPointF(40 + i * 30, 120 - 60 * (i % 2))).toPoint());
    QTest::mouseRelease(m_window, Qt::LeftButton, {}, (origin + QPointF(340, 120)).toPoint());
    QQuickItem *save = findItem(m_window->contentItem(), QStringLiteral("saveSignature"));
    QVERIFY(save && save->isEnabled());
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, save->mapToScene(QPointF(save->width() / 2, save->height() / 2)).toPoint());
    QTRY_VERIFY(!dialog->property("opened").toBool());

    QCOMPARE(StampLibrary::instance()->signatures().size(), 1);
    // Signed: a signature in the field, as big as fits.
    QTRY_COMPARE(stamps().size(), 1);
    const QVariantMap s = stamps()[0].toMap();
    QCOMPARE(s["kind"].toString(), QStringLiteral("stamp"));
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Signature"));
    const QVariantMap f = field(QStringLiteral("signature"));
    QVERIFY(s["x"].toReal() >= f["x"].toReal() - 0.5);
    QVERIFY(s["x"].toReal() + s["width"].toReal() <= f["x"].toReal() + f["width"].toReal() + 0.5);
    QVERIFY(s["y"].toReal() >= f["y"].toReal() - 0.5);
    QVERIFY(s["y"].toReal() + s["height"].toReal() <= f["y"].toReal() + f["height"].toReal() + 0.5);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Signature"));
}

void FormsTest::stampToolClickPlaces()
{
    selectTool(QStringLiteral("stamp"));
    // Signatures and stamps have a mode of their own.
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("sign"));
    QVERIFY(m_pages->property("annotating").toBool());
    clickAt(300, 400);
    QTRY_COMPARE(stamps().size(), 2);
    const QVariantMap s = stamps()[1].toMap();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Approved"));
    // Its usual size, centred on the click.
    const QSizeF size = StampLibrary::instance()->naturalSize(QStringLiteral("standard:Approved"));
    QVERIFY(qAbs(s["width"].toReal() - size.width()) < 1);
    QVERIFY(qAbs(s["x"].toReal() + s["width"].toReal() / 2 - 300) < 2);
    QVERIFY(qAbs(s["y"].toReal() + s["height"].toReal() / 2 - 400) < 2);
    QCOMPARE(selectedId(), s["id"].toInt());
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Stamp"));
    // Its bar: inks to redraw it in (see tst_fillsign), and no note.
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    QVERIFY(findItem(bar, QStringLiteral("annotationCustomColour"))->isVisible());
    QVERIFY(!findItem(bar, QStringLiteral("annotationNote"))->isVisible());
}

void FormsTest::stampToolDragSizes()
{
    // Draft, from the menu's choices.
    QQmlProperty::write(m_engine->singletonInstance<QObject *>("Postilla", "AppSettings"), QStringLiteral("activeStamp"),
                        QStringLiteral("standard:Draft"));
    drag(QPointF(100, 500), QPointF(300, 520));
    QTRY_COMPARE(stamps().size(), 3);
    const QVariantMap s = stamps()[2].toMap();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Draft"));
    const QSizeF size = StampLibrary::instance()->naturalSize(QStringLiteral("standard:Draft"));
    // As wide as dragged, in proportion.
    QVERIFY(qAbs(s["x"].toReal() - 100) < 1.5);
    QVERIFY(qAbs(s["width"].toReal() - 200) < 2);
    QVERIFY(qAbs(s["height"].toReal() / s["width"].toReal() - size.height() / size.width()) < 0.01);
}

void FormsTest::stampResizesInProportion()
{
    const QVariantMap before = stamps()[2].toMap();
    const qreal ratio = before["height"].toReal() / before["width"].toReal();
    QCOMPARE(selectedId(), before["id"].toInt());
    // The bottom-right grip, out to the right.
    const QPointF corner(before["x"].toReal() + before["width"].toReal(), before["y"].toReal() + before["height"].toReal());
    drag(corner, corner + QPointF(60, 0));
    QTRY_VERIFY(stamps()[2].toMap()["width"].toReal() > before["width"].toReal() + 50);
    const QVariantMap after = stamps()[2].toMap();
    QVERIFY(qAbs(after["x"].toReal() - before["x"].toReal()) < 0.5);
    QVERIFY(qAbs(after["y"].toReal() - before["y"].toReal()) < 0.5);
    QVERIFY(qAbs(after["height"].toReal() / after["width"].toReal() - ratio) < 0.01);
}

void FormsTest::signatureToolPlacesSignature()
{
    selectTool(QStringLiteral("signature"));
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("sign"));
    clickAt(400, 650);
    QTRY_COMPARE(stamps().size(), 4);
    const QVariantMap s = stamps()[3].toMap();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Signature"));
    // Signatures start 40 points tall.
    QVERIFY(qAbs(s["height"].toReal() - 40) < 1);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Signature"));

    // Picked again, it's put down: Fill & Sign stays, and clicks fill in fields again.
    QMetaObject::invokeMethod(m_pane, "selectTool", Q_ARG(QVariant, QStringLiteral("signature")));
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("select"));
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("sign"));
    QVERIFY(m_pages->property("fillsForms").toBool());
    // Annotate has no stamp tools.
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("annotate")));
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("select"));
    QVERIFY(!findItem(m_window->contentItem(), QStringLiteral("stampButton"))->isVisible());
}

void FormsTest::savesToFile()
{
    QVERIFY(m_document->save());
    QString error;
    auto doc = MuDocument::open(m_path, &error);
    QVERIFY2(doc, qPrintable(error));
    const auto fields = doc->fields(0);
    const auto value = [&](const QString &name) {
        for (const auto &f : fields)
            if (f.name == name)
                return f.value;
        return QString();
    };
    QCOMPARE(value(QStringLiteral("name")), QStringLiteral("Ada"));
    QCOMPARE(value(QStringLiteral("country")), QStringLiteral("Italy"));
    QCOMPARE(doc->annotations(0).size(), 4);
}

QTEST_MAIN(FormsTest)
#include "tst_forms.moc"
