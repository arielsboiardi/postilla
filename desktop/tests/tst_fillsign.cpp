// SPDX-License-Identifier: GPL-3.0-or-later
// Fill & Sign in the real interface (offscreen): its tools (Text, Date, Checkmark,
// Cross, Image), colours of one's own for stamps and signatures, recolouring placed ones,
// signatures made from a picture or a vector file, the "Sign here" flags and what the
// selected stamp's bar offers. Works on a copy of form.pdf, with the stamp library in
// Qt's test folder. Pictures and vector signatures are made here, not read from anywhere.

#include "DocumentRegistry.h"
#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "PageImageProvider.h"
#include "PdfDocument.h"
#include "Stamps.h"
#include "Workspace.h"
#include "engine/MuDocument.h"

#include <QDir>
#include <QGuiApplication>
#include <QJSValue>
#include <QPainter>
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
// "Name: ________" and two more blanks drawn as underscores (see make-fixtures.sh).
const QString kBlanks = QStringLiteral(POSTILLA_TEST_DATA "/blanks.pdf");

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

/// How many visible items named `name` there are under `root`.
int countItems(QQuickItem *root, const QString &name)
{
    if (!root || !root->isVisible())
        return 0;
    int count = root->objectName() == name ? 1 : 0;
    for (QQuickItem *child : root->childItems())
        count += countItems(child, name);
    return count;
}

bool near(const QColor &a, const QColor &b, int tolerance = 40)
{
    return std::abs(a.red() - b.red()) <= tolerance && std::abs(a.green() - b.green()) <= tolerance
        && std::abs(a.blue() - b.blue()) <= tolerance;
}

} // namespace

class FillSignTest : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase();
    void cleanupTestCase();

    // The library, without the interface.
    void customColoursAreKept();
    void marksAreDrawn();
    void imagesAreKeptApart();
    void textStampPreviewShowsTheStamp();
    void pictureSignatureIsInk();
    void vectorSignatureKeepsItsColours();
    void unreadableSignatureFile();

    // The interface.
    void toolbarHasTheTools();
    void signHereFlagsUnsignedFields();
    void checkAndCrossPlaceMarks();
    void stampBarRecolours();
    void nextOfAKindTakesTheColour();
    void dateToolWritesToday();
    void textToolTypesInSign();
    void imageToolPlacesPicture();
    void pictureSignaturePlacedInItsInk();
    void vectorSignatureCannotBeRecoloured();
    void savesAndReads();
    // In another tab, last.
    void blanksAreTypedOn();

private:
    QPointF windowPoint(int page, qreal x, qreal y);
    QVariantMap field(const QString &name, int page = 0);
    void clickAt(qreal x, qreal y);
    void clickItem(QQuickItem *item);
    void selectTool(const QString &tool);
    QVariantList annotations() { return m_document->annotations(0); }
    QVariantMap last() { return annotations().constLast().toMap(); }
    int selectedId();
    QObject *settings() { return m_engine->singletonInstance<QObject *>("Postilla", "AppSettings"); }
    /// The page as it is now, drawn at a point a pixel.
    QImage rendered();
    /// How many pixels in `rect` (page points) are near `color`.
    int pixelsNear(const QImage &page, const QRectF &rect, const QColor &color);
    QString makePicture(const QString &name);
    QString makeSvg(const QString &name);
    void waitBetweenClicks() { QTest::qWait(QGuiApplication::styleHints()->mouseDoubleClickInterval() + 50); }

    QTemporaryDir m_dir;
    QString m_path;
    std::unique_ptr<QQmlApplicationEngine> m_engine;
    QQuickWindow *m_window = nullptr;
    QQuickItem *m_pane = nullptr;
    QQuickItem *m_pages = nullptr;
    PdfDocument *m_document = nullptr;
    QString m_pictureSignature;
    QString m_vectorSignature;
};

void FillSignTest::initTestCase()
{
    // The stamp library in Qt's test folder, emptied, not the user's.
    QStandardPaths::setTestModeEnabled(true);
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("postilla.org"));
    QCoreApplication::setApplicationName(QStringLiteral("PostillaFillSignTests"));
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
    // The form's fields on (it opens with them off: see tst_forms).
    m_document->setFormFieldsEnabled(true);
    QTRY_VERIFY(windowPoint(0, 150, 90).x() >= 0);
    // The whole first page in the window.
    QMetaObject::invokeMethod(m_pages, "zoomAt", Q_ARG(QVariant, 0.75), Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
    QMetaObject::invokeMethod(m_pages, "goTo", Q_ARG(QVariant, 0), Q_ARG(QVariant, 0));
    QTRY_VERIFY(windowPoint(0, 600, 790).y() < m_window->height() && windowPoint(0, 600, 790).y() > 0);
}

void FillSignTest::cleanupTestCase()
{
    m_engine.reset();
    QDir(StampLibrary::folder()).removeRecursively();
}

QPointF FillSignTest::windowPoint(int page, qreal x, qreal y)
{
    QVariant result;
    QMetaObject::invokeMethod(m_pages, "viewPoint", Q_RETURN_ARG(QVariant, result),
                              Q_ARG(QVariant, page), Q_ARG(QVariant, x), Q_ARG(QVariant, y));
    if (!result.isValid() || result.isNull())
        return QPointF(-1, -1);
    return m_pages->mapToScene(result.toPointF());
}

QVariantMap FillSignTest::field(const QString &name, int page)
{
    for (const QVariant &f : m_document->fields(page)) {
        if (f.toMap()[QStringLiteral("name")].toString() == name)
            return f.toMap();
    }
    return {};
}

void FillSignTest::clickAt(qreal x, qreal y)
{
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {}, windowPoint(0, x, y).toPoint());
}

void FillSignTest::clickItem(QQuickItem *item)
{
    QVERIFY(item);
    waitBetweenClicks();
    QTest::mouseClick(m_window, Qt::LeftButton, {},
                      item->mapToScene(QPointF(item->width() / 2, item->height() / 2)).toPoint());
}

void FillSignTest::selectTool(const QString &tool)
{
    QMetaObject::invokeMethod(m_pane, "selectTool", Q_ARG(QVariant, tool));
    QCOMPARE(m_pane->property("tool").toString(), tool);
}

int FillSignTest::selectedId()
{
    const QJSValue selected = m_pages->property("selectedAnnotation").value<QJSValue>();
    return selected.isObject() ? selected.property("id").toInt() : 0;
}

QImage FillSignTest::rendered()
{
    // The open document as it is now (not a saved copy: a save would change the undo
    // history this tests).
    const auto doc = DocumentRegistry::get(m_document->docId());
    QString error;
    return doc ? doc->render(0, 1.0, &error) : QImage();
}

int FillSignTest::pixelsNear(const QImage &page, const QRectF &rect, const QColor &color)
{
    int count = 0;
    const QRect r = rect.toAlignedRect().intersected(page.rect());
    for (int y = r.top(); y <= r.bottom(); ++y) {
        for (int x = r.left(); x <= r.right(); ++x) {
            if (near(page.pixelColor(x, y), color))
                ++count;
        }
    }
    return count;
}

QString FillSignTest::makePicture(const QString &name)
{
    // A photo of a signature: off-white paper, a dark grey scrawl, margins to crop.
    QImage image(600, 300, QImage::Format_RGB32);
    image.fill(QColor(236, 232, 224));
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(QPen(QColor(40, 40, 50), 9, Qt::SolidLine, Qt::RoundCap));
    QPainterPath path(QPointF(150, 200));
    path.cubicTo(200, 80, 260, 240, 320, 140);
    path.cubicTo(360, 90, 420, 220, 450, 150);
    painter.drawPath(path);
    painter.end();
    const QString file = m_dir.filePath(name);
    return image.save(file) ? file : QString();
}

QString FillSignTest::makeSvg(const QString &name)
{
    const QString file = m_dir.filePath(name);
    QFile out(file);
    if (!out.open(QIODevice::WriteOnly))
        return {};
    out.write(R"(<svg xmlns="http://www.w3.org/2000/svg" width="200" height="80" viewBox="0 0 200 80">
<path d="M10 60 C 50 0, 90 80, 130 30 S 180 60, 190 20" fill="none" stroke="#0a8a3a" stroke-width="8"/>
</svg>
)");
    return file;
}

// ---- The library ---------------------------------------------------------------------

void FillSignTest::customColoursAreKept()
{
    StampLibrary *library = StampLibrary::instance();
    const QString choice = library->addTextStamp(QStringLiteral("PAID"), QStringLiteral("#336699"), false);
    QVERIFY(choice.startsWith(QStringLiteral("text:")));
    const auto d = library->drawing(choice);
    QVERIFY(d);
    QCOMPARE(d->color, QColor(QStringLiteral("#336699")));
    QVERIFY(d->recolourable);
    // Named colours as before.
    const QString red = library->addTextStamp(QStringLiteral("LATE"), QStringLiteral("red"), false);
    QCOMPARE(library->drawing(red)->color, QColor::fromRgbF(0.80f, 0.12f, 0.12f));
    const QString typed = library->addTypedSignature(QStringLiteral("Ada"), {}, QStringLiteral("#7a1fa2"));
    QCOMPARE(library->drawing(typed)->color, QColor(QStringLiteral("#7a1fa2")));
    // Kept in the library's file.
    QFile file(QDir(StampLibrary::folder()).filePath(QStringLiteral("Stamps.json")));
    QVERIFY(file.open(QIODevice::ReadOnly));
    QVERIFY(file.readAll().contains("#336699"));
    library->remove(choice);
    library->remove(red);
    library->remove(typed);
}

void FillSignTest::marksAreDrawn()
{
    StampLibrary *library = StampLibrary::instance();
    for (const QString &mark : {QStringLiteral("Check"), QStringLiteral("Cross")}) {
        const auto d = library->drawing(QStringLiteral("mark:") + mark);
        QVERIFY(d);
        QCOMPARE(d->kind, mark);
        QVERIFY(d->recolourable);
        QVERIFY(!d->stroke.isEmpty());
        QCOMPARE(library->naturalSize(QStringLiteral("mark:") + mark), QSizeF(14, 14));
    }
    QVERIFY(!library->exists(QStringLiteral("mark:Star")));
}

void FillSignTest::imagesAreKeptApart()
{
    StampLibrary *library = StampLibrary::instance();
    const QString picture = makePicture(QStringLiteral("photo.png"));
    const QString image = library->addImageStamp(QUrl::fromLocalFile(picture));
    QVERIFY(image.startsWith(QStringLiteral("image:")));
    const QString text = library->addTextStamp(QStringLiteral("RECEIVED"), QStringLiteral("blue"), true);
    const auto has = [](const QVariantList &list, const QString &choice) {
        return std::any_of(list.begin(), list.end(), [&](const QVariant &v) { return v.toMap()["id"] == choice; });
    };
    // The Stamp tool's menu has the text stamps; the Image tool's, the pictures.
    QVERIFY(has(library->stamps(), text));
    QVERIFY(!has(library->stamps(), image));
    QVERIFY(has(library->images(), image));
    QVERIFY(!has(library->images(), text));
    QVERIFY(!library->drawing(image)->recolourable);
    library->remove(text);
}

void FillSignTest::textStampPreviewShowsTheStamp()
{
    // A text stamp not saved yet is drawn for the dialog, in its colour.
    StampLibrary *library = StampLibrary::instance();
    const int saved = library->stamps().size();
    const QImage preview = library->preview(library->textStampPreview(QStringLiteral("PAID | LATE"),
                                                                      QStringLiteral("#1f6feb"), true), 64);
    QVERIFY(!preview.isNull());
    QVERIFY(preview.width() > preview.height());
    int blue = 0;
    for (int y = 0; y < preview.height(); ++y)
        for (int x = 0; x < preview.width(); ++x)
            if (preview.pixelColor(x, y).alpha() > 200 && near(preview.pixelColor(x, y), QColor(0x1f, 0x6f, 0xeb)))
                ++blue;
    QVERIFY(blue > 50);
    QVERIFY(library->preview(library->textStampPreview(QStringLiteral("  "), QStringLiteral("red"), false), 64).isNull());
    QCOMPARE(library->stamps().size(), saved); // nothing kept

    // The dialog shows it as it's typed.
    auto *dialog = m_pages->findChild<QObject *>(QStringLiteral("textStampDialog"));
    QVERIFY(dialog);
    QMetaObject::invokeMethod(dialog, "show", Q_ARG(QVariant, QVariant()));
    QTRY_VERIFY(dialog->property("opened").toBool());
    auto *image = findItem(m_window->contentItem(), QStringLiteral("textStampPreview"));
    QVERIFY(image);
    QVERIFY(!image->isVisible());
    findItem(m_window->contentItem(), QStringLiteral("stampText"))->setProperty("text", QStringLiteral("RECEIVED"));
    QTRY_VERIFY(image->isVisible());
    QTRY_COMPARE(image->property("status").toInt(), 1); // Image.Ready
    QVERIFY(image->property("source").toString().contains(QStringLiteral("RECEIVED")));
    QMetaObject::invokeMethod(dialog, "close");
    QTRY_VERIFY(!dialog->property("visible").toBool());
}

void FillSignTest::pictureSignatureIsInk()
{
    StampLibrary *library = StampLibrary::instance();
    const QString picture = makePicture(QStringLiteral("signature.png"));
    const QVariantMap art = library->readSignatureFile(QUrl::fromLocalFile(picture));
    QVERIFY(!art.isEmpty());
    QVERIFY(!art["vector"].toBool());
    // Cropped to the ink, with the paper left out.
    QVERIFY(art["width"].toInt() < 340 && art["width"].toInt() > 280);
    QVERIFY(art["height"].toInt() < 160);
    m_pictureSignature = library->addArtSignature(art, QStringLiteral("#c01010"));
    QVERIFY(m_pictureSignature.startsWith(QStringLiteral("signature:")));
    const auto d = library->drawing(m_pictureSignature);
    QVERIFY(d && !d->mask.isNull());
    QVERIFY(d->recolourable);
    QCOMPARE(d->kind, QStringLiteral("Signature"));
    // The paper is clear in the mask, the ink solid.
    QCOMPARE(qGray(d->mask.pixel(0, 0)), 0);
    QImage preview = library->preview(m_pictureSignature, 64);
    QVERIFY(!preview.isNull());
    int red = 0;
    for (int y = 0; y < preview.height(); ++y)
        for (int x = 0; x < preview.width(); ++x)
            if (preview.pixelColor(x, y).alpha() > 200 && near(preview.pixelColor(x, y), QColor(0xc0, 0x10, 0x10)))
                ++red;
    QVERIFY(red > 20);
}

void FillSignTest::vectorSignatureKeepsItsColours()
{
    StampLibrary *library = StampLibrary::instance();
    const QVariantMap art = library->readSignatureFile(QUrl::fromLocalFile(makeSvg(QStringLiteral("signature.svg"))));
    QVERIFY(!art.isEmpty());
    QVERIFY(art["vector"].toBool());
    QVERIFY(qAbs(art["width"].toReal() - 200) < 1);
    QVERIFY(qAbs(art["height"].toReal() - 80) < 1);
    m_vectorSignature = library->addArtSignature(art, QStringLiteral("black"));
    const auto d = library->drawing(m_vectorSignature);
    QVERIFY(d && !d->vectorPdf.isEmpty());
    QVERIFY(!d->recolourable);
    const QVariantList signatures = library->signatures();
    const auto entry = std::find_if(signatures.begin(), signatures.end(),
                                    [&](const QVariant &v) { return v.toMap()["id"] == m_vectorSignature; });
    QVERIFY(entry != signatures.end());
    QVERIFY(!entry->toMap()["recolourable"].toBool());
    // Its preview in its own green.
    const QImage preview = library->preview(m_vectorSignature, 80);
    int green = 0;
    for (int y = 0; y < preview.height(); ++y)
        for (int x = 0; x < preview.width(); ++x)
            if (preview.pixelColor(x, y).alpha() > 200 && near(preview.pixelColor(x, y), QColor(0x0a, 0x8a, 0x3a)))
                ++green;
    QVERIFY(green > 20);
}

void FillSignTest::unreadableSignatureFile()
{
    StampLibrary *library = StampLibrary::instance();
    const QString junk = m_dir.filePath(QStringLiteral("junk.png"));
    QFile out(junk);
    QVERIFY(out.open(QIODevice::WriteOnly));
    out.write("not a picture");
    out.close();
    QVERIFY(library->readSignatureFile(QUrl::fromLocalFile(junk)).isEmpty());
    // A blank page has no ink.
    QImage blank(200, 100, QImage::Format_RGB32);
    blank.fill(Qt::white);
    const QString empty = m_dir.filePath(QStringLiteral("blank.png"));
    QVERIFY(blank.save(empty));
    QVERIFY(library->readSignatureFile(QUrl::fromLocalFile(empty)).isEmpty());
}

// ---- The interface ---------------------------------------------------------------------

void FillSignTest::toolbarHasTheTools()
{
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("sign")));
    for (const char *tool : {"formText", "signature", "date", "check", "cross", "stamp", "image"}) {
        QQuickItem *button = findItem(m_window->contentItem(), QLatin1String(tool) + QStringLiteral("Button"));
        QVERIFY2(button && button->isVisible(), tool);
        // Each belongs to Fill & Sign.
        QVariant mode;
        QMetaObject::invokeMethod(m_pane, "modeOf", Q_RETURN_ARG(QVariant, mode), Q_ARG(QVariant, QLatin1String(tool)));
        QCOMPARE(mode.toString(), QStringLiteral("sign"));
    }
    // The colour of Text and Date, with them only.
    QQuickItem *colour = findItem(m_window->contentItem(), QStringLiteral("signColourButton"));
    QVERIFY(colour && !colour->isVisible());
    selectTool(QStringLiteral("date"));
    QVERIFY(colour->isVisible());
    selectTool(QStringLiteral("check"));
    QVERIFY(!colour->isVisible());
}

void FillSignTest::signHereFlagsUnsignedFields()
{
    // The Checkmark picked again: put down, Fill & Sign stays.
    QMetaObject::invokeMethod(m_pane, "selectTool", Q_ARG(QVariant, QStringLiteral("check")));
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("select"));
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("sign"));
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("signHere-signature")));
    QQuickItem *flag = findItem(m_pages, QStringLiteral("signHere-signature"));
    QVERIFY(flag->isVisible());
    // By the field, pointing at it.
    const QVariantMap f = field(QStringLiteral("signature"));
    const QPointF fieldLeft = windowPoint(0, f["x"].toReal(), f["y"].toReal() + f["height"].toReal() / 2);
    const QPointF flagRight = flag->mapToScene(QPointF(flag->width(), flag->height() / 2));
    QVERIFY(qAbs(flagRight.y() - fieldLeft.y()) < 2);
    QVERIFY(flagRight.x() <= fieldLeft.x() + 1);
    // Only in Fill & Sign.
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("annotate")));
    QTRY_VERIFY(!findItem(m_pages, QStringLiteral("signHere-signature")));
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("sign")));
    QTRY_VERIFY(findItem(m_pages, QStringLiteral("signHere-signature")));

    // A click offers the saved signatures; one picked signs the field, and the flag goes.
    clickItem(findItem(m_pages, QStringLiteral("signHere-signature")));
    auto *menu = m_pages->findChild<QObject *>(QStringLiteral("fieldSignatureMenu"));
    QVERIFY(menu);
    QTRY_VERIFY(menu->property("opened").toBool());
    QMetaObject::invokeMethod(menu, "close");
    QMetaObject::invokeMethod(menu, "chosen", Q_ARG(QString, m_pictureSignature));
    QTRY_COMPARE(annotations().size(), 1);
    QCOMPARE(last()["stampKind"].toString(), QStringLiteral("Signature"));
    QTRY_VERIFY(field(QStringLiteral("signature"))["signed"].toBool());
    QTRY_VERIFY(!findItem(m_pages, QStringLiteral("signHere-signature")));
}

void FillSignTest::checkAndCrossPlaceMarks()
{
    selectTool(QStringLiteral("check"));
    QVERIFY(m_pages->property("stampTool").toBool());
    clickAt(460, 400);
    QTRY_COMPARE(annotations().size(), 2);
    QVariantMap s = last();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Check"));
    QVERIFY(qAbs(s["width"].toReal() - 14) < 0.5);
    QVERIFY(qAbs(s["x"].toReal() + 7 - 460) < 1.5);
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Checkmark"));
    QVERIFY(s["recolourable"].toBool());

    selectTool(QStringLiteral("cross"));
    clickAt(500, 400);
    QTRY_COMPARE(annotations().size(), 3);
    s = last();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Cross"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Cross"));
    // Black, as drawn.
    const QImage page = rendered();
    QVERIFY(pixelsNear(page, QRectF(s["x"].toReal(), s["y"].toReal(), 14, 14), QColor(20, 20, 20)) > 10);
}

void FillSignTest::stampBarRecolours()
{
    const QVariantMap cross = last();
    QCOMPARE(selectedId(), cross["id"].toInt());
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    // Colours and a well of its own; no note.
    QVERIFY(findItem(bar, QStringLiteral("annotationColor-red")));
    QVERIFY(findItem(bar, QStringLiteral("annotationColor-red"))->isVisible());
    QVERIFY(findItem(bar, QStringLiteral("annotationCustomColour"))->isVisible());
    QVERIFY(!findItem(bar, QStringLiteral("annotationNote"))->isVisible());

    clickItem(findItem(bar, QStringLiteral("annotationColor-red")));
    QTRY_VERIFY(near(last()["color"].value<QColor>(), QColor::fromRgbF(0.80f, 0.12f, 0.12f), 3));
    QCOMPARE(m_document->undoName(), QStringLiteral("Change Colour"));
    // Drawn in it: the picture itself is recoloured.
    QImage page = rendered();
    const QRectF box(cross["x"].toReal(), cross["y"].toReal(), 14, 14);
    QVERIFY(pixelsNear(page, box, QColor(204, 31, 31)) > 10);
    QCOMPARE(pixelsNear(page, box, QColor(20, 20, 20)), 0);

    // A colour of one's own (drawn in: see pictureSignaturePlacedInItsInk).
    QMetaObject::invokeMethod(m_pages, "colourSelected", Q_ARG(QVariant, QColor(QStringLiteral("#1f6feb"))));
    QTRY_VERIFY(near(last()["color"].value<QColor>(), QColor(QStringLiteral("#1f6feb")), 3));

    // Undone, it's red again, in the picture too.
    QVERIFY(m_document->undo());
    QTRY_VERIFY(near(last()["color"].value<QColor>(), QColor::fromRgbF(0.80f, 0.12f, 0.12f), 3));
    page = rendered();
    QVERIFY(pixelsNear(page, box, QColor(204, 31, 31)) > 10);
}

void FillSignTest::nextOfAKindTakesTheColour()
{
    // The cross was last made blue (undoing that doesn't change what's remembered): the
    // next checkmark is blue too (marks remember one colour).
    selectTool(QStringLiteral("check"));
    clickAt(540, 400);
    QTRY_COMPARE(annotations().size(), 4);
    QVERIFY(near(last()["color"].value<QColor>(), QColor(QStringLiteral("#1f6feb")), 3));
    // A stamp isn't a mark: it keeps its own colour.
    QQmlProperty::write(settings(), QStringLiteral("activeStamp"), QStringLiteral("standard:Approved"));
    selectTool(QStringLiteral("stamp"));
    clickAt(300, 450);
    QTRY_COMPARE(annotations().size(), 5);
    QVERIFY(near(last()["color"].value<QColor>(), QColor::fromRgbF(0.10f, 0.55f, 0.22f), 3));
}

void FillSignTest::dateToolWritesToday()
{
    selectTool(QStringLiteral("date"));
    QQmlProperty::write(settings(), QStringLiteral("dateStyle"), QStringLiteral("iso"));
    QVERIFY(m_pages->property("textTool").toBool());
    clickAt(100, 650);
    const QString today = QDate::currentDate().toString(Qt::ISODate);
    QTRY_VERIFY(m_pages->property("textEdit").value<QJSValue>().isObject());
    QCOMPARE(m_pages->property("textEdit").value<QJSValue>().property("text").toString(), today);
    QMetaObject::invokeMethod(m_pages, "endTextEdit", Q_ARG(QVariant, true));
    QTRY_COMPARE(annotations().size(), 6);
    QCOMPARE(last()["kind"].toString(), QStringLiteral("text"));
    QCOMPARE(last()["contents"].toString(), today);
    // Still Fill & Sign.
    QCOMPARE(m_pane->property("mode").toString(), QStringLiteral("sign"));

    // Each style writes the date.
    for (const char *style : {"numeric", "abbreviated", "long", "iso"}) {
        QVariant text;
        QMetaObject::invokeMethod(settings(), "dateString", Q_RETURN_ARG(QVariant, text), Q_ARG(QVariant, QLatin1String(style)),
                                  Q_ARG(QVariant, QVariant()));
        QVERIFY2(!text.toString().isEmpty(), style);
        QVERIFY2(!text.toString().contains(QLatin1Char(':')), style); // no time
    }
}

void FillSignTest::textToolTypesInSign()
{
    selectTool(QStringLiteral("formText"));
    QVERIFY(m_pages->property("textTool").toBool());
    clickAt(100, 700);
    QTRY_VERIFY(m_pages->property("textEdit").value<QJSValue>().isObject());
    QCOMPARE(m_pages->property("textEdit").value<QJSValue>().property("text").toString(), QString());
    for (const QChar c : QStringLiteral("Rome")) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
    QMetaObject::invokeMethod(m_pages, "endTextEdit", Q_ARG(QVariant, true));
    QTRY_COMPARE(annotations().size(), 7);
    QCOMPARE(last()["contents"].toString(), QStringLiteral("Rome"));
}

void FillSignTest::imageToolPlacesPicture()
{
    selectTool(QStringLiteral("image"));
    QVERIFY(m_pages->property("stampTool").toBool());
    // The picture saved earlier, as nothing else is picked.
    const QString choice = m_pages->property("imageChoice").toString();
    QVERIFY(choice.startsWith(QStringLiteral("image:")));
    QCOMPARE(m_pages->property("stampChoice").toString(), choice);
    clickAt(420, 560);
    QTRY_COMPARE(annotations().size(), 8);
    QCOMPARE(last()["stampKind"].toString(), QStringLiteral("Image"));
    QCOMPARE(m_document->undoName(), QStringLiteral("Add Image"));
    QVERIFY(!last()["recolourable"].toBool());
    // Its bar has no colours.
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    QVERIFY(!findItem(bar, QStringLiteral("annotationCustomColour"))->isVisible());
    QVERIFY(!findItem(bar, QStringLiteral("annotationColor-red")));
}

void FillSignTest::pictureSignaturePlacedInItsInk()
{
    QQmlProperty::write(settings(), QStringLiteral("activeSignature"), m_pictureSignature);
    // Signatures remember no colour yet: the signature's own.
    selectTool(QStringLiteral("signature"));
    clickAt(300, 720);
    QTRY_COMPARE(annotations().size(), 9);
    const QVariantMap s = last();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Signature"));
    QVERIFY(s["recolourable"].toBool());
    QVERIFY(near(s["color"].value<QColor>(), QColor(QStringLiteral("#c01010")), 3));
    const QRectF box(s["x"].toReal(), s["y"].toReal(), s["width"].toReal(), s["height"].toReal());
    QImage page = rendered();
    QVERIFY(pixelsNear(page, box, QColor(0xc0, 0x10, 0x10)) > 20);
    // Recoloured like any other: the mask takes the new ink.
    QMetaObject::invokeMethod(m_pages, "colourSelected", Q_ARG(QVariant, QColor(QStringLiteral("#103080"))));
    QTRY_VERIFY(near(last()["color"].value<QColor>(), QColor(QStringLiteral("#103080")), 3));
    page = rendered();
    QVERIFY(pixelsNear(page, box, QColor(0x10, 0x30, 0x80)) > 20);
    QCOMPARE(pixelsNear(page, box, QColor(0xc0, 0x10, 0x10)), 0);
}

void FillSignTest::vectorSignatureCannotBeRecoloured()
{
    QQmlProperty::write(settings(), QStringLiteral("activeSignature"), m_vectorSignature);
    clickAt(150, 560);
    QTRY_COMPARE(annotations().size(), 10);
    const QVariantMap s = last();
    QCOMPARE(s["stampKind"].toString(), QStringLiteral("Signature"));
    QVERIFY(!s["recolourable"].toBool());
    // In its own green, though the last signature was made blue.
    const QRectF box(s["x"].toReal(), s["y"].toReal(), s["width"].toReal(), s["height"].toReal());
    const QImage page = rendered();
    QVERIFY(pixelsNear(page, box, QColor(0x0a, 0x8a, 0x3a)) > 20);
    QVERIFY(!m_document->setStampColor(0, s["id"].toInt(), Qt::red));
    auto *bar = m_pages->findChild<QQuickItem *>(QStringLiteral("annotationBar"));
    QTRY_VERIFY(bar->isVisible());
    QVERIFY(!findItem(bar, QStringLiteral("annotationCustomColour"))->isVisible());
}

void FillSignTest::savesAndReads()
{
    QVERIFY(m_document->save());
    QString error;
    auto doc = MuDocument::open(m_path, &error);
    QVERIFY2(doc, qPrintable(error));
    QStringList kinds;
    int recolourable = 0;
    for (const MuDocument::Annotation &a : doc->annotations(0)) {
        if (a.kind == MuDocument::AnnotationKind::Stamp) {
            kinds << a.stampKind;
            if (a.color.isValid())
                ++recolourable;
        }
    }
    QCOMPARE(kinds, QStringList({QStringLiteral("Signature"), QStringLiteral("Check"), QStringLiteral("Cross"),
                                 QStringLiteral("Check"), QStringLiteral("Approved"), QStringLiteral("Image"),
                                 QStringLiteral("Signature"), QStringLiteral("Signature")}));
    // All but the picture and the vector signature keep their ink as /C.
    QCOMPARE(recolourable, 6);
    // A picture signature is an image through its own soft mask (the ink in an indexed
    // colour space), not a luminosity mask group, which PDFKit draws at the wrong size.
    QFile file(m_path);
    QVERIFY(file.open(QIODevice::ReadOnly));
    const QByteArray bytes = file.readAll();
    QVERIFY(bytes.contains("/Ink0"));
    QVERIFY(!bytes.contains("/Luminosity"));
}

void FillSignTest::blanksAreTypedOn()
{
    const QString path = m_dir.filePath(QStringLiteral("blanks.pdf"));
    QVERIFY(QFile::copy(kBlanks, path));
    QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner);
    auto *workspace = m_window->findChild<Workspace *>();
    QVERIFY(workspace);
    QQuickItem *formPane = m_pane;
    workspace->open(QUrl::fromLocalFile(path));
    QTRY_VERIFY(m_window->property("currentPane").value<QQuickItem *>() != formPane);
    m_pane = m_window->property("currentPane").value<QQuickItem *>();
    m_pages = m_pane->property("view").value<QQuickItem *>();
    m_document = m_pane->property("document").value<PdfDocument *>();
    QTRY_COMPARE(m_document->status(), PdfDocument::Ready);
    QTRY_VERIFY(windowPoint(0, 150, 90).x() >= 0);

    // Only in Fill & Sign.
    QCOMPARE(countItems(m_pages, QStringLiteral("blank")), 0);
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("sign")));
    QCOMPARE(m_pane->property("tool").toString(), QStringLiteral("select"));
    // Page 1's three and page 2's six.
    QTRY_COMPARE(countItems(m_pages, QStringLiteral("blank")), 9);

    // A click on "Name: ____" types there: a box as wide as the blank, the text on its line
    // in the form's size.
    const QVariantMap name = m_document->blanks(0).constFirst().toMap();
    clickAt(name["x"].toReal() + 20, name["baseline"].toReal() - 4);
    QTRY_VERIFY(m_pages->property("textEdit").value<QJSValue>().isObject());
    for (const QChar c : QStringLiteral("Ada")) {
        QKeyEvent press(QEvent::KeyPress, 0, Qt::NoModifier, QString(c));
        QKeyEvent release(QEvent::KeyRelease, 0, Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(m_window, &press);
        QCoreApplication::sendEvent(m_window, &release);
    }
    QMetaObject::invokeMethod(m_pages, "endTextEdit", Q_ARG(QVariant, false));
    QTRY_COMPARE(annotations().size(), 1);
    const QVariantMap box = last();
    QCOMPARE(box["kind"].toString(), QStringLiteral("text"));
    QCOMPARE(box["contents"].toString(), QStringLiteral("Ada"));
    // In the form's size (12 pt), not the Text tool's.
    QCOMPARE(box["textStyle"].toMap()["size"].toReal(), 12.0);
    const QVariantMap metrics = m_document->textMetrics(box["textStyle"].toMap());
    QVERIFY(std::abs(box["x"].toReal() + metrics["side"].toReal() - name["x"].toReal()) < 0.5);
    QVERIFY(std::abs(box["width"].toReal() - 2 * metrics["side"].toReal() - name["width"].toReal()) < 0.5);
    QVERIFY(std::abs(box["y"].toReal() + metrics["top"].toReal() + metrics["baseline"].toReal()
                     - name["baseline"].toReal()) < 0.5);
    // Filled in: that blank is no longer offered.
    QTRY_COMPARE(countItems(m_pages, QStringLiteral("blank")), 8);

    // Closing Fill & Sign hides them.
    QMetaObject::invokeMethod(m_pane, "setMode", Q_ARG(QVariant, QStringLiteral("view")));
    QTRY_COMPARE(countItems(m_pages, QStringLiteral("blank")), 0);
}

QTEST_MAIN(FillSignTest)
#include "tst_fillsign.moc"
