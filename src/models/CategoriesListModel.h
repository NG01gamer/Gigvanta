#pragma once

#include <QAbstractListModel>
#include <QString>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

namespace mw {

// Fixed list of job categories with a lowercase slug key. Non-mutable; no
// refresh needed. The "icon" role is kept for existing delegates but is
// always empty: categories are shown as plain names, without emoji.
class CategoriesListModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("CategoriesListModel is provided via AppContext.")
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        NameRole = Qt::UserRole + 1,
        IconRole,
        KeyRole,
    };

    explicit CategoriesListModel(QObject* parent = nullptr);

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    Q_INVOKABLE QVariantMap get(int row) const;

signals:
    void countChanged();
};

} // namespace mw
