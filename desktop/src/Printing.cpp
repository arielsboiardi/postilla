// SPDX-License-Identifier: GPL-3.0-or-later
#include "Printing.h"

#include "engine/MuDocument.h"

#include <QPageSize>
#include <QPainter>
#include <QPrinter>
#include <QPrinterInfo>

#include <algorithm>

namespace Printing {

bool printPages(const MuDocument &document, QPrinter &printer, const QList<int> &pages,
                QString *error, bool annotations)
{
    QPainter painter;
    if (!painter.begin(&printer)) {
        *error = QStringLiteral("The printer couldn't be started.");
        return false;
    }
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    const bool grayscale = printer.colorMode() == QPrinter::GrayScale;

    // The pages are images: at most 300 pixels per inch, which prints sharply.
    const qreal deviceScale = printer.resolution() / 72.0; // device pixels per point
    const qreal maxImageScale = 300.0 / 72.0;

    bool first = true;
    for (const int index : pages) {
        if (!first && !printer.newPage()) {
            *error = QStringLiteral("The printer stopped.");
            return false;
        }
        first = false;
        const QSizeF page = document.pageSize(index); // points
        const QSizeF area(painter.device()->width(), painter.device()->height());
        if (page.isEmpty() || area.isEmpty())
            continue;
        // A landscape page on portrait paper (or the other way round) is turned.
        const bool turned = (page.width() > page.height()) != (area.width() > area.height());
        const QSizeF shown = turned ? page.transposed() : page;
        const qreal scale = std::min({ area.width() / shown.width(), area.height() / shown.height(),
                                       deviceScale });

        QImage image = document.render(index, std::min(scale, maxImageScale), error, annotations);
        if (image.isNull())
            return false;
        if (grayscale)
            image.convertTo(QImage::Format_Grayscale8);

        painter.save();
        painter.translate(area.width() / 2, area.height() / 2);
        if (turned)
            painter.rotate(90);
        const QSizeF size = page * scale;
        painter.drawImage(QRectF(QPointF(-size.width() / 2, -size.height() / 2), size), image);
        painter.restore();
    }
    return painter.end();
}

}

// ---- Printers ----

namespace {
const QString kSystemPdf = QStringLiteral("Microsoft Print to PDF");
}

QStringList Printers::names()
{
    QStringList names = QPrinterInfo::availablePrinterNames();
    names.removeAll(kSystemPdf);
    return names;
}

QString Printers::defaultName()
{
    const QString name = QPrinterInfo::defaultPrinterName();
    return name == kSystemPdf ? QString() : name;
}

QVariantMap Printers::details(const QString &name)
{
    const QPrinterInfo info = QPrinterInfo::printerInfo(name);
    QStringList papers;
    for (const QPageSize &size : info.supportedPageSizes())
        if (!papers.contains(size.name()))
            papers << size.name();
    const QList<QPrinter::DuplexMode> duplex = info.supportedDuplexModes();
    QStringList sides;
    // Auto: the printer's own choice, which is the long edge unless it's told otherwise.
    if (duplex.contains(QPrinter::DuplexLongSide) || duplex.contains(QPrinter::DuplexAuto))
        sides << QStringLiteral("long");
    if (duplex.contains(QPrinter::DuplexShortSide))
        sides << QStringLiteral("short");
    const QPrinter::DuplexMode defaultDuplex = info.defaultDuplexMode();
    QString side = defaultDuplex == QPrinter::DuplexShortSide ? QStringLiteral("short")
        : defaultDuplex == QPrinter::DuplexLongSide || defaultDuplex == QPrinter::DuplexAuto ? QStringLiteral("long")
        : QStringLiteral("none");
    if (side != QLatin1String("none") && !sides.contains(side))
        side = QStringLiteral("none");
    const QList<QPrinter::ColorMode> colors = info.supportedColorModes();
    const bool color = colors.contains(QPrinter::Color);
    return {
        { QStringLiteral("papers"), papers },
        { QStringLiteral("paper"), info.defaultPageSize().name() },
        { QStringLiteral("sides"), sides },
        { QStringLiteral("side"), side },
        { QStringLiteral("color"), color },
        { QStringLiteral("grayscale"), color && info.defaultColorMode() == QPrinter::GrayScale },
    };
}

#if !defined(Q_OS_WIN)
bool Printers::hasDriverWindow()
{
    return false;
}

QVariantMap Printers::driverSettings(const QString &, const QVariantMap &)
{
    return {};
}
#endif

#if !defined(POSTILLA_HAS_CUPS)
QVariantMap Printers::driverOptions(const QString &)
{
    return {};
}
#endif

#if !defined(Q_OS_WIN) && !defined(POSTILLA_HAS_CUPS)
Printing::DriverSettings::DriverSettings(const QVariantMap &)
{
}

Printing::DriverSettings::~DriverSettings() = default;

void Printing::DriverSettings::applyTo(QPrinter &)
{
}
#endif
