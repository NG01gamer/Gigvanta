#include "models/FirstRowsModel.h"

namespace mw {

FirstRowsModel::FirstRowsModel(QObject* parent)
    : QAbstractListModel(parent)
{
}

int FirstRowsModel::shownFor(int limit) const
{
    const int all = m_source ? m_source->rowCount() : 0;
    return limit > 0 ? qMin(all, limit) : all;
}

int FirstRowsModel::rowCount(const QModelIndex& parent) const
{
    if (parent.isValid()) return 0;
    return shownFor(m_limit);
}

QVariant FirstRowsModel::data(const QModelIndex& index, int role) const
{
    if (!m_source || !index.isValid() || index.row() >= rowCount()) return {};
    return m_source->data(m_source->index(index.row(), 0), role);
}

QHash<int, QByteArray> FirstRowsModel::roleNames() const
{
    return m_source ? m_source->roleNames() : QHash<int, QByteArray>{};
}

void FirstRowsModel::setSource(QAbstractItemModel* source)
{
    if (m_source == source) return;
    beginResetModel();
    if (m_source) disconnect(m_source, nullptr, this, nullptr);
    m_source = source;
    if (m_source) {
        // A reset is announced before the source changes, so views let go of
        // the rows first.
        connect(m_source, &QAbstractItemModel::modelAboutToBeReset, this, [this] {
            m_resetting = true;
            beginResetModel();
        });
        connect(m_source, &QAbstractItemModel::modelReset, this, [this] {
            m_resetting = false;
            endResetModel();
            emit countChanged();
        });
        // Rows added, removed or moved anywhere can change which rows are the
        // first ones: rebuild those on show.
        connect(m_source, &QAbstractItemModel::rowsInserted, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::rowsRemoved, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::rowsMoved, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::layoutChanged, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::dataChanged, this,
                [this](const QModelIndex& from, const QModelIndex& to, const QList<int>& roles) {
                    const int last = qMin(to.row(), rowCount() - 1);
                    if (from.row() <= last)
                        emit dataChanged(index(from.row()), index(last), roles);
                });
    }
    endResetModel();
    emit sourceChanged();
    emit countChanged();
}

void FirstRowsModel::sourceChangedRows()
{
    if (m_resetting) return;
    beginResetModel();
    endResetModel();
    emit countChanged();
}

void FirstRowsModel::setLimit(int limit)
{
    if (m_limit == limit) return;
    const int before = rowCount();
    const int after = shownFor(limit);
    if (after > before) {
        beginInsertRows(QModelIndex(), before, after - 1);
        m_limit = limit;
        endInsertRows();
    } else if (after < before) {
        beginRemoveRows(QModelIndex(), after, before - 1);
        m_limit = limit;
        endRemoveRows();
    } else {
        m_limit = limit;
    }
    emit limitChanged();
    if (after != before) emit countChanged();
}

} // namespace mw
