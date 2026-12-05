#pragma once

#include <QAbstractListModel>
#include <QPointer>
#include <QtQml/qqmlregistration.h>

namespace mw {

// The first `limit` rows of another list model. A page that shows a few
// rows of a long list (Home's five latest jobs) or one page at a time (Find
// work) gives this to its Repeater, so delegates are built only for the rows
// on show: a Repeater over the whole list built thousands of hidden rows and
// froze the window. A limit of 0 or less shows every row.
//
// Row numbers are the source's, so a delegate's `index` still works with the
// source's get(). Raising the limit adds rows below the ones already built;
// a change in the source rebuilds the rows on show (most sources reset), and
// a data change in them passes through as one.
class FirstRowsModel : public QAbstractListModel
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QAbstractItemModel* source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(int limit READ limit WRITE setLimit NOTIFY limitChanged)
    // Rows on show: the smaller of the limit and the source's row count.
    Q_PROPERTY(int count READ count NOTIFY countChanged)

public:
    explicit FirstRowsModel(QObject* parent = nullptr);

    QAbstractItemModel* source() const { return m_source; }
    void setSource(QAbstractItemModel* source);
    int limit() const { return m_limit; }
    void setLimit(int limit);
    int count() const { return rowCount(); }

    int rowCount(const QModelIndex& parent = QModelIndex()) const override;
    QVariant data(const QModelIndex& index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

signals:
    void sourceChanged();
    void limitChanged();
    void countChanged();

private:
    int shownFor(int limit) const;
    void sourceChangedRows();

    QPointer<QAbstractItemModel> m_source;
    int m_limit = 0;
    bool m_resetting = false;
};

} // namespace mw
