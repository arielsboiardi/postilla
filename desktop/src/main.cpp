// SPDX-License-Identifier: GPL-3.0-or-later
#include "FileThumbnailProvider.h"
#include "IconProvider.h"
#include "PageImageProvider.h"
#include "Platform.h"
#include "Stamps.h"

#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QApplication>
#include <QQmlApplicationEngine>
#include <QImage>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSettings>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <QtQml/qqmlextensionplugin.h>

// The QML module is a static library; this links its types into the app.
Q_IMPORT_QML_PLUGIN(PostillaPlugin)

// The app was called NoteIt, and its settings and saved signatures and stamps were stored
// under that name. The first time it runs as Postilla, with nothing of its own yet, it copies
// them over; the old ones are left as they were.
static void carryOverFromNoteIt()
{
    // Without fallbacks, each reads only the app's own file (on macOS they'd add system keys).
    QSettings now;
    now.setFallbacksEnabled(false);
    if (!now.allKeys().isEmpty())
        return;

    // Where NoteIt kept things: the same lookups, made under its names
    QCoreApplication::setOrganizationName(QStringLiteral("NoteIt"));
    QCoreApplication::setApplicationName(QStringLiteral("NoteIt"));
    QSettings old;
    old.setFallbacksEnabled(false);
    const QString oldData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    QCoreApplication::setOrganizationName(QStringLiteral("Postilla"));
    QCoreApplication::setApplicationName(QStringLiteral("Postilla"));

    const QStringList keys = old.allKeys();
    for (const QString &key : keys)
        now.setValue(key, old.value(key));

    const QString data = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    if (oldData == data || !QDir(oldData).exists() || QDir(data).exists())
        return;
    QDirIterator it(oldData, QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString from = it.next();
        const QString to = data + QDir(oldData).relativeFilePath(from).prepend(u'/');
        QDir().mkpath(QFileInfo(to).absolutePath());
        QFile::copy(from, to);
    }
}

int main(int argc, char *argv[])
{
    // QApplication, not QGuiApplication: printing (Qt's PrintSupport) is built on Widgets.
    QApplication app(argc, argv);
#ifdef Q_OS_MACOS
    // Trying the Windows and Linux interface on a Mac: keep their menu bar in the window.
    if (!Platform::isMac())
        QCoreApplication::setAttribute(Qt::AA_DontUseNativeMenuBar);
#endif
    // The application and organization names place the settings (recents, open tabs,
    // preferences) and the saved signatures and stamps on disk.
    QGuiApplication::setApplicationName(QStringLiteral("Postilla"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("Postilla"));
    QGuiApplication::setOrganizationName(QStringLiteral("Postilla"));
    // Settings live under io.github.arielsboiardi.Postilla on macOS (the Apple app's own are
    // separate: a sandboxed app keeps them in its container).
    QGuiApplication::setOrganizationDomain(QStringLiteral("arielsboiardi.github.io"));
    // The app's ID on Linux: Wayland matches the window to its .desktop file and icon by it.
    QGuiApplication::setDesktopFileName(QStringLiteral("io.github.arielsboiardi.Postilla"));

    // For automated checks: keep settings (recents, open tabs) in a throwaway folder.
    if (const QString dir = qEnvironmentVariable("POSTILLA_SETTINGS_DIR"); !dir.isEmpty()) {
        QSettings::setDefaultFormat(QSettings::IniFormat);
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, dir);
    } else {
        carryOverFromNoteIt();
    }

    // The app draws its own chrome; "Basic" keeps controls the same on every system.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("pages"), new PageImageProvider);
    engine.addImageProvider(QStringLiteral("icon"), new IconProvider);
    engine.addImageProvider(QStringLiteral("filethumb"), new FileThumbnailProvider);
    engine.addImageProvider(QStringLiteral("stamps"), new StampImageProvider);

    QUrl initialFile;
    const QStringList args = QGuiApplication::arguments();
    if (args.size() > 1)
        initialFile = QUrl::fromUserInput(args.at(1), QDir::currentPath(), QUrl::AssumeLocalFile);
    engine.setInitialProperties({{QStringLiteral("initialFile"), initialFile}});

    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed, &app,
                     [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.loadFromModule("Postilla", "Main");

    // For automated checks: POSTILLA_SNAPSHOT=out.png saves the window after a moment and quits.
    const QString snapshot = qEnvironmentVariable("POSTILLA_SNAPSHOT");
    if (!snapshot.isEmpty() && !engine.rootObjects().isEmpty()) {
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst());
        QTimer::singleShot(2500, &app, [window, snapshot] {
            if (window)
                window->grabWindow().save(snapshot);
            QCoreApplication::quit();
        });
    }

    return QGuiApplication::exec();
}
