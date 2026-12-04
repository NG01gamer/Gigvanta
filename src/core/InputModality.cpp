#include "core/InputModality.h"

#include <QCoreApplication>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QWindow>

namespace mw {

InputModality::InputModality(QObject* parent)
    : QObject(parent)
{
    if (QCoreApplication* app = QCoreApplication::instance())
        app->installEventFilter(this);
}

void InputModality::setKeyboard(bool keyboard)
{
    if (m_keyboard == keyboard) return;
    m_keyboard = keyboard;
    emit keyboardChanged();
}

bool InputModality::eventFilter(QObject* watched, QEvent* event)
{
    // Only events sent to a window: the same event is offered again to each
    // item it is delivered to.
    if (!watched->isWindowType()) return false;
    switch (event->type()) {
    case QEvent::KeyPress: {
        const int key = static_cast<QKeyEvent*>(event)->key();
        if (key != Qt::Key_Shift && key != Qt::Key_Control && key != Qt::Key_Alt && key != Qt::Key_Meta)
            setKeyboard(true);
        break;
    }
    case QEvent::MouseButtonPress:
    case QEvent::MouseButtonDblClick: {
        setKeyboard(false);
        const QPointF pos = static_cast<QMouseEvent*>(event)->scenePosition();
        if (pos != m_lastPress) {
            m_lastPress = pos;
            emit lastPressPositionChanged();
        }
        break;
    }
    case QEvent::TouchBegin:
        setKeyboard(false);
        break;
    default:
        break;
    }
    return false;
}

} // namespace mw
