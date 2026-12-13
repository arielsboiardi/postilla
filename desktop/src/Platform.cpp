// SPDX-License-Identifier: GPL-3.0-or-later
#include "Platform.h"

#ifdef Q_OS_MACOS
#include "MacAlert.h"
#include <QUtiMimeConverter>
#endif

#include <QDesktopServices>
#include <QGuiApplication>
#include <QDir>
#include <QFileInfo>
#include <QKeySequence>
#include <QProcess>
#include <QUrl>

namespace {
#ifdef Q_OS_MACOS
/// application/pdf ⇄ com.adobe.pdf, so copied pages paste into other apps and back.
class PdfMimeConverter : public QUtiMimeConverter
{
public:
    QString mimeForUti(const QString &uti) const override
    {
        return uti == QLatin1String("com.adobe.pdf") ? QStringLiteral("application/pdf") : QString();
    }
    QString utiForMime(const QString &mime) const override
    {
        return mime == QLatin1String("application/pdf") ? QStringLiteral("com.adobe.pdf") : QString();
    }
    QVariant convertToMime(const QString &, const QList<QByteArray> &data, const QString &) const override
    {
        return data.isEmpty() ? QVariant() : QVariant(data.first());
    }
    QList<QByteArray> convertFromMime(const QString &, const QVariant &data, const QString &) const override
    {
        return {data.toByteArray()};
    }
};
#endif

// POSTILLA_PLATFORM=windows (or "other") or =linux makes a build behave as on that system
// (shortcuts, the ≡ menu, the title bar and its window buttons), to try and test those
// paths on another one.
QString simulatedPlatform()
{
    static const QString name = [] {
        const QString value = qEnvironmentVariable("POSTILLA_PLATFORM");
        if (value == QLatin1String("other") || value == QLatin1String("windows"))
            return QStringLiteral("windows");
        return value == QLatin1String("linux") ? value : QString();
    }();
    return name;
}
}

bool Platform::isMac()
{
#ifdef Q_OS_MACOS
    return simulatedPlatform().isEmpty();
#else
    return false;
#endif
}

bool Platform::nativeAlerts()
{
    // Not in the tests' offscreen windows, nor when trying another system's interface.
    return isMac() && QGuiApplication::platformName() == QLatin1String("cocoa");
}

int Platform::alert(const QString &message, const QString &informativeText, const QStringList &buttons,
                    bool warning, int commandDIndex)
{
#ifdef Q_OS_MACOS
    if (nativeAlerts())
        return MacAlert::run(message, informativeText, buttons, warning, commandDIndex);
#else
    Q_UNUSED(message) Q_UNUSED(informativeText) Q_UNUSED(buttons) Q_UNUSED(warning) Q_UNUSED(commandDIndex)
#endif
    return -1;
}

QString Platform::windowButtons()
{
    if (const QString simulated = simulatedPlatform(); !simulated.isEmpty())
        return simulated;
#if defined(Q_OS_MACOS)
    return QStringLiteral("mac");
#elif defined(Q_OS_WIN)
    return QStringLiteral("windows");
#else
    return QStringLiteral("linux");
#endif
}

QString Platform::fileManagerName()
{
#if defined(Q_OS_MACOS)
    return QStringLiteral("Finder");
#elif defined(Q_OS_WIN)
    return QStringLiteral("Explorer");
#else
    return QStringLiteral("File Manager");
#endif
}

void Platform::revealInFileManager(const QString &path)
{
#if defined(Q_OS_MACOS)
    QProcess::startDetached(QStringLiteral("/usr/bin/open"), {QStringLiteral("-R"), path});
#elif defined(Q_OS_WIN)
    QProcess::startDetached(QStringLiteral("explorer.exe"),
                            {QStringLiteral("/select,"), QDir::toNativeSeparators(path)});
#else
    QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(path).absolutePath()));
#endif
}

QString Platform::encodePath(const QString &path)
{
    return QString::fromLatin1(QUrl::toPercentEncoding(path));
}

QString Platform::shortcutText(const QVariant &sequence)
{
    // macOS shows ⇧⌘S; elsewhere Ctrl+Shift+S, also when trying that on a Mac.
    const auto format = isMac() ? QKeySequence::NativeText : QKeySequence::PortableText;
    if (sequence.typeId() == QMetaType::QString)
        return QKeySequence(sequence.toString()).toString(format);
    if (sequence.typeId() == QMetaType::QKeySequence)
        return sequence.value<QKeySequence>().toString(format);
    bool isNumber = false;
    const int key = sequence.toInt(&isNumber);
    if (!isNumber || key == 0)
        return {};
    const QList<QKeySequence> bindings = QKeySequence::keyBindings(QKeySequence::StandardKey(key));
    return bindings.isEmpty() ? QString() : bindings.first().toString(format);
}

void Platform::usePdfClipboard()
{
#ifdef Q_OS_MACOS
    // Registers itself; kept for the life of the app.
    static auto *converter = new PdfMimeConverter;
    Q_UNUSED(converter);
#endif
}
