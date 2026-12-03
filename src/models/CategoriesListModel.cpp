#include "models/CategoriesListModel.h"

#include <QVariantMap>
#include <QVector>

namespace mw {

namespace {

struct Entry {
    QString name;
    QString key;
};

static const QVector<Entry>& table()
{
    static const QVector<Entry> kEntries = {
        { QStringLiteral("Tutoring"), QStringLiteral("tutoring") },
        { QStringLiteral("Programming"), QStringLiteral("programming") },
        { QStringLiteral("Graphic design"), QStringLiteral("graphic-design") },
        { QStringLiteral("Pet sitting"), QStringLiteral("pet-sitting") },
        { QStringLiteral("Gardening"), QStringLiteral("gardening") },
        { QStringLiteral("Photography"), QStringLiteral("photography") },
        { QStringLiteral("Event assistance"), QStringLiteral("event-assistance") },
        { QStringLiteral("Retail assistance"), QStringLiteral("retail-assistance") },
        { QStringLiteral("Social media management"), QStringLiteral("social-media") },
        { QStringLiteral("Freelancing"), QStringLiteral("freelancing") },
        { QStringLiteral("Household assistance"), QStringLiteral("household-assistance") },
    };
    return kEntries;
}

} // namespace

CategoriesListModel::CategoriesListModel(QObject* parent)
    : QAbstractListModel(parent)
{
}

int CategoriesListModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return table().size();
}

QHash<int, QByteArray> CategoriesListModel::roleNames() const
{
    return {
        { NameRole, "name" },
        { IconRole, "icon" },
        { KeyRole,  "key" },
    };
}

QVariant CategoriesListModel::data(const QModelIndex& index, int role) const
{
    const auto& t = table();
    if (!index.isValid() || index.row() < 0 || index.row() >= t.size())
        return {};
    const Entry& e = t.at(index.row());
    switch (role) {
    case NameRole: return e.name;
    case IconRole: return QString(); // categories show as plain names
    case KeyRole:  return e.key;
    default:       return {};
    }
}

QVariantMap CategoriesListModel::get(int row) const
{
    const auto& t = table();
    if (row < 0 || row >= t.size()) return {};
    const Entry& e = t.at(row);
    QVariantMap m;
    m.insert(QStringLiteral("name"), e.name);
    m.insert(QStringLiteral("key"),  e.key);
    m.insert(QStringLiteral("icon"), QString());
    return m;
}

} // namespace mw
