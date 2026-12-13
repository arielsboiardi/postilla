// SPDX-License-Identifier: GPL-3.0-or-later
// Linux: the printer's driver options (tray, quality, finishing…), read from its PPD as
// CUPS describes the printer, for the print dialog's Printer Settings…; the choices go to
// CUPS with the job. CUPS printers have no settings window of their own, as Windows
// drivers do: the dialog draws one from these.
#include "Printing.h"

#include <QFile>
#include <QPrintEngine>
#include <QPrinter>

// CUPS deprecates its PPD functions in favour of IPP's printer attributes, but drivers'
// options are still PPDs, and Qt reads printers through the same functions.
#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif

#include <cups/cups.h>
#include <cups/ppd.h>

#include <unistd.h>

namespace {

/// Qt's CUPS engine takes job options as [name, value, name, value…] under this key
/// (PPK_CupsOptions, in Qt's qcups_p.h).
constexpr auto kCupsOptions = QPrintEngine::PrintEnginePropertyKey(0xfe00);

/// What the print dialog has controls of its own for (copies are always collated).
bool handledElsewhere(const char *keyword)
{
    for (const char *own : { "PageSize", "PageRegion", "Duplex", "ColorModel", "Collate" })
        if (qstrcmp(keyword, own) == 0)
            return true;
    return false;
}

QString text(const char *string)
{
    return QString::fromUtf8(string).trimmed();
}

QVariantMap optionsOf(ppd_file_t *ppd)
{
    QVariantList groups;
    QString grayModel;
    for (int g = 0; g < ppd->num_groups; ++g) {
        const ppd_group_t &group = ppd->groups[g];
        if (qstrcmp(group.name, "InstallableOptions") == 0)
            continue;
        QVariantList options;
        const auto add = [&](const ppd_option_t &option) {
            if (handledElsewhere(option.keyword) || option.ui == PPD_UI_PICKMANY || option.num_choices < 2)
                return;
            QVariantList choices;
            QString current;
            for (int c = 0; c < option.num_choices; ++c) {
                const ppd_choice_t &choice = option.choices[c];
                // A custom value ("Custom.1234"), which would need a field of its own.
                if (qstrcmp(choice.choice, "Custom") == 0)
                    continue;
                choices << QVariantMap { { QStringLiteral("key"), text(choice.choice) },
                                         { QStringLiteral("title"), text(choice.text[0] ? choice.text : choice.choice) } };
                if (choice.marked)
                    current = text(choice.choice);
            }
            if (choices.size() < 2)
                return;
            if (current.isEmpty())
                current = text(option.defchoice);
            options << QVariantMap { { QStringLiteral("key"), text(option.keyword) },
                                     { QStringLiteral("title"), text(option.text[0] ? option.text : option.keyword) },
                                     { QStringLiteral("boolean"), option.ui == PPD_UI_BOOLEAN },
                                     { QStringLiteral("default"), current },
                                     { QStringLiteral("choices"), choices } };
        };
        for (int o = 0; o < group.num_options; ++o)
            add(group.options[o]);
        for (int s = 0; s < group.num_subgroups; ++s)
            for (int o = 0; o < group.subgroups[s].num_options; ++o)
                add(group.subgroups[s].options[o]);
        if (!options.isEmpty())
            groups << QVariantMap { { QStringLiteral("title"), text(group.text[0] ? group.text : group.name) },
                                    { QStringLiteral("options"), options } };
    }
    // Black & White: the driver's own grey colour model too, where it has one (it may
    // then print with black ink only).
    if (ppd_option_t *model = ppdFindOption(ppd, "ColorModel")) {
        for (int c = 0; c < model->num_choices && grayModel.isEmpty(); ++c) {
            const QString choice = text(model->choices[c].choice);
            for (const char *word : { "gray", "grey", "mono", "black" })
                if (choice.contains(QLatin1String(word), Qt::CaseInsensitive)) {
                    grayModel = choice;
                    break;
                }
        }
    }
    return { { QStringLiteral("groups"), groups }, { QStringLiteral("grayModel"), grayModel } };
}

}

QVariantMap Printing::ppdOptions(const QString &path, const QVariantMap &marked)
{
    ppd_file_t *ppd = ppdOpenFile(QFile::encodeName(path).constData());
    if (!ppd)
        return {};
    ppdMarkDefaults(ppd);
    for (auto it = marked.cbegin(); it != marked.cend(); ++it)
        ppdMarkOption(ppd, it.key().toUtf8().constData(), it.value().toString().toUtf8().constData());
    ppdLocalize(ppd);
    const QVariantMap options = optionsOf(ppd);
    ppdClose(ppd);
    return options;
}

QVariantMap Printers::driverOptions(const QString &name)
{
    // As Qt reads it: the printer's PPD, with the user's own defaults for it (lpoptions)
    // marked. "printer/instance" names an instance with defaults of its own.
    const QByteArray printer = name.section(QLatin1Char('/'), 0, 0).toLocal8Bit();
    const QByteArray instance = name.section(QLatin1Char('/'), 1).toLocal8Bit();
    cups_dest_t *dests = nullptr;
    const int count = cupsGetDests(&dests);
    const cups_dest_t *dest = cupsGetDest(printer.constData(), instance.isEmpty() ? nullptr : instance.constData(),
                                          count, dests);
    QVariantMap marked;
    for (int i = 0; dest && i < dest->num_options; ++i)
        marked.insert(QString::fromUtf8(dest->options[i].name), QString::fromUtf8(dest->options[i].value));
    cupsFreeDests(count, dests);

    const char *file = cupsGetPPD(printer.constData());
    if (!file)
        return {};
    const QString path = QFile::decodeName(file);
    const QVariantMap options = Printing::ppdOptions(path, marked);
    unlink(file);
    return options;
}

Printing::DriverSettings::DriverSettings(const QVariantMap &options)
{
    const QVariantMap cups = options.value(QStringLiteral("cupsOptions")).toMap();
    for (auto it = cups.cbegin(); it != cups.cend(); ++it)
        m_cupsOptions << it.key() << it.value().toString();
}

Printing::DriverSettings::~DriverSettings() = default;

void Printing::DriverSettings::applyTo(QPrinter &printer)
{
    if (m_cupsOptions.isEmpty() || printer.outputFormat() != QPrinter::NativeFormat)
        return;
    QStringList options = printer.printEngine()->property(kCupsOptions).toStringList();
    options << m_cupsOptions;
    printer.printEngine()->setProperty(kCupsOptions, options);
}
