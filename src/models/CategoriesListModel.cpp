#include "models/CategoriesListModel.h"

#include <QVariantMap>
#include <QVector>

namespace mw {

namespace {

struct Entry {
    QString name;
    QString icon;
    QString key;
};

static QString emoji(char32_t cp) { return QString::fromUcs4(&cp, 1); }

static const QVector<Entry>& table()
{
    static const QVector<Entry> kEntries = {
        { QStringLiteral("Tutoring"),            emoji(0x1F393), QStringLiteral("tutoring") },
        { QStringLiteral("Programming"),         emoji(0x1F4BB), QStringLiteral("programming") },
        { QStringLiteral("Graphic design"),      emoji(0x1F3A8), QStringLiteral("graphic-design") },
        { QStringLiteral("Pet sitting"),         emoji(0x1F415), QStringLiteral("pet-sitting") },
        { QStringLiteral("Gardening"),           emoji(0x1F331), QStringLiteral("gardening") },
        { QStringLiteral("Photography"),         emoji(0x1F4F7), QStringLiteral("photography") },
        { QStringLiteral("Event assistance"),    emoji(0x1F389), QStringLiteral("event-assistance") },
        { QStringLiteral("Retail assistance"),   emoji(0x1F6CD), QStringLiteral("retail-assistance") },
        { QStringLiteral("Social media management"), emoji(0x1F4F1), QStringLiteral("social-media") },
        { QStringLiteral("Freelancing"),         emoji(0x1F4BC), QStringLiteral("freelancing") },
        { QStringLiteral("Household assistance"),emoji(0x1F3E0), QStringLiteral("household-assistance") },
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
    case IconRole: return e.icon;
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
    m.insert(QStringLiteral("icon"), e.icon);
    return m;
}

} // namespace mw
