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
    return m_shown;
}

QVariant FirstRowsModel::data(const QModelIndex& index, int role) const
{
    if (!m_source || !index.isValid() || index.row() >= m_shown) return {};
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
            m_shown = shownFor(m_limit);
            endResetModel();
            emit countChanged();
        });
        // Rows added or removed pass through as rows added or removed here,
        // so the rows that stay keep their delegates (an open comment thread
        // on Community); rows pushed past the limit leave, rows pulled up
        // into it join at the end.
        connect(m_source, &QAbstractItemModel::rowsInserted, this, &FirstRowsModel::sourceInserted);
        connect(m_source, &QAbstractItemModel::rowsRemoved, this, &FirstRowsModel::sourceRemoved);
        // Moves are rare (no source here moves rows): rebuild the rows on show.
        connect(m_source, &QAbstractItemModel::rowsMoved, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::layoutChanged, this, &FirstRowsModel::sourceChangedRows);
        connect(m_source, &QAbstractItemModel::dataChanged, this,
                [this](const QModelIndex& from, const QModelIndex& to, const QList<int>& roles) {
                    const int last = qMin(to.row(), rowCount() - 1);
                    if (from.row() <= last)
                        emit dataChanged(index(from.row()), index(last), roles);
                });
    }
    m_shown = shownFor(m_limit);
    endResetModel();
    emit sourceChanged();
    emit countChanged();
}

void FirstRowsModel::sourceChangedRows()
{
    if (m_resetting) return;
    beginResetModel();
    m_shown = shownFor(m_limit);
    endResetModel();
    emit countChanged();
}

void FirstRowsModel::fillTo(int target)
{
    if (m_shown < target) {
        beginInsertRows(QModelIndex(), m_shown, target - 1);
        m_shown = target;
        endInsertRows();
    }
}

void FirstRowsModel::sourceInserted(const QModelIndex& parent, int first, int last)
{
    if (m_resetting || parent.isValid()) return;
    const int before = m_shown;
    const int added = last - first + 1;
    const int target = shownFor(m_limit);
    if (first < m_shown) {
        // The rows from `first` on moved down by `added`; those now past the
        // limit leave first, then the new ones join at `first`.
        const int keepTo = qMax(first, target - added);
        if (keepTo < m_shown) {
            beginRemoveRows(QModelIndex(), keepTo, m_shown - 1);
            m_shown = keepTo;
            endRemoveRows();
        }
        const int joining = qMin(added, target - first);
        if (joining > 0) {
            beginInsertRows(QModelIndex(), first, first + joining - 1);
            m_shown += joining;
            endInsertRows();
        }
    }
    fillTo(target);
    if (m_shown != before) emit countChanged();
}

void FirstRowsModel::sourceRemoved(const QModelIndex& parent, int first, int last)
{
    if (m_resetting || parent.isValid()) return;
    const int before = m_shown;
    if (first < m_shown) {
        const int to = qMin(last, m_shown - 1);
        beginRemoveRows(QModelIndex(), first, to);
        m_shown -= to - first + 1;
        endRemoveRows();
    }
    fillTo(shownFor(m_limit));   // rows below move up into view
    if (m_shown != before) emit countChanged();
}

void FirstRowsModel::setLimit(int limit)
{
    if (m_limit == limit) return;
    const int before = m_shown;
    const int after = shownFor(limit);
    if (after > before) {
        beginInsertRows(QModelIndex(), before, after - 1);
        m_limit = limit;
        m_shown = after;
        endInsertRows();
    } else if (after < before) {
        beginRemoveRows(QModelIndex(), after, before - 1);
        m_limit = limit;
        m_shown = after;
        endRemoveRows();
    } else {
        m_limit = limit;
    }
    emit limitChanged();
    if (after != before) emit countChanged();
}

} // namespace mw
