#pragma once

#include <QList>

class QAbstractItemModel;
class QTimer;

namespace mw {

// Relative times ("4 min ago") are worked out when a row is read, so a list
// whose rows stay the same must tell its views that they moved on. Starts a
// timer (a child of `model`, named "ageTimer") that once a minute emits
// dataChanged for `roles` over every row, without building the rows again.
QTimer* refreshAgesEveryMinute(QAbstractItemModel* model, const QList<int>& roles);

} // namespace mw
