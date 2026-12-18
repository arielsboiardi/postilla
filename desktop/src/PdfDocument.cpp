// SPDX-License-Identifier: GPL-3.0-or-later
#include "PdfDocument.h"

#include "DocumentRegistry.h"
#include "LinkPreviewer.h"
#include "PageAppearance.h"
#include "Platform.h"
#include "SystemFonts.h"
#include "Printing.h"
#include "Stamps.h"
#include "engine/AnnotationExport.h"
#include "engine/MuDocument.h"
#include "engine/Spline.h"

#include <QClipboard>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFontDatabase>
#include <QFontInfo>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QImage>
#include <QLocale>
#include <QMimeData>
#include <QPageSize>
#include <QPrinter>
#include <QPrinterInfo>
#include <QRegularExpression>
#include <QTimeZone>

#include <algorithm>
#include <cmath>

namespace {
/// Seconds of quiet after an edit before it is written to the file.
constexpr int kAutosaveDelay = 1500;
/// Milliseconds after a change on disk before it is looked at.
constexpr int kFileSettleDelay = 120;
/// How often to look again for a file that is gone (being replaced, say), before giving up.
constexpr int kFileRetries = 60;
} // namespace

PdfDocument::PdfDocument(QObject *parent)
    : QObject(parent)
{
    SystemFonts::install();
    m_autosave.setSingleShot(true);
    m_autosave.setInterval(kAutosaveDelay);
    connect(&m_autosave, &QTimer::timeout, this, &PdfDocument::autosaveNow);

    // A change on disk is looked at once it settles (an app saving may write in steps).
    m_fileCheck.setSingleShot(true);
    m_fileCheck.setInterval(kFileSettleDelay);
    connect(&m_fileCheck, &QTimer::timeout, this, &PdfDocument::checkFile);
    connect(&m_watcher, &QFileSystemWatcher::fileChanged, this, [this] {
        m_fileRetries = 0;
        m_fileCheck.start();
    });
}

PdfDocument::~PdfDocument()
{
    close();
}

void PdfDocument::setSource(const QUrl &source)
{
    if (source == m_source)
        return;
    close();
    m_source = source;
    m_untitled = false;
    setFormFieldsEnabled(false);
    emit sourceChanged();

    if (source.isEmpty()) {
        setStatus(Null);
        return;
    }
    if (!source.isLocalFile()) {
        setStatus(Error, tr("Only local files can be opened."));
        return;
    }

    QString error;
    m_doc = MuDocument::open(source.toLocalFile(), &error);
    if (!m_doc) {
        setStatus(Error, error.isEmpty() ? tr("The file could not be opened.") : error);
        return;
    }
    m_docId = DocumentRegistry::add(m_doc);
    m_fileStamp = fileStamp();
    setProtectsSignatures(isSignedFile(source.toLocalFile()));
    watchFile();
    setStatus(m_doc->needsPassword() ? NeedsPassword : Ready);
}

bool PdfDocument::openUntitled(const QByteArray &pdf, const QString &name)
{
    close();
    m_source.clear();
    m_untitled = true;
    setFormFieldsEnabled(false);
    m_untitledName = name;
    emit sourceChanged();
    QString error;
    m_doc = MuDocument::openData(pdf, &error);
    if (!m_doc) {
        setStatus(Error, error.isEmpty() ? tr("The pages could not be read.") : error);
        return false;
    }
    m_docId = DocumentRegistry::add(m_doc);
    setProtectsSignatures(false);
    setStatus(Ready);
    emit historyChanged(); // modified: there's no file yet
    return true;
}

void PdfDocument::setAutosave(bool autosave)
{
    if (autosave == m_autosaveEnabled)
        return;
    m_autosaveEnabled = autosave;
    emit autosaveChanged();
    if (!autosave)
        m_autosave.stop();
    else if (isEdited())
        m_autosave.start();
}

void PdfDocument::setAutoReload(bool autoReload)
{
    if (autoReload == m_autoReload)
        return;
    m_autoReload = autoReload;
    emit autoReloadChanged();
}

void PdfDocument::setDiffersFromDisk(bool differs)
{
    if (differs == m_differsFromDisk)
        return;
    m_differsFromDisk = differs;
    emit historyChanged();
}

bool PdfDocument::fileChangedSinceRead() const
{
    return m_doc && !m_source.isEmpty() && fileStamp() != m_fileStamp;
}

void PdfDocument::setChangedOnDisk(bool changed)
{
    if (changed == m_changedOnDisk)
        return;
    m_changedOnDisk = changed;
    emit changedOnDiskChanged();
}

void PdfDocument::setProtectsSignatures(bool protects)
{
    if (protects == m_protectsSignatures)
        return;
    m_protectsSignatures = protects;
    emit protectsSignaturesChanged();
}

bool PdfDocument::isSignedFile(const QString &path)
{
    // Every signature dictionary has a `/ByteRange [...]` naming the bytes it covers. It
    // can't be in a compressed object stream (the signed bytes must be readable as they
    // are), so searching the raw bytes finds every signature. Empty signature fields
    // have no signature dictionary and don't count.
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    const QByteArray data = file.readAll();
    static const QByteArray key("/ByteRange");
    for (qsizetype at = data.indexOf(key); at >= 0; at = data.indexOf(key, at + key.size())) {
        qsizetype i = at + key.size();
        while (i < data.size() && QByteArrayView("\0 \t\r\n\f", 6).contains(data[i]))
            ++i;
        if (i < data.size() && data[i] == '[')
            return true;
    }
    return false;
}

bool PdfDocument::unlock(const QString &password)
{
    if (!m_doc || m_status != NeedsPassword)
        return false;
    if (!m_doc->authenticate(password))
        return false;
    setStatus(Ready);
    return true;
}

int PdfDocument::pageCount() const
{
    return m_doc && m_status == Ready ? m_doc->pageCount() : 0;
}

qreal PdfDocument::maxPageWidth() const
{
    return m_doc && m_status == Ready ? m_doc->maxPageWidth() : 0;
}

QString PdfDocument::title() const
{
    if (!m_doc)
        return {};
    const QString title = m_status == Ready ? m_doc->title() : QString();
    return title.isEmpty() ? fileName() : title;
}

QString PdfDocument::fileName() const
{
    return m_untitled ? m_untitledName : QFileInfo(m_source.toLocalFile()).completeBaseName();
}

QSizeF PdfDocument::pageSize(int index, int) const
{
    return m_doc && m_status == Ready ? m_doc->pageSize(index) : QSizeF();
}

const QStringList &PdfDocument::pageLabels() const
{
    if (m_pageLabelsRevision != m_layoutRevision) {
        // A change to the pages drops the numbering (MuDocument), so pages moved, added
        // or taken out are numbered by place, until it is undone.
        m_pageLabels = m_doc && m_status == Ready ? m_doc->pageLabels() : QStringList();
        m_pageLabelsRevision = m_layoutRevision;
    }
    return m_pageLabels;
}

QString PdfDocument::pageLabel(int index, int) const
{
    const QStringList &labels = pageLabels();
    return index >= 0 && index < labels.size() ? labels[index] : QString::number(index + 1);
}

QString PdfDocument::pageDescription(int index, int) const
{
    const QString label = pageLabel(index);
    const QString place = QString::number(index + 1);
    return label == place ? tr("Page %1 of %2").arg(place).arg(pageCount())
                          : tr("Page %1 (%2 of %3)").arg(label, place).arg(pageCount());
}

int PdfDocument::pageForLabel(const QString &text) const
{
    const QString typed = text.trimmed();
    if (typed.isEmpty())
        return -1;
    const QStringList &labels = pageLabels();
    for (int index = 0; index < labels.size(); ++index) {
        if (labels[index].compare(typed, Qt::CaseInsensitive) == 0)
            return index;
    }
    bool ok = false;
    const int number = typed.toInt(&ok);
    return ok && number >= 1 && number <= labels.size() ? number - 1 : -1;
}

void PdfDocument::close()
{
    m_textEdges.clear();
    m_annotationLists.clear();
    while (m_openChanges > 0)
        endChanges();
    // With autosave only (otherwise the user was asked), and not over a signed file or a
    // version changed on disk that the user hasn't chosen to replace.
    if (m_doc && m_status == Ready && m_doc->isModified() && canAutosave() && !fileChangedSinceRead())
        save();
    m_differsFromDisk = false;
    m_autosave.stop();
    m_fileCheck.stop();
    if (!m_watcher.files().isEmpty())
        m_watcher.removePaths(m_watcher.files());
    setChangedOnDisk(false);
    if (m_docId)
        DocumentRegistry::remove(m_docId);
    m_docId = 0;
    m_doc.reset();
}

void PdfDocument::setFormFieldsEnabled(bool enabled)
{
    if (enabled == m_formFieldsEnabled)
        return;
    m_formFieldsEnabled = enabled;
    emit formFieldsChanged();
}

void PdfDocument::findFormFields()
{
    const bool has = m_status == Ready && m_doc && m_doc->hasFormFields();
    if (has == m_hasFormFields)
        return;
    m_hasFormFields = has;
    emit formFieldsChanged();
}

void PdfDocument::setStatus(Status status, const QString &error)
{
    m_status = status;
    m_error = error;
    engineReplaced();
    emit statusChanged();
    emit layoutChanged();
}

void PdfDocument::engineReplaced()
{
    const bool ready = m_status == Ready && m_doc;
    m_outline.setItems(ready ? m_doc->outline() : std::vector<MuDocument::OutlineItem>());
    m_search.setEngine(ready ? m_doc : nullptr);
    m_previewer = ready ? std::make_unique<LinkPreviewer>(m_doc) : nullptr;
    m_textEdges.clear();
    m_annotationLists.clear();
    m_engineLayout = ready ? m_doc->layoutRevision() : 0;
    ++m_layoutRevision;
    findFormFields();
}

void PdfDocument::pagesRearranged(bool force)
{
    if (!engine())
        return;
    m_textEdges.clear();
    const quint64 layout = m_doc->layoutRevision();
    if (!force && layout == m_engineLayout)
        return;
    m_engineLayout = layout;
    ++m_layoutRevision;
    m_annotationLists.clear();
    // Outline targets and search results are by page number.
    m_outline.setItems(m_doc->outline());
    m_search.setEngine(m_doc);
    // Deleting pages can take the last fields away, and undoing it bring them back.
    // (Pages of another document come without their fields: see graftAnnotations.)
    findFormFields();
    emit layoutChanged();
}

QVariantList PdfDocument::links(int page) const
{
    QVariantList result;
    if (!engine())
        return result;
    for (const MuDocument::Link &link : m_doc->links(page)) {
        result.append(QVariantMap{
            {QStringLiteral("x"), link.rect.x()},
            {QStringLiteral("y"), link.rect.y()},
            {QStringLiteral("width"), link.rect.width()},
            {QStringLiteral("height"), link.rect.height()},
            {QStringLiteral("uri"), link.uri},
            {QStringLiteral("page"), link.page},
            {QStringLiteral("targetY"), std::isfinite(link.y) ? link.y : -1.0},
        });
    }
    return result;
}

QVariantMap PdfDocument::linkPreview(int page, int link)
{
    if (!engine() || !m_previewer)
        return {};
    const QList<MuDocument::Link> links = m_doc->links(page);
    if (link < 0 || link >= links.size())
        return {};
    const auto preview = m_previewer->preview(page, links.at(link));
    if (!preview)
        return {};
    if (!preview->uri.isEmpty())
        return {{QStringLiteral("caption"), preview->caption}, {QStringLiteral("uri"), preview->uri}};
    return {
        {QStringLiteral("caption"), preview->caption},
        {QStringLiteral("page"), preview->page},
        {QStringLiteral("x"), preview->region.x()},
        {QStringLiteral("y"), preview->region.y()},
        {QStringLiteral("width"), preview->region.width()},
        {QStringLiteral("height"), preview->region.height()},
        {QStringLiteral("displayWidth"), preview->size.width()},
        {QStringLiteral("displayHeight"), preview->size.height()},
    };
}

namespace {

/// A PDF date ("D:20240131093000+01'00'", most parts optional) as a date and time.
QDateTime parsePdfDate(QString text)
{
    if (text.startsWith(QLatin1String("D:")))
        text = text.mid(2);
    static const QRegularExpression pattern(QStringLiteral(
        R"(^(\d{4})(\d{2})?(\d{2})?(\d{2})?(\d{2})?(\d{2})?([Zz+-])?(\d{2})?'?(\d{2})?)"));
    const QRegularExpressionMatch m = pattern.match(text);
    if (!m.hasMatch())
        return {};
    const auto part = [&](int i, int fallback) { return m.captured(i).isEmpty() ? fallback : m.captured(i).toInt(); };
    const QDate date(part(1, 1), part(2, 1), part(3, 1));
    const QTime time(part(4, 0), part(5, 0), part(6, 0));
    if (!date.isValid() || !time.isValid())
        return {};
    const QString sign = m.captured(7);
    if (sign.isEmpty())
        return QDateTime(date, time);
    int offset = (part(8, 0) * 60 + part(9, 0)) * 60;
    if (sign == QLatin1String("-"))
        offset = -offset;
    return QDateTime(date, time, QTimeZone::fromSecondsAheadOfUtc(offset)).toLocalTime();
}

QString formatDate(const QDateTime &date)
{
    return date.isValid() ? QLocale().toString(date, QLocale::ShortFormat) : QString();
}

QString formatSize(qint64 bytes)
{
    return QLocale().formattedDataSize(bytes, 1, QLocale::DataSizeSIFormat);
}

/// e.g. "A4 · 210 × 297 mm"
QString pageSizeText(QSizeF points)
{
    if (points.isEmpty())
        return {};
    const auto mm = [](qreal p) { return int(std::lround(p / 72 * 25.4)); };
    const int w = mm(points.width()), h = mm(points.height());
    struct Named { const char *name; int w, h; };
    static const Named named[] = {{"A4", 210, 297}, {"A5", 148, 210}, {"A3", 297, 420}, {"Letter", 216, 279}, {"Legal", 216, 356}};
    QString text = QStringLiteral("%1 × %2 mm").arg(w).arg(h);
    for (const Named &n : named) {
        if (std::abs(n.w - std::min(w, h)) <= 2 && std::abs(n.h - std::max(w, h)) <= 2)
            return QLatin1String(n.name) + QStringLiteral(" · ") + text;
    }
    return text;
}

QVariantMap section(const QString &title, const QList<std::pair<QString, QString>> &rows)
{
    QVariantList list;
    for (const auto &[label, value] : rows) {
        if (!value.isEmpty())
            list.append(QVariantMap{{QStringLiteral("label"), label}, {QStringLiteral("value"), value}});
    }
    return {{QStringLiteral("title"), title}, {QStringLiteral("rows"), list}};
}

} // namespace

QVariantList PdfDocument::info() const
{
    QVariantList sections;
    const QFileInfo file(filePath());
    if (file.exists()) {
        sections.append(section(tr("File"), {
            {tr("Name"), file.fileName()},
            {tr("Folder"), QDir::toNativeSeparators(file.absolutePath()).replace(
                 QDir::toNativeSeparators(QDir::homePath()), QStringLiteral("~"))},
            {tr("Size"), formatSize(file.size())},
            {tr("Modified"), formatDate(file.lastModified())},
        }));
    }
    if (!engine())
        return sections;
    const auto meta = [this](const char *key) { return m_doc->metadata(key); };
    QString keywords = meta("info:Keywords");
    sections.append(section(tr("Document"), {
        {tr("Title"), meta("info:Title")},
        {tr("Author"), meta("info:Author")},
        {tr("Subject"), meta("info:Subject")},
        {tr("Keywords"), keywords},
        {tr("Created"), formatDate(parsePdfDate(meta("info:CreationDate")))},
        {tr("Modified"), formatDate(parsePdfDate(meta("info:ModDate")))},
        {tr("Created with"), meta("info:Creator")},
        {tr("PDF producer"), meta("info:Producer")},
    }));
    const QString format = meta("format");
    const QString encryption = meta("encryption");
    sections.append(section(tr("Contents"), {
        {tr("Pages"), QString::number(m_doc->pageCount())},
        {tr("Page size"), pageSizeText(m_doc->pageSize(0))},
        {tr("PDF version"), format.startsWith(QLatin1String("PDF ")) ? format.mid(4) : format},
        {tr("Encrypted"), encryption.isEmpty() || encryption == QLatin1String("None") ? tr("No") : tr("Yes")},
    }));
    return sections;
}

// ---- Annotations ------------------------------------------------------------------

namespace {

using Kind = MuDocument::AnnotationKind;

QString kindName(Kind kind)
{
    switch (kind) {
    case Kind::Highlight: return QStringLiteral("highlight");
    case Kind::Underline: return QStringLiteral("underline");
    case Kind::Squiggly: return QStringLiteral("squiggly");
    case Kind::StrikeOut: return QStringLiteral("strikeout");
    case Kind::Caret: return QStringLiteral("caret");
    case Kind::Note: return QStringLiteral("note");
    case Kind::Ink: return QStringLiteral("ink");
    case Kind::Area: return QStringLiteral("area");
    case Kind::TextBox: return QStringLiteral("text");
    case Kind::Stamp: return QStringLiteral("stamp");
    case Kind::Other: break;
    }
    return QStringLiteral("other");
}

QVariantMap rectMap(const QRectF &r)
{
    return {{QStringLiteral("x"), r.x()}, {QStringLiteral("y"), r.y()},
            {QStringLiteral("width"), r.width()}, {QStringLiteral("height"), r.height()}};
}

/// A line of marked text for QML: its rect, and which way it runs ("right", "up", "down").
QVariantMap lineMap(const QRectF &r, MuDocument::TextDirection direction)
{
    QVariantMap map = rectMap(r);
    map.insert(QStringLiteral("direction"), direction == MuDocument::TextDirection::Up ? QStringLiteral("up")
                                            : direction == MuDocument::TextDirection::Down ? QStringLiteral("down")
                                                                                           : QStringLiteral("right"));
    return map;
}

/// A rect from QML: a QRectF, or anything with x, y, width and height.
QRectF toRect(const QVariant &value)
{
    if (value.canConvert<QRectF>() && value.metaType() == QMetaType::fromType<QRectF>())
        return value.toRectF();
    const QVariantMap map = value.toMap();
    return QRectF(map.value(QStringLiteral("x")).toReal(), map.value(QStringLiteral("y")).toReal(),
                  map.value(QStringLiteral("width")).toReal(), map.value(QStringLiteral("height")).toReal());
}

QPointF toPoint(const QVariant &value)
{
    if (value.metaType() == QMetaType::fromType<QPointF>())
        return value.toPointF();
    const QVariantMap map = value.toMap();
    return QPointF(map.value(QStringLiteral("x")).toReal(), map.value(QStringLiteral("y")).toReal());
}

/// Whether two annotation colours are the same (they go through the file as fractions).
bool sameColor(const QColor &a, const QColor &b)
{
    return std::abs(a.red() - b.red()) <= 2 && std::abs(a.green() - b.green()) <= 2
        && std::abs(a.blue() - b.blue()) <= 2;
}

/// `r` mirrored in the diagonal: a line of text running up or down becomes one running across.
QRectF turnedOver(const QRectF &r)
{
    return QRectF(r.y(), r.x(), r.height(), r.width());
}

/// Whether some line of `a` overlaps or touches some line of `b` on the same line of text.
bool touches(const MuDocument &document, int page, const QList<QRectF> &a, const QList<QRectF> &b)
{
    for (const QRectF &marked : b) {
        // Text running up or down: turned on its side.
        const bool turned = document.textDirection(page, marked) != MuDocument::TextDirection::Right;
        const QRectF other = turned ? turnedOver(marked) : marked;
        for (const QRectF &rect : a) {
            const QRectF line = turned ? turnedOver(rect) : rect;
            const qreal overlap = std::min(line.bottom(), other.bottom()) - std::max(line.top(), other.top());
            const qreal gap = std::max(line.left(), other.left()) - std::min(line.right(), other.right());
            if (overlap > 0.5 * std::min(line.height(), other.height()) && gap <= 2)
                return true;
        }
    }
    return false;
}

QString markupName(Kind kind)
{
    switch (kind) {
    case Kind::Highlight: return QStringLiteral("Highlight");
    case Kind::Underline: return QStringLiteral("Underline");
    case Kind::Squiggly: return QStringLiteral("Squiggly");
    case Kind::StrikeOut: return QStringLiteral("Strikethrough");
    case Kind::Caret: return QStringLiteral("Insert Text");
    case Kind::Note: return QStringLiteral("Note");
    case Kind::Ink: return QStringLiteral("Drawing");
    case Kind::Area: return QStringLiteral("Area");
    case Kind::TextBox: return QStringLiteral("Text Box");
    case Kind::Stamp: return QStringLiteral("Stamp");
    case Kind::Other: break;
    }
    return QStringLiteral("Annotation");
}

using TextStyle = MuDocument::TextStyle;

QString installedFamily(const QString &fontName)
{
    const std::optional<SystemFonts::Face> face = SystemFonts::face(fontName);
    return face ? face->family : QString();
}

QVariantMap textStyleMap(const TextStyle &style)
{
    const QString family = style.family == MuDocument::TextFamily::Serif ? QStringLiteral("serif")
                         : style.family == MuDocument::TextFamily::Mono ? QStringLiteral("mono") : QStringLiteral("sans");
    const QString align = style.align == MuDocument::TextAlign::Center ? QStringLiteral("center")
                        : style.align == MuDocument::TextAlign::Right ? QStringLiteral("right") : QStringLiteral("left");
    return {{QStringLiteral("family"), family}, {QStringLiteral("size"), style.size},
            {QStringLiteral("bold"), style.bold}, {QStringLiteral("italic"), style.italic},
            {QStringLiteral("color"), style.color}, {QStringLiteral("align"), align},
            {QStringLiteral("background"), style.background.isValid() ? QVariant(style.background) : QVariant()},
            {QStringLiteral("fontName"), style.fontName},
            // The installed family of the style's own font, if it's installed.
            {QStringLiteral("fontFamily"), installedFamily(style.fontName)}};
}

TextStyle textStyleFrom(const QVariantMap &map)
{
    TextStyle style;
    const QString family = map.value(QStringLiteral("family")).toString();
    style.family = family == QLatin1String("serif") ? MuDocument::TextFamily::Serif
                 : family == QLatin1String("mono") ? MuDocument::TextFamily::Mono : MuDocument::TextFamily::Sans;
    const qreal size = map.value(QStringLiteral("size")).toReal();
    style.size = size > 0 ? std::clamp<qreal>(size, 4, 144) : 14;
    style.bold = map.value(QStringLiteral("bold")).toBool();
    style.italic = map.value(QStringLiteral("italic")).toBool();
    const QVariant color = map.value(QStringLiteral("color"));
    style.color = color.isValid() ? color.value<QColor>() : QColor(Qt::black);
    if (!style.color.isValid())
        style.color = QColor(color.toString());
    const QString align = map.value(QStringLiteral("align")).toString();
    style.align = align == QLatin1String("center") ? MuDocument::TextAlign::Center
                : align == QLatin1String("right") ? MuDocument::TextAlign::Right : MuDocument::TextAlign::Left;
    const QVariant background = map.value(QStringLiteral("background"));
    if (background.isValid() && !background.isNull() && !background.toString().isEmpty()) {
        style.background = background.value<QColor>();
        if (!style.background.isValid())
            style.background = QColor(background.toString());
    }
    style.fontName = map.value(QStringLiteral("fontName")).toString();
    // An installed family chosen: its style nearest to bold and italic, unless the font
    // named is already one of the family's of that boldness and slant.
    const QString fontFamily = map.value(QStringLiteral("fontFamily")).toString();
    if (!fontFamily.isEmpty()) {
        const std::optional<SystemFonts::Face> face = SystemFonts::face(style.fontName);
        if (!face || face->family != fontFamily || face->bold != style.bold || face->italic != style.italic) {
            const QString name = SystemFonts::postScriptName(fontFamily, style.bold, style.italic);
            if (!name.isEmpty())
                style.fontName = name;
        }
    }
    return style;
}

} // namespace

bool PdfDocument::canAnnotate() const
{
    return engine() && m_doc->canAnnotate();
}

QString PdfDocument::pageRevision(int page) const
{
    return engine() ? QString::number(m_doc->pageRevision(page)) : QString();
}

namespace {

QString dashName(MuDocument::LineDash dash)
{
    switch (dash) {
    case MuDocument::LineDash::Dashed: return QStringLiteral("dashed");
    case MuDocument::LineDash::Dotted: return QStringLiteral("dotted");
    default: return QStringLiteral("solid");
    }
}

MuDocument::LineDash dashFrom(const QString &name)
{
    if (name == QLatin1String("dashed"))
        return MuDocument::LineDash::Dashed;
    if (name == QLatin1String("dotted"))
        return MuDocument::LineDash::Dotted;
    return MuDocument::LineDash::Solid;
}

/// An open Line's arrowheads, as QML names them: "none", "end", "start" or "both".
QString arrowsName(bool start, bool end)
{
    return start ? (end ? QStringLiteral("both") : QStringLiteral("start"))
                 : (end ? QStringLiteral("end") : QStringLiteral("none"));
}

bool arrowAtStart(const QString &arrows)
{
    return arrows == QLatin1String("start") || arrows == QLatin1String("both");
}

bool arrowAtEnd(const QString &arrows)
{
    return arrows == QLatin1String("end") || arrows == QLatin1String("both");
}

} // namespace

QVariantList PdfDocument::annotations(int page) const
{
    QVariantList result;
    if (!engine())
        return result;
    for (const MuDocument::Annotation &a : m_doc->annotations(page)) {
        QVariantMap item = rectMap(a.rect);
        QVariantList lines, strokes;
        for (qsizetype i = 0; i < a.lines.size(); ++i)
            lines.append(lineMap(a.lines[i], a.directions[i]));
        for (const QList<QPointF> &stroke : a.strokes) {
            QVariantList points;
            for (const QPointF &p : stroke)
                points.append(p);
            strokes.append(QVariant(points));
        }
        item.insert(QStringLiteral("id"), a.id);
        item.insert(QStringLiteral("kind"), kindName(a.kind));
        item.insert(QStringLiteral("subtype"), a.subtype);
        item.insert(QStringLiteral("lines"), lines);
        item.insert(QStringLiteral("strokes"), strokes);
        item.insert(QStringLiteral("color"), a.color);
        item.insert(QStringLiteral("lineWidth"), a.width);
        item.insert(QStringLiteral("dash"), dashName(a.dash));
        item.insert(QStringLiteral("opacity"), a.opacity);
        item.insert(QStringLiteral("filled"), a.filled);
        item.insert(QStringLiteral("fillOpacity"), a.fillOpacity);
        // Only a fill of its own colour: otherwise it's the area's colour.
        const bool ownFill = a.filled && a.fillColor.isValid() && a.width > 0
            && (std::abs(a.fillColor.redF() - a.color.redF()) > 0.004
                || std::abs(a.fillColor.greenF() - a.color.greenF()) > 0.004
                || std::abs(a.fillColor.blueF() - a.color.blueF()) > 0.004);
        item.insert(QStringLiteral("fillColor"), ownFill ? QVariant(a.fillColor) : QVariant());
        item.insert(QStringLiteral("hidden"), a.hidden);
        item.insert(QStringLiteral("partner"), a.partner);
        item.insert(QStringLiteral("replaces"), a.replaces);
        QVariantList linePoints;
        for (const QPointF &p : a.linePoints)
            linePoints.append(p);
        item.insert(QStringLiteral("linePoints"), linePoints);
        item.insert(QStringLiteral("lineClosed"), a.lineClosed);
        item.insert(QStringLiteral("arrows"), arrowsName(a.startArrow, a.endArrow));
        item.insert(QStringLiteral("contents"), a.contents);
        if (a.kind == Kind::TextBox) {
            item.insert(QStringLiteral("textStyle"), textStyleMap(a.text));
            item.insert(QStringLiteral("growsWithText"), a.growsWithText);
        }
        if (a.kind == Kind::Stamp) {
            item.insert(QStringLiteral("stampKind"), a.stampKind);
            // Ours have /C when they can be drawn in another colour.
            item.insert(QStringLiteral("recolourable"), a.color.isValid());
        }
        if (a.modified.isValid())
            item.insert(QStringLiteral("modified"), a.modified);
        result.append(item);
    }
    // A Replace caret: the text it replaces, for its marker's tip.
    for (QVariant &item : result) {
        QVariantMap map = item.toMap();
        const int partner = map.value(QStringLiteral("partner")).toInt();
        if (!partner || map.value(QStringLiteral("kind")) != QLatin1String("caret"))
            continue;
        for (const QVariant &other : std::as_const(result)) {
            const QVariantMap struck = other.toMap();
            if (struck.value(QStringLiteral("id")).toInt() != partner)
                continue;
            QStringList text;
            for (const QVariant &line : struck.value(QStringLiteral("lines")).toList()) {
                const QString part = m_doc->textInRect(page, m_doc->lineCore(page, toRect(line))).simplified();
                if (!part.isEmpty())
                    text.append(part);
            }
            map.insert(QStringLiteral("replacedText"), text.join(QLatin1Char(' ')));
        }
        item = map;
    }
    return result;
}

QVariantList PdfDocument::annotationList() const
{
    QVariantList result;
    if (!engine())
        return result;
    for (int page = 0; page < m_doc->pageCount(); ++page) {
        // Only pages changed since the last call are read again.
        const QString revision = pageRevision(page);
        auto cached = m_annotationLists.find(page);
        if (cached == m_annotationLists.end() || cached->first != revision) {
            const QVariantList all = annotations(page);
            QVariantList items;
            for (const QVariant &item : all) {
                QVariantMap map = item.toMap();
                // A Replace mark is listed once, as its caret.
                if (map.value(QStringLiteral("kind")) == QLatin1String("strikeout")
                    && map.value(QStringLiteral("partner")).toInt() > 0)
                    continue;
                // A Replace caret's text is the text it replaces (the new text is its note).
                QVariantList marked = map.value(QStringLiteral("lines")).toList();
                if (const int partner = map.value(QStringLiteral("partner")).toInt()) {
                    for (const QVariant &other : all) {
                        if (other.toMap().value(QStringLiteral("id")).toInt() == partner)
                            marked = other.toMap().value(QStringLiteral("lines")).toList();
                    }
                }
                QStringList text;
                for (const QVariant &line : std::as_const(marked)) {
                    // The middle of the line only: its box may reach into the next line.
                    const QString part = m_doc->textInRect(page, m_doc->lineCore(page, toRect(line))).simplified();
                    if (!part.isEmpty())
                        text.append(part);
                }
                map.insert(QStringLiteral("text"), text.join(QLatin1Char(' ')));
                items.append(map);
            }
            // Top to bottom, then left to right.
            std::stable_sort(items.begin(), items.end(), [](const QVariant &a, const QVariant &b) {
                const QVariantMap p = a.toMap(), q = b.toMap();
                const qreal py = p.value(QStringLiteral("y")).toReal(), qy = q.value(QStringLiteral("y")).toReal();
                if (std::abs(py - qy) > 2)
                    return py < qy;
                return p.value(QStringLiteral("x")).toReal() < q.value(QStringLiteral("x")).toReal();
            });
            cached = m_annotationLists.insert(page, { revision, items });
        }
        if (!cached->second.isEmpty())
            result.append(QVariantMap{ { QStringLiteral("page"), page }, { QStringLiteral("items"), cached->second } });
    }
    return result;
}

int PdfDocument::addMarkup(int page, const QString &kind, const QVariantList &lines, const QColor &color,
                           qreal opacity)
{
    if (!engine())
        return 0;
    Kind k;
    if (kind == QLatin1String("highlight"))
        k = Kind::Highlight;
    else if (kind == QLatin1String("underline"))
        k = Kind::Underline;
    else if (kind == QLatin1String("squiggly"))
        k = Kind::Squiggly;
    else if (kind == QLatin1String("strikeout"))
        k = Kind::StrikeOut;
    else
        return 0;
    QList<QRectF> rects;
    for (const QVariant &line : lines)
        rects.append(toRect(line));
    if (rects.isEmpty())
        return 0;

    // Marks that overlap or touch one of the same kind, colour and opacity join it, so
    // marking past the end of a highlight extends it instead of stacking a second one on top.
    QList<MuDocument::Annotation> joining;
    for (const MuDocument::Annotation &a : m_doc->annotations(page)) {
        if (a.kind == k && sameColor(a.color, color) && std::abs(a.opacity - opacity) < 0.01
            && touches(*m_doc, page, a.lines, rects))
            joining.append(a);
    }
    if (joining.isEmpty()) {
        const int id = m_doc->addMarkup(page, k, rects, color, opacity);
        if (id)
            edited(page);
        return id;
    }

    // The text under the new lines and under every line of the marks joined, as one set
    // of lines. Where there's no text (a mark over a picture), the line as it is.
    QList<QRectF> pieces;
    const auto addText = [&](const QRectF &line) {
        const QPointF c = line.center();
        QPointF from(line.left() + 0.5, c.y()), to(line.right() - 0.5, c.y());
        const MuDocument::TextDirection direction = m_doc->textDirection(page, line);
        if (direction != MuDocument::TextDirection::Right) {
            from = QPointF(c.x(), line.top() + 0.5);
            to = QPointF(c.x(), line.bottom() - 0.5);
            if (direction == MuDocument::TextDirection::Up)
                std::swap(from, to);
        }
        const QList<QRectF> text = m_doc->selectionRects(page, from, to);
        pieces += text.isEmpty() ? QList<QRectF>{line} : text;
    };
    for (const QRectF &line : std::as_const(rects))
        addText(line);
    QStringList notes;
    for (const MuDocument::Annotation &a : std::as_const(joining)) {
        for (const QRectF &line : a.lines)
            addText(line);
        if (!a.contents.trimmed().isEmpty())
            notes.append(a.contents);
    }

    const QByteArray name = markupName(k).toUtf8();
    const MuDocument::Annotation &keeper = joining.first();
    beginChanges(QString::fromUtf8(name));
    bool ok = m_doc->setMarkupLines(page, keeper.id, joinLines(*m_doc, page, pieces), name.constData());
    const QString note = notes.join(QStringLiteral("\n\n"));
    if (ok && note != keeper.contents)
        m_doc->setAnnotationContents(page, keeper.id, note);
    for (qsizetype i = 1; ok && i < joining.size(); ++i)
        m_doc->removeAnnotation(page, joining[i].id, name.constData());
    edited(page);
    endChanges();
    return ok ? keeper.id : 0;
}

int PdfDocument::insertText(int page, qreal x, qreal y, const QColor &color, qreal opacity)
{
    qreal at = 0;
    QRectF character;
    if (!engine() || !m_doc->insertionPoint(page, QPointF(x, y), &at, &character))
        return 0;
    const int id = m_doc->addCaret(page, MuDocument::caretRect(at, character), color, opacity);
    if (id)
        edited(page);
    return id;
}

int PdfDocument::replaceText(int page, const QVariantList &lines, const QColor &color, qreal opacity)
{
    QList<QRectF> rects;
    for (const QVariant &line : lines)
        rects.append(toRect(line));
    const int id = engine() ? m_doc->replaceText(page, rects, color, opacity) : 0;
    if (id)
        edited(page);
    return id;
}

int PdfDocument::addNote(int page, QPointF centre, const QColor &color, const QString &text, qreal opacity)
{
    const int id = engine() ? m_doc->addNote(page, centre, color, text, opacity) : 0;
    if (id)
        edited(page);
    return id;
}

int PdfDocument::addInk(int page, const QVariantList &strokes, const QColor &color, qreal lineWidth,
                        qreal opacity, const QString &dash)
{
    if (!engine())
        return 0;
    QList<QList<QPointF>> paths;
    for (const QVariant &stroke : strokes) {
        QList<QPointF> points;
        for (const QVariant &p : stroke.toList())
            points.append(toPoint(p));
        paths.append(points);
    }
    const int id = m_doc->addInk(page, paths, color, lineWidth, opacity, dashFrom(dash));
    if (id)
        edited(page);
    return id;
}

namespace {

QList<QPointF> toPoints(const QVariantList &values)
{
    QList<QPointF> points;
    for (const QVariant &p : values)
        points.append(toPoint(p));
    return points;
}

QVariantList toVariants(const QList<QPointF> &points)
{
    QVariantList values;
    for (const QPointF &p : points)
        values.append(p);
    return values;
}

} // namespace

int PdfDocument::addLine(int page, const QVariantList &points, bool closed, const QColor &color, qreal lineWidth,
                         qreal opacity, const QString &dash, const QString &arrows)
{
    const int id = engine() ? m_doc->addLine(page, toPoints(points), closed, color, lineWidth, opacity, dashFrom(dash),
                                             arrowAtStart(arrows), arrowAtEnd(arrows))
                            : 0;
    if (id)
        edited(page);
    return id;
}

bool PdfDocument::setLinePoints(int page, int id, const QVariantList &points, bool closed, const QString &name)
{
    const QByteArray utf8 = name.toUtf8();
    const bool ok = engine() && m_doc->setLinePoints(page, id, toPoints(points), closed, utf8.constData());
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setLineArrows(int page, int id, const QString &arrows)
{
    const bool ok = engine() && m_doc->setLineArrows(page, id, arrowAtStart(arrows), arrowAtEnd(arrows));
    if (ok)
        edited(page);
    return ok;
}

QVariantList PdfDocument::lineStrokes(const QVariantList &points, bool closed, const QString &arrows,
                                      qreal lineWidth) const
{
    QVariantList result;
    for (const QList<QPointF> &stroke :
         Spline::strokes(toPoints(points), closed, arrowAtStart(arrows), arrowAtEnd(arrows), lineWidth))
        result.append(QVariant(toVariants(stroke)));
    return result;
}

QVariantList PdfDocument::splineSamples(const QVariantList &points, bool closed) const
{
    return toVariants(Spline::samples(toPoints(points), closed));
}

QVariantList PdfDocument::splineMidpoints(const QVariantList &points, bool closed) const
{
    return toVariants(Spline::midpoints(toPoints(points), closed));
}

int PdfDocument::addArea(int page, QRectF rect, const QColor &color, qreal lineWidth, qreal opacity,
                         bool filled, qreal fillOpacity, const QString &dash, const QColor &fillColor)
{
    const int id = engine() ? m_doc->addArea(page, rect.normalized(), color, lineWidth, opacity, filled, fillOpacity,
                                             dashFrom(dash), fillColor)
                            : 0;
    if (id)
        edited(page);
    return id;
}

int PdfDocument::addTextBox(int page, QPointF topLeft, qreal width, const QVariantMap &style, const QString &text)
{
    const int id = engine() ? m_doc->addTextBox(page, topLeft, width, textStyleFrom(style), text) : 0;
    if (id)
        edited(page);
    return id;
}

bool PdfDocument::setTextBoxText(int page, int id, const QString &text)
{
    const bool ok = engine() && m_doc->setTextBoxText(page, id, text);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setTextBoxStyle(int page, int id, const QVariantMap &style)
{
    const bool ok = engine() && m_doc->setTextBoxStyle(page, id, textStyleFrom(style));
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setTextBoxWidth(int page, int id, qreal left, qreal width)
{
    const bool ok = engine() && m_doc->setTextBoxWidth(page, id, left, width);
    if (ok)
        edited(page);
    return ok;
}

QSizeF PdfDocument::textBoxSize(const QString &text, const QVariantMap &style, qreal width) const
{
    return MuDocument::textBoxSize(text, textStyleFrom(style), width);
}

namespace {

/// Whether Qt draws `family` with the widths of the standard font of `which` (sans,
/// serif or mono), as text boxes are drawn: a font Qt registered but can't draw (macOS
/// and Windows don't read MuPDF's bare CFF fonts) falls back to another without saying.
bool drawsLikeStandardFont(const QString &family, MuDocument::TextFamily which)
{
    static const QString sample = QStringLiteral("Hamburgefonstiv WAVY quiz 0123");
    MuDocument::TextStyle style;
    style.family = which;
    style.size = 100;
    // A growing box: the line's width rounded up, plus its insets and slack.
    const qreal expected = MuDocument::textBoxSize(sample, style, 0).width() - 2 * MuDocument::kTextSideInset - 2;
    QFont font(family);
    font.setPixelSize(100);
    // Drawn without kerning or hinting, as text boxes are.
    font.setKerning(false);
    font.setHintingPreference(QFont::PreferNoHinting);
    const qreal drawn = QFontMetricsF(font).horizontalAdvance(sample);
    return QFontInfo(font).family().compare(family, Qt::CaseInsensitive) == 0 && std::abs(drawn - expected) <= 2;
}

/// The Qt families text boxes are shown in while typing, sans, serif and mono: MuPDF's
/// copies of the standard fonts, registered with Qt the first time they're needed, where
/// Qt can draw them (Linux); elsewhere the system's own fonts of the same widths.
const QStringList &standardFamilies()
{
    static const QStringList families = [] {
        QStringList found(3);
        const QList<QByteArray> files = MuDocument::standardFontFiles();
        for (qsizetype i = 0; i < files.size(); ++i) {
            const int id = QFontDatabase::addApplicationFontFromData(files[i]);
            const QStringList names = id >= 0 ? QFontDatabase::applicationFontFamilies(id) : QStringList();
            // Four styles of each family, in order.
            if (!names.isEmpty() && i / 4 < 3 && found[i / 4].isEmpty())
                found[i / 4] = names.first();
        }
        const QList<QStringList> system = {
            {QStringLiteral("Helvetica"), QStringLiteral("Arial"), QStringLiteral("Liberation Sans")},
            {QStringLiteral("Times"), QStringLiteral("Times New Roman"), QStringLiteral("Liberation Serif")},
            {QStringLiteral("Courier"), QStringLiteral("Courier New"), QStringLiteral("Liberation Mono")}};
        // MuPDF's own where Qt draws them; else the first of the system's that matches.
        for (int i = 0; i < 3; ++i) {
            const auto which = MuDocument::TextFamily(i);
            if (!found[i].isEmpty() && drawsLikeStandardFont(found[i], which))
                continue;
            found[i].clear();
            for (const QString &candidate : system[i]) {
                if (drawsLikeStandardFont(candidate, which)) {
                    found[i] = candidate;
                    break;
                }
            }
            if (found[i].isEmpty())
                found[i] = system[i].first();
        }
        return found;
    }();
    return families;
}

} // namespace

QVariantMap PdfDocument::textMetrics(const QVariantMap &style) const
{
    const TextStyle textStyle = textStyleFrom(style);
    // An installed font is drawn in itself, when it can be embedded.
    std::optional<SystemFonts::Face> face = SystemFonts::face(textStyle.fontName);
    if (face && !SystemFonts::canEmbed(textStyle.fontName))
        face.reset();
    return {{QStringLiteral("lineHeight"), MuDocument::textLineHeight(textStyle)},
            {QStringLiteral("baseline"), MuDocument::textBaseline(textStyle)},
            {QStringLiteral("side"), MuDocument::kTextSideInset},
            {QStringLiteral("top"), MuDocument::kTextTopInset},
            // The font the text is drawn in, for showing it as it will be.
            {QStringLiteral("family"), face ? face->family : standardFamilies().at(int(textStyle.family))},
            {QStringLiteral("styleName"), face ? face->style : QString()}};
}

QStringList PdfDocument::fontFamilies() const
{
    return SystemFonts::families();
}

QColor PdfDocument::shownColor(const QColor &color, const QString &appearance) const
{
    QImage pixel(1, 1, QImage::Format_RGB32);
    pixel.fill(color);
    PageAppearance::apply(pixel, appearance);
    return pixel.pixelColor(0, 0);
}

void PdfDocument::setHiddenFromDrawing(int page, int id)
{
    if (!engine())
        return;
    m_doc->setHiddenFromDrawing(id ? page : -1, id);
    ++m_revision;
    if (page >= 0)
        emit pagesChanged(page);
    emit revisionChanged();
}

bool PdfDocument::setAnnotationColor(int page, int id, const QColor &color)
{
    const bool ok = engine() && m_doc->setAnnotationColor(page, id, color);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAnnotationLineWidth(int page, int id, qreal lineWidth)
{
    const bool ok = engine() && m_doc->setAnnotationWidth(page, id, lineWidth);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAnnotationOpacity(int page, int id, qreal opacity)
{
    const bool ok = engine() && m_doc->setAnnotationOpacity(page, id, opacity);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAnnotationDash(int page, int id, const QString &dash)
{
    const bool ok = engine() && m_doc->setAnnotationDash(page, id, dashFrom(dash));
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAreaFill(int page, int id, bool filled, qreal fillOpacity, const QColor &fillColor)
{
    const bool ok = engine() && m_doc->setAreaFill(page, id, filled, fillOpacity, fillColor);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAreaFillColor(int page, int id, const QColor &fillColor)
{
    const bool ok = engine() && m_doc->setAreaFillColor(page, id, fillColor);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAnnotationContents(int page, int id, const QString &text)
{
    const bool ok = engine() && m_doc->setAnnotationContents(page, id, text);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::moveAnnotation(int page, int id, qreal dx, qreal dy)
{
    const bool ok = engine() && m_doc->moveAnnotation(page, id, QPointF(dx, dy));
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAreaRect(int page, int id, QRectF rect)
{
    const bool ok = engine() && m_doc->setAreaRect(page, id, rect.normalized());
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setMarkupLines(int page, int id, const QVariantList &lines)
{
    QList<QRectF> rects;
    for (const QVariant &line : lines)
        rects.append(toRect(line));
    const bool ok = engine() && m_doc->setMarkupLines(page, id, rects);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setAnnotationHidden(int page, int id, bool hidden)
{
    const bool ok = engine() && m_doc->setAnnotationHidden(page, id, hidden);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::removeAnnotation(int page, int id)
{
    if (!engine())
        return false;
    // Named for what goes, e.g. "Delete Highlight".
    Kind kind = Kind::Other;
    bool signature = false;
    for (const MuDocument::Annotation &a : m_doc->annotations(page)) {
        if (a.id == id) {
            kind = a.kind;
            signature = a.stampKind == QLatin1String("Signature");
        }
    }
    const QByteArray name = ("Delete " + (signature ? QStringLiteral("Signature") : markupName(kind))).toUtf8();
    const bool ok = m_doc->removeAnnotation(page, id, name.constData());
    if (ok)
        edited(page);
    return ok;
}

// ---- Form fields and stamps ----------------------------------------------------

namespace {

QString fieldTypeName(MuDocument::FieldType type)
{
    using T = MuDocument::FieldType;
    switch (type) {
    case T::Text: return QStringLiteral("text");
    case T::Checkbox: return QStringLiteral("checkbox");
    case T::Radio: return QStringLiteral("radio");
    case T::Combo: return QStringLiteral("combo");
    case T::List: return QStringLiteral("list");
    case T::Signature: return QStringLiteral("signature");
    case T::Button: break;
    }
    return QStringLiteral("button");
}

} // namespace

QVariantList PdfDocument::fields(int page) const
{
    QVariantList result;
    if (!engine())
        return result;
    // A signature field is signed when it's digitally signed, or when a signature (ours)
    // covers its middle, as in the Apple app.
    QList<QRectF> signatures;
    for (const MuDocument::Annotation &a : m_doc->annotations(page)) {
        if (a.kind == MuDocument::AnnotationKind::Stamp && a.stampKind == QLatin1String("Signature"))
            signatures.append(a.rect);
    }
    for (const MuDocument::Field &f : m_doc->fields(page)) {
        QVariantMap item = rectMap(f.rect);
        const bool signedField = f.signedField
            || (f.type == MuDocument::FieldType::Signature
                && std::any_of(signatures.begin(), signatures.end(),
                               [&](const QRectF &r) { return r.contains(f.rect.center()); }));
        item.insert(QStringLiteral("id"), f.id);
        item.insert(QStringLiteral("type"), fieldTypeName(f.type));
        item.insert(QStringLiteral("name"), f.name);
        item.insert(QStringLiteral("value"), f.value);
        item.insert(QStringLiteral("on"), f.on);
        item.insert(QStringLiteral("readOnly"), f.readOnly);
        item.insert(QStringLiteral("multiline"), f.multiline);
        item.insert(QStringLiteral("maxLength"), f.maxLength);
        item.insert(QStringLiteral("options"), f.options);
        item.insert(QStringLiteral("fontSize"), f.fontSize);
        item.insert(QStringLiteral("align"), f.align);
        item.insert(QStringLiteral("signed"), signedField);
        item.insert(QStringLiteral("firstRow"), f.firstRow);
        item.insert(QStringLiteral("border"), f.border);
        result.append(item);
    }
    return result;
}

QVariantList PdfDocument::blanks(int page) const
{
    QVariantList result;
    if (!engine())
        return result;
    QList<QRectF> taken;
    for (const MuDocument::Field &f : m_doc->fields(page))
        taken.append(f.rect);
    for (const MuDocument::Annotation &a : m_doc->annotations(page)) {
        if (a.kind == MuDocument::AnnotationKind::TextBox)
            taken.append(a.rect);
    }
    for (const MuDocument::Blank &b : m_doc->blanks(page)) {
        // Filled in already: a field or a text box covers a good part of it.
        const bool covered = std::any_of(taken.begin(), taken.end(), [&](const QRectF &r) {
            const QRectF both = r & b.rect;
            return both.width() * both.height() > 0.3 * b.rect.width() * b.rect.height();
        });
        if (covered)
            continue;
        QVariantMap item = rectMap(b.rect);
        item.insert(QStringLiteral("baseline"), b.baseline);
        item.insert(QStringLiteral("fontSize"), b.fontSize);
        result.append(item);
    }
    return result;
}

QVariantList PdfDocument::textFieldOrder() const
{
    QVariantList result;
    if (!engine())
        return result;
    for (int page = 0; page < m_doc->pageCount(); ++page) {
        QList<MuDocument::Field> fields;
        for (const MuDocument::Field &f : m_doc->fields(page)) {
            if (f.type == MuDocument::FieldType::Text && !f.readOnly)
                fields.append(f);
        }
        // Top to bottom; on about the same line, left first.
        std::stable_sort(fields.begin(), fields.end(), [](const MuDocument::Field &a, const MuDocument::Field &b) {
            if (std::abs(a.rect.top() - b.rect.top()) > std::min(a.rect.height(), b.rect.height()) / 2)
                return a.rect.top() < b.rect.top();
            return a.rect.left() < b.rect.left();
        });
        for (const MuDocument::Field &f : std::as_const(fields))
            result.append(QVariantMap{{QStringLiteral("page"), page}, {QStringLiteral("id"), f.id}});
    }
    return result;
}

bool PdfDocument::setFieldValue(int page, int id, const QString &value)
{
    const bool ok = engine() && m_doc->setFieldValue(page, id, value);
    // A field may show on several pages.
    if (ok)
        edited(-1);
    return ok;
}

bool PdfDocument::toggleField(int page, int id)
{
    const bool ok = engine() && m_doc->toggleField(page, id);
    if (ok)
        edited(-1);
    return ok;
}

int PdfDocument::addStamp(int page, QRectF rect, const QString &choice, const QColor &ink)
{
    if (!engine())
        return 0;
    auto drawing = StampLibrary::instance()->drawing(choice);
    if (!drawing)
        return 0;
    if (ink.isValid() && drawing->recolourable)
        drawing->color = ink;
    const int id = m_doc->addStamp(page, rect.normalized(), *drawing);
    if (id)
        edited(page);
    return id;
}

bool PdfDocument::setStampColor(int page, int id, const QColor &color)
{
    const bool ok = engine() && m_doc->setStampColor(page, id, color);
    if (ok)
        edited(page);
    return ok;
}

bool PdfDocument::setStampRect(int page, int id, QRectF rect)
{
    const bool ok = engine() && m_doc->setStampRect(page, id, rect.normalized());
    if (ok)
        edited(page);
    return ok;
}

QVariantList PdfDocument::markupLines(int page, QPointF from, QPointF to) const
{
    QVariantList result;
    if (!engine())
        return result;
    for (const QRectF &line : joinLines(*m_doc, page, m_doc->selectionRects(page, from, to)))
        result.append(lineMap(line, m_doc->textDirection(page, line)));
    return result;
}

QVariantMap PdfDocument::textEdges(int page) const
{
    if (!engine())
        return {};
    const auto cached = m_textEdges.constFind(page);
    if (cached != m_textEdges.constEnd())
        return *cached;
    qreal left = qInf(), right = -qInf();
    for (const MuDocument::TextLine &line : m_doc->textLines(page)) {
        left = std::min(left, line.bounds.left());
        right = std::max(right, line.bounds.right());
    }
    const QSizeF size = m_doc->pageSize(page);
    // No text: an inch in from the sides.
    if (left > right) {
        left = std::min<qreal>(72, size.width() / 4);
        right = size.width() - left;
    }
    QVariantMap edges{{QStringLiteral("left"), left}, {QStringLiteral("right"), right}};
    m_textEdges.insert(page, edges);
    return edges;
}

QList<QRectF> PdfDocument::joinLines(const MuDocument &document, int page, const QList<QRectF> &rects)
{
    // Text running up or down is joined turned on its side.
    QList<QRectF> across, along;
    for (const QRectF &rect : rects) {
        if (document.textDirection(page, rect) == MuDocument::TextDirection::Right)
            across.append(rect);
        else
            along.append(turnedOver(rect));
    }
    QList<QRectF> lines = joinLines(across);
    for (const QRectF &line : joinLines(along))
        lines.append(turnedOver(line));
    return lines;
}

QList<QRectF> PdfDocument::joinLines(QList<QRectF> rects)
{
    // Pieces that share most of their height and sit close together are on the same line
    // (pieces side by side further apart are separate columns). Text boxes are usually
    // taller than the line spacing; where two lines overlap they meet halfway instead, so
    // a highlight is one even colour rather than darker between the lines.
    std::sort(rects.begin(), rects.end(), [](const QRectF &a, const QRectF &b) {
        return a.center().y() < b.center().y();
    });
    QList<QRectF> lines;
    for (const QRectF &rect : std::as_const(rects)) {
        if (rect.isEmpty())
            continue;
        bool joined = false;
        for (QRectF &line : lines) {
            const qreal height = std::min(line.height(), rect.height());
            const qreal overlap = std::min(line.bottom(), rect.bottom()) - std::max(line.top(), rect.top());
            const qreal gap = std::max(line.left(), rect.left()) - std::min(line.right(), rect.right());
            if (overlap > 0.5 * height && gap < 2 * height) {
                line = line.united(rect);
                joined = true;
                break;
            }
        }
        if (!joined)
            lines.append(rect);
    }
    std::sort(lines.begin(), lines.end(), [](const QRectF &a, const QRectF &b) { return a.top() < b.top(); });
    for (qsizetype i = 0; i < lines.size(); ++i) {
        for (qsizetype j = i + 1; j < lines.size(); ++j) {
            QRectF &upper = lines[i];
            QRectF &lower = lines[j];
            const bool sideBySide = upper.right() <= lower.left() || lower.right() <= upper.left();
            if (sideBySide || upper.bottom() <= lower.top())
                continue;
            const qreal middle = (upper.bottom() + lower.top()) / 2;
            upper.setBottom(middle);
            lower.setTop(middle);
        }
    }
    return lines;
}

void PdfDocument::beginChanges(const QString &name)
{
    if (!engine())
        return;
    ++m_openChanges;
    m_doc->beginChanges(name);
}

void PdfDocument::endChanges()
{
    if (m_openChanges == 0)
        return;
    --m_openChanges;
    if (m_doc)
        m_doc->endChanges();
    if (m_openChanges == 0) {
        emit historyChanged();
        if (m_doc && m_doc->isModified() && canAutosave())
            m_autosave.start();
    }
}

bool PdfDocument::canUndo() const
{
    return engine() && m_openChanges == 0 && m_doc->canUndo();
}

bool PdfDocument::canRedo() const
{
    return engine() && m_openChanges == 0 && m_doc->canRedo();
}

QString PdfDocument::undoName() const
{
    return engine() ? m_doc->undoName() : QString();
}

QString PdfDocument::redoName() const
{
    return engine() ? m_doc->redoName() : QString();
}

bool PdfDocument::isModified() const
{
    return engine() && (m_untitled || m_doc->isModified() || m_differsFromDisk);
}

bool PdfDocument::isEdited() const
{
    return engine() && m_doc->isModified();
}

bool PdfDocument::undo()
{
    const bool ok = canUndo() && m_doc->undo();
    if (ok) {
        pagesRearranged(false);
        edited(-1);
    }
    return ok;
}

bool PdfDocument::redo()
{
    const bool ok = canRedo() && m_doc->redo();
    if (ok) {
        pagesRearranged(false);
        edited(-1);
    }
    return ok;
}

namespace {
QList<int> pageNumbers(const QVariantList &pages)
{
    QList<int> result;
    for (const QVariant &page : pages)
        result.append(page.toInt());
    return result;
}
} // namespace

bool PdfDocument::rotatePages(const QVariantList &pages, int degrees)
{
    const bool ok = engine() && m_openChanges == 0 && m_doc->rotatePages(pageNumbers(pages), degrees);
    if (ok) {
        pagesRearranged(true);
        edited(-1);
    }
    return ok;
}

bool PdfDocument::deletePages(const QVariantList &pages)
{
    const bool ok = engine() && m_openChanges == 0 && m_doc->deletePages(pageNumbers(pages));
    if (ok) {
        pagesRearranged(true);
        edited(-1);
    }
    return ok;
}

QVariantList PdfDocument::movePages(const QVariantList &pages, int destination)
{
    QVariantList result;
    if (!engine() || m_openChanges != 0)
        return result;
    const QList<int> moved = m_doc->movePages(pageNumbers(pages), destination);
    if (!moved.isEmpty()) {
        pagesRearranged(true);
        edited(-1);
    }
    for (int page : moved)
        result.append(page);
    return result;
}

bool PdfDocument::insertBlankPage(int index)
{
    const bool ok = engine() && m_openChanges == 0 && m_doc->insertBlankPage(index);
    if (ok) {
        pagesRearranged(true);
        edited(-1);
    }
    return ok;
}

int PdfDocument::insertPages(const QList<QUrl> &urls, int index, const QVariantList &pages)
{
    m_lastError.clear();
    if (!engine() || m_openChanges != 0)
        return 0;
    QList<MuDocument::PageSource> sources;
    for (const QUrl &url : urls) {
        MuDocument::PageSource source;
        source.path = url.isLocalFile() ? url.toLocalFile() : url.toString();
        if (urls.size() == 1)
            source.pages = pageNumbers(pages);
        sources.append(source);
    }
    const int count = m_doc->insertPages(sources, index, &m_lastError);
    if (count > 0) {
        pagesRearranged(true);
        edited(-1);
    }
    return count;
}

int PdfDocument::pageCountOfFile(const QUrl &url)
{
    return MuDocument::countPages(url.isLocalFile() ? url.toLocalFile() : url.toString());
}

QVariantList PdfDocument::parsePageRange(const QString &text, int pageCount)
{
    QVariantList result;
    const QStringList parts = text.split(QRegularExpression(QStringLiteral("[,;]")), Qt::SkipEmptyParts);
    static const QRegularExpression range(QStringLiteral("^\\s*(\\d+)\\s*(?:[-–—]\\s*(\\d+)\\s*)?$"));
    for (const QString &part : parts) {
        if (part.trimmed().isEmpty())
            continue;
        const QRegularExpressionMatch match = range.match(part);
        if (!match.hasMatch())
            return {};
        const int first = match.captured(1).toInt();
        const int last = match.captured(2).isEmpty() ? first : match.captured(2).toInt();
        if (first < 1 || last < 1 || first > pageCount || last > pageCount)
            return {};
        const int step = first <= last ? 1 : -1;
        for (int page = first;; page += step) {
            if (!result.contains(page - 1))
                result.append(page - 1);
            if (page == last)
                break;
        }
    }
    return result;
}

bool PdfDocument::copyPages(const QVariantList &pages)
{
    if (!engine())
        return false;
    const QByteArray pdf = m_doc->pagesAsPdf(pageNumbers(pages));
    if (pdf.isEmpty() || !qobject_cast<QGuiApplication *>(QCoreApplication::instance()))
        return false;
    Platform::usePdfClipboard();
    auto *data = new QMimeData;
    data->setData(QStringLiteral("application/pdf"), pdf);
    QGuiApplication::clipboard()->setMimeData(data);
    return true;
}

bool PdfDocument::canPastePages()
{
    if (!qobject_cast<QGuiApplication *>(QCoreApplication::instance()))
        return false;
    Platform::usePdfClipboard();
    const QMimeData *data = QGuiApplication::clipboard()->mimeData();
    return data && data->hasFormat(QStringLiteral("application/pdf"));
}

int PdfDocument::pastePages(int index)
{
    m_lastError.clear();
    if (!engine() || m_openChanges != 0)
        return 0;
    const bool gui = qobject_cast<QGuiApplication *>(QCoreApplication::instance()) != nullptr;
    if (gui)
        Platform::usePdfClipboard();
    const QMimeData *data = gui ? QGuiApplication::clipboard()->mimeData() : nullptr;
    MuDocument::PageSource source;
    if (data)
        source.data = data->data(QStringLiteral("application/pdf"));
    if (source.data.isEmpty()) {
        m_lastError = tr("There are no pages on the clipboard. Copy pages here or in another app first.");
        return 0;
    }
    const int count = m_doc->insertPages({source}, index, &m_lastError, "Paste");
    if (count > 0) {
        pagesRearranged(true);
        edited(-1);
    }
    return count;
}

void PdfDocument::autosaveNow()
{
    // Not in the middle of a drag: its end saves.
    // Not over a version another app has just saved: the watcher reports it shortly.
    if (m_openChanges == 0 && canAutosave() && !fileChangedSinceRead())
        save();
}

bool PdfDocument::save()
{
    m_autosave.stop();
    if (!engine() || !isModified())
        return true;
    // No file yet: Save As gives it one.
    if (m_untitled)
        return false;
    QString error;
    if (!m_doc->save(m_source.toLocalFile(), &error)) {
        emit saveFailed(error.isEmpty() ? tr("The file could not be saved.") : error);
        return false;
    }
    // Our own write isn't a change on disk. The file was replaced, so watch the new one.
    m_fileStamp = fileStamp();
    watchFile();
    setChangedOnDisk(false);
    m_differsFromDisk = false;
    // The signatures are broken now, so later saves can't do further harm.
    setProtectsSignatures(false);
    emit historyChanged();
    return true;
}

bool PdfDocument::saveAs(const QUrl &url)
{
    if (!engine() || !url.isLocalFile())
        return false;
    const QString path = url.toLocalFile();
    if (!m_untitled && QFileInfo(path) == QFileInfo(m_source.toLocalFile()))
        return save();
    m_autosave.stop();
    QString error;
    if (!m_doc->save(path, &error)) {
        emit saveFailed(error.isEmpty() ? tr("The file could not be saved.") : error);
        return false;
    }
    // The document is the new file's now: watch that one instead.
    if (!m_watcher.files().isEmpty())
        m_watcher.removePaths(m_watcher.files());
    m_source = QUrl::fromLocalFile(path);
    m_untitled = false;
    m_fileStamp = fileStamp();
    watchFile();
    setChangedOnDisk(false);
    m_differsFromDisk = false;
    setProtectsSignatures(false);
    emit sourceChanged();
    emit statusChanged(); // the title may be the file name
    emit historyChanged();
    return true;
}

bool PdfDocument::saveCopy(const QUrl &url)
{
    if (!engine() || !url.isLocalFile())
        return false;
    QString error;
    if (!m_doc->save(url.toLocalFile(), &error, false)) {
        emit saveFailed(error.isEmpty() ? tr("The copy could not be saved.") : error);
        return false;
    }
    return true;
}

bool PdfDocument::exportAnnotations(const QUrl &url, const QString &format)
{
    const auto doc = engine();
    if (!doc || !url.isLocalFile())
        return false;
    QString error;
    const QByteArray data = format == QLatin1String("markdown")
        ? AnnotationExport::markdown(*doc, fileName()).toUtf8()
        : AnnotationExport::marginPdf(*doc, &error);
    QFile file(url.toLocalFile());
    if (data.isEmpty() || !file.open(QIODevice::WriteOnly | QIODevice::Truncate) || file.write(data) != data.size()) {
        if (error.isEmpty() && !data.isEmpty())
            error = file.errorString();
        emit saveFailed(error.isEmpty() ? tr("The annotations couldn't be exported.")
                                        : tr("The annotations couldn't be exported: %1").arg(error));
        return false;
    }
    return true;
}

bool PdfDocument::print(const QVariantMap &options)
{
    const auto doc = engine();
    if (!doc || doc->pageCount() == 0)
        return false;
    const auto option = [&](const char *key) { return options.value(QLatin1String(key)); };
    const bool annotations = option("annotations").toBool();
    const bool notesInMargin = annotations && option("notesInMargin").toBool();
    QList<int> pages;
    for (const QVariant &page : option("pages").toList())
        if (page.toInt() >= 0 && page.toInt() < doc->pageCount())
            pages << page.toInt();
    const bool allPages = pages.isEmpty();
    if (allPages)
        for (int i = 0; i < doc->pageCount(); ++i)
            pages << i;
    const QUrl file = option("file").toUrl();

    QString error;
    const auto failed = [&] {
        emit saveFailed(error.isEmpty() ? tr("The document couldn't be printed.")
                                        : tr("The document couldn't be printed: %1").arg(error));
        return false;
    };

    // Save as PDF: written as a file would be, the text kept as text.
    if (file.isValid()) {
        const QString path = file.toLocalFile();
        if (notesInMargin) {
            // The proof Export Annotations makes, of the chosen pages.
            const QByteArray data = AnnotationExport::marginPdf(*doc, &error, allPages ? QList<int>() : pages);
            QFile out(path);
            if (data.isEmpty())
                return failed();
            if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate) || out.write(data) != data.size()) {
                error = out.errorString();
                return failed();
            }
            return true;
        }
        std::shared_ptr<MuDocument> chosen = doc;
        if (!allPages) {
            chosen = MuDocument::openData(doc->pagesAsPdf(pages), &error);
            if (!chosen)
                return failed();
        }
        return chosen->saveFlattened(path, &error, annotations) || failed();
    }

    // Made first, so the printer is done with them before they go.
    Printing::DriverSettings driverSettings(options);
    QPrinter printer(QPrinter::HighResolution);
    printer.setPrinterName(option("printer").toString());
    if (!printer.isValid()) {
        error = tr("The printer isn't available.");
        return failed();
    }
    driverSettings.applyTo(printer);
    printer.setDocName(title());
    printer.setCopyCount(std::max(1, option("copies").toInt()));
    printer.setCollateCopies(true);
    const QString side = option("side").toString();
    printer.setDuplex(side == QLatin1String("long") ? QPrinter::DuplexLongSide
                      : side == QLatin1String("short") ? QPrinter::DuplexShortSide : QPrinter::DuplexNone);
    printer.setColorMode(option("grayscale").toBool() ? QPrinter::GrayScale : QPrinter::Color);
    const QString paper = option("paper").toString();
    for (const QPageSize &size : QPrinterInfo::printerInfo(printer.printerName()).supportedPageSizes())
        if (size.name() == paper) {
            printer.setPageSize(size);
            break;
        }

    if (notesInMargin) {
        // The proof Export Annotations makes, of the chosen pages, printed whole.
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error, allPages ? QList<int>() : pages);
        const auto proof = data.isEmpty() ? nullptr : MuDocument::openData(data, &error);
        if (!proof)
            return failed();
        QList<int> all;
        for (int i = 0; i < proof->pageCount(); ++i)
            all << i;
        return Printing::printPages(*proof, printer, all, &error) || failed();
    }
    return Printing::printPages(*doc, printer, pages, &error, annotations) || failed();
}

// ---- The file ----

QPair<QDateTime, qint64> PdfDocument::fileStamp() const
{
    const QFileInfo info(m_source.toLocalFile());
    if (!info.exists())
        return {};
    return { info.lastModified(QTimeZone::UTC), info.size() };
}

void PdfDocument::watchFile()
{
    const QString path = m_source.toLocalFile();
    if (!path.isEmpty() && !m_watcher.files().contains(path) && QFileInfo::exists(path))
        m_watcher.addPath(path);
}

void PdfDocument::checkFile()
{
    if (!m_doc)
        return;
    if (!QFileInfo::exists(m_source.toLocalFile())) {
        // Being replaced (saved by another app), or gone: look again for a while.
        if (++m_fileRetries <= kFileRetries)
            m_fileCheck.start();
        return;
    }
    watchFile();
    if (fileStamp() == m_fileStamp || m_changedOnDisk)
        return;
    if (m_openChanges > 0 || m_status == NeedsPassword) {
        // After the drag, or once unlocked.
        m_fileCheck.start();
        return;
    }
    if (m_status != Ready || (m_autoReload && !isModified())) {
        reload();
        return;
    }
    m_autosave.stop();
    setChangedOnDisk(true);
}

bool PdfDocument::reload()
{
    const QString path = m_source.toLocalFile();
    if (path.isEmpty() || m_openChanges > 0)
        return false;
    QString error;
    std::shared_ptr<MuDocument> doc = MuDocument::open(path, &error);
    if (!doc) {
        // Half written, perhaps: the next change on disk tries again.
        qWarning("Could not read the file again: %s", qPrintable(error));
        return false;
    }
    m_autosave.stop();
    if (m_docId)
        DocumentRegistry::remove(m_docId);
    m_doc = std::move(doc);
    m_docId = DocumentRegistry::add(m_doc);
    m_fileStamp = fileStamp();
    setProtectsSignatures(isSignedFile(path));
    watchFile();
    setChangedOnDisk(false);
    m_differsFromDisk = false;
    if (m_doc->needsPassword() || m_status != Ready) {
        setStatus(m_doc->needsPassword() ? NeedsPassword : Ready);
    } else {
        // The same document read again: the view stays where it is.
        engineReplaced();
        ++m_revision;
        emit layoutChanged();
        emit pagesChanged(-1);
        emit revisionChanged();
        emit annotationsChanged(-1);
        emit historyChanged();
    }
    emit reloaded();
    return true;
}

void PdfDocument::keepChanges()
{
    if (!m_changedOnDisk)
        return;
    // Their version is the one on disk now: only a later change is news. The version
    // here differs from it, edited or not, so it counts as unsaved until saved over it.
    m_fileStamp = fileStamp();
    setChangedOnDisk(false);
    setDiffersFromDisk(true);
    m_autosave.stop();
}

void PdfDocument::edited(int page)
{
    ++m_revision;
    emit pagesChanged(page);
    emit revisionChanged();
    emit annotationsChanged(page);
    // During a drag, once at its end.
    if (m_openChanges == 0) {
        emit historyChanged();
        if (canAutosave())
            m_autosave.start();
    }
}
