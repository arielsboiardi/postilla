// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <QByteArray>
#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

class MuDocument;
class QPrinter;

namespace Printing {

/// Draws `pages` (0-based) on `printer`: each page turned to suit the paper, scaled down
/// to fit its printable area (never up) and centred. `annotations: false` prints the
/// pages without them. With the printer's colour mode GrayScale the pages are drawn in
/// grey, whatever the driver does with colour.
bool printPages(const MuDocument &document, QPrinter &printer, const QList<int> &pages,
                QString *error, bool annotations = true);

/// The printer driver's settings chosen in Printer Settings…, from PdfDocument::print()'s
/// options: on Windows devMode (the driver window's DEVMODE), on Linux cupsOptions
/// ({ PPD option: choice }, sent to CUPS with the job). Make this before the QPrinter, so
/// it outlives it: Qt's Windows engine uses the DEVMODE's memory without freeing it.
/// Elsewhere it does nothing.
class DriverSettings
{
public:
    explicit DriverSettings(const QVariantMap &options);
    ~DriverSettings();
    DriverSettings(const DriverSettings &) = delete;
    DriverSettings &operator=(const DriverSettings &) = delete;

    /// Puts the settings on `printer`, which must already have that printer's name. The
    /// dialog's own choices go on afterwards and adjust them.
    void applyTo(QPrinter &printer);

private:
    // Only one is used, as the system has it.
    [[maybe_unused]] void *m_memory = nullptr;
    [[maybe_unused]] QStringList m_cupsOptions;
};

#ifdef POSTILLA_HAS_CUPS
/// Linux: Printers::driverOptions() for a PPD file, with `marked` ({ option: choice })
/// chosen over its defaults. Empty if it can't be read.
QVariantMap ppdOptions(const QString &path, const QVariantMap &marked = {});
#endif
}

/// The installed printers, for File ▸ Print's dialog (PrintDialog.qml), which is the
/// app's own on every system: the system's dialogs take no "Print annotations" option
/// (Windows 11's newer one drops the tab the older one took).
class Printers : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    using QObject::QObject;

    /// The printers' names, as the system lists them. Leaves out "Microsoft Print to
    /// PDF", which would print the pages as images: the dialog's "Save as PDF" writes
    /// the PDF itself, the text kept as text.
    Q_INVOKABLE static QStringList names();
    /// The system's default printer, "" if there's none.
    Q_INVOKABLE static QString defaultName();
    /// What one printer can do, as its driver reports it, so the dialog offers only
    /// that: { papers: [paper names], paper: its default paper, sides: the two-sided
    /// modes it has besides "none" ("long", "short"), side: its default ("none",
    /// "long" or "short"), color: whether it prints in colour (then the dialog offers
    /// Black & White), grayscale: whether it prints in grey unless told otherwise }.
    Q_INVOKABLE static QVariantMap details(const QString &name);

    /// Whether printers' drivers have windows of their own for their settings (Windows).
    Q_INVOKABLE static bool hasDriverWindow();
    /// Windows: the driver's own settings window for printer `name` (tray, quality,
    /// finishing…), starting from the dialog's choices in `current`: { copies, side,
    /// grayscale, paper, devMode (from an earlier call, for the same printer) }. Returns
    /// the same keys as the driver left them, devMode the whole of its settings for
    /// PdfDocument::print(); empty if cancelled or not available.
    Q_INVOKABLE static QVariantMap driverSettings(const QString &name, const QVariantMap &current);
    /// Linux: the driver's options for printer `name` (tray, quality, finishing…), as its
    /// PPD lists them, for the dialog to draw a settings window from: { groups: [{ title,
    /// options: [{ key, title, boolean, default (the printer's, or the user's own from
    /// lpoptions), choices: [{ key, title }] }] }], grayModel: the ColorModel choice that
    /// prints in grey, if any }. Leaves out what the dialog has controls for (paper,
    /// two-sided, colour) and the printer's installed hardware. Empty elsewhere, or if
    /// the printer has no PPD.
    Q_INVOKABLE static QVariantMap driverOptions(const QString &name);
};
