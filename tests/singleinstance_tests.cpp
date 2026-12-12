#include "platform/singleinstancecoordinator.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <QProcess>
#include <QTimer>
#include <QUuid>

#include <cstdio>

using filemanager::platform::SingleInstanceCoordinator;

int main(int argc, char* argv[])
{
    QCoreApplication app(argc, argv);
    const QStringList args = app.arguments();
    if (args.size() == 4 && args.at(1) == QStringLiteral("--forward")) {
        SingleInstanceCoordinator secondary(args.at(2));
        QString error;
        const auto role = secondary.startOrForward({args.at(3)}, &error);
        if (role != SingleInstanceCoordinator::Role::Secondary)
            std::fprintf(stderr, "Secondary routing failed: %s\n", error.toUtf8().constData());
        return role == SingleInstanceCoordinator::Role::Secondary ? 0 : 2;
    }
    if (args.size() != 1)
        return 3;

    const QString baseName = QStringLiteral("FileManagerIpcTests.")
        + QUuid::createUuid().toString(QUuid::WithoutBraces);
    SingleInstanceCoordinator primary(baseName);
    SingleInstanceCoordinator sameUser(baseName);
    if (primary.endpointName() != sameUser.endpointName()) {
        std::fputs("The same user must select the same endpoint.\n", stderr);
        return 4;
    }
#ifdef Q_OS_WIN
    if (primary.endpointName() == baseName
            || !primary.endpointName().startsWith(baseName + QLatin1Char('.'))) {
        std::fputs("The Windows endpoint must be scoped to the user.\n", stderr);
        return 5;
    }
#endif
    QString error;
    if (primary.startOrForward({}, &error) != SingleInstanceCoordinator::Role::Primary) {
        std::fprintf(stderr, "Primary routing failed: %s\n", error.toUtf8().constData());
        return 6;
    }

    const QString expected = QStringLiteral("C:/IpcFixture");
    QStringList received;
    QEventLoop wait;
    QObject::connect(&primary, &SingleInstanceCoordinator::pathsReceived,
        &wait, [&](const QStringList& paths) { received = paths; wait.quit(); });
    QProcess child;
    QObject::connect(&child, &QProcess::finished, &wait, &QEventLoop::quit);
    QTimer timeout;
    timeout.setSingleShot(true);
    QObject::connect(&timeout, &QTimer::timeout, &wait, &QEventLoop::quit);
    timeout.start(5000);
    child.start(QCoreApplication::applicationFilePath(),
        {QStringLiteral("--forward"), baseName, expected});
    wait.exec();
    if (child.state() != QProcess::NotRunning)
        child.waitForFinished(2000);
    timeout.stop();
    const bool passed = child.state() == QProcess::NotRunning
        && child.exitStatus() == QProcess::NormalExit && child.exitCode() == 0
        && received == QStringList{expected};
    if (!passed) {
        const QByteArray childError = child.readAllStandardError();
        std::fprintf(stderr, "Same-user forwarding failed: exit=%d received=%lld error=%s\n",
            child.exitCode(), static_cast<long long>(received.size()), childError.constData());
        return 7;
    }
    std::puts("Single-instance same-user forwarding passed.");
    return 0;
}
