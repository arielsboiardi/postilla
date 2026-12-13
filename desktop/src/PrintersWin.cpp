// SPDX-License-Identifier: GPL-3.0-or-later
// Windows: the printer driver's own settings window (DocumentProperties), for what the
// app's print dialog doesn't offer (tray, quality, finishing…), and the settings chosen
// there handed to Qt's print engine.
#include "Printing.h"

#include <QGuiApplication>
#include <QPageSize>
#include <QPrinter>
#include <QPrinterInfo>
#include <QWindow>

#include <QtPrintSupport/private/qprintengine_win_p.h>

#include <windows.h>
#include <winspool.h>

#include <algorithm>
#include <cstring>
#include <string>

namespace {

HWND ownerWindow()
{
    QWindow *window = QGuiApplication::focusWindow();
    if (!window) {
        for (QWindow *candidate : QGuiApplication::topLevelWindows())
            if (candidate->isVisible()) {
                window = candidate;
                break;
            }
    }
    return window ? reinterpret_cast<HWND>(window->winId()) : nullptr;
}

DEVMODEW *devMode(QByteArray &bytes)
{
    return reinterpret_cast<DEVMODEW *>(bytes.data());
}

}

bool Printers::hasDriverWindow()
{
    return true;
}

QVariantMap Printers::driverSettings(const QString &name, const QVariantMap &current)
{
    std::wstring printer = name.toStdWString();
    HANDLE handle = nullptr;
    if (!OpenPrinterW(printer.data(), &handle, nullptr))
        return {};
    const LONG size = DocumentPropertiesW(nullptr, handle, printer.data(), nullptr, nullptr, 0);
    if (size < LONG(sizeof(DEVMODEW))) {
        ClosePrinter(handle);
        return {};
    }

    // The settings to start from: those chosen here before, else the printer's own.
    QByteArray in = current.value(QStringLiteral("devMode")).toByteArray();
    if (in.size() != size) {
        in = QByteArray(size, 0);
        if (DocumentPropertiesW(nullptr, handle, printer.data(), devMode(in), nullptr, DM_OUT_BUFFER) != IDOK) {
            ClosePrinter(handle);
            return {};
        }
    }
    // With the dialog's choices on them, so the driver's window shows those.
    DEVMODEW *dm = devMode(in);
    dm->dmCopies = short(std::max(1, current.value(QStringLiteral("copies")).toInt()));
    dm->dmFields |= DM_COPIES;
    const QString side = current.value(QStringLiteral("side")).toString();
    dm->dmDuplex = side == QLatin1String("long") ? DMDUP_VERTICAL
        : side == QLatin1String("short") ? DMDUP_HORIZONTAL : DMDUP_SIMPLEX;
    dm->dmFields |= DM_DUPLEX;
    if (dm->dmFields & DM_COLOR)
        dm->dmColor = current.value(QStringLiteral("grayscale")).toBool() ? DMCOLOR_MONOCHROME : DMCOLOR_COLOR;
    const QList<QPageSize> papers = QPrinterInfo::printerInfo(name).supportedPageSizes();
    const QString paper = current.value(QStringLiteral("paper")).toString();
    for (const QPageSize &size : papers)
        if (size.name() == paper && size.windowsId() > 0) {
            dm->dmPaperSize = short(size.windowsId());
            dm->dmFields |= DM_PAPERSIZE;
            dm->dmFields &= ~(DM_PAPERLENGTH | DM_PAPERWIDTH);
            break;
        }

    QByteArray out(size, 0);
    const LONG result = DocumentPropertiesW(ownerWindow(), handle, printer.data(), devMode(out), devMode(in),
                                            DM_IN_BUFFER | DM_IN_PROMPT | DM_OUT_BUFFER);
    ClosePrinter(handle);
    if (result != IDOK)
        return {};

    // Back to the dialog's choices, as the driver left them.
    dm = devMode(out);
    QVariantMap chosen = current;
    chosen.insert(QStringLiteral("devMode"), out);
    if (dm->dmFields & DM_COPIES)
        chosen.insert(QStringLiteral("copies"), std::max<int>(1, dm->dmCopies));
    if (dm->dmFields & DM_DUPLEX)
        chosen.insert(QStringLiteral("side"), dm->dmDuplex == DMDUP_VERTICAL ? QStringLiteral("long")
                                              : dm->dmDuplex == DMDUP_HORIZONTAL ? QStringLiteral("short")
                                                                                 : QStringLiteral("none"));
    if (dm->dmFields & DM_COLOR)
        chosen.insert(QStringLiteral("grayscale"), dm->dmColor == DMCOLOR_MONOCHROME);
    if (dm->dmFields & DM_PAPERSIZE)
        for (const QPageSize &size : papers)
            if (size.windowsId() == dm->dmPaperSize) {
                chosen.insert(QStringLiteral("paper"), size.name());
                break;
            }
    return chosen;
}

Printing::DriverSettings::DriverSettings(const QVariantMap &options)
{
    const QByteArray settings = options.value(QStringLiteral("devMode")).toByteArray();
    if (settings.size() < int(sizeof(DEVMODEW)))
        return;
    HGLOBAL global = GlobalAlloc(GHND, SIZE_T(settings.size()));
    void *memory = global ? GlobalLock(global) : nullptr;
    if (!memory) {
        if (global)
            GlobalFree(global);
        return;
    }
    std::memcpy(memory, settings.constData(), size_t(settings.size()));
    GlobalUnlock(global);
    m_memory = global;
}

Printing::DriverSettings::~DriverSettings()
{
    if (m_memory)
        GlobalFree(static_cast<HGLOBAL>(m_memory));
}

void Printing::DriverSettings::applyTo(QPrinter &printer)
{
    // (With no printer installed Qt has no Windows engine, and there is nothing to print to.)
    if (!m_memory || printer.outputFormat() != QPrinter::NativeFormat)
        return;
    // The engine locks the memory and uses it until it's done (it unlocks it, but never
    // frees it).
    static_cast<QWin32PrintEngine *>(printer.printEngine())->setGlobalDevMode(nullptr, static_cast<HGLOBAL>(m_memory));
}
