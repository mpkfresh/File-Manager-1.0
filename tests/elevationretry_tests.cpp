#include "files/transfercontroller.h"

#include <QCoreApplication>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>
#include <QTimer>

#include <iostream>

namespace {

bool writeFile(const QString& path, const QByteArray& bytes)
{
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(bytes) == bytes.size();
}

bool runCase(bool occupied)
{
    using namespace filemanager::files;
    QTemporaryDir fixture;
    if (!fixture.isValid())
        return false;
    const QString source = fixture.filePath("source.txt");
    const QString destinationDirectory = fixture.filePath("target");
    const QString destination = QDir(destinationDirectory).filePath("source.txt");
    if (!QDir().mkpath(destinationDirectory) || !writeFile(source, "source")
            || (occupied && !writeFile(destination, "retained"))) {
        return false;
    }
    TransferController controller([](const QString&, const QString&, bool,
            const std::function<bool(qint64, qint64)>&, bool) {
        filemanager::platform::NativeCopyResult denied;
        denied.error = QStringLiteral("Synthetic access denied");
        denied.nativeCode = 5;
        return denied;
    }, [](const QString&) {
        return TransferController::DestinationState{true, -1};
    });
    QEventLoop loop;
    QTimer timeout;
    timeout.setSingleShot(true);
    QObject::connect(&timeout, &QTimer::timeout, &loop, &QEventLoop::quit);
    bool finished = false;
    QList<TransferFailure> failures;
    QStringList reportedErrors;
    QObject::connect(&controller, &TransferController::conflict, &loop,
        [&controller](quint64 generation, const QString&, const QString&, bool) {
            controller.resolveConflict(generation, ConflictDecision::Replace);
        });
    QObject::connect(&controller, &TransferController::itemFailed, &loop,
        [&failures](quint64, const TransferFailure& failure) {
            failures.append(failure);
        });
    QObject::connect(&controller, &TransferController::finished, &loop,
        [&loop, &finished, &reportedErrors](quint64, bool, const QStringList& errors) {
            finished = true;
            reportedErrors = errors;
            loop.quit();
        });
    const TransferRequest request{{source}, destinationDirectory, TransferOperation::Copy};
    controller.start(request);
    timeout.start(10'000);
    loop.exec();
    if (!finished)
        controller.cancel();
    QFile sourceFile(source);
    if (!sourceFile.open(QIODevice::ReadOnly) || sourceFile.readAll() != "source")
        return false;
    if (occupied) {
        QFile destinationFile(destination);
        if (!destinationFile.open(QIODevice::ReadOnly) || destinationFile.readAll() != "retained")
            return false;
    } else if (QFileInfo::exists(destination)) {
        return false;
    }
    return finished && failures.size() == 1
        && reportedErrors.size() == 1
        && reportedErrors.constFirst().contains(QStringLiteral("Source: ") + source)
        && reportedErrors.constFirst().contains(QStringLiteral("Destination: ") + destination)
        && failures.constFirst().error == reportedErrors.constFirst()
        && failures.constFirst().nativeCode == 5
        && failures.constFirst().destinationOccupiedAtFailure == occupied
        && isElevationEligibleCopy(request, failures) == !occupied;
}

} // namespace

int main(int argc, char** argv)
{
    QCoreApplication application(argc, argv);
    if (!runCase(true) || !runCase(false)) {
        std::cerr << "FAIL: worker-side administrator retry eligibility\n";
        return 1;
    }
    std::cout << "Worker-side administrator retry eligibility passed.\n";
    return 0;
}
