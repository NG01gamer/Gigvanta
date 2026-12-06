#include "models/AgeRefresh.h"

#include <QAbstractItemModel>
#include <QTimer>

namespace mw {

QTimer* refreshAgesEveryMinute(QAbstractItemModel* model, const QList<int>& roles)
{
    auto* ages = new QTimer(model);
    ages->setObjectName(QStringLiteral("ageTimer"));
    ages->setInterval(60 * 1000);
    QObject::connect(ages, &QTimer::timeout, model, [model, roles] {
        const int rows = model->rowCount();
        if (rows > 0)
            emit model->dataChanged(model->index(0, 0), model->index(rows - 1, 0), roles);
    });
    ages->start();
    return ages;
}

} // namespace mw
