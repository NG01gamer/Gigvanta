#pragma once

#include <QObject>
#include <QPointF>

namespace mw {

// Which kind of input the person used last, like the web's :focus-visible.
// Focus rings show only while `keyboard` is true, so a control that keeps
// focus while the person goes on with the mouse doesn't stay ringed. Also
// remembers where the last mouse press landed (window coordinates), so a
// dialog opened by a click can hand focus back to the control clicked.
class InputModality : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool keyboard READ keyboard NOTIFY keyboardChanged)
    Q_PROPERTY(QPointF lastPressPosition READ lastPressPosition NOTIFY lastPressPositionChanged)

public:
    explicit InputModality(QObject* parent = nullptr);

    bool keyboard() const { return m_keyboard; }
    QPointF lastPressPosition() const { return m_lastPress; }

    // For tests and the smoke test.
    Q_INVOKABLE void setKeyboard(bool keyboard);

signals:
    void keyboardChanged();
    void lastPressPositionChanged();

protected:
    bool eventFilter(QObject* watched, QEvent* event) override;

private:
    bool m_keyboard = false;
    QPointF m_lastPress { -1, -1 };
};

} // namespace mw
