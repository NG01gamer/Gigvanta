#include <QGuiApplication>
#include <QStyleHints>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlProperty>
#include <QtQml/qqml.h>
#include <QQuickStyle>
#include <QDir>
#include <QFile>
#include <QStandardPaths>
#include <QLockFile>
#include <QLoggingCategory>
#include <QTimer>
#include <QFont>
#include <QFontDatabase>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <memory>
#include <functional>
#include <vector>

#include "controllers/LinkController.h"
#include "core/AppContext.h"
#include "core/LegacyData.h"
#include "database/Database.h"
#include "services/ApplicationsService.h"
#include "services/JobsService.h"
#include "services/PostsService.h"
#include "services/ReviewsService.h"
#include "services/SafetyService.h"
#include "core/Settings.h"
#include "models/JobsListModel.h"
#include "utils/Schedule.h"

#include <QAccessible>
#include <QHash>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>
#include <QMouseEvent>
#include <QKeyEvent>
#include <QLocale>
#include <QSqlQuery>
#include <QDate>
#include <QDateTime>
#include <QJsonDocument>
#include "utils/LocalOnlyNetwork.h"

namespace {

std::atomic<int> g_smokeWarnings{0};

// How far a text button's focus ring must sit outside its label: the ring's
// own 4px offset plus some air (Theme.focusRing * 2 + Theme.spacingXS).
constexpr qreal kTextButtonRingGap = 8;

void smokeMessageHandler(QtMsgType type, const QMessageLogContext&, const QString& msg)
{
    if (msg.contains(QLatin1String("XDG_RUNTIME_DIR"))) return;
    // The offscreen platform on Windows looks for Qt's own font folder, which
    // Qt no longer ships; the app bundles and loads its fonts itself.
    if (msg.contains(QLatin1String("QFontDatabase: Cannot find font directory"))) return;
    // The deployed-app check runs on a real Windows desktop whose screen can be
    // smaller than a size a step asks for; Windows then fits the window to it.
    if (msg.contains(QLatin1String("QWindowsWindow::setGeometry: Unable to set geometry"))) return;
    if (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg) {
        ++g_smokeWarnings;
        fprintf(stderr, "SMOKE WARNING: %s\n", qPrintable(msg));
    }
}

void smokeFail(const char* what)
{
    ++g_smokeWarnings;
    fprintf(stderr, "SMOKE WARNING: %s\n", what);
}

int smokeScalar(const QString& sql)
{
    QSqlQuery q = mw::Database::prepared(sql);
    return (q.exec() && q.next()) ? q.value(0).toInt() : 0;
}

// The one live object with this objectName (pages being replaced are gone
// by the time a step runs, as steps are 400 ms apart).
QObject* smokeFind(QObject* root, const char* name)
{
    const auto all = root->findChildren<QObject*>(QString::fromLatin1(name));
    return all.isEmpty() ? nullptr : all.constLast();
}

// Visual items with this objectName, including list delegates (which aren't
// QObject children of the window).
QList<QObject*> smokeItems(QObject* root, const char* name)
{
    QList<QObject*> out;
    auto* window = qobject_cast<QQuickWindow*>(root);
    if (!window) return out;
    std::function<void(QQuickItem*)> walk = [&](QQuickItem* item) {
        if (!name || item->objectName() == QLatin1String(name)) out << item;
        for (QQuickItem* child : item->childItems()) walk(child);
    };
    walk(window->contentItem());
    return out;
}

// A real left click at the centre of a visual item, delivered through the
// window like the mouse would, so pointer handlers under it see it too.
void smokeClick(QObject* root, QObject* target)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    auto* item = qobject_cast<QQuickItem*>(target);
    if (!window || !item) { smokeFail("smokeClick: no window or item"); return; }
    const QPointF pos = item->mapToScene(QPointF(item->width() / 2, item->height() / 2));
    const QPointF global = window->mapToGlobal(pos);
    QMouseEvent press(QEvent::MouseButtonPress, pos, global, Qt::LeftButton, Qt::LeftButton, Qt::NoModifier);
    QCoreApplication::sendEvent(window, &press);
    QMouseEvent release(QEvent::MouseButtonRelease, pos, global, Qt::LeftButton, Qt::NoButton, Qt::NoModifier);
    QCoreApplication::sendEvent(window, &release);
}

// A key press and release sent to the window, as from the keyboard.
// Sends a key to the window, or straight to `target` when given. Windows and
// macOS test machines may never activate the window, and an inactive window
// drops keys before they reach the focused field.
void smokeKey(QObject* root, int key, QQuickItem* target = nullptr)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    if (!window) { smokeFail("smokeKey: no window"); return; }
    QObject* receiver = target ? static_cast<QObject*>(target) : window;
    QKeyEvent press(QEvent::KeyPress, key, Qt::NoModifier);
    QCoreApplication::sendEvent(receiver, &press);
    QKeyEvent release(QEvent::KeyRelease, key, Qt::NoModifier);
    QCoreApplication::sendEvent(receiver, &release);
}

// Types `text` into a text field one key at a time, as a person would, so
// its validator gets to refuse keys.
void smokeType(QQuickItem* input, const QString& text)
{
    for (const QChar c : text) {
        QKeyEvent press(QEvent::KeyPress, c.unicode(), Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(input, &press);
        QKeyEvent release(QEvent::KeyRelease, c.unicode(), Qt::NoModifier, QString(c));
        QCoreApplication::sendEvent(input, &release);
    }
}

// `n` as this system's locale writes it, with its digit groups (1500 is
// "1,500" in English and in C, "1 500" in Czech): what an IntValidator lets
// a person type.
QString smokeGrouped(int n)
{
    QLocale locale;
    locale.setNumberOptions({});
    return locale.toString(n);
}

// Visual items with this objectName on the current page only (the page
// being replaced can linger while it fades out).
QList<QObject*> smokePageItems(QObject* root, const char* name)
{
    auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "contentStack"));
    auto* page = stack ? stack->property("currentItem").value<QQuickItem*>() : nullptr;
    QList<QObject*> out;
    for (QObject* o : smokeItems(root, name))
        if (auto* item = qobject_cast<QQuickItem*>(o); item && page && page->isAncestorOf(item) && item->isVisible())
            out << item;
    return out;
}

// The control with keyboard focus when it is on the current page and can
// take Tab focus; null when focus dropped to nowhere or left the page.
QQuickItem* smokeFocusedInPage(QObject* root)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    QQuickItem* focused = window ? window->activeFocusItem() : nullptr;
    auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "contentStack"));
    auto* page = stack ? stack->property("currentItem").value<QQuickItem*>() : nullptr;
    if (!focused || !page || focused == page || !page->isAncestorOf(focused)
        || !focused->activeFocusOnTab() || !focused->isVisible() || !focused->isEnabled())
        return nullptr;
    return focused;
}

// Presses a "Show more" button from the keyboard and remembers the rows
// (objectName `rowName`) built before it.
void smokeShowMoreFromKeyboard(QObject* root, QObject* button, const char* rowName,
                               QList<QPointer<QObject>>& before)
{
    before.clear();
    for (QObject* row : smokePageItems(root, rowName)) before << row;
    auto* more = qobject_cast<QQuickItem*>(button);
    if (!more) { smokeFail("smokeShowMoreFromKeyboard: no button"); return; }
    mw::AppContext::instance()->input()->setKeyboard(true);
    more->forceActiveFocus(Qt::TabFocusReason);
    smokeKey(root, Qt::Key_Space, more);
}

// Whether keyboard focus is on a Tab stop (so its focus ring shows) inside
// a row that "Show more" just built.
bool smokeFocusInNewRow(QObject* root, const char* rowName, const QList<QPointer<QObject>>& before)
{
    QQuickItem* focused = smokeFocusedInPage(root);
    if (!focused) return false;
    for (QObject* o : smokePageItems(root, rowName)) {
        auto* row = qobject_cast<QQuickItem*>(o);
        if (row && (row == focused || row->isAncestorOf(focused)))
            return !before.contains(QPointer<QObject>(row));
    }
    return false;
}

// Regression: icon-only buttons (a job's star, a post's menu, like and
// comment, the search field's clear, Report and Block in Messages) had no
// tooltip, so only a screen reader could tell what they do. Every icon-only
// button, shown or hidden, names itself in a tooltip that starts with its
// accessible name's words (the bell's name adds the unread count).
void smokeCheckIconTips(QObject* root, const QString& where)
{
    for (QObject* o : smokeItems(root, nullptr)) {
        if (!o->property("toolTipItem").isValid() || !o->property("badgeCount").isValid()) continue;
        const QString tip = o->property("toolTip").toString();
        const QString name = o->property("accessibleName").toString();
        if (tip.isEmpty() || name.isEmpty() || !name.startsWith(tip))
            smokeFail(qPrintable(QStringLiteral("%1: the icon button \"%2\" (%3) has no matching tooltip (\"%4\")")
                                     .arg(where, name, o->property("icon").toString(), tip)));
    }
}

// Regression: focus rings hugged bare-text buttons and links, and ran over
// the like count next to a post's heart. A ring must not reach into a text
// beside its control in the same row.
void smokeCheckFocusRings(QObject* root, const QString& where)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    if (!window) return;
    std::function<void(QQuickItem*)> walk = [&](QQuickItem* item) {
        // A ring is hidden until its control has focus; check it anyway.
        const bool ring = QByteArray(item->metaObject()->className()).startsWith("FocusRing");
        if (!item->isVisible() && !ring) return;
        auto* target = ring ? qvariant_cast<QQuickItem*>(item->property("target")) : nullptr;
        if (target && target->isVisible()) {
            QQuickItem* row = target->parentItem();
            if (row && (row->inherits("QQuickRow") || row->inherits("QQuickRowLayout"))) {
                const QRectF ringRect = item->mapRectToItem(row, QRectF(0, 0, item->width(), item->height()));
                for (QQuickItem* sibling : row->childItems()) {
                    const bool isText = sibling->inherits("QQuickText")
                        || QByteArray(sibling->metaObject()->className()).startsWith("TextButton");
                    if (sibling == target || !sibling->isVisible() || !isText
                        || sibling->property("text").toString().isEmpty())
                        continue;
                    const QRectF text(sibling->x(), sibling->y(), sibling->width(), sibling->height());
                    if (ringRect.intersects(text)) {
                        smokeFail(qPrintable(QStringLiteral("%1: a focus ring covers the text \"%2\"")
                                                 .arg(where, sibling->property("text").toString())));
                        break;
                    }
                }
            }
            // Regression: Job details' Back link was grey while every other
            // Back link uses the accent colour.
            if (QByteArray(target->metaObject()->className()).startsWith("TextButton")
                && target->property("text").toString() == QLatin1String("Back")
                && target->property("muted").toBool())
                smokeFail(qPrintable(QStringLiteral("%1: the Back link is muted").arg(where)));
            if (QByteArray(target->metaObject()->className()).startsWith("TextButton")
                && item->x() > -kTextButtonRingGap)
                smokeFail(qPrintable(QStringLiteral("%1: the focus ring hugs the text button \"%2\"")
                                         .arg(where, target->property("text").toString())));
        }
        for (QQuickItem* child : item->childItems()) walk(child);
    };
    walk(window->contentItem());
}

// Regression: screen readers heard "heading" with no text, unnamed text
// fields (the placeholder became the description), buttons drawn disabled
// but exposed as enabled, and a list of identical names ("Delete",
// "Accept", "Like") for controls on different rows. On the screen shown:
// every heading and every control Tab reaches has an accessible name, no
// two buttons on the page share one, and an item's real enabled state is
// the one drawn.
void smokeCheckAccessibility(QObject* root, const QString& where)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    if (!window) return;
    QHash<QString, int> buttonNames;
    auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "contentStack"));
    auto* page = stack ? stack->property("currentItem").value<QQuickItem*>() : nullptr;
    std::function<void(QQuickItem*)> walk = [&](QQuickItem* item) {
        if (!item->isVisible()) return;
        const QByteArray cls(item->metaObject()->className());
        // A component of ours that declares its own `enabled` (MouseArea's
        // is Qt's own and does disable it).
        const QVariant enabled = item->property("enabled");
        if (cls.contains("_QML") && !item->inherits("QQuickMouseArea") && enabled.isValid()
            && enabled.toBool() != item->isEnabled())
            smokeFail(qPrintable(QStringLiteral("%1: %2 \"%3\" shadows Item.enabled, so it is exposed as enabled while drawn disabled")
                                     .arg(where, QString::fromLatin1(cls), item->property("text").toString())));
        if (QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(item)) {
            const QString name = a11y->text(QAccessible::Name).trimmed();
            const QAccessible::Role role = a11y->role();
            const bool control = item->activeFocusOnTab() && item->isEnabled();
            // A text field reads what our component says (label, hint or
            // error), not what Qt put there when accessibility came on (its
            // placeholder: an example like "2008" read as if typed).
            if (role == QAccessible::EditableText) {
                QObject* owner = item;
                while (owner && !owner->property("accessibleDescription").isValid()) owner = owner->parent();
                if (owner && a11y->text(QAccessible::Description) != owner->property("accessibleDescription").toString())
                    smokeFail(qPrintable(QStringLiteral("%1: the field \"%2\" is described to screen readers as \"%3\", not \"%4\"")
                                             .arg(where, name, a11y->text(QAccessible::Description),
                                                  owner->property("accessibleDescription").toString())));
            }
            // Qt names no password field; its label leads the description.
            const bool password = role == QAccessible::EditableText && a11y->state().passwordEdit
                                  && !a11y->text(QAccessible::Description).trimmed().isEmpty();
            if (name.isEmpty() && !password && (role == QAccessible::Heading || role == QAccessible::EditableText
                                                || role == QAccessible::ComboBox || control))
                smokeFail(qPrintable(QStringLiteral("%1: a %2 (%3 %4) has no accessible name")
                                         .arg(where, role == QAccessible::Heading ? QStringLiteral("heading")
                                                                                  : QStringLiteral("control"),
                                              QString::fromLatin1(cls), item->objectName())));
            // Links with one name go to one place; buttons act on their row.
            // Two posts alike in every word can't be told apart by anyone.
            if (control && !name.isEmpty() && role == QAccessible::Button && page && page->isAncestorOf(item)) {
                QString key = name;
                for (QQuickItem* p = item->parentItem(); p; p = p->parentItem())
                    if (p->objectName() == QLatin1String("postCard")) { key += QLatin1Char('#') + p->property("postId").toString(); break; }
                ++buttonNames[key];
            }
        }
        for (QQuickItem* child : item->childItems()) walk(child);
    };
    walk(window->contentItem());
    for (auto it = buttonNames.cbegin(); it != buttonNames.cend(); ++it)
        if (it.value() > 1)
            smokeFail(qPrintable(QStringLiteral("%1: %2 buttons are all called \"%3\"").arg(where).arg(it.value())
                                     .arg(it.key().section(QLatin1Char('#'), 0, 0))));
}

// The messages of the toasts on screen.
QStringList smokeToasts(QObject* root)
{
    QStringList out;
    for (QObject* o : smokeItems(root, nullptr))
        if (o->property("rowMessage").isValid()) out << o->property("rowMessage").toString();
    return out;
}

// What the screen-reader-only announcer last said, while it says it.
QString smokeAnnounced(QObject* root)
{
    auto* region = qobject_cast<QQuickItem*>(smokeFind(root, "liveRegion"));
    QAccessibleInterface* a11y = region ? QAccessible::queryAccessibleInterface(region) : nullptr;
    if (!region || !region->isVisible() || !a11y || a11y->role() != QAccessible::AlertMessage) return {};
    return a11y->text(QAccessible::Name);
}

// Whether the one live item with this objectName is disabled, and exposed
// as disabled. Qt before 6.5 doesn't report a Qt Quick item's disabled state
// to screen readers at all; there only the item itself is checked.
bool smokeExposedDisabled(QObject* root, const char* name)
{
    const auto items = smokeItems(root, name);
    auto* item = items.isEmpty() ? nullptr : qobject_cast<QQuickItem*>(items.constLast());
    if (!item || item->isEnabled() || item->hasActiveFocus()) return false;
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(item);
    return a11y && a11y->state().disabled && !a11y->state().focused;
#else
    return true;
#endif
}

// A popup menu is heard as a named menu opening, not an unnamed dialog.
void smokeCheckPopupMenu(QObject* popup, const QString& where)
{
    auto* content = popup ? popup->property("contentItem").value<QQuickItem*>() : nullptr;
    QAccessibleInterface* a11y = content && content->parentItem()
                                 ? QAccessible::queryAccessibleInterface(content->parentItem()) : nullptr;
    // Qt 6.4 keeps a popup's role at Dialog whatever it is given (as for the
    // account menu); the name is what counts there.
#if QT_VERSION < QT_VERSION_CHECK(6, 8, 0)
    const bool menuRole = a11y && (a11y->role() == QAccessible::PopupMenu || a11y->role() == QAccessible::Dialog);
#else
    const bool menuRole = a11y && a11y->role() == QAccessible::PopupMenu;
#endif
    if (!menuRole || a11y->text(QAccessible::Name).trimmed().isEmpty())
        smokeFail(qPrintable(QStringLiteral("%1: the menu opens as role %2 named \"%3\", not a named popup menu")
                                 .arg(where).arg(a11y ? int(a11y->role()) : -1)
                                 .arg(a11y ? a11y->text(QAccessible::Name) : QString())));
}

// The accessible interface of the one live item with this objectName.
QAccessibleInterface* smokeA11y(QObject* root, const char* name)
{
    const auto items = smokeItems(root, name);
    return items.isEmpty() ? nullptr : QAccessible::queryAccessibleInterface(items.constLast());
}

// Regression: on Qt 6.4 a layout could keep the sizes from its first pass
// (a wrapped text laid out at zero width, many lines tall), leaving a gap
// and pushing the last section past the end of the page, or keep a title in
// place when a marker appeared before it, drawing one on the other. Every
// visible item in a layout must lie within that layout, and the items of a
// row must not overlap.
void smokeCheckLayouts(QObject* root, const QString& where)
{
    auto* window = qobject_cast<QQuickWindow*>(root);
    if (!window) return;
    // Names an item well enough to find it: its QML file, its objectName,
    // the start of its text (or of the first text in it) and where it sits.
    auto describe = [](QQuickItem* it) {
        QString name = it->objectName();
        if (QQmlContext* ctx = qmlContext(it)) {
            const QString file = ctx->baseUrl().fileName();
            if (!file.isEmpty()) name += (name.isEmpty() ? QString() : QStringLiteral(" ")) + file;
        }
        if (name.isEmpty()) name = QString::fromLatin1(it->metaObject()->className());
        QString text = it->inherits("QQuickText") ? it->property("text").toString() : QString();
        for (QQuickItem* c : it->findChildren<QQuickItem*>()) {
            if (!text.isEmpty()) break;
            if (c->inherits("QQuickText")) text = c->property("text").toString();
        }
        if (!text.isEmpty()) name += QStringLiteral(" \"%1\"").arg(text.left(30));
        return QStringLiteral("%1 [x %2, w %3]").arg(name).arg(it->x()).arg(it->width());
    };
    std::function<void(QQuickItem*)> walk = [&](QQuickItem* item) {
        if (!item->isVisible()) return;
        // Regression: a long word (a pasted link) in a bio or a job
        // description ran out of its column, over the Details column and
        // off the window, as word wrapping can't break inside a word.
        if (item->inherits("QQuickText") && item->property("wrapMode").toInt() != 0 && item->width() > 0
            && item->property("contentWidth").toReal() > item->width() + 1) {
            smokeFail(qPrintable(QStringLiteral("%1: wrapped text runs out of its box: \"%2\"")
                                     .arg(where, item->property("text").toString().left(40))));
        }
        // Regression: with display scaling (QT_SCALE_FACTOR=2), an Icon in a
        // RowLayout or ColumnLayout took its size from its high-resolution
        // image and was drawn twice as big as the same icon elsewhere. An
        // Icon is `size` px square at every scale.
        if (item->inherits("QQuickImage") && item->property("strokeWidth").isValid()
            && item->property("size").isValid()) {
            const qreal size = item->property("size").toReal();
            if (qAbs(item->width() - size) > 0.5 || qAbs(item->height() - size) > 0.5) {
                QString file;
                if (QQmlContext* ctx = qmlContext(item->parentItem() ? item->parentItem() : item))
                    file = ctx->baseUrl().fileName();
                smokeFail(qPrintable(QStringLiteral("%1: the icon \"%2\" in %3 is %4x%5 instead of %6 px")
                                         .arg(where, item->property("name").toString(), file)
                                         .arg(item->width()).arg(item->height()).arg(size)));
            }
        }
        if (item->inherits("QQuickRow") || item->inherits("QQuickRowLayout")) {
            QList<QQuickItem*> cells;
            for (QQuickItem* child : item->childItems())
                if (child->isVisible() && child->width() > 0 && child->height() > 0) cells << child;
            std::sort(cells.begin(), cells.end(), [](QQuickItem* a, QQuickItem* b) { return a->x() < b->x(); });
            for (int i = 1; i < cells.size(); ++i) {
                if (cells[i]->x() < cells[i - 1]->x() + cells[i - 1]->width() - 1.5) {
                    smokeFail(qPrintable(QStringLiteral("%1: %2 overlaps %3 in a row (row in %4, width %5)")
                                             .arg(where, describe(cells[i]), describe(cells[i - 1]),
                                                  describe(item)).arg(item->width())));
                    return;
                }
            }
        }
        // Regression: a long name, job title or address (each within its
        // limit) wasn't cut short or wrapped, so it ran out of its row or
        // column: under a status badge or the pay figure, across the next
        // column or off the window. A layout or a line of parts (Flow) must
        // hold its items across as well as down. (A list that bleeds out the
        // same on both sides, for its hover tint, is meant to, and so is one
        // given a negative Layout.rightMargin on purpose: a dialog's scrolling
        // area reaches into the card's padding for its scroll bar.)
        if ((item->inherits("QQuickLayout") || item->inherits("QQuickFlow")) && item->width() > 0) {
            for (QQuickItem* child : item->childItems()) {
                if (!child->isVisible() || child->width() <= 0 || child->height() <= 0) continue;
                qreal bleed = qMax<qreal>(0, -child->x());
                if (child->x() + child->width() > item->width() + bleed + 1.5 && item->inherits("QQuickLayout")) {
                    const QQmlProperty rightMargin(child, QStringLiteral("Layout.rightMargin"), qmlContext(child));
                    if (rightMargin.isValid()) bleed = qMax(bleed, -rightMargin.read().toReal());
                }
                if (child->x() + child->width() > item->width() + bleed + 1.5) {
                    smokeFail(qPrintable(QStringLiteral("%1: %2 runs out of its %3 (width %4)")
                                             .arg(where, describe(child), describe(item)).arg(item->width())));
                    return;
                }
            }
        }
        // The same for a row of texts placed in a plain item (a review's
        // name and stars, with the date on the right).
        if (item->inherits("QQuickRow") && item->parentItem()
            && QString::fromLatin1(item->parentItem()->metaObject()->className()) == QLatin1String("QQuickItem")
            && item->parentItem()->width() > 0
            && item->x() + item->width() > item->parentItem()->width() + 1.5) {
            smokeFail(qPrintable(QStringLiteral("%1: %2 runs out of its %3 (width %4)")
                                     .arg(where, describe(item), describe(item->parentItem()))
                                     .arg(item->parentItem()->width())));
            return;
        }
        if (item->inherits("QQuickLayout")) {
            for (QQuickItem* child : item->childItems()) {
                if (!child->isVisible() || child->height() <= 0) continue;
                if (child->y() + child->height() > item->height() + 1.5) {
                    smokeFail(qPrintable(QStringLiteral("%1: %2 sticks out of its layout (%3 + %4 > %5)")
                                             .arg(where, QString::fromLatin1(child->metaObject()->className()))
                                             .arg(child->y()).arg(child->height()).arg(item->height())));
                    return;
                }
            }
        }
        for (QQuickItem* child : item->childItems()) walk(child);
    };
    walk(window->contentItem());
}

// Signs in as each role and visits every page, then exits with 0 only if no
// Qt/QML warning was raised. Used by CI against the deployed build. Between
// the page visits it also drives a few flows that once crashed or left a
// stale screen (see the steps marked "Regression").
void runSmokeTest(QObject* root)
{
    qInstallMessageHandler(smokeMessageHandler);
    auto* auth = mw::AppContext::instance()->auth();

    const QStringList workerPages = { "home", "find", "jobDetail:1", "applications",
                                      "saved", "messages:1", "profile", "settings",
                                      "feed", "user:3", "user:1", "notifications" };
    const QStringList employerPages = { "home", "post", "myJobs", "editJob:1", "profile", "messages", "find", "feed",
                                        "user:1", "notifications" };

    auto steps = std::make_shared<std::vector<std::function<void()>>>();
    // Regression: a new worker's own Profile (no bio, skills, experience or
    // reviews) opened with a gap above Reviews and "No reviews yet" out of
    // reach below the end of the page.
    steps->push_back([root, auth] {
        qobject_cast<QQuickWindow*>(root)->resize(1440, 900);   // two columns, as reported
        auth->registerUser(QStringLiteral("Smoke Worker"), QStringLiteral("smoke.worker@example.com"),
                           QStringLiteral("smoke-password-1"), QStringLiteral("worker"), 2008);
        // Regression: the second click of a double-click on "Create account"
        // landed on Home, which had just replaced the form, and opened Find
        // work filtered to the category under the pointer.
        // The second click comes once Home has faded in.
        QTimer::singleShot(250, root, [root] {
            const auto rows = smokeItems(root, "homeCategoryRow");
            if (rows.isEmpty()) smokeFail("Home: no category rows right after signing up");
            else smokeClick(root, rows.constFirst());
        });
    });
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        if (root->property("currentTarget").toString() != QLatin1String("home")
            || !jobs->property("category").toString().isEmpty())
            smokeFail("Register: a second click right after signing up went through to Home");
        jobs->setProperty("category", QString());
    });
    // Regression: Home's category list kept a search left in Find work, so
    // "Pet sitting, 4 open jobs" opened as "0 open jobs".
    steps->push_back([root] {
        mw::AppContext::instance()->allJobs()->setProperty("searchTerm", QStringLiteral("no such job"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        const auto rows = smokePageItems(root, "homeCategoryRow");
        if (rows.isEmpty()) { smokeFail("Home: no category rows"); return; }
        QMetaObject::invokeMethod(rows.constFirst(), "activate");
        if (!jobs->property("searchTerm").toString().isEmpty()
            || jobs->property("category").toString() != rows.constFirst()->property("name").toString())
            smokeFail("Home: a category opened Find work with an old search still applied");
        jobs->setProperty("category", QString());
    });
    // Regression: a name starting with an emoji showed half of it as the
    // first initial on every avatar.
    steps->push_back([root] {
        QQmlComponent component(qmlEngine(root));
        component.setData(QByteArrayLiteral("import MicroWork\nAvatar { name: \"\xF0\x9F\x98\x80 Eva Nov\xC3\xA1kov\xC3\xA1\" }"),
                          QUrl());
        std::unique_ptr<QObject> avatar(component.create());
        QObject* initials = avatar ? avatar->findChild<QObject*>(QStringLiteral("avatarInitials")) : nullptr;
        if (!initials) { smokeFail("Avatar: couldn't make one"); return; }
        if (initials->property("text").toString() != QLatin1String("EN"))
            smokeFail(qPrintable(QStringLiteral("Avatar: initials for an emoji name are \"%1\"")
                                     .arg(initials->property("text").toString())));
        avatar->setProperty("size", 24);
        if (initials->property("text").toString() != QLatin1String("E"))
            smokeFail("Avatar: a small avatar doesn't show one whole initial");
    });
    // It only showed after Home had settled and Profile had finished
    // opening, so wait as a person would.
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        if (!mw::AppContext::instance()->session()->loggedIn()) smokeFail("Register: the new worker isn't signed in");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("profile")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] { smokeCheckLayouts(root, QStringLiteral("new worker's profile")); });

    // Cloudflare's bot check, passed in the browser when the server asks for
    // it (steps below): no browser opens here and no server is asked: the
    // check is started on its own, with a browser that "opens".
    auto humanCheck = std::make_shared<QString>();
    auto visibleItem = [](QObject* root, const char* name) -> QQuickItem* {
        for (QObject* o : smokeItems(root, name))
            if (auto* item = qobject_cast<QQuickItem*>(o); item && item->isVisible()) return item;
        return nullptr;
    };
    auto startHumanCheck = [humanCheck] {
        auto* online = mw::AppContext::instance()->online();
        // A website to send the browser to (an offline build has none).
        if (online->websiteUrl().isEmpty()) qputenv("MW_WEBSITE_URL", "https://example.invalid/");
        online->setHumanCheckOpener([](const QUrl&) { return true; });
        *humanCheck = QStringLiteral("waiting");
        online->checkHuman([humanCheck](const QString& token, const QString& problem) {
            *humanCheck = token.isEmpty() ? problem : QStringLiteral("passed");
        });
    };
    auto endHumanChecks = [] {
        mw::AppContext::instance()->online()->setHumanCheckOpener({});
        if (qgetenv("MW_WEBSITE_URL") == "https://example.invalid/") qunsetenv("MW_WEBSITE_URL");
    };

    // Regression: an account had no way to change its password or email,
    // download its data or be deleted. Settings has them for an account of
    // its own (not for the demo accounts), each asking for the password.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("settings"))); });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    // The email choices live on the website; Settings links to them for an
    // online account only (the smoke run has none, so the rule is asked for
    // each kind of account).
    steps->push_back([root] {
        QObject* row = smokeFind(root, "emailsRow");
        QObject* button = smokeFind(root, "emailsButton");
        const QString expected = mw::AppContext::instance()->online()->websitePage(QStringLiteral("settings/emails"));
        if (!row || !button) { smokeFail("Settings: no Emails row for online accounts"); return; }
        QVariant online, local, demo, noAddress;
        QMetaObject::invokeMethod(row, "shownFor", Q_RETURN_ARG(QVariant, online), Q_ARG(QVariant, QStringLiteral("online")), Q_ARG(QVariant, expected));
        QMetaObject::invokeMethod(row, "shownFor", Q_RETURN_ARG(QVariant, local), Q_ARG(QVariant, QStringLiteral("local")), Q_ARG(QVariant, expected));
        QMetaObject::invokeMethod(row, "shownFor", Q_RETURN_ARG(QVariant, demo), Q_ARG(QVariant, QStringLiteral("demo")), Q_ARG(QVariant, expected));
        QMetaObject::invokeMethod(row, "shownFor", Q_RETURN_ARG(QVariant, noAddress), Q_ARG(QVariant, QStringLiteral("online")), Q_ARG(QVariant, QString()));
        if (row->property("visible").toBool() || row->property("page").toString() != expected
            || (!expected.isEmpty() && !expected.endsWith(QLatin1String("#/settings/emails")))
            || online.toBool() != !expected.isEmpty() || local.toBool() || demo.toBool() || noAddress.toBool()
            || button->property("text").toString() != QLatin1String("Choose emails on gigvanta.eu"))
            smokeFail("Settings: the Emails row shows for the wrong accounts or opens the wrong page");
    });
    for (const char* mode : { "password", "email", "delete" }) {
        steps->push_back([root, mode] {
            const char* button = qstrcmp(mode, "password") == 0 ? "changePasswordButton"
                               : qstrcmp(mode, "email") == 0 ? "changeEmailButton" : "deleteAccountButton";
            const auto buttons = smokePageItems(root, button);
            if (buttons.isEmpty() || !buttons.first()->property("visible").toBool()) {
                smokeFail(qPrintable(QStringLiteral("Settings: no visible %1 for an account of its own").arg(button)));
                return;
            }
            QMetaObject::invokeMethod(buttons.first(), "clicked");
        });
        for (int i = 0; i < 3; ++i) steps->push_back([] {});
        steps->push_back([root, mode, startHumanCheck] {
            QObject* dialog = smokeFind(root, "accountDialog");
            if (!dialog || !dialog->property("opened").toBool() || dialog->property("mode").toString() != QLatin1String(mode)) {
                smokeFail(qPrintable(QStringLiteral("Settings: the %1 dialog didn't open").arg(QLatin1String(mode))));
                return;
            }
            if (dialog->property("confirmEnabled").toBool())
                smokeFail("Settings: an account dialog can be confirmed before its password is typed");
            smokeCheckLayouts(root, QStringLiteral("account dialog (%1)").arg(QLatin1String(mode)));
            // Only employers send ID documents for verification, so only
            // they are told when those are deleted.
            if (qstrcmp(mode, "delete") == 0) {
                QVariant worker, employer;
                QMetaObject::invokeMethod(dialog, "deleteText", Q_RETURN_ARG(QVariant, worker),
                                          Q_ARG(QVariant, true), Q_ARG(QVariant, QStringLiteral("worker")));
                QMetaObject::invokeMethod(dialog, "deleteText", Q_RETURN_ARG(QVariant, employer),
                                          Q_ARG(QVariant, true), Q_ARG(QVariant, QStringLiteral("employer")));
                if (worker.toString().isEmpty() || worker.toString().contains(QStringLiteral("ID documents"))
                    || !employer.toString().contains(QStringLiteral("ID documents you sent for verification")))
                    smokeFail("Delete account: ID documents are mentioned to workers, or not to employers");
            }
            if (qstrcmp(mode, "password") != 0) { QMetaObject::invokeMethod(dialog, "close"); return; }
            dialog->setProperty("_waiting", true);   // as if "Change password" had been pressed
            startHumanCheck();
        });
        if (qstrcmp(mode, "password") == 0) {
            for (int i = 0; i < 2; ++i) steps->push_back([] {});
            // Regression: closing the dialog (Cancel, Escape) while the bot
            // check waited left it waiting, unseen, for 5 minutes; passing it
            // in the browser then still changed the password.
            steps->push_back([root, visibleItem] {
                if (!visibleItem(root, "accountHumanCheck"))
                    smokeFail("Settings: no notice in the account dialog while the bot check waits");
                if (QObject* dialog = smokeFind(root, "accountDialog")) QMetaObject::invokeMethod(dialog, "close");
            });
            for (int i = 0; i < 2; ++i) steps->push_back([] {});
            steps->push_back([root, humanCheck, endHumanChecks] {
                if (mw::AppContext::instance()->online()->humanCheckPending() || *humanCheck != QLatin1String("cancelled"))
                    smokeFail(qPrintable(QStringLiteral("Settings: closing the account dialog didn't end the bot check (%1)")
                                             .arg(*humanCheck)));
                QObject* dialog = smokeFind(root, "accountDialog");
                if (dialog && dialog->property("_waiting").toBool())
                    smokeFail("Settings: the closed account dialog still waits for its answer");
                endHumanChecks();
            });
        }
        for (int i = 0; i < 2; ++i) steps->push_back([] {});
    }

    // Regression: with every conversation hidden by a block, the inbox said
    // "No conversations yet", as if there had never been one.
    auto blockedId = std::make_shared<int>(0);
    steps->push_back([root, blockedId] {
        *blockedId = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer2@demo.cz'"));
        mw::AppContext::instance()->safety()->block(*blockedId);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("messages")));
    });
    steps->push_back([root, blockedId] {
        QObject* empty = smokeFind(root, "inboxEmptyText");
        if (!empty || !empty->property("text").toString().contains(QLatin1String("blocked")))
            smokeFail("Messages: an inbox emptied by a block doesn't say conversations are hidden");
        mw::AppContext::instance()->safety()->unblock(*blockedId);
    });

    // Regression: a new employer's first published job landed on My jobs
    // with the group's chevron drawn over the "O" of "Open".
    steps->push_back([auth] { auth->logout(); });
    steps->push_back([auth] {
        auth->registerUser(QStringLiteral("Smoke Bakery"), QStringLiteral("smoke.bakery@example.com"),
                           QStringLiteral("smoke-password-1"), QStringLiteral("employer"));
    });
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    steps->push_back([] {
        mw::AppContext::instance()->jobs()->createJob({
            { QStringLiteral("title"), QStringLiteral("Bread delivery") },
            { QStringLiteral("description"), QStringLiteral("Deliver fresh bread to three cafés on Saturday morning.") },
            { QStringLiteral("category"), QStringLiteral("Retail assistance") },
            { QStringLiteral("location"), QStringLiteral("Praha 2") },
            { QStringLiteral("paymentType"), QStringLiteral("hourly") },
            { QStringLiteral("payment"), 200 },
            { QStringLiteral("duration"), QStringLiteral("Saturday 7-10") },
            { QStringLiteral("durationKind"), QStringLiteral("hours") },
            { QStringLiteral("experienceLevel"), QStringLiteral("none") },
            { QStringLiteral("status"), QStringLiteral("open") },
        });
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        if (root->property("currentTarget").toString() != QLatin1String("myJobs"))
            smokeFail("Post a job: publishing didn't open My jobs");
        smokeCheckLayouts(root, QStringLiteral("new employer's My jobs"));
    });
    // Regression: signing out of an online account with changes not yet
    // sent (offline) gave no warning, and they could then only be sent by
    // signing in again on this computer, online. Sign out warns first; it
    // stays signed in unless "Sign out anyway" is chosen.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "warnBeforeSignOut");
        QObject* dialog = smokeFind(root, "signOutDialog");
        if (!dialog || !dialog->property("visible").toBool()) { smokeFail("Sign out: the unsent-changes warning didn't open"); return; }
        if (dialog->property("confirmText").toString() != QLatin1String("Sign out anyway")
            || dialog->property("cancelText").toString() != QLatin1String("Stay signed in")
            || !dialog->property("body").toString().contains(QLatin1String("next time you sign in")))
            smokeFail("Sign out: the unsent-changes warning doesn't say what happens to the changes");
        QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        if (!mw::AppContext::instance()->session()->loggedIn())
            smokeFail("Sign out: \"Stay signed in\" signed out");
        QMetaObject::invokeMethod(root, "warnBeforeSignOut");
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "signOutDialog");
        if (!dialog || !dialog->property("opened").toBool()) { smokeFail("Sign out: the warning didn't open again"); return; }
        QMetaObject::invokeMethod(dialog, "accepted");
        QMetaObject::invokeMethod(dialog, "finish");
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([] {
        if (mw::AppContext::instance()->session()->loggedIn())
            smokeFail("Sign out: \"Sign out anyway\" didn't sign out");
    });
    // Regression: Sign in offered the email of whoever last typed theirs in,
    // not of the account that had just signed out (here one just created).
    steps->push_back([root] {
        QObject* email = smokeFind(root, "loginEmail");
        if (!email || email->property("text").toString() != QLatin1String("smoke.bakery@example.com"))
            smokeFail("Sign in: after signing out, the email isn't that of the account that signed out");
    });

    // Regression: there was no way back into an account whose password was
    // forgotten. Sign in offers a reset (a code by email) for online
    // accounts; the dialog itself opens here in any build.
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog) { smokeFail("Sign in: no password reset dialog"); return; }
        QMetaObject::invokeMethod(dialog, "openWith", Q_ARG(QVariant, QStringLiteral("smoke.bakery@example.com")));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog || !dialog->property("opened").toBool()) { smokeFail("Sign in: the password reset didn't open"); return; }
        if (!dialog->property("confirmEnabled").toBool())
            smokeFail("Sign in: the password reset doesn't take the email from the form");
        smokeCheckLayouts(root, QStringLiteral("password reset"));
        dialog->setProperty("step", QStringLiteral("code"));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog) return;
        if (dialog->property("confirmEnabled").toBool())
            smokeFail("Sign in: a new password can be set without the code");
        smokeCheckLayouts(root, QStringLiteral("password reset, code step"));
        QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});

    // The bot check on Sign in: while the app waits, the form says so, can't
    // be sent again, and Cancel ends the wait.
    // The control with keyboard focus, when it is one that can be seen and
    // used (null when focus was left on nothing or on a hidden control).
    auto usableFocus = [](QObject* root) -> QQuickItem* {
        auto* window = qobject_cast<QQuickWindow*>(root);
        QQuickItem* focused = window ? window->activeFocusItem() : nullptr;
        if (!focused || !focused->isVisible() || !focused->isEnabled() || !focused->activeFocusOnTab()) return nullptr;
        return focused;
    };
    steps->push_back(startHumanCheck);
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem, humanCheck] {
        if (!mw::AppContext::instance()->online()->humanCheckPending()) { smokeFail("Bot check: not waiting"); return; }
        QQuickItem* notice = visibleItem(root, "loginHumanCheck");
        if (!notice) { smokeFail("Sign in: no notice while the bot check waits in the browser"); return; }
        QObject* text = notice->findChild<QObject*>(QStringLiteral("humanCheckText"));
        if (!text || !text->property("text").toString().contains(QLatin1String("Finish the check in your browser")))
            smokeFail("Sign in: the bot-check notice doesn't say to finish the check in the browser");
        QObject* button = smokeFind(root, "signInButton");
        if (!button || button->property("enabled").toBool())
            smokeFail("Sign in: the form can be sent again while the bot check waits");
        auto* cancel = notice->findChild<QQuickItem*>(QStringLiteral("humanCheckCancel"));
        if (!cancel || !cancel->hasActiveFocus())
            smokeFail("Sign in: the keyboard isn't on the bot check's Cancel");
        smokeCheckLayouts(root, QStringLiteral("sign in, waiting for the bot check"));
        if (cancel) smokeKey(root, Qt::Key_Space, cancel);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem, humanCheck, usableFocus] {
        if (mw::AppContext::instance()->online()->humanCheckPending() || *humanCheck != QLatin1String("cancelled"))
            smokeFail(qPrintable(QStringLiteral("Sign in: Cancel didn't end the bot check (%1)").arg(*humanCheck)));
        if (visibleItem(root, "loginHumanCheck")) smokeFail("Sign in: the bot-check notice stays after Cancel");
        // Regression: focus stayed on the hidden Cancel button.
        if (!usableFocus(root)) smokeFail("Sign in: after Cancel, keyboard focus is on a hidden or disabled control");
    });

    // Regression: a sign-in's check showed on Create account too, and
    // turned its button off.
    steps->push_back(startHumanCheck);
    steps->push_back([root] { root->setProperty("showRegister", true); });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem] {
        if (!mw::AppContext::instance()->online()->humanCheckPending()) smokeFail("Bot check: not waiting");
        if (visibleItem(root, "registerHumanCheck"))
            smokeFail("Create account: shows the bot-check notice of a sign-in");
        QObject* submit = smokeFind(root, "registerSubmit");
        if (!submit || !submit->property("enabled").toBool())
            smokeFail("Create account: a sign-in's bot check turns Create account off");
        root->setProperty("showRegister", false);
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});

    // The password reset shows its own notice. Opening it ends a sign-in's
    // check: it used to leave "Send code" off with no notice and no Cancel.
    steps->push_back([root] {
        if (!mw::AppContext::instance()->online()->humanCheckPending()) smokeFail("Bot check: not waiting");
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog) return;
        QMetaObject::invokeMethod(dialog, "openWith", Q_ARG(QVariant, QStringLiteral("smoke.bakery@example.com")));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, startHumanCheck] {
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog || !dialog->property("opened").toBool()) { smokeFail("Sign in: the password reset didn't open"); return; }
        if (mw::AppContext::instance()->online()->humanCheckPending() || !dialog->property("confirmEnabled").toBool())
            smokeFail("Password reset: opened while a sign-in's bot check waited, \"Send code\" is off");
        dialog->setProperty("_waiting", true);   // as if "Send code" had been pressed
        startHumanCheck();
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem] {
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        QQuickItem* notice = visibleItem(root, "resetHumanCheck");
        if (!notice) { smokeFail("Password reset: no notice while the bot check waits in the browser"); return; }
        if (visibleItem(root, "loginHumanCheck"))
            smokeFail("Password reset: the Sign in form behind it shows the bot-check notice too");
        if (dialog && dialog->property("confirmEnabled").toBool())
            smokeFail("Password reset: the code can be asked for again while the bot check waits");
        smokeCheckLayouts(root, QStringLiteral("password reset, waiting for the bot check"));
        if (auto* cancel = notice->findChild<QQuickItem*>(QStringLiteral("humanCheckCancel")))
            smokeKey(root, Qt::Key_Space, cancel);
        else
            smokeFail("Password reset: the bot-check notice has no Cancel");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem, humanCheck, usableFocus, startHumanCheck] {
        if (mw::AppContext::instance()->online()->humanCheckPending() || *humanCheck != QLatin1String("cancelled"))
            smokeFail("Password reset: Cancel didn't end the bot check");
        if (visibleItem(root, "resetHumanCheck")) smokeFail("Password reset: the bot-check notice stays after Cancel");
        if (!usableFocus(root)) smokeFail("Password reset: after Cancel, keyboard focus is on a hidden or disabled control");
        // Closing the dialog (its Cancel, Escape) while the check waits
        // ends the check: it used to wait on, unseen, and the Sign in form
        // said to finish it in the browser.
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (!dialog) return;
        dialog->setProperty("_waiting", true);
        startHumanCheck();
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem] {
        if (!visibleItem(root, "resetHumanCheck")) smokeFail("Password reset: no notice while the bot check waits");
        if (QObject* dialog = smokeFind(root, "passwordResetDialog")) QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, visibleItem, humanCheck, endHumanChecks] {
        if (mw::AppContext::instance()->online()->humanCheckPending() || *humanCheck != QLatin1String("cancelled"))
            smokeFail(qPrintable(QStringLiteral("Password reset: closing it didn't end the bot check (%1)").arg(*humanCheck)));
        if (visibleItem(root, "loginHumanCheck"))
            smokeFail("Password reset: after closing it, Sign in says to finish a bot check");
        QObject* dialog = smokeFind(root, "passwordResetDialog");
        if (dialog && (dialog->property("opened").toBool() || dialog->property("_waiting").toBool()))
            smokeFail("Password reset: still open or waiting after close()");
        endHumanChecks();
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});

    // Regression: a MicroWork still running at start-up (its data waits) was
    // only mentioned on stderr. The start-up notice must open on screen.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "showNotice", Q_ARG(QVariant, QStringLiteral("Smoke notice")),
                                  Q_ARG(QVariant, QStringLiteral("Shown in the window.")));
        QObject* dialog = smokeFind(root, "noticeDialog");
        if (!dialog || !dialog->property("visible").toBool()) smokeFail("Start-up: the notice didn't open");
        if (dialog) QMetaObject::invokeMethod(dialog, "close");
    });

    // Regression: the account menu said "Log out" while the rest of the app
    // says "Sign in" and "Sign out".
    steps->push_back([root] {
        QObject* item = smokeFind(root, "signOutMenuItem");
        if (!item || item->property("text").toString() != QLatin1String("Sign out"))
            smokeFail("Account menu: the sign-out item doesn't say \"Sign out\"");
    });

    // Regression: the collapsed sidebar showed icons only, with no tooltip
    // to say which page each one opens.
    steps->push_back([root] {
        const auto rows = smokeItems(root, "sidebarRow_find");
        QObject* tip = rows.isEmpty() ? nullptr : rows.first()->findChild<QObject*>(QStringLiteral("sidebarTip_find"));
        if (!tip || tip->property("text").toString() != QLatin1String("Find work"))
            smokeFail("Sidebar: the Find work icon has no tooltip for the collapsed sidebar");
    });

    // Regression: at 1024x640, with the form scrolled down, the theme switch
    // in the corner sat on the top-right corner of the Sign in card.
    auto loginSize = std::make_shared<QSize>();
    steps->push_back([root, loginSize] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        *loginSize = window->size();
        window->resize(1024, 640);
    });
    steps->push_back([root, loginSize] {
        auto* flick = qobject_cast<QQuickItem*>(smokeFind(root, "loginFlick"));
        auto* card = qobject_cast<QQuickItem*>(smokeFind(root, "loginCard"));
        auto* toggle = qobject_cast<QQuickItem*>(smokeFind(root, "loginThemeSwitch"));
        if (!flick || !card || !toggle) { smokeFail("Sign in: no form, card or theme switch"); return; }
        smokeCheckLayouts(root, QStringLiteral("Sign in"));
        const qreal maxY = qMax<qreal>(0, flick->property("contentHeight").toReal() - flick->height());
        for (qreal y : { qreal(0), maxY / 2, maxY }) {
            flick->setProperty("contentY", y);
            const QRectF shown = card->mapRectToScene(QRectF(0, 0, card->width(), card->height()))
                                     .intersected(flick->mapRectToScene(QRectF(0, 0, flick->width(), flick->height())));
            if (toggle->isVisible() && toggle->mapRectToScene(QRectF(0, 0, toggle->width(), toggle->height())).intersects(shown)) {
                smokeFail("Sign in: the theme switch covers the Sign in card at 1024x640");
                break;
            }
        }
        flick->setProperty("contentY", 0);
        qobject_cast<QQuickWindow*>(root)->resize(*loginSize);
    });

    // Regression: Create account had the same theme switch pinned over its
    // card once a short window scrolled the form.
    steps->push_back([root, loginSize] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        *loginSize = window->size();
        window->resize(1024, 640);
        root->setProperty("showRegister", true);
    });
    steps->push_back([root] {
        auto* flick = qobject_cast<QQuickItem*>(smokeFind(root, "registerFlick"));
        auto* card = qobject_cast<QQuickItem*>(smokeFind(root, "registerCard"));
        auto* toggle = qobject_cast<QQuickItem*>(smokeFind(root, "registerThemeSwitch"));
        if (!flick || !card || !toggle) { smokeFail("Create account: no form, card or theme switch"); return; }
        const qreal maxY = qMax<qreal>(0, flick->property("contentHeight").toReal() - flick->height());
        if (maxY <= 0) smokeFail("Create account: the form doesn't scroll at 1024x640, so the check proves nothing");
        for (qreal y : { qreal(0), maxY / 3, maxY / 2, maxY }) {
            flick->setProperty("contentY", y);
            const QRectF shown = card->mapRectToScene(QRectF(0, 0, card->width(), card->height()))
                                     .intersected(flick->mapRectToScene(QRectF(0, 0, flick->width(), flick->height())));
            const QRectF tog = toggle->mapRectToScene(QRectF(0, 0, toggle->width(), toggle->height()));
            if (toggle->isVisible() && tog.intersects(shown) && flick->mapRectToScene(QRectF(0, 0, flick->width(), flick->height())).intersects(tog)) {
                smokeFail("Create account: the theme switch covers the card at 1024x640");
                break;
            }
        }
        flick->setProperty("contentY", 0);
        // Regression: submitting an empty form from the keyboard marked every
        // field but left focus on the button; it goes to the first error.
        auto* submit = qobject_cast<QQuickItem*>(smokeFind(root, "registerSubmit"));
        if (!submit) { smokeFail("Create account: no Create account button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        submit->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, submit);
    });
    steps->push_back([root, loginSize] {
        QObject* name = smokeFind(root, "registerName");
        auto* input = name ? name->property("field").value<QQuickItem*>() : nullptr;
        if (!input || name->property("errorText").toString().isEmpty())
            smokeFail("Create account: an empty form didn't mark Full name");
        else if (!input->hasActiveFocus())
            smokeFail("Create account: an invalid form left focus on the button, not the first field with an error");
        mw::AppContext::instance()->input()->setKeyboard(false);
        root->setProperty("showRegister", false);
        qobject_cast<QQuickWindow*>(root)->resize(*loginSize);
    });

    // Regression: Create account's year of birth took digit groups ("2,006"
    // in English), which were read as the year 2. It takes digits only.
    steps->push_back([root] { root->setProperty("showRegister", true); });
    steps->push_back([root] {
        QObject* birth = smokeFind(root, "registerBirth");
        auto* input = birth ? birth->property("field").value<QQuickItem*>() : nullptr;
        if (!input) { smokeFail("Create account: no Year of birth field"); return; }
        const int year = QDate::currentDate().year() - 20;
        const QString typed = smokeGrouped(year);
        birth->setProperty("text", QString());
        input->forceActiveFocus();
        smokeType(input, typed);
        const QString shown = birth->property("text").toString();
        if (shown != QString::number(year))
            smokeFail(qPrintable(QStringLiteral("Create account: typing \"%1\" as the year of birth left \"%2\", not \"%3\"")
                                     .arg(typed, shown).arg(year)));
        birth->setProperty("text", QString());
        root->setProperty("showRegister", false);
    });

    // Employers are 18 or over (the server refuses an employer's sign-up
    // without such a year): "Hire people" keeps the Year of birth field, its
    // note and example year follow the role, and a year that says under 18
    // is refused in the form.
    steps->push_back([root] { root->setProperty("showRegister", true); });
    steps->push_back([root] {
        QObject* hire = smokeFind(root, "registerRoleEmployer");
        if (!hire) { smokeFail("Create account: no Hire people choice"); return; }
        smokeClick(root, hire);
    });
    steps->push_back([root] {
        auto* birth = qobject_cast<QQuickItem*>(smokeFind(root, "registerBirth"));
        QObject* note = smokeFind(root, "registerBirthNote");
        if (!birth || !birth->isVisible()) { smokeFail("Create account: an employer isn't asked for a year of birth"); return; }
        if (!note || !note->property("text").toString().startsWith(QLatin1String("Employers must be 18 or over")))
            smokeFail("Create account: the note under Year of birth doesn't say employers must be 18 or over");
        const int year = mw::SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());
        if (birth->property("hint").toString() != QStringLiteral("Four digits, for example %1").arg(year - 30))
            smokeFail(qPrintable(QStringLiteral("Create account: an employer's example year reads \"%1\"")
                                     .arg(birth->property("hint").toString())));
        birth->setProperty("text", QString::number(year - 18));   // 17 by the year
        // From the keyboard, as above: a click lands where the button is on
        // screen, and in a small window it can be below the visible form.
        auto* submit = qobject_cast<QQuickItem*>(smokeFind(root, "registerSubmit"));
        if (!submit) { smokeFail("Create account: no Create account button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        submit->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, submit);
    });
    steps->push_back([root] {
        mw::AppContext::instance()->input()->setKeyboard(false);
        QObject* birth = smokeFind(root, "registerBirth");
        if (!birth || birth->property("errorText").toString() != QLatin1String("Employers on Gigvanta must be 18 or over"))
            smokeFail(qPrintable(QStringLiteral("Create account: an employer under 18 is told \"%1\"")
                                     .arg(birth ? birth->property("errorText").toString() : QString())));
        if (mw::AppContext::instance()->session()->loggedIn())
            smokeFail("Create account: an employer under 18 got an account");
        smokeCheckLayouts(root, QStringLiteral("Create account as an employer"));
        if (birth) birth->setProperty("text", QString());
        if (QObject* work = smokeFind(root, "registerRoleWorker")) smokeClick(root, work);
    });
    steps->push_back([root] {
        QObject* birth = smokeFind(root, "registerBirth");
        const int year = mw::SafetyService::yearInPrague(QDateTime::currentDateTimeUtc());
        if (!birth || birth->property("hint").toString() != QStringLiteral("Four digits, for example %1").arg(year - 18))
            smokeFail("Create account: back on Find work, the example year isn't a worker's");
        root->setProperty("showRegister", false);
    });

    // Regression: Return in the sign-in Email field did nothing; only the
    // Password field submitted.
    steps->push_back([root] {
        QObject* email = smokeFind(root, "loginEmail");
        QObject* password = smokeFind(root, "loginPassword");
        if (!email || !password) { smokeFail("Sign in: no Email or Password field"); return; }
        email->setProperty("text", QStringLiteral("worker1@demo.cz"));
        password->setProperty("text", QStringLiteral("demo1234"));
        auto* input = email->property("field").value<QQuickItem*>();
        if (!input) { smokeFail("Sign in: the Email field has no input"); return; }
        // A build with online accounts signs in online from this page; the
        // smoke test must not reach the real service, so there Return with an
        // empty password is checked instead (it moves on to the password).
        if (mw::AppContext::instance()->online()->available())
            password->setProperty("text", QString());
        input->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, input);
    });
    steps->push_back([root] {
        if (mw::AppContext::instance()->online()->available()) {
            auto* password = smokeFind(root, "loginPassword");
            auto* input = password ? password->property("field").value<QQuickItem*>() : nullptr;
            if (!input || !input->hasFocus())
                smokeFail("Sign in: Return in the Email field didn't move on to the empty password");
            return;
        }
        if (!mw::AppContext::instance()->session()->loggedIn())
            smokeFail("Sign in: Return in the Email field didn't sign in");
    });
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("worker1")); });
    // Regression: the sidebar's Messages row showed an unread badge (and a
    // "Messages (1 unread)" tooltip when collapsed), but a screen reader only
    // heard "Messages"; nor did it hear which page is the current one.
    steps->push_back([root] {
        auto* sidebar = smokeFind(root, "sidebar");
        const int unread = sidebar ? sidebar->property("unreadMessageCount").toInt() : 0;
        const auto rows = smokeItems(root, "sidebarRow_messages");
        QAccessibleInterface* a11y = rows.isEmpty() ? nullptr : QAccessible::queryAccessibleInterface(rows.first());
        if (unread <= 0) smokeFail("Sidebar: the demo worker has no unread messages, so the check proves nothing");
        else if (!a11y || a11y->text(QAccessible::Name) != QStringLiteral("Messages, %1 unread").arg(unread))
            smokeFail(qPrintable(QStringLiteral("Sidebar: the Messages row's accessible name \"%1\" leaves out the %2 unread")
                                     .arg(a11y ? a11y->text(QAccessible::Name) : QString()).arg(unread)));
        const auto home = smokeItems(root, "sidebarRow_home");
        QAccessibleInterface* homeA11y = home.isEmpty() ? nullptr : QAccessible::queryAccessibleInterface(home.first());
        if (!homeA11y || !homeA11y->state().checkable || !homeA11y->state().checked)
            smokeFail("Sidebar: the current page's row isn't exposed as checked to screen readers");
    });
    // Long unbroken words, for the wrapped-text check on every page.
    steps->push_back([] {
        const QString word(300, QLatin1Char('B'));
        QSqlQuery bio = mw::Database::prepared(QStringLiteral(
            "UPDATE profiles SET bio = :bio WHERE user_id = (SELECT id FROM users WHERE email = 'worker1@demo.cz')"));
        bio.bindValue(QStringLiteral(":bio"), word);
        bio.exec();
        QSqlQuery job = mw::Database::prepared(QStringLiteral("UPDATE jobs SET description = :d WHERE id = 1"));
        job.bindValue(QStringLiteral(":d"), QStringLiteral("(Demo) ") + QString(300, QLatin1Char('D')) + QStringLiteral(" and more words"));
        job.exec();
    });
    for (const QString& page : workerPages) {
        steps->push_back([root, page] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, page)); });
        steps->push_back([root, page] {
            smokeCheckFocusRings(root, page);
            smokeCheckLayouts(root, page);
            smokeCheckIconTips(root, page);
            smokeCheckAccessibility(root, page);
        });
    }

    // Screen-reader and keyboard regressions (lane K review).
    // A conversation's messages were missing from the accessibility tree,
    // nothing said a message was sent or had come in, and focus stayed on
    // the disabled Send button.
    // Opening a conversation read out its messages from the other person as
    // if each had just come in: end it with one from them first.
    steps->push_back([root] {
        const int me = mw::AppContext::instance()->session()->currentUserId();
        mw::Database::exec(QStringLiteral(
            "INSERT INTO messages (conversation_id, sender_id, body, read, created_at) "
            "SELECT id, CASE WHEN user_a = %1 THEN user_b ELSE user_a END, 'Smoke earlier reply', 1, "
            "(SELECT MAX(created_at) + 1 FROM messages WHERE conversation_id = 1) FROM conversations WHERE id = 1").arg(me));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("messages:1")));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        const auto bubbles = smokePageItems(root, "messageBubble");
        if (bubbles.isEmpty()) smokeFail("Messages: the demo conversation shows no messages, so the check proves nothing");
        // Opening a conversation reads nothing out: none of it just arrived.
        if (!smokeAnnounced(root).isEmpty())
            smokeFail(qPrintable(QStringLiteral("Messages: opening a conversation announced \"%1\" as if it had just come in")
                                     .arg(smokeAnnounced(root))));
        for (QObject* b : bubbles) {
            QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(b);
            if (!a11y || a11y->role() != QAccessible::ListItem || !a11y->text(QAccessible::Name).contains(QLatin1String(": "))) {
                smokeFail("Messages: a message isn't readable by a screen reader (no list item with sender and text)");
                break;
            }
        }
        QObject* box = smokeFind(root, "composerInput");
        auto* send = qobject_cast<QQuickItem*>(smokeFind(root, "sendButton"));
        if (!box || !send) { smokeFail("Messages: no message box or Send button"); return; }
        box->setProperty("text", QStringLiteral("Smoke screen reader hello"));
        mw::AppContext::instance()->input()->setKeyboard(true);
        send->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, send);
    });
    steps->push_back([root] {
        if (smokeAnnounced(root) != QLatin1String("Message sent"))
            smokeFail("Messages: sending isn't announced to screen readers");
        QObject* box = smokeFind(root, "composerInput");
        auto* field = box ? box->property("field").value<QQuickItem*>() : nullptr;
        if (!field || !field->hasActiveFocus())
            smokeFail("Messages: after sending from the keyboard, focus isn't back in the message box");
        if (!smokeExposedDisabled(root, "sendButton"))
            smokeFail("Messages: the greyed-out Send button is exposed as enabled");
        bool mine = false;
        for (QObject* b : smokePageItems(root, "messageBubble"))
            if (QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(b))
                mine |= a11y->text(QAccessible::Name).startsWith(QLatin1String("You: Smoke screen reader hello"));
        if (!mine) smokeFail("Messages: your sent message isn't readable as \"You: ...\"");
        // Messages from the other person arrive in the open conversation,
        // two in one sync: each was announced in turn, all at once, so a
        // screen reader read the last one twice and never the first.
        const int me = mw::AppContext::instance()->session()->currentUserId();
        for (const char* body : { "Smoke first reply for screen readers", "Smoke reply for screen readers" })
            mw::Database::exec(QStringLiteral(
                "INSERT INTO messages (conversation_id, sender_id, body, read, created_at) "
                "SELECT id, CASE WHEN user_a = %1 THEN user_b ELSE user_a END, '%2', 0, "
                "(SELECT MAX(created_at) + 1 FROM messages WHERE conversation_id = 1) FROM conversations WHERE id = 1")
                .arg(me).arg(QLatin1String(body)));
        auto* region = qobject_cast<QQuickItem*>(smokeFind(root, "liveRegion"));
        auto shown = std::make_shared<QStringList>();
        auto watch = std::make_shared<QMetaObject::Connection>();
        if (region) {
            *watch = QObject::connect(region, &QQuickItem::visibleChanged, region, [region, shown] {
                QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(region);
                if (region->isVisible() && a11y) *shown << a11y->text(QAccessible::Name);
            });
        }
        mw::AppContext::instance()->refreshAll();
        // What a screen reader reads is the name once it gets to it, after
        // the sync: every time the announcer appeared, it must say both.
        QTimer::singleShot(0, region, [region, shown, watch] {
            QObject::disconnect(*watch);
            QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(region);
            const QString now = a11y ? a11y->text(QAccessible::Name) : QString();
            if (shown->isEmpty() || !now.contains(QLatin1String("Smoke first reply")) || !now.contains(QLatin1String("Smoke reply for")))
                smokeFail(qPrintable(QStringLiteral("Messages: two messages that came in together weren't both announced (\"%1\")").arg(now)));
            if (shown->size() > 1)
                smokeFail(qPrintable(QStringLiteral("Messages: two messages that came in together were announced %1 times over").arg(shown->size())));
        });
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        if (!smokeAnnounced(root).contains(QLatin1String("Smoke reply for screen readers")))
            smokeFail(qPrintable(QStringLiteral("Messages: a message that came in wasn't announced (\"%1\")").arg(smokeAnnounced(root))));
        mw::AppContext::instance()->input()->setKeyboard(false);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed")));
    });
    // Community posts' text was missing from the accessibility tree; after
    // Post, focus stayed on the now disabled button and nothing was said.
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        const auto cards = smokePageItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Community: no posts"); return; }
        auto* body = cards.constFirst()->findChild<QQuickItem*>(QStringLiteral("postBody"));
        QAccessibleInterface* a11y = body ? QAccessible::queryAccessibleInterface(body) : nullptr;
        const QString text = cards.constFirst()->property("body").toString().section(QLatin1Char(' '), -1);
        if (!a11y || !a11y->text(QAccessible::Name).contains(text))
            smokeFail("Community: a post's text isn't readable by a screen reader");
        QObject* composer = smokeFind(root, "postComposer");
        auto* post = qobject_cast<QQuickItem*>(smokeFind(root, "postButton"));
        if (!composer || !post) { smokeFail("Community: no post box or Post button"); return; }
        composer->setProperty("text", QStringLiteral("Smoke post for screen readers"));
        mw::AppContext::instance()->input()->setKeyboard(true);
        post->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, post);
    });
    steps->push_back([root] {
        QObject* composer = smokeFind(root, "postComposer");
        auto* area = composer ? composer->property("area").value<QQuickItem*>() : nullptr;
        if (!area || !area->hasActiveFocus())
            smokeFail("Community: after posting from the keyboard, focus isn't back in the post box");
        if (!smokeExposedDisabled(root, "postButton"))
            smokeFail("Community: the greyed-out Post button is exposed as enabled, or keeps focus");
        if (!smokeToasts(root).contains(QStringLiteral("Posted to Community")))
            smokeFail("Community: posting doesn't say it worked");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });
    // A confirmation's body was not exposed, and the dialog popup had no name.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "showNotice", Q_ARG(QVariant, QStringLiteral("Smoke dialog title")),
                                  Q_ARG(QVariant, QStringLiteral("What confirming does.")));
    });
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "noticeDialog");
        auto* content = dialog ? dialog->property("contentItem").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* frame = content ? QAccessible::queryAccessibleInterface(content) : nullptr;
        QAccessibleInterface* popup = content && content->parentItem()
                                      ? QAccessible::queryAccessibleInterface(content->parentItem()) : nullptr;
        if (!popup || popup->role() != QAccessible::Dialog || popup->text(QAccessible::Name) != QLatin1String("Smoke dialog title"))
            smokeFail("Dialogs: the popup a screen reader hears open isn't a dialog named by its title");
        if (!popup || popup->text(QAccessible::Description) != QLatin1String("What confirming does."))
            smokeFail("Dialogs: the body isn't the dialog's accessible description");
        // One dialog, read once: the frame inside isn't a second one.
        if (frame && (frame->role() == QAccessible::Dialog || !frame->text(QAccessible::Name).isEmpty()))
            smokeFail("Dialogs: the frame inside the popup is a second dialog, so its title and body are read twice");
        if (dialog) QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    // The account menu stayed open after Tab left it, over every page after.
    steps->push_back([root] {
        auto* avatar = qobject_cast<QQuickItem*>(smokeFind(root, "avatarButton"));
        if (!avatar) { smokeFail("Account menu: no avatar button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        avatar->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, avatar);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    // Up on the first item and Down on the last left the menu, closed it and
    // put focus on whatever came next in the page behind: they wrap now.
    auto accountFocus = [root]() -> QString {
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        QObject* menu = smokeFind(root, "accountMenu");
        if (!focused || !menu || !menu->property("opened").toBool()) return {};
        QAccessibleInterface* a11y = QAccessible::queryAccessibleInterface(focused);
        return a11y && a11y->role() == QAccessible::MenuItem ? a11y->text(QAccessible::Name) : QString();
    };
    steps->push_back([root, accountFocus] {
        if (accountFocus() != QLatin1String("Profile")) return;   // reported below
        smokeKey(root, Qt::Key_Up, qobject_cast<QQuickWindow*>(root)->activeFocusItem());
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, accountFocus] {
        if (accountFocus() != QLatin1String("Sign out")) {
            smokeFail(qPrintable(QStringLiteral("Account menu: Up on the first item went to \"%1\", not round to Sign out")
                                     .arg(accountFocus())));
            return;
        }
        smokeKey(root, Qt::Key_Down, qobject_cast<QQuickWindow*>(root)->activeFocusItem());
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, accountFocus] {
        if (accountFocus() != QLatin1String("Profile"))
            smokeFail(qPrintable(QStringLiteral("Account menu: Down on the last item went to \"%1\", not round to Profile")
                                     .arg(accountFocus())));
    });
    steps->push_back([root] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (!menu || !menu->property("opened").toBool()) { smokeFail("Account menu: Return on the avatar didn't open it"); return; }
        // Tab past the last item: focus goes on to the sidebar.
        const auto home = smokeItems(root, "sidebarRow_home");
        if (!home.isEmpty()) qobject_cast<QQuickItem*>(home.constFirst())->forceActiveFocus(Qt::TabFocusReason);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (!menu || menu->property("visible").toBool()) smokeFail("Account menu: it stays open after focus left it");
        auto* avatar = qobject_cast<QQuickItem*>(smokeFind(root, "avatarButton"));
        if (!avatar) return;
        avatar->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, avatar);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    // After Sign out from the keyboard, focus stayed on the hidden account
    // menu button and Return opened the menu over the Sign in screen.
    steps->push_back([root] {
        auto* item = qobject_cast<QQuickItem*>(smokeFind(root, "signOutMenuItem"));
        if (!item) { smokeFail("Account menu: no Sign out item"); return; }
        item->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, item);
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        if (mw::AppContext::instance()->session()->loggedIn()) { smokeFail("Account menu: Sign out didn't sign out"); return; }
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        QObject* password = smokeFind(root, "loginPassword");
        if (!focused || !password || focused != password->property("field").value<QQuickItem*>())
            smokeFail("Sign out: focus isn't in the Sign in form's empty password field");
        auto* avatar = qobject_cast<QQuickItem*>(smokeFind(root, "avatarButton"));
        if (avatar && avatar->hasActiveFocus()) smokeFail("Sign out: focus stayed on the hidden account menu button");
        // Return now: with no password, Sign in says so (it did nothing).
        if (focused) smokeKey(root, Qt::Key_Return, focused);
    });
    steps->push_back([root] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (menu && menu->property("visible").toBool()) smokeFail("Sign out: Return opened the account menu over Sign in");
        QAccessibleInterface* error = smokeA11y(root, "loginError");
        if (!error || error->role() != QAccessible::AlertMessage || error->text(QAccessible::Name).isEmpty())
            smokeFail("Sign in: Return without a password gives no message a screen reader reads");
        if (!smokeExposedDisabled(root, "signInButton")) smokeFail("Sign in: the greyed-out Sign in button is exposed as enabled");
        QObject* email = smokeFind(root, "loginEmail");
        auto* field = email ? email->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* a11y = field ? QAccessible::queryAccessibleInterface(field) : nullptr;
        if (!a11y || a11y->text(QAccessible::Name) != QLatin1String("Email"))
            smokeFail("Sign in: the Email field isn't named by its label");
        if (a11y && a11y->text(QAccessible::Description).contains(QLatin1String("example.com")))
            smokeFail("Sign in: the Email field reads the example address as if it were typed");
        QObject* password = smokeFind(root, "loginPassword");
        auto* passwordField = password ? password->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* p11y = passwordField ? QAccessible::queryAccessibleInterface(passwordField) : nullptr;
        if (!p11y || !p11y->text(QAccessible::Description).startsWith(QLatin1String("Password")))
            smokeFail("Sign in: the Password field doesn't say it is the password");
        smokeCheckAccessibility(root, QStringLiteral("Sign in"));
        // Return in an empty Email field went on to Password and said
        // nothing; Return there then went back: round and round.
        if (email && password && field) {
            email->setProperty("text", QString());
            password->setProperty("text", QString());
            field->forceActiveFocus(Qt::TabFocusReason);
            smokeKey(root, Qt::Key_Return, field);
        }
    });
    steps->push_back([root] {
        QObject* email = smokeFind(root, "loginEmail");
        auto* field = email ? email->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* error = smokeA11y(root, "loginError");
        if (!error || !error->text(QAccessible::Name).contains(QLatin1String("email address")))
            smokeFail(qPrintable(QStringLiteral("Sign in: Return in an empty Email field says \"%1\", not that the email is missing")
                                     .arg(error ? error->text(QAccessible::Name) : QString())));
        if (!field || !field->hasActiveFocus()) smokeFail("Sign in: Return in an empty Email field moved focus away from it");
        auto* link = qobject_cast<QQuickItem*>(smokeFind(root, "createAccountLink"));
        if (!link) { smokeFail("Sign in: no Create one link"); return; }
        link->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, link);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    // Create one left focus on the form's Loader, so nothing was announced.
    steps->push_back([root] {
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        QObject* name = smokeFind(root, "registerName");
        if (!focused || !name || focused != name->property("field").value<QQuickItem*>())
            smokeFail("Create account: opening it from Sign in didn't put focus in its first field");
        QObject* birth = smokeFind(root, "registerBirth");
        auto* field = birth ? birth->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* a11y = field ? QAccessible::queryAccessibleInterface(field) : nullptr;
        if (!a11y || a11y->text(QAccessible::Name) != QLatin1String("Year of birth")
            || !a11y->text(QAccessible::Description).startsWith(QLatin1String("Four digits")))
            smokeFail("Create account: Year of birth isn't named by its label, or reads a bare year as its hint");
        auto* nameField = name ? name->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* n11y = nameField ? QAccessible::queryAccessibleInterface(nameField) : nullptr;
        if (!n11y || n11y->text(QAccessible::Description).contains(QLatin1String("Eva")))
            smokeFail("Create account: Full name reads the example name as if it were typed");
        QObject* regEmail = smokeFind(root, "registerEmail");
        auto* emailField = regEmail ? regEmail->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* e11y = emailField ? QAccessible::queryAccessibleInterface(emailField) : nullptr;
        if (!e11y || e11y->text(QAccessible::Name) != QLatin1String("Email")
            || e11y->text(QAccessible::Description).contains(QLatin1String("example.com")))
            smokeFail("Create account: Email isn't named by its label, or reads the example address as if it were typed");
        smokeCheckAccessibility(root, QStringLiteral("Create account"));
        // While Create account works, the button keeps focus (it went to
        // nothing a screen reader can read while the request ran).
        auto* submit = qobject_cast<QQuickItem*>(smokeFind(root, "registerSubmit"));
        if (submit) {
            submit->forceActiveFocus(Qt::TabFocusReason);
            submit->setProperty("loading", true);
            QAccessibleInterface* s11y = QAccessible::queryAccessibleInterface(submit);
            if (!submit->hasActiveFocus() || !s11y || s11y->state().disabled)
                smokeFail("Create account: while it works, the button loses focus or reads as unavailable");
            submit->setProperty("loading", false);
        }
        auto* link = qobject_cast<QQuickItem*>(smokeFind(root, "signInLink"));
        if (!link) { smokeFail("Create account: no Sign in link"); return; }
        link->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, link);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, auth] {
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        QObject* password = smokeFind(root, "loginPassword");
        if (!focused || !password || focused != password->property("field").value<QQuickItem*>())
            smokeFail("Sign in: coming back from Create account didn't put focus in the form");
        auth->loginAsDemo(QStringLiteral("worker1"));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    // Signing in from the keyboard left focus on nothing.
    steps->push_back([root] {
        if (!smokeFocusedInPage(root)) smokeFail("Sign in: from the keyboard, focus didn't move to the first control on Home");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: dialogs only dimmed the page, so the sidebar and top bar
    // stayed clickable and Tab/Escape went to the page behind them. A dialog
    // must open on the window overlay as a modal popup and take focus.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:2"))); });
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "applyDialog");
        if (!dialog) { smokeFail("Job detail: no apply dialog"); return; }
        QMetaObject::invokeMethod(dialog, "open");
    });
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "applyDialog");
        if (!dialog) return;
        QObject* parentItem = dialog->property("parent").value<QObject*>();
        if (!dialog->property("modal").toBool() || !parentItem
            || !QByteArray(parentItem->metaObject()->className()).contains("Overlay"))
            smokeFail("Job detail: the apply dialog is not a modal popup on the window overlay");
        if (!dialog->property("activeFocus").toBool() && !dialog->property("opened").toBool())
            smokeFail("Job detail: the apply dialog did not open");
        QMetaObject::invokeMethod(dialog, "close");
    });

    // Regression: sending an application from the keyboard left focus on the
    // Apply button, now a disabled "Already applied", and the next Tab
    // jumped to the sidebar. Focus moves on to the next control, Save.
    steps->push_back([root] {
        const int job = smokeScalar(QStringLiteral(
            "SELECT j.id FROM jobs j WHERE j.status = 'open' AND NOT EXISTS (SELECT 1 FROM applications a "
            "WHERE a.job_id = j.id AND a.worker_id = (SELECT id FROM users WHERE email = 'worker1@demo.cz')) "
            "AND j.employer_id <> (SELECT id FROM users WHERE email = 'worker1@demo.cz') ORDER BY j.id LIMIT 1"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(job)));
    });
    steps->push_back([root] {
        auto* button = qobject_cast<QQuickItem*>(smokeFind(root, "applyButton"));
        if (!button || !button->isEnabled()) { smokeFail("Job detail: no Apply button to apply with"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        button->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, button);
    });
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "applyDialog");
        if (!dialog || !dialog->property("opened").toBool()) { smokeFail("Job detail: Space on Apply didn't open the dialog"); return; }
        QMetaObject::invokeMethod(dialog, "accepted");
    });
    steps->push_back([root] {
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        // The next control in the platform's Tab order: Save, except on macOS,
        // whose default Tab order skips buttons (Keyboard navigation off).
        auto* apply = qobject_cast<QQuickItem*>(smokeFind(root, "applyButton"));
        QQuickItem* expected = apply ? apply->nextItemInFocusChain(true) : nullptr;
        if (QGuiApplication::styleHints()->tabFocusBehavior() == Qt::TabFocusAllControls
            && expected != smokeFind(root, "saveJobButton"))
            smokeFail("Job detail: Save isn't the next control after Apply");
        if (!focused || focused == apply || focused != expected || !focused->isEnabled())
            smokeFail("Job detail: after sending an application, focus didn't move on to the next control");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: a job card kept its Apply button after applying from the
    // list, because its binding never re-ran on applicationsChanged.
    auto appliedJob = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find"))); });
    steps->push_back([root, appliedJob] {
        // Spec §6: every listing shows its required skills.
        bool skillsShown = false;
        for (QObject* card : smokeItems(root, "jobCard"))
            skillsShown = skillsShown || !card->property("_skills").toList().isEmpty();
        if (!skillsShown) smokeFail("Find work: no job card shows its required skills");
        for (QObject* card : smokeItems(root, "jobCard")) {
            const int id = card->property("_jobId").toInt();
            if (id > 0 && !card->property("_applied").toBool()
                && !mw::AppContext::instance()->applications()->hasApplied(id)) {
                *appliedJob = id;
                break;
            }
        }
        if (*appliedJob <= 0) { smokeFail("Find work: no job card to apply to"); return; }
        mw::AppContext::instance()->applications()->apply(*appliedJob, QStringLiteral("Smoke test"));
    });
    steps->push_back([root, appliedJob] {
        bool seen = false;
        for (QObject* card : smokeItems(root, "jobCard")) {
            if (card->property("_jobId").toInt() != *appliedJob) continue;
            seen = true;
            if (!card->property("_applied").toBool()) smokeFail("Find work: the card still offers Apply after applying");
        }
        if (!seen) smokeFail("Find work: the applied job's card is gone");
    });
    // Regression: every model refresh (a search keystroke, a send, a sync)
    // rebuilt the delegates and replayed their entrance, so whole lists
    // blinked. Once the page has settled, rebuilt rows must just appear.
    steps->push_back([root] {
        mw::AppContext::instance()->allJobs()->refresh();
        const QList<QObject*> cards = smokeItems(root, "jobCard");
        if (cards.isEmpty()) smokeFail("Find work: no job cards after a refresh");
        for (QObject* card : cards)
            if (card->property("opacity").toReal() < 1.0) {
                smokeFail("Find work: a refresh replayed the job cards' entrance");
                break;
            }
    });

    // Regression: choosing a sort option with the mouse also tapped the job
    // card under the menu (Qt 6.4 lets an unaccepted tap in a popup through
    // to TapHandlers below), which logged "QObject::disconnect: Unexpected
    // nullptr parameter" or opened that job.
    steps->push_back([root] {
        QObject* button = smokeFind(root, "sortButton");
        if (!button) { smokeFail("Find work: no sort button"); return; }
        QMetaObject::invokeMethod(button, "clicked");
    });
    steps->push_back([root] {
        QObject* row = nullptr;
        for (QObject* r : smokeItems(root, "sortRow"))
            if (r->property("index").toInt() == 1) row = r;
        if (!row) { smokeFail("Find work: the sort menu didn't open"); return; }
        smokeCheckPopupMenu(smokeFind(root, "sortMenu"), QStringLiteral("Find work: sort"));
        smokeClick(root, row);
    });
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        if (jobs->property("sortOrder").toString() != QLatin1String("payHigh"))
            smokeFail("Find work: clicking Highest pay didn't sort by pay");
        if (root->property("currentTarget").toString() != QLatin1String("find"))
            smokeFail("Find work: clicking a sort option also opened the job under the menu");
        jobs->setProperty("sortOrder", QStringLiteral("newest"));
    });

    // Regression: Find work built a card for every open job at once, and
    // Home a hidden row for each, so a few hundred jobs froze the window for
    // seconds on every search keystroke, and a few thousand for minutes and
    // gigabytes. Find work builds one page of cards with "Show more jobs"
    // under it, a new search starts again from one page, and Home builds
    // only the rows it shows.
    steps->push_back([root] {
        mw::Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 70) "
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
            "                 duration, status, created_at) "
            "SELECT (SELECT id FROM users WHERE email = 'employer2@demo.cz'), 'Smoke bulk job ' || v, "
            "       'Help with a bulk listing.', 'Gardening', 'Praha', 'hourly', 150, 'Two hours', 'open', 1000 + v "
            "FROM n"));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find")));
    });
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        const int cards = smokePageItems(root, "jobCard").size();
        if (jobs->property("count").toInt() < 70)
            smokeFail("Find work: the job count leaves out jobs past the first page");
        if (cards > 25)
            smokeFail(qPrintable(QStringLiteral("Find work: %1 job cards built at once").arg(cards)));
        auto* more = qobject_cast<QQuickItem*>(smokePageItems(root, "showMoreJobs").value(0));
        if (!more) { smokeFail("Find work: no Show more jobs button under a long list"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        more->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, more);
    });
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        const auto cards = smokePageItems(root, "jobCard");
        if (cards.size() <= 25 || cards.size() > 45)
            smokeFail(qPrintable(QStringLiteral("Find work: Show more jobs left %1 cards").arg(cards.size())));
        // From the keyboard, focus moves on to the first job just added.
        QQuickItem* focused = smokeFocusedInPage(root);
        const int firstNew = jobs->property("pageSize").toInt();
        if (!focused || focused->objectName() != QLatin1String("jobCard")
            || focused->property("_jobId").toInt() != jobs->get(firstNew).value(QStringLiteral("id")).toInt())
            smokeFail("Find work: after Show more jobs, focus isn't on the first new job");
        mw::AppContext::instance()->input()->setKeyboard(false);
        jobs->setProperty("searchTerm", QStringLiteral("Smoke bulk"));
    });
    steps->push_back([root] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        const int cards = smokePageItems(root, "jobCard").size();
        if (jobs->property("count").toInt() != 70)
            smokeFail("Find work: a search doesn't count every match");
        if (cards > 25)
            smokeFail(qPrintable(QStringLiteral("Find work: a search built %1 job cards").arg(cards)));
        jobs->setProperty("searchTerm", QString());
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    steps->push_back([root] {
        const int rows = smokeItems(root, "recentJobRow").size();
        if (rows == 0 || rows > 5)
            smokeFail(qPrintable(QStringLiteral("Home: %1 Recently published rows built for 5 shown").arg(rows)));
        mw::Database::exec(QStringLiteral("DELETE FROM jobs WHERE title LIKE 'Smoke bulk job %'"));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find")));
    });

    // Regression: at 1024x640 a long schedule ran past the job card's edge,
    // cut mid-word with no "…".
    auto findSize = std::make_shared<QSize>();
    steps->push_back([root, findSize] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        *findSize = window->size();
        window->resize(1024, 640);
        QSqlQuery q = mw::Database::prepared(QStringLiteral(
            "UPDATE jobs SET duration = 'Every Saturday morning from eight until noon, sometimes also on Sundays when busy' "
            "WHERE id = (SELECT MIN(id) FROM jobs WHERE status = 'open')"));
        q.exec();
        mw::AppContext::instance()->allJobs()->refresh();
    });
    steps->push_back([root, findSize] {
        const auto metas = smokeItems(root, "jobCardMeta");
        if (metas.isEmpty()) smokeFail("Find work: no job card meta lines");
        for (QObject* o : metas) {
            auto* meta = qobject_cast<QQuickItem*>(o);
            std::function<bool(QQuickItem*)> fits = [&](QQuickItem* it) {
                if (it != meta && it->isVisible() && it->inherits("QQuickText")
                    && it->mapToItem(meta, QPointF(it->width(), 0)).x() > meta->width() + 0.5)
                    return false;
                for (QQuickItem* c : it->childItems()) if (!fits(c)) return false;
                return true;
            };
            if (!fits(meta)) { smokeFail("Find work: a job card's details run past the card"); break; }
        }
        qobject_cast<QQuickWindow*>(root)->resize(*findSize);
    });

    // Regression: opening "Switch demo account" widened the account menu, so
    // every row jumped sideways, and the signed-in account wasn't marked.
    auto menuWidth = std::make_shared<qreal>(0);
    steps->push_back([root, menuWidth] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (!menu) { smokeFail("Account menu: not found"); return; }
        QMetaObject::invokeMethod(menu, "open");
        *menuWidth = menu->property("width").toReal();
        if (QObject* header = smokeFind(root, "switchDemoHeader")) header->setProperty("expanded", true);
    });
    steps->push_back([root, menuWidth] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (!menu) return;
        if (qAbs(menu->property("width").toReal() - *menuWidth) > 0.5)
            smokeFail("Account menu: opening the demo accounts changed its width");
        int current = 0;
        for (QObject* row : smokeItems(root, "demoAccountRow"))
            if (row->property("current").toBool()) ++current;
        if (current != 1) smokeFail("Account menu: the signed-in demo account isn't marked");
        QMetaObject::invokeMethod(menu, "close");   // left expanded, for the check below
    });

    // Regression: Escape on the account menu opened with a click left
    // keyboard focus nowhere (or on a control used earlier), so the next Tab
    // started over at the sidebar. Closed from the keyboard, the menu gives
    // focus back to the avatar button.
    steps->push_back([root] {
        auto* avatar = qobject_cast<QQuickItem*>(smokeFind(root, "avatarButton"));
        if (!avatar) { smokeFail("Account menu: no avatar button"); return; }
        smokeClick(root, avatar);
    });
    steps->push_back([root] {
        QObject* menu = smokeFind(root, "accountMenu");
        if (!menu || !menu->property("opened").toBool()) { smokeFail("Account menu: a click didn't open it"); return; }
        // Regression: "Switch demo account" stayed expanded from the last
        // time, so the items sat lower than before and a click meant for a
        // demo account landed on Sign out. The menu always opens collapsed.
        QObject* header = smokeFind(root, "switchDemoHeader");
        if (!header || header->property("expanded").toBool())
            smokeFail("Account menu: it opened with Switch demo account still expanded");
        // Escape goes straight to the menu (an inactive test window drops
        // keys), so mark the keyboard as in use as the window would.
        mw::AppContext::instance()->input()->setKeyboard(true);
        auto* content = menu->property("contentItem").value<QQuickItem*>();
        if (content && content->parentItem()) smokeKey(root, Qt::Key_Escape, content->parentItem());
        if (menu->property("opened").toBool()) QMetaObject::invokeMethod(menu, "close");
    });
    steps->push_back([root] {
        auto* avatar = qobject_cast<QQuickItem*>(smokeFind(root, "avatarButton"));
        if (!avatar || !avatar->hasActiveFocus())
            smokeFail("Account menu: Escape didn't give focus back to the avatar button");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: spaces alone in the search box showed an empty quoted term
    // and "Reset filters" although nothing was filtered.
    steps->push_back([] { mw::AppContext::instance()->allJobs()->setProperty("searchTerm", QStringLiteral("     ")); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "findWorkPage");
        QObject* panel = smokeFind(root, "filterPanel");
        QVariant summary;
        if (!page || !panel || !QMetaObject::invokeMethod(page, "_filterSummary", Q_RETURN_ARG(QVariant, summary)))
            smokeFail("Find work: page or filter panel not found");
        else if (summary.toString() != QLatin1String("No filters") || panel->property("_anyFilter").toBool())
            smokeFail("Find work: a search of only spaces counts as a filter");
        mw::AppContext::instance()->allJobs()->setProperty("searchTerm", QString());
    });

    // Regression: Find work's pay filter read "1500 Kč", unlike the job cards'
    // "1 500 Kč" beside it: it uses the app's money format too.
    steps->push_back([] {
        auto* jobs = mw::AppContext::instance()->allJobs();
        jobs->setProperty("paymentType", QStringLiteral("fixed"));
        jobs->setProperty("minPayment", 1500);
    });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "findWorkPage");
        QObject* label = smokeFind(root, "minPayValue");
        const QString money = mw::AppContext::instance()->applications()->formatMoney(1500);
        QVariant summary;
        if (!page || !label || !QMetaObject::invokeMethod(page, "_filterSummary", Q_RETURN_ARG(QVariant, summary)))
            smokeFail("Find work: page or minimum pay not found");
        else if (label->property("text").toString() != money
                 || !summary.toString().contains(QStringLiteral("Fixed price from ") + money))
            smokeFail(qPrintable(QStringLiteral("Find work: the minimum pay reads \"%1\" and \"%2\", not %3")
                                     .arg(label->property("text").toString(), summary.toString(), money)));
        auto* jobs = mw::AppContext::instance()->allJobs();
        jobs->setProperty("minPayment", 0);
        jobs->setProperty("paymentType", QString());
    });

    // Find work's Location lists Prague, Outside Prague and Online under
    // group headings, and an area reads as itself in the box and the summary.
    steps->push_back([] { mw::AppContext::instance()->allJobs()->setProperty("location", QStringLiteral("outside")); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "findWorkPage");
        QObject* box = smokeFind(root, "locationFilterBox");
        auto* control = box ? box->property("control").value<QQuickItem*>() : nullptr;
        QVariant summary;
        if (!page || !control || !QMetaObject::invokeMethod(page, "_filterSummary", Q_RETURN_ARG(QVariant, summary))) {
            smokeFail("Find work: page or Location filter not found");
            return;
        }
        if (box->property("currentText").toString() != QLatin1String("Anywhere outside Prague")
            || !summary.toString().contains(QLatin1String("Anywhere outside Prague")))
            smokeFail(qPrintable(QStringLiteral("Find work: the outside-Prague area reads \"%1\" / \"%2\"")
                                     .arg(box->property("currentText").toString(), summary.toString())));
    });
    // The open list shows the headings near the chosen item: collected with
    // the first item chosen, then the last, they are all there, in order.
    auto headings = std::make_shared<QStringList>();
    auto openLocations = [](QObject* root, bool open) {
        QObject* box = smokeFind(root, "locationFilterBox");
        auto* control = box ? box->property("control").value<QQuickItem*>() : nullptr;
        if (QObject* popup = control ? control->property("popup").value<QObject*>() : nullptr)
            popup->setProperty("visible", open);
    };
    auto readHeadings = [headings](QObject* root) {
        QList<QQuickItem*> shown;
        for (QObject* h : smokeItems(root, "comboSection"))
            if (auto* item = qobject_cast<QQuickItem*>(h); item && item->isVisible()) shown << item;
        std::sort(shown.begin(), shown.end(), [](QQuickItem* a, QQuickItem* b) {
            return a->mapToScene(QPointF()).y() < b->mapToScene(QPointF()).y();
        });
        for (QQuickItem* h : std::as_const(shown))
            if (!headings->contains(h->property("text").toString())) headings->append(h->property("text").toString());
        // Each place reads as itself ("Brno"), and with its group for a
        // screen reader ("Brno, Outside Prague").
        int places = 0;
        for (QObject* item : smokeItems(root, "comboItem")) {
            const QString label = item->property("label").toString();
            const QString name = QAccessible::queryAccessibleInterface(item)
                                     ? QAccessible::queryAccessibleInterface(item)->text(QAccessible::Name) : QString();
            if (label.isEmpty()) smokeFail("Find work: an item in the Location list has no text");
            if (label == QLatin1String("Brno") && name != QLatin1String("Brno, Outside Prague"))
                smokeFail(qPrintable(QStringLiteral("Find work: Brno is read as \"%1\"").arg(name)));
            ++places;
        }
        if (places == 0) smokeFail("Find work: the Location list didn't open");
    };
    for (const QString& location : { QString(), QStringLiteral("Online") }) {
        steps->push_back([root, location, openLocations] {
            mw::AppContext::instance()->allJobs()->setProperty("location", location);
            openLocations(root, true);
        });
        steps->push_back([root, location, openLocations, readHeadings] {
            readHeadings(root);
            // The chosen item is in sight, also at the end of the list.
            QObject* box = smokeFind(root, "locationFilterBox");
            auto* control = box ? box->property("control").value<QQuickItem*>() : nullptr;
            QObject* popup = control ? control->property("popup").value<QObject*>() : nullptr;
            auto* list = popup ? popup->property("contentItem").value<QQuickItem*>() : nullptr;
            const QString chosen = location.isEmpty() ? QStringLiteral("Any location") : location;
            bool inSight = false;
            for (QObject* o : smokeItems(root, "comboItem")) {
                auto* item = qobject_cast<QQuickItem*>(o);
                if (!list || !item || item->property("label").toString() != chosen) continue;
                const QRectF r = item->mapRectToItem(list, QRectF(0, 0, item->width(), item->height()));
                inSight = r.top() >= -0.5 && r.bottom() <= list->height() + 0.5;
            }
            if (!inSight) smokeFail(qPrintable(QStringLiteral("Find work: \"%1\" is out of sight in the open Location list").arg(chosen)));
            openLocations(root, false);
        });
    }
    steps->push_back([headings] {
        if (*headings != QStringList{ "Prague", "Outside Prague", "Online" })
            smokeFail(qPrintable(QStringLiteral("Find work: the Location list's groups read \"%1\"")
                                     .arg(headings->join(QLatin1String(", ")))));
        mw::AppContext::instance()->allJobs()->setProperty("location", QString());
    });

    // Regression: a category hidden in Settings was still offered, and
    // choosing it blamed "these filters" for the empty list.
    auto savedHidden = std::make_shared<QStringList>();
    steps->push_back([root, savedHidden] {
        auto* app = mw::AppContext::instance();
        *savedHidden = app->settings()->prohibitedCategories();
        app->settings()->setProhibitedCategories({ QStringLiteral("Programming") });
        app->allJobs()->setProperty("category", QStringLiteral("Programming"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find")));
    });
    steps->push_back([root, savedHidden] {
        QObject* empty = smokeFind(root, "findEmptyState");
        if (!empty || !empty->property("title").toString().contains(QLatin1String("hidden")))
            smokeFail("Find work: a hidden category's empty list doesn't say it is hidden");
        auto* app = mw::AppContext::instance();
        app->allJobs()->setProperty("category", QString());
        app->settings()->setProhibitedCategories(*savedHidden);
    });

    // Regression: reporting something already reported opened the full form
    // and only refused it on Send, throwing away what was typed.
    steps->push_back([root] {
        auto* safety = mw::AppContext::instance()->safety();
        if (!safety->hasReported(QStringLiteral("job"), 3))
            safety->report(QStringLiteral("job"), 3, QStringLiteral("Something else"), QString());
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:3")));
    });
    steps->push_back([root] {
        QObject* dialog = smokeFind(root, "reportDialog");
        if (!dialog) { smokeFail("Job detail: no report dialog"); return; }
        QMetaObject::invokeMethod(dialog, "openFor", Q_ARG(QVariant, QStringLiteral("job")), Q_ARG(QVariant, 3),
                                  Q_ARG(QVariant, QStringLiteral("this job")));
        if (!dialog->property("alreadyReported").toBool())
            smokeFail("Job detail: the report dialog doesn't say the job was already reported");
    });
    // The dialog's enter animation waits for the new page's first frame:
    // give it time before checking that it opened.
    for (int i = 0; i < 2; ++i) steps->push_back([] {});

    // Every report and block dialog says where to get help at once: 112,
    // Linka bezpečí 116 111 and the labour inspectorate (as on the website).
    auto visibleHelpLine = [](QObject* root) -> QString {
        for (QObject* o : smokeItems(root, "helpLine"))
            if (auto* item = qobject_cast<QQuickItem*>(o); item && item->isVisible()) return o->property("text").toString();
        return {};
    };
    auto saysWhereToGetHelp = [](const QString& text) {
        return text.contains(QStringLiteral("call 112")) && text.contains(QStringLiteral("Linka bezpečí: 116 111"))
               && text.contains(QStringLiteral("labour inspectorate (SÚIP)"));
    };
    // Also the "already reported" dialog: someone back at Report because it
    // goes on needs the numbers most.
    steps->push_back([root, visibleHelpLine, saysWhereToGetHelp] {
        QObject* dialog = smokeFind(root, "reportDialog");
        if (!dialog) { smokeFail("Job detail: no report dialog"); return; }
        if (!dialog->property("opened").toBool()) smokeFail("Report: the dialog didn't open");
        else if (!saysWhereToGetHelp(visibleHelpLine(root)))
            smokeFail(qPrintable(QStringLiteral("Report: the \"already reported\" dialog doesn't say where to get help (\"%1\")")
                                     .arg(visibleHelpLine(root))));
        // Closed also when a check failed, so one failure doesn't cascade.
        QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});  // the exit animation
    // ... and 112 and 116 111 can be called from it (tel: links), as on the website.
    auto visibleHelpLinks = [](QObject* root) -> QString {
        for (QObject* o : smokeItems(root, "helpLine"))
            if (auto* item = qobject_cast<QQuickItem*>(o); item && item->isVisible()) return o->property("links").toString();
        return {};
    };
    const QString helpLinks = QStringLiteral("tel:112 tel:116111 https://www.suip.cz/");
    steps->push_back([root, visibleHelpLine] {
        QObject* dialog = smokeFind(root, "reportDialog");
        if (!dialog) { smokeFail("Job detail: no report dialog"); return; }
        if (!visibleHelpLine(root).isEmpty()) smokeFail("Report: a help line shows while no dialog is open");
        QMetaObject::invokeMethod(dialog, "openFor", Q_ARG(QVariant, QStringLiteral("user")), Q_ARG(QVariant, 2),
                                  Q_ARG(QVariant, QStringLiteral("this person")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleHelpLine, saysWhereToGetHelp, visibleHelpLinks, helpLinks] {
        QObject* dialog = smokeFind(root, "reportDialog");
        if (!dialog) { smokeFail("Job detail: no report dialog"); return; }
        if (!dialog->property("opened").toBool()) {
            smokeFail("Report: the dialog didn't open");
        } else {
            if (!saysWhereToGetHelp(visibleHelpLine(root)))
                smokeFail(qPrintable(QStringLiteral("Report: the dialog doesn't say where to get help (\"%1\")")
                                         .arg(visibleHelpLine(root))));
            if (visibleHelpLinks(root) != helpLinks)
                smokeFail(qPrintable(QStringLiteral("Report: the help line's links are \"%1\"").arg(visibleHelpLinks(root))));
            smokeCheckLayouts(root, QStringLiteral("report dialog"));
        }
        QMetaObject::invokeMethod(dialog, "close");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});  // the exit animation
    steps->push_back([root] {
        if (QObject* block = smokeFind(root, "blockDialog")) QMetaObject::invokeMethod(block, "open");
        else smokeFail("Job detail: no block dialog");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, visibleHelpLine, saysWhereToGetHelp, visibleHelpLinks, helpLinks] {
        QObject* block = smokeFind(root, "blockDialog");
        if (!block) return;
        if (!block->property("opened").toBool()) {
            smokeFail("Block: the dialog didn't open");
        } else {
            if (!saysWhereToGetHelp(visibleHelpLine(root)))
                smokeFail("Block: the confirmation doesn't say where to get help");
            if (visibleHelpLinks(root) != helpLinks) smokeFail("Block: the help line can't call 112 and 116 111");
            smokeCheckLayouts(root, QStringLiteral("block dialog"));
        }
        QMetaObject::invokeMethod(block, "close");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});  // the exit animation

    // A job whose last day has passed but that the night hasn't closed yet
    // (opened from a notification or a link; the lists leave it out): it
    // says it has ended, and Apply is off, as on the website.
    auto endedJob = std::make_shared<int>(0);
    steps->push_back([root, endedJob] {
        mw::Database::exec(QStringLiteral(
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
            "                 duration, status, created_at, schedule_kind, start_date) "
            "SELECT id, 'Smoke ended job', 'Its day has passed.', 'Gardening', 'Praha 5', 'hourly', 150, "
            "       'Two hours', 'open', 1000, 'once', '%1' FROM users WHERE email = 'employer1@demo.cz'")
                               .arg(mw::schedule::pragueToday().addDays(-1).toString(Qt::ISODate)));
        *endedJob = smokeScalar(QStringLiteral("SELECT id FROM jobs WHERE title = 'Smoke ended job'"));
        if (*endedJob <= 0) { smokeFail("Job detail: couldn't add a job that has ended"); return; }
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(*endedJob)));
    });
    steps->push_back([root, endedJob] {
        QObject* ended = smokeItems(root, "endedLine").value(0);
        QObject* apply = smokeItems(root, "applyButton").value(0);
        if (!ended || !ended->property("visible").toBool())
            smokeFail("Job detail: a job whose last day has passed doesn't say it has ended");
        if (!apply || apply->property("enabled").toBool()
            || apply->property("text").toString() != QLatin1String("Not taking applications"))
            smokeFail(qPrintable(QStringLiteral("Job detail: a job that has ended offers \"%1\"")
                                     .arg(apply ? apply->property("text").toString() : QString())));
        mw::Database::exec(QStringLiteral("DELETE FROM jobs WHERE id = %1").arg(*endedJob));
    });

    // Regression: Home's activity chart counted an application made at 22:00
    // yesterday as today's, and put every earlier one a day late. Each counts
    // on the calendar day it was made.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home"))); });
    steps->push_back([root] {
        QObject* home = smokeFind(root, "homePage");
        if (!home) { smokeFail("Home: page not found"); return; }
        const QDate today = QDate::currentDate();
        const struct { QDateTime at; int daysAgo; } cases[] = {
            { QDateTime(today, QTime(0, 0, 1)), 0 },
            { QDateTime(today.addDays(-1), QTime(22, 0)), 1 },
            { QDateTime(today.addDays(-1), QTime(0, 0, 1)), 1 },
            { QDateTime(today.addDays(-3), QTime(12, 0)), 3 },
            { QDateTime(today.addDays(-6), QTime(23, 59)), 6 },
        };
        for (const auto& c : cases) {
            QVariant day;
            QMetaObject::invokeMethod(home, "_dayBucket", Q_RETURN_ARG(QVariant, day),
                                      Q_ARG(QVariant, double(c.at.toSecsSinceEpoch())));
            if (day.toInt() != c.daysAgo)
                smokeFail(qPrintable(QStringLiteral("Home: the activity chart puts %1 %2 days back, not %3")
                                         .arg(c.at.toString(Qt::ISODate)).arg(day.toInt()).arg(c.daysAgo)));
        }
    });

    // Regression: keyboard focus moving below the fold didn't scroll the page,
    // so the focused control was out of sight.
    auto scrolled = std::make_shared<QPointer<QQuickItem>>();
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home"))); });
    steps->push_back([root, scrolled] {
        auto* home = qobject_cast<QQuickItem*>(smokeFind(root, "homePage"));
        if (!home) { smokeFail("Home: page not found"); return; }
        QQuickItem* flick = nullptr;
        std::function<void(QQuickItem*)> findFlick = [&](QQuickItem* it) {
            if (flick) return;
            if (it->inherits("QQuickFlickable") && it->property("contentHeight").toReal() > it->height() + 200)
                flick = it;
            for (QQuickItem* c : it->childItems()) findFlick(c);
        };
        findFlick(home);
        if (!flick) { smokeFail("Home: no scrolling area"); return; }
        QQuickItem* target = nullptr;
        std::function<void(QQuickItem*)> findTarget = [&](QQuickItem* it) {
            if (target || !it->isVisible()) return;
            if (it->activeFocusOnTab() && it->mapToItem(flick, QPointF(0, 0)).y() > flick->height() + 50)
                target = it;
            for (QQuickItem* c : it->childItems()) findTarget(c);
        };
        findTarget(flick);
        if (!target) { smokeFail("Home: no control below the fold"); return; }
        *scrolled = flick;
        target->forceActiveFocus(Qt::TabFocusReason);
    });
    steps->push_back([scrolled] {
        if (*scrolled && (*scrolled)->property("contentY").toReal() <= 0)
            smokeFail("Home: the page did not scroll to the focused control");
    });

    // Regression: clicking a conversation row logged a ReferenceError (the
    // row was destroyed by markRead while its handler still ran).
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("messages"))); });
    steps->push_back([root] {
        const auto rows = smokeItems(root, "conversationRow");
        if (rows.isEmpty()) { smokeFail("Messages: no conversation rows"); return; }
        QMetaObject::invokeMethod(rows.constFirst(), "clicked");
    });
    // Regression: toasts sat on the start of the message box; and opening a
    // conversation left the message box unfocused, so typing was lost.
    steps->push_back([root] {
        QObject* box = smokeFind(root, "composerInput");
        auto* input = box ? box->property("field").value<QQuickItem*>() : nullptr;
        if (!input || !input->hasActiveFocus())
            smokeFail("Messages: opening a conversation didn't focus the message box");
        // Regression: a message the server refused vanished with its text.
        const int conv = mw::AppContext::instance()->conversations()->openId();
        mw::AppContext::instance()->messaging()->keepUnsent(conv, QStringLiteral("Smoke refused message"));
        if (!box || box->property("text").toString() != QLatin1String("Smoke refused message"))
            smokeFail("Messages: a refused message's text didn't come back into the message box");
        if (box) box->setProperty("text", QString());
        QObject* toast = smokeFind(root, "toast");
        auto* composer = qobject_cast<QQuickItem*>(smokeFind(root, "composer"));
        auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "toastStack"));
        if (!toast || !composer || !stack) { smokeFail("Messages: no toast or composer"); return; }
        QMetaObject::invokeMethod(toast, "show", Q_ARG(QVariant, QStringLiteral("Smoke toast")), Q_ARG(QVariant, QString()));
    });
    steps->push_back([root] {
        auto* composer = qobject_cast<QQuickItem*>(smokeFind(root, "composer"));
        auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "toastStack"));
        if (!composer || !stack) return;
        const qreal toastBottom = stack->mapToScene(QPointF(0, stack->height())).y();
        if (toastBottom > composer->mapToScene(QPointF(0, 0)).y() + 0.5)
            smokeFail("Messages: a toast covers the message box");
        QMetaObject::invokeMethod(smokeFind(root, "toast"), "clear");
    });

    // Regression: deleting your own comment had no confirmation.
    auto smokeComment = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed"))); });
    steps->push_back([root, smokeComment] {
        const auto cards = smokeItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Community: no posts"); return; }
        *smokeComment = mw::AppContext::instance()->posts()->addComment(
            cards.constFirst()->property("postId").toInt(), QStringLiteral("Smoke comment"));
        QMetaObject::invokeMethod(cards.constFirst(), "deleteCommentRequested", Q_ARG(int, *smokeComment));
    });
    steps->push_back([root, smokeComment] {
        QObject* dialog = smokeFind(root, "deleteCommentDialog");
        if (!dialog || !dialog->property("visible").toBool())
            smokeFail("Community: deleting a comment didn't ask first");
        if (smokeScalar(QStringLiteral("SELECT deleted FROM post_comments WHERE id = %1").arg(*smokeComment)) != 0)
            smokeFail("Community: the comment was deleted without confirmation");
        if (dialog) QMetaObject::invokeMethod(dialog, "close");
    });

    // Regression: a post that started in a right-to-left script laid every
    // paragraph out right to left, reordering a later English line.
    steps->push_back([root] {
        mw::AppContext::instance()->posts()->createPost(QString::fromUtf8("שלום עולם\n\nHello world 🙂"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed")));
    });
    steps->push_back([root] {
        bool checked = false;
        for (QObject* body : smokeItems(root, "postBody")) {
            QList<QQuickItem*> lines;
            for (QQuickItem* c : qobject_cast<QQuickItem*>(body)->childItems())
                if (c->inherits("QQuickText")) lines << c;
            if (lines.size() != 3 || !lines.first()->property("text").toString().startsWith(QString::fromUtf8("שלום")))
                continue;
            checked = true;
            if (lines.first()->property("effectiveHorizontalAlignment").toInt() != Qt::AlignRight
                || lines.last()->property("effectiveHorizontalAlignment").toInt() != Qt::AlignLeft)
                smokeFail("Community: a post's paragraphs don't each take their own direction");
        }
        if (!checked) smokeFail("Community: the mixed-direction post isn't shown");
    });

    // Regression: on a public profile's Posts tab, a commenter's name looked
    // like a link (underline, hand cursor) but clicking it did nothing.
    auto profileOwner = std::make_shared<int>(0);
    auto commenter = std::make_shared<int>(0);
    steps->push_back([root, profileOwner] {
        const int me = mw::AppContext::instance()->session()->currentUserId();
        *profileOwner = smokeScalar(QStringLiteral(
            "SELECT author_id FROM posts WHERE author_id <> %1 ORDER BY id LIMIT 1").arg(me));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("user:%1").arg(*profileOwner)));
    });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "userProfilePage");
        if (!page) { smokeFail("Public profile: page not found"); return; }
        page->setProperty("tab", 3);
    });
    steps->push_back([root, profileOwner, commenter] {
        const auto cards = smokeItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Public profile: no posts on the Posts tab"); return; }
        const int me = mw::AppContext::instance()->session()->currentUserId();
        *commenter = smokeScalar(QStringLiteral("SELECT id FROM users WHERE id NOT IN (%1, %2) ORDER BY id LIMIT 1")
                                     .arg(*profileOwner).arg(me));
        QMetaObject::invokeMethod(cards.constFirst(), "authorClicked", Q_ARG(int, *commenter));
    });
    steps->push_back([root, commenter] {
        if (root->property("currentTarget").toString() != QStringLiteral("user:%1").arg(*commenter))
            smokeFail("Public profile: a commenter's name on the Posts tab doesn't open their profile");
    });

    // Regression: clicking an author's or commenter's name in Community
    // called a function that no longer existed (a TypeError), so it did
    // nothing. Someone else's name opens their profile, your own your Profile.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed"))); });
    steps->push_back([root, commenter] {
        const auto cards = smokeItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Community: no posts"); return; }
        QMetaObject::invokeMethod(cards.constFirst(), "authorClicked", Q_ARG(int, *commenter));
    });
    steps->push_back([root, commenter] {
        if (root->property("currentTarget").toString() != QStringLiteral("user:%1").arg(*commenter))
            smokeFail("Community: an author's name doesn't open their profile");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed")));
    });
    steps->push_back([root] {
        const auto cards = smokeItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Community: no posts"); return; }
        QMetaObject::invokeMethod(cards.constFirst(), "authorClicked",
                                  Q_ARG(int, mw::AppContext::instance()->session()->currentUserId()));
    });
    steps->push_back([root] {
        if (root->property("currentTarget").toString() != QLatin1String("profile"))
            smokeFail("Community: your own name doesn't open your Profile");
    });

    // Regression: "New comment on your post" opened Community at the top
    // with every thread closed. It opens on the post, its comments shown.
    auto commentedPost = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed"))); });
    steps->push_back([root, commentedPost] {
        const auto cards = smokeItems(root, "postCard");
        if (cards.isEmpty()) { smokeFail("Community: no posts"); return; }
        // The oldest post, far down the feed.
        *commentedPost = cards.constLast()->property("postId").toInt();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications")));
    });
    steps->push_back([root, commentedPost] {
        QObject* page = smokeFind(root, "notificationsPage");
        QVariant target;
        if (!page || !QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, target),
                                                Q_ARG(QVariant, QStringLiteral("comment")), Q_ARG(QVariant, *commentedPost),
                                                Q_ARG(QVariant, QStringLiteral("New comment on your post")))
            || target.toString() != QStringLiteral("feed:post:%1").arg(*commentedPost))
            smokeFail("Notifications: a comment notification doesn't lead to the post");
        // A moderator's notices (the server's 20261222000000_admins.sql), each
        // with the warning icon: an edited job opens; a removed comment opens
        // its post while it is still there, else Community, as a removed post
        // does; a removed job leads nowhere.
        const auto moderation = [page](int link, const QString& title) {
            QVariant to, icon;
            if (page) {
                QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, to),
                                          Q_ARG(QVariant, QStringLiteral("moderation")), Q_ARG(QVariant, link),
                                          Q_ARG(QVariant, title));
                QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, icon),
                                          Q_ARG(QVariant, QStringLiteral("moderation")), Q_ARG(QVariant, title));
            }
            if (icon.toString() != QLatin1String("circle-alert"))
                smokeFail(qPrintable(QStringLiteral("Notifications: \"%1\" doesn't show the warning icon").arg(title)));
            return to.toString();
        };
        const QString edited = QStringLiteral("Job edited by a moderator");
        const QString jobGone = QStringLiteral("Job removed by a moderator");
        const QString postGone = QStringLiteral("Post removed by a moderator");
        const QString commentGone = QStringLiteral("Comment removed by a moderator");
        if (moderation(7, edited) != QLatin1String("jobDetail:7") || moderation(0, edited) != QString())
            smokeFail("Notifications: a moderator's edit doesn't open the job");
        if (moderation(7, jobGone) != QString() || moderation(0, jobGone) != QString())
            smokeFail("Notifications: a job a moderator removed leads somewhere");
        if (moderation(0, postGone) != QLatin1String("feed"))
            smokeFail("Notifications: a post a moderator removed doesn't open Community");
        if (moderation(*commentedPost, commentGone) != QStringLiteral("feed:post:%1").arg(*commentedPost))
            smokeFail("Notifications: a comment a moderator removed doesn't open its post");
        if (moderation(987654321, commentGone) != QLatin1String("feed") || moderation(0, commentGone) != QLatin1String("feed"))
            smokeFail("Notifications: a removed comment whose post is gone doesn't open Community");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed:post:%1").arg(*commentedPost)));
    });
    // Feed keeps scrolling to the post for up to a second while the thread
    // lays out; check once that has settled, even on a slow runner.
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, commentedPost] {
        auto* scroll = qobject_cast<QQuickItem*>(smokeFind(root, "feedScroll"));
        QQuickItem* card = nullptr;
        for (QObject* c : smokeItems(root, "postCard"))
            if (c->property("postId").toInt() == *commentedPost) card = qobject_cast<QQuickItem*>(c);
        if (!scroll || !card) { smokeFail("Community: the commented post isn't shown"); return; }
        if (!card->property("showComments").toBool())
            smokeFail("Community: opening a comment notification didn't show the post's comments");
        // Near the top, or wholly in view where the page ends below it.
        const qreal top = card->mapToItem(scroll, QPointF(0, 0)).y();
        if (top < 0 || (top > scroll->height() / 2 && top + card->height() > scroll->height()))
            smokeFail("Community: opening a comment notification didn't scroll to the post");
    });
    // Regression: opened from the keyboard, Community scrolled to the post
    // but focus went to the post box at the top of the page, out of sight,
    // so the next Tab lost the place. Focus goes to the post itself.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications"))); });
    steps->push_back([root, commentedPost] {
        const auto rows = smokePageItems(root, "notificationRow");
        if (rows.isEmpty()) { smokeFail("Notifications: no notification rows"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        qobject_cast<QQuickItem*>(rows.constFirst())->forceActiveFocus(Qt::TabFocusReason);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed:post:%1").arg(*commentedPost)));
    });
    steps->push_back([] {});   // the post's thread and the posts above it settle
    steps->push_back([root, commentedPost] {
        auto* scroll = qobject_cast<QQuickItem*>(smokeFind(root, "feedScroll"));
        QQuickItem* card = nullptr;
        for (QObject* c : smokeItems(root, "postCard"))
            if (c->property("postId").toInt() == *commentedPost) card = qobject_cast<QQuickItem*>(c);
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        if (!scroll || !card || !focused) { smokeFail("Community: no post or no focus after a keyboard open"); }
        else if (!card->isAncestorOf(focused)) {
            smokeFail("Community: opening a comment notification from the keyboard didn't focus the post");
        } else {
            const qreal top = focused->mapToItem(scroll, QPointF(0, 0)).y();
            if (top < 0 || top + focused->height() > scroll->height())
                smokeFail("Community: the post focused from a comment notification is out of sight");
        }
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: a comment notification for a post that was deleted since
    // opened Community at the top, with nothing said. The page says the post
    // is no longer available; it says nothing for a post that is there.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed:post:999999")));
    });
    steps->push_back([root, commentedPost] {
        if (smokePageItems(root, "postUnavailable").isEmpty())
            smokeFail("Community: opening a deleted post's notification doesn't say the post is gone");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed:post:%1").arg(*commentedPost)));
    });
    steps->push_back([root] {
        if (!smokePageItems(root, "postUnavailable").isEmpty())
            smokeFail("Community: a post that is there is said to be gone");
        // Older than the newest 200 posts (the feed's first load): still
        // there, and shown.
        mw::Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 205) "
            "INSERT INTO posts(author_id, body, created_at) "
            "SELECT (SELECT id FROM users WHERE email = 'employer2@demo.cz'), 'Smoke newer post ' || v, "
            "       strftime('%s', 'now') + v FROM n"));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    steps->push_back([root, commentedPost] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed:post:%1").arg(*commentedPost)));
    });
    steps->push_back([root, commentedPost] {
        if (!smokePageItems(root, "postUnavailable").isEmpty())
            smokeFail("Community: a post older than the newest 200 is said to be gone");
        bool shown = false;
        for (QObject* c : smokePageItems(root, "postCard"))
            shown = shown || c->property("postId").toInt() == *commentedPost;
        if (!shown) smokeFail("Community: a post older than the newest 200 isn't shown when opened");
        mw::Database::exec(QStringLiteral("DELETE FROM posts WHERE body LIKE 'Smoke newer post %'"));
        mw::AppContext::instance()->refreshAll();
    });

    // Regression: a post's "More actions" menu couldn't be used from the
    // keyboard: its items never took focus, Escape didn't close it, and it
    // stayed open while Tab went on through the page.
    auto menuCard = std::make_shared<QPointer<QQuickItem>>();
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed"))); });
    steps->push_back([root, menuCard] {
        for (QObject* c : smokeItems(root, "postCard"))
            if (!c->property("mine").toBool()) { *menuCard = qobject_cast<QQuickItem*>(c); break; }
        if (!*menuCard) { smokeFail("Community: no one else's post"); return; }
        auto* button = (*menuCard)->findChild<QQuickItem*>(QStringLiteral("postMoreButton"));
        if (!button) { smokeFail("Community: a post has no More actions button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        button->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, button);
    });
    auto postMenuFocus = [root](const char* label) -> QQuickItem* {
        QQuickItem* focused = qobject_cast<QQuickWindow*>(root)->activeFocusItem();
        if (!focused || focused->objectName() != QLatin1String("postMenuItem")
            || !focused->property("accessibleName").toString().startsWith(QLatin1String(label)))
            return nullptr;
        return focused;
    };
    steps->push_back([menuCard, postMenuFocus, root] {
        if (!*menuCard) return;
        QObject* menu = (*menuCard)->findChild<QObject*>(QStringLiteral("postMenu"));
        if (!menu || !menu->property("opened").toBool()) { smokeFail("Community: Space on More actions didn't open the menu"); return; }
        smokeCheckPopupMenu(menu, QStringLiteral("Community: More actions"));
        QQuickItem* first = postMenuFocus("Report");
        if (!first) { smokeFail("Community: the post menu opened from the keyboard doesn't focus its first item"); return; }
        smokeKey(root, Qt::Key_Down, first);
        QQuickItem* second = postMenuFocus("Block");
        if (!second) { smokeFail("Community: Down doesn't move to the next item of the post menu"); return; }
        smokeKey(root, Qt::Key_Tab, second);
        QQuickItem* wrapped = postMenuFocus("Report");
        if (!wrapped) { smokeFail("Community: Tab doesn't stay within the post menu"); return; }
        smokeKey(root, Qt::Key_Up, wrapped);
        if (!postMenuFocus("Block")) smokeFail("Community: Up doesn't move between the post menu's items");
        auto* content = menu->property("contentItem").value<QQuickItem*>();
        if (content && content->parentItem()) smokeKey(root, Qt::Key_Escape, content->parentItem());
    });
    steps->push_back([menuCard, root] {
        if (!*menuCard) return;
        QObject* menu = (*menuCard)->findChild<QObject*>(QStringLiteral("postMenu"));
        auto* button = (*menuCard)->findChild<QQuickItem*>(QStringLiteral("postMoreButton"));
        if (!menu || menu->property("opened").toBool()) {
            smokeFail("Community: Escape didn't close the post menu");
            if (menu) QMetaObject::invokeMethod(menu, "close");
        }
        if (!button || !button->hasActiveFocus())
            smokeFail("Community: closing the post menu with Escape didn't give focus back to More actions");
        if (button) smokeKey(root, Qt::Key_Return, button);
    });
    // Focus leaving the open menu (a click elsewhere) closes it.
    steps->push_back([menuCard, root] {
        if (!*menuCard) return;
        QObject* menu = (*menuCard)->findChild<QObject*>(QStringLiteral("postMenu"));
        if (!menu || !menu->property("opened").toBool()) { smokeFail("Community: Return on More actions didn't open the menu"); return; }
        QObject* other = nullptr;
        for (QObject* c : smokeItems(root, "postCard"))
            if (c != menuCard->data()) other = c->findChild<QQuickItem*>(QStringLiteral("postMoreButton"));
        if (auto* item = qobject_cast<QQuickItem*>(other)) item->forceActiveFocus(Qt::TabFocusReason);
    });
    steps->push_back([menuCard] {
        if (!*menuCard) return;
        QObject* menu = (*menuCard)->findChild<QObject*>(QStringLiteral("postMenu"));
        if (menu && menu->property("opened").toBool()) {
            smokeFail("Community: the post menu stays open after focus left it");
            QMetaObject::invokeMethod(menu, "close");
        }
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: the focus ring on a notification row was cut off by the
    // list: no sides on any row, no top edge on the first.
    steps->push_back([root] {
        mw::AppContext::instance()->input()->setKeyboard(true);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications")));
    });
    steps->push_back([root] {
        auto* list = qobject_cast<QQuickItem*>(smokeFind(root, "notificationsList"));
        const auto rows = smokeItems(root, "notificationRow");
        if (!list || rows.isEmpty()) { smokeFail("Notifications: no notification rows"); return; }
        int checked = 0;
        for (QObject* o : rows) {
            auto* row = qobject_cast<QQuickItem*>(o);
            QQuickItem* ring = nullptr;
            for (QQuickItem* c : row->childItems())
                if (QByteArray(c->metaObject()->className()).startsWith("FocusRing")) ring = c;
            if (!ring) { smokeFail("Notifications: a row has no focus ring"); return; }
            const QRectF r = ring->mapRectToItem(list, QRectF(0, 0, ring->width(), ring->height()));
            if (r.bottom() > list->height()) continue;   // below the fold
            ++checked;
            if (r.left() < -0.5 || r.right() > list->width() + 0.5 || r.top() < -0.5) {
                smokeFail("Notifications: the list cuts off a row's focus ring");
                break;
            }
        }
        if (checked == 0) smokeFail("Notifications: no row in view to check");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: Edit profile at the smallest window size hid Save and
    // Cancel below the fold with no scroll bar; Return in a one-line field
    // didn't save; closing the dialog dropped keyboard focus, so the next
    // Tab started over at the sidebar.
    // Regression: "Blocked users in Settings" (an inbox emptied by a block)
    // opened Settings at the top, with Blocked users far out of view.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("settings:blocked")));
    });
    steps->push_back([root] {
        auto* flick = qobject_cast<QQuickItem*>(smokeFind(root, "settingsFlick"));
        auto* section = qobject_cast<QQuickItem*>(smokeFind(root, "blockedSection"));
        if (!flick || !section) { smokeFail("Settings: no Blocked users section"); return; }
        const qreal top = section->mapToItem(flick, QPointF(0, 0)).y();
        if (top < 0 || top > flick->height() / 2)
            smokeFail("Settings: the Blocked users link didn't scroll to Blocked users");
    });

    auto savedSize = std::make_shared<QSize>();
    steps->push_back([root, savedSize] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        *savedSize = window->size();
        window->resize(1024, 640);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("profile")));
    });
    steps->push_back([root] {
        auto* button = qobject_cast<QQuickItem*>(smokeFind(root, "editProfileButton"));
        if (!button) { smokeFail("Profile: no Edit profile button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        button->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space);
    });
    steps->push_back([root] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        auto* save = qobject_cast<QQuickItem*>(smokeFind(root, "dialogConfirmButton"));
        auto* phone = smokeFind(root, "phoneField");
        if (!save || !phone || !save->isVisible()) { smokeFail("Profile: Edit profile didn't open"); return; }
        if (save->mapToScene(QPointF(0, save->height())).y() > window->height())
            smokeFail("Profile: Edit profile's Save button is below the window at 1024x640");
        // Regression: an empty or over-long name only greyed Save, or was
        // refused below the buttons; a bad phone number was reported twice.
        QObject* name = smokeFind(root, "nameField");
        if (!name) { smokeFail("Profile: no name field"); return; }
        const QString realName = name->property("text").toString();
        auto expectInvalid = [&](const QString& nameText, const QString& phoneText, QObject* faulty) {
            name->setProperty("text", nameText);
            phone->setProperty("text", phoneText);
            if (faulty->property("errorText").toString().isEmpty() || save->property("enabled").toBool())
                smokeFail(qPrintable(QStringLiteral("Profile: Edit profile accepts name \"%1\", phone \"%2\" "
                                                    "or doesn't mark the field").arg(nameText, phoneText)));
        };
        expectInvalid(QString(), QString(), name);
        expectInvalid(QString(90, QLatin1Char('x')), QString(), name);
        expectInvalid(realName, QStringLiteral("abc"), phone);
        name->setProperty("text", realName);
        phone->setProperty("text", QStringLiteral("+420 777 999 888"));
        // Regression: the same skill twice ("maths" and "Maths") counted as
        // two, refusing 15 skills as "more than 15"; they save as one.
        if (QObject* skills = smokeFind(root, "skillsField")) {
            const QString realSkills = skills->property("text").toString();
            const QString fifteen = QStringLiteral("maths, english, tutoring, piano, guitar, chess, python, html, css, "
                                                   "dogs, cats, gardening, photo, events, coffee");
            skills->setProperty("text", fifteen + QStringLiteral(", Maths"));
            if (!skills->property("errorText").toString().isEmpty() || !save->property("enabled").toBool())
                smokeFail("Profile: a repeated skill counts towards the limit of 15");
            skills->setProperty("text", fifteen + QStringLiteral(", chemistry"));
            if (skills->property("errorText").toString().isEmpty())
                smokeFail("Profile: 16 different skills are accepted");
            skills->setProperty("text", realSkills);
        } else {
            smokeFail("Profile: no skills field");
        }
        if (!save->property("enabled").toBool()) smokeFail("Profile: Save is disabled for a valid profile");
        if (auto* input = phone->property("field").value<QQuickItem*>()) input->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return);
    });
    steps->push_back([root, savedSize] {
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM profiles WHERE phone = '+420 777 999 888'")) != 1)
            smokeFail("Profile: Return in the Phone field didn't save");
        auto* button = qobject_cast<QQuickItem*>(smokeFind(root, "editProfileButton"));
        if (!button || !button->hasActiveFocus())
            smokeFail("Profile: closing Edit profile didn't give focus back to the Edit profile button");
        mw::AppContext::instance()->input()->setKeyboard(false);
        qobject_cast<QQuickWindow*>(root)->resize(*savedSize);
    });

    // Regression: "New review" opened the job page, which shows the
    // employer's reputation, not the review the worker received.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications"))); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "notificationsPage");
        QVariant target;
        if (!page || !QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, target),
                                                Q_ARG(QVariant, QStringLiteral("review")), Q_ARG(QVariant, 1),
                                                Q_ARG(QVariant, QStringLiteral("New review")))
            || target.toString() != QLatin1String("profile"))
            smokeFail("Notifications: a review notification doesn't open the profile");
    });

    // Regression: opening a job from Find work with the keyboard left no
    // control focused, so the next Tab started over at the sidebar; Back did
    // the same. Focus goes to the start of the new page, and Back returns it
    // to the job's card.
    auto openedJob = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find"))); });
    steps->push_back([root, openedJob] {
        const auto cards = smokeItems(root, "jobCard");
        QQuickItem* card = nullptr;   // the last one, below the fold
        for (QObject* c : cards)
            if (c->property("_jobId").toInt() > 0) card = qobject_cast<QQuickItem*>(c);
        if (!card) { smokeFail("Find work: no job card to open"); return; }
        *openedJob = card->property("_jobId").toInt();
        mw::AppContext::instance()->input()->setKeyboard(true);
        card->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, card);
    });
    steps->push_back([root] {
        if (!root->property("currentTarget").toString().startsWith(QLatin1String("jobDetail")))
            { smokeFail("Find work: Return on a job card didn't open the job"); return; }
        QQuickItem* focused = smokeFocusedInPage(root);
        if (!focused) { smokeFail("Job detail: opened from the keyboard, no control on the page has focus"); return; }
        smokeKey(root, Qt::Key_Return, focused);   // the page starts with Back
    });
    steps->push_back([root, openedJob] {
        if (root->property("currentTarget").toString() != QLatin1String("find"))
            { smokeFail("Job detail: Return on the first control didn't go Back"); return; }
        QQuickItem* focused = smokeFocusedInPage(root);
        if (!focused) smokeFail("Find work: after Back from the keyboard, no control on the page has focus");
        else if (focused->objectName() != QLatin1String("jobCard") || focused->property("_jobId").toInt() != *openedJob)
            smokeFail("Find work: after Back, focus isn't on the job's card");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });
    // Regression: where the opener was stayed stored after Back used it, and
    // wasn't replaced when a page was opened with the mouse. Open a job from
    // the keyboard, click Back, click another job, then go Back from the
    // keyboard: focus (and the scroll) returned to the first job's card, not
    // the one opened last. With no stored place, Back starts at the top.
    steps->push_back([root, openedJob] {
        QQuickItem* card = nullptr;
        for (QObject* c : smokePageItems(root, "jobCard"))
            if (c->property("_jobId").toInt() == *openedJob) card = qobject_cast<QQuickItem*>(c);
        if (!card) { smokeFail("Find work: the job card is gone after Back"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        card->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, card);
    });
    steps->push_back([root] {
        if (!root->property("currentTarget").toString().startsWith(QLatin1String("jobDetail")))
            { smokeFail("Find work: Return on a job card didn't open the job"); return; }
        mw::AppContext::instance()->input()->setKeyboard(false);
        QMetaObject::invokeMethod(root, "goBack");   // Back clicked with the mouse
    });
    steps->push_back([root, openedJob] {
        int other = 0;
        for (QObject* c : smokeItems(root, "jobCard"))
            if (const int id = c->property("_jobId").toInt(); id > 0 && id != *openedJob) { other = id; break; }
        if (!other) { smokeFail("Find work: no second job card to open"); return; }
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(other)));
    });
    steps->push_back([root] {
        if (!root->property("currentTarget").toString().startsWith(QLatin1String("jobDetail")))
            { smokeFail("Find work: a mouse click didn't open the job"); return; }
        auto* stack = qobject_cast<QQuickItem*>(smokeFind(root, "contentStack"));
        auto* page = stack ? stack->property("currentItem").value<QQuickItem*>() : nullptr;
        QQuickItem* back = nullptr;
        for (QObject* o : smokeItems(root, nullptr))
            if (auto* item = qobject_cast<QQuickItem*>(o); item && page && page->isAncestorOf(item)
                && item->isVisible() && item->activeFocusOnTab() && item->property("text").toString() == QLatin1String("Back"))
                { back = item; break; }
        if (!back) { smokeFail("Job detail: no Back link"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        back->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, back);
    });
    steps->push_back([root, openedJob] {
        if (root->property("currentTarget").toString() != QLatin1String("find"))
            { smokeFail("Job detail: Return on Back didn't go Back"); return; }
        QQuickItem* focused = smokeFocusedInPage(root);
        if (!focused) smokeFail("Find work: after Back from a mouse-opened job, no control on the page has focus");
        else if (focused->objectName() == QLatin1String("jobCard") && focused->property("_jobId").toInt() == *openedJob)
            smokeFail("Find work: after Back from a mouse-opened job, focus went to the card opened earlier");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: an action that removes the focused control (unsaving a job
    // in Saved jobs, unblocking someone in Settings) dropped focus to
    // nowhere, and the next Tab started over at the sidebar. Focus moves to
    // the control that took its place or the next one on the page.
    steps->push_back([root] {
        auto* saved = mw::AppContext::instance()->saved();
        for (int id : { 1, 2, 3 })
            if (!saved->isSaved(id)) saved->toggle(id);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("saved")));
    });
    // Regression: after unsaving, focus landed on the next job's star, so a
    // second Space removed another job with no way to undo it. Focus moves
    // to the card that took the removed job's place, which only opens it.
    auto unsavedJob = std::make_shared<int>(0);
    steps->push_back([root, unsavedJob] {
        const auto stars = smokePageItems(root, "jobCardSaveButton");
        auto* star = stars.isEmpty() ? nullptr : qobject_cast<QQuickItem*>(stars.constFirst());
        if (!star) { smokeFail("Saved jobs: no star to unsave with"); return; }
        for (QQuickItem* p = star->parentItem(); p; p = p->parentItem())
            if (p->objectName() == QLatin1String("jobCard")) { *unsavedJob = p->property("_jobId").toInt(); break; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        star->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, star);
    });
    steps->push_back([root, unsavedJob] {
        QQuickItem* focused = smokeFocusedInPage(root);
        const auto* saved = mw::AppContext::instance()->saved();
        if (!focused) smokeFail("Saved jobs: unsaving a job from the keyboard dropped focus off the page");
        else if (focused->objectName() == QLatin1String("jobCardSaveButton"))
            smokeFail("Saved jobs: after unsaving, focus is on another job's star");
        else if (focused->objectName() != QLatin1String("jobCard")
                 || !saved->isSaved(focused->property("_jobId").toInt()))
            smokeFail("Saved jobs: after unsaving, focus isn't on the next saved job's card");
        if (*unsavedJob <= 0 || saved->isSaved(*unsavedJob))
            smokeFail("Saved jobs: Space on the star didn't unsave the job");
    });
    auto unblockId = std::make_shared<int>(0);
    steps->push_back([root, unblockId] {
        *unblockId = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer2@demo.cz'"));
        mw::AppContext::instance()->safety()->block(*unblockId);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("settings")));
    });
    steps->push_back([root] {
        const auto buttons = smokePageItems(root, "unblockButton");
        auto* button = buttons.isEmpty() ? nullptr : qobject_cast<QQuickItem*>(buttons.constFirst());
        if (!button) { smokeFail("Settings: no Unblock button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        button->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, button);
    });
    steps->push_back([root, unblockId] {
        if (mw::AppContext::instance()->safety()->isBlocked(*unblockId))
            smokeFail("Settings: Space on Unblock didn't unblock");
        if (!smokeFocusedInPage(root))
            smokeFail("Settings: unblocking from the keyboard dropped focus off the page");
        if (!smokeToasts(root).join(QLatin1Char('|')).contains(QLatin1String("Unblocked")))
            smokeFail("Settings: Unblock doesn't say it worked");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: in the collapsed sidebar, an icon focused from the keyboard
    // showed no name; the tooltip only came up on mouse hover.
    steps->push_back([root] {
        QObject* sidebar = smokeFind(root, "sidebar");
        const auto rows = smokeItems(root, "sidebarRow_find");
        if (!sidebar || rows.isEmpty()) { smokeFail("Sidebar: no sidebar or Find work row"); return; }
        sidebar->setProperty("collapsed", true);
        mw::AppContext::instance()->input()->setKeyboard(true);
        qobject_cast<QQuickItem*>(rows.constFirst())->forceActiveFocus(Qt::TabFocusReason);
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});   // the tooltip's delay, on slow runners too
    steps->push_back([root] {
        const auto rows = smokeItems(root, "sidebarRow_find");
        QObject* tip = rows.isEmpty() ? nullptr : rows.first()->findChild<QObject*>(QStringLiteral("sidebarTip_find"));
        if (!tip || !tip->property("opened").toBool())
            smokeFail("Sidebar: a collapsed icon focused from the keyboard shows no tooltip");
        smokeFind(root, "sidebar")->setProperty("collapsed", false);
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: an icon-only button named itself in a tooltip on mouse
    // hover only, so tabbing to it gave no hint what it does.
    steps->push_back([root] {
        auto* toggle = qobject_cast<QQuickItem*>(smokeFind(root, "sidebarCollapseButton"));
        if (!toggle) { smokeFail("Sidebar: no collapse button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        toggle->forceActiveFocus(Qt::TabFocusReason);
    });
    // The tooltip's 600 ms delay, with room for a slow runner.
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        auto* toggle = smokeFind(root, "sidebarCollapseButton");
        QObject* tip = toggle ? toggle->property("toolTipItem").value<QObject*>() : nullptr;
        if (!tip || !tip->property("opened").toBool())
            smokeFail("Sidebar: the collapse button focused from the keyboard shows no tooltip");
        auto* bell = qobject_cast<QQuickItem*>(smokeFind(root, "notificationsBell"));
        if (!bell) { smokeFail("Top bar: no notifications bell"); return; }
        bell->forceActiveFocus(Qt::TabFocusReason);
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});   // the tooltip's delay, on slow runners too
    steps->push_back([root] {
        auto* bell = smokeFind(root, "notificationsBell");
        QObject* tip = bell ? bell->property("toolTipItem").value<QObject*>() : nullptr;
        if (!tip || !tip->property("opened").toBool())
            smokeFail("Top bar: the bell focused from the keyboard shows no tooltip");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: Return on the top bar's bell opened Notifications but left
    // focus on the bell, so reaching the notifications took a Tab through
    // the rest of the top bar and the sidebar. The bell has one page, so
    // focus goes into it. The sidebar keeps focus on its item, for moving on
    // through the sidebar.
    steps->push_back([root] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
        auto* bell = qobject_cast<QQuickItem*>(smokeFind(root, "notificationsBell"));
        if (!bell) { smokeFail("Top bar: no notifications bell"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        bell->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, bell);
    });
    steps->push_back([root] {
        if (root->property("currentTarget").toString() != QLatin1String("notifications"))
            smokeFail("Top bar: Return on the bell didn't open Notifications");
        else if (!smokeFocusedInPage(root))
            smokeFail("Top bar: Notifications opened from the bell with the keyboard has no control focused");
        auto* row = qobject_cast<QQuickItem*>(smokeItems(root, "sidebarRow_find").value(0));
        if (!row) { smokeFail("Sidebar: no Find work row"); return; }
        row->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Return, row);
    });
    steps->push_back([root] {
        auto* row = qobject_cast<QQuickItem*>(smokeItems(root, "sidebarRow_find").value(0));
        if (root->property("currentTarget").toString() != QLatin1String("find"))
            smokeFail("Sidebar: Return on Find work didn't open it");
        else if (!row || !row->hasActiveFocus())
            smokeFail("Sidebar: opening a page from the keyboard moved focus off the sidebar");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Regression: Saved jobs, My applications and Community built a row for
    // every saved job, application and post at once, so a few hundred froze
    // the window as Find work and My jobs did. Each builds one page with a
    // "Show more" button under it, and a new post on Community keeps the
    // cards already built (an open comment thread stays open).
    auto bulkJobsFrom = std::make_shared<int>(0);
    steps->push_back([root, bulkJobsFrom] {
        *bulkJobsFrom = smokeScalar(QStringLiteral("SELECT COALESCE(MAX(id), 0) + 1 FROM jobs"));
        const QString worker = QStringLiteral("(SELECT id FROM users WHERE email = 'worker1@demo.cz')");
        const QString employer = QStringLiteral("(SELECT id FROM users WHERE email = 'employer2@demo.cz')");
        mw::Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 70) "
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
            "                 duration, status, created_at) "
            "SELECT %1, 'Smoke paged job ' || v, 'A job in a long list.', 'Gardening', 'Praha', 'hourly', 150, "
            "       'Two hours', 'open', 1000 + v FROM n").arg(employer));
        mw::Database::exec(QStringLiteral(
            "INSERT INTO saved_jobs(user_id, job_id, saved_at) SELECT %1, id, 2000 + id FROM jobs "
            "WHERE title LIKE 'Smoke paged job %'").arg(worker));
        mw::Database::exec(QStringLiteral(
            "INSERT INTO applications(job_id, worker_id, cover_message, status, created_at, updated_at) "
            "SELECT id, %1, '', CASE WHEN id % 2 = 0 THEN 'pending' ELSE 'rejected' END, 3000 + id, 3000 + id "
            "FROM jobs WHERE title LIKE 'Smoke paged job %'").arg(worker));
        mw::Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 70) "
            "INSERT INTO posts(author_id, body, created_at) SELECT %1, 'Smoke paged post ' || v, 1000 + v FROM n")
                               .arg(employer));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("saved")));
    });
    // Pressed from the keyboard, each "Show more" moves focus to a Tab stop
    // in the first row it added: on Community it went to the post card
    // itself, which can't take Tab focus, so no focus ring showed anywhere.
    auto rowsBefore = std::make_shared<QList<QPointer<QObject>>>();
    steps->push_back([root, rowsBefore] {
        const int cards = smokePageItems(root, "jobCard").size();
        if (cards == 0 || cards > 25)
            smokeFail(qPrintable(QStringLiteral("Saved jobs: %1 cards built at once").arg(cards)));
        QObject* more = smokePageItems(root, "showMoreSaved").value(0);
        if (!more) { smokeFail("Saved jobs: no Show more jobs button under a long list"); return; }
        smokeShowMoreFromKeyboard(root, more, "jobCard", *rowsBefore);
    });
    steps->push_back([root, rowsBefore] {
        const int cards = smokePageItems(root, "jobCard").size();
        if (cards <= 25 || cards > 45)
            smokeFail(qPrintable(QStringLiteral("Saved jobs: Show more jobs left %1 cards").arg(cards)));
        if (!smokeFocusInNewRow(root, "jobCard", *rowsBefore))
            smokeFail("Saved jobs: after Show more jobs from the keyboard, focus isn't on a new job");
        mw::AppContext::instance()->input()->setKeyboard(false);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("applications")));
    });
    auto appRows = std::make_shared<int>(0);
    steps->push_back([root, appRows, rowsBefore] {
        *appRows = smokePageItems(root, "applicationRow").size();
        // Active and Finished build one page each.
        if (*appRows == 0 || *appRows > 45)
            smokeFail(qPrintable(QStringLiteral("My applications: %1 rows built at once").arg(*appRows)));
        QObject* more = smokePageItems(root, "showMoreApplications").value(0);
        if (!more) { smokeFail("My applications: no Show more applications button under a long group"); return; }
        smokeShowMoreFromKeyboard(root, more, "applicationRow", *rowsBefore);
    });
    steps->push_back([root, appRows, rowsBefore] {
        const int rows = smokePageItems(root, "applicationRow").size();
        if (rows <= *appRows || rows > *appRows + 20)
            smokeFail(qPrintable(QStringLiteral("My applications: Show more applications went from %1 rows to %2")
                                     .arg(*appRows).arg(rows)));
        if (!smokeFocusInNewRow(root, "applicationRow", *rowsBefore))
            smokeFail("My applications: after Show more applications from the keyboard, focus isn't on a new row");
        mw::AppContext::instance()->input()->setKeyboard(false);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("feed")));
    });
    auto firstPost = std::make_shared<QPointer<QObject>>();
    steps->push_back([root, firstPost, rowsBefore] {
        const auto cards = smokePageItems(root, "postCard");
        if (cards.isEmpty() || cards.size() > 25)
            smokeFail(qPrintable(QStringLiteral("Community: %1 post cards built at once").arg(cards.size())));
        *firstPost = cards.value(0);
        QObject* more = smokePageItems(root, "showMorePosts").value(0);
        if (!more) { smokeFail("Community: no Show more posts button under a long feed"); return; }
        smokeShowMoreFromKeyboard(root, more, "postCard", *rowsBefore);
    });
    steps->push_back([root, firstPost, rowsBefore] {
        const int cards = smokePageItems(root, "postCard").size();
        if (cards <= 25 || cards > 45)
            smokeFail(qPrintable(QStringLiteral("Community: Show more posts left %1 cards").arg(cards)));
        if (!smokeFocusInNewRow(root, "postCard", *rowsBefore))
            smokeFail("Community: after Show more posts from the keyboard, focus isn't on a new post");
        mw::AppContext::instance()->input()->setKeyboard(false);
        if (*firstPost) (*firstPost)->setProperty("showComments", true);
        mw::AppContext::instance()->posts()->createPost(QStringLiteral("Smoke paged post, the newest"));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});   // slow runners
    steps->push_back([root, firstPost, bulkJobsFrom] {
        if (!*firstPost) smokeFail("Community: a new post built the cards already listed again");
        else if (!(*firstPost)->property("showComments").toBool())
            smokeFail("Community: a new post closed the comment thread open below it");
        const auto cards = smokePageItems(root, "postCard");
        QObject* top = cards.value(0);
        if (!top || !top->property("body").toString().contains(QLatin1String("the newest")))
            smokeFail("Community: the new post isn't at the top");
        mw::Database::exec(QStringLiteral("DELETE FROM posts WHERE body LIKE 'Smoke paged post%'"));
        mw::Database::exec(QStringLiteral("DELETE FROM jobs WHERE id >= %1 AND title LIKE 'Smoke paged job %'")
                               .arg(*bulkJobsFrom));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});

    steps->push_back([auth] { auth->logout(); });
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("employer1")); });
    for (const QString& page : employerPages) {
        steps->push_back([root, page] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, page)); });
        steps->push_back([root, page] {
            smokeCheckFocusRings(root, page);
            smokeCheckLayouts(root, page);
            smokeCheckIconTips(root, page);
            smokeCheckAccessibility(root, page);
        });
    }

    // Regression: long names, job titles, addresses and schedules (each
    // within what the forms accept) weren't cut short or wrapped where they
    // are shown on one line: on Home a name ran under the status badge and an
    // address under the pay figure, on Job details the address ran off the
    // window (and across the right column when wide), and on Profile a long
    // job title pushed the pay figure out of view. Every page that shows
    // them is checked at the smallest window and a wide one, as both roles.
    struct LongTextSaved { QList<QStringList> users; QList<QStringList> jobs; QSize size; };
    auto longText = std::make_shared<LongTextSaved>();
    steps->push_back([root, longText] {
        const QString word = QStringLiteral("Nejneobhospodařovávatelnějšími");
        // A spaceless name or title can only be cut short; one with spaces
        // tests the same as well.
        const QString spaced = QStringLiteral("Základní umělecká škola Nejsvětější Trojice "
                                              "při Kongregaci sester Vršovice Základní umělecká");
        const QString spaceless = QString(word).repeated(5);
        const QString address = (QStringLiteral("Praha 10 – Vršovice, Kodaňská 1441/46, vchod ze dvora, "
                                                "třetí patro vlevo, zvonek ") + word + QLatin1Char(' ')).repeated(3);
        const struct { const char* email; QString name; } users[] = {
            { "employer1@demo.cz", spaced.left(80) },
            { "worker1@demo.cz", spaceless.left(80) },
            { "worker2@demo.cz", spaceless.left(80) },
        };
        for (const auto& u : users) {
            QSqlQuery q = mw::Database::prepared(QStringLiteral("SELECT id, full_name FROM users WHERE email = :e"));
            q.bindValue(QStringLiteral(":e"), QString::fromLatin1(u.email));
            if (!q.exec() || !q.next()) { smokeFail("Long text: a demo account is missing"); continue; }
            longText->users << QStringList{ q.value(0).toString(), q.value(1).toString() };
            QSqlQuery set = mw::Database::prepared(QStringLiteral("UPDATE users SET full_name = :n WHERE id = :id"));
            set.bindValue(QStringLiteral(":n"), u.name);
            set.bindValue(QStringLiteral(":id"), q.value(0));
            set.exec();
        }
        // Job 1 (employer1's, accepted for worker1) and the newest open jobs,
        // so "Recently published" shows the long address as well.
        QSqlQuery jobs(QStringLiteral(
            "SELECT id, title, location, duration FROM jobs WHERE id = 1 OR id IN "
            "(SELECT id FROM jobs WHERE status = 'open' ORDER BY created_at DESC LIMIT 3)"),
            mw::Database::db());
        while (jobs.next())
            longText->jobs << QStringList{ jobs.value(0).toString(), jobs.value(1).toString(),
                                           jobs.value(2).toString(), jobs.value(3).toString() };
        if (longText->jobs.size() < 2) smokeFail("Long text: not enough jobs to lengthen");
        for (const QStringList& j : std::as_const(longText->jobs)) {
            QSqlQuery set = mw::Database::prepared(QStringLiteral(
                "UPDATE jobs SET title = :t, location = :l, duration = :d WHERE id = :id"));
            set.bindValue(QStringLiteral(":t"), spaceless.left(120));
            set.bindValue(QStringLiteral(":l"), address.left(200));
            set.bindValue(QStringLiteral(":d"), (QStringLiteral("tři hodiny týdně ") + spaceless).left(100));
            set.bindValue(QStringLiteral(":id"), j.at(0));
            set.exec();
        }
        mw::AppContext::instance()->refreshAll();
        longText->size = qobject_cast<QQuickWindow*>(root)->size();
    });
    auto checkLongText = [steps, root](const QString& who, const QStringList& pages) {
        for (const QSize size : { QSize(1024, 640), QSize(2000, 1000) }) {
            steps->push_back([root, size] { qobject_cast<QQuickWindow*>(root)->resize(size); });
            for (const QString& page : pages) {
                steps->push_back([root, page] {
                    // "user:<email>" opens that account's public profile.
                    QString target = page;
                    if (page.contains(QLatin1Char('@')))
                        target = QStringLiteral("user:%1").arg(smokeScalar(
                            QStringLiteral("SELECT id FROM users WHERE email = '%1'").arg(page.mid(5))));
                    QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, target));
                });
                steps->push_back([root, page, who, size] {
                    smokeCheckLayouts(root, QStringLiteral("long text, %1's %2 at %3x%4")
                                                .arg(who, page).arg(size.width()).arg(size.height()));
                });
            }
        }
    };
    checkLongText(QStringLiteral("employer"),
                  { "home", "profile", "myJobs", "jobDetail:1", "user:worker1@demo.cz" });
    steps->push_back([auth] { auth->logout(); });
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("worker1")); });
    checkLongText(QStringLiteral("worker"),
                  { "home", "jobDetail:1", "applications", "user:employer1@demo.cz" });
    steps->push_back([root, auth, longText] {
        for (const QStringList& u : std::as_const(longText->users)) {
            QSqlQuery set = mw::Database::prepared(QStringLiteral("UPDATE users SET full_name = :n WHERE id = :id"));
            set.bindValue(QStringLiteral(":n"), u.at(1));
            set.bindValue(QStringLiteral(":id"), u.at(0));
            set.exec();
        }
        for (const QStringList& j : std::as_const(longText->jobs)) {
            QSqlQuery set = mw::Database::prepared(QStringLiteral(
                "UPDATE jobs SET title = :t, location = :l, duration = :d WHERE id = :id"));
            set.bindValue(QStringLiteral(":t"), j.at(1));
            set.bindValue(QStringLiteral(":l"), j.at(2));
            set.bindValue(QStringLiteral(":d"), j.at(3));
            set.bindValue(QStringLiteral(":id"), j.at(0));
            set.exec();
        }
        qobject_cast<QQuickWindow*>(root)->resize(longText->size);
        auth->logout();
    });
    steps->push_back([auth] { auth->loginAsDemo(QStringLiteral("employer1")); });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});

    // Regression: Publish on an empty form marked the fields in red, but a
    // screen reader heard only an empty field: the error is now the focused
    // field's accessible description.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        if (!page) { smokeFail("Post a job: no page"); return; }
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("open")));
        QObject* title = smokeFind(root, "titleField");
        auto* field = title ? title->property("field").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* a11y = field ? QAccessible::queryAccessibleInterface(field) : nullptr;
        const QString error = title ? title->property("errorText").toString() : QString();
        if (error.isEmpty() || !field->hasActiveFocus()) smokeFail("Post a job: an empty form didn't mark and focus Title");
        else if (!a11y || a11y->text(QAccessible::Name) != title->property("labelText").toString()
                 || a11y->text(QAccessible::Description) != error)
            smokeFail(qPrintable(QStringLiteral("Post a job: the focused Title field reads \"%1\" / \"%2\", not its label and error")
                                     .arg(a11y ? a11y->text(QAccessible::Name) : QString(),
                                          a11y ? a11y->text(QAccessible::Description) : QString())));
        for (const char* name : { "titleField", "descField", "scheduleField" })
            if (QObject* f = smokeFind(root, name)) f->setProperty("errorText", QString());
    });

    // Combo boxes named by their label lost their value: a screen reader
    // heard "Location" and never which one, even after changing it.
    auto comboName = [](QObject* root) -> QString {
        QObject* box = smokeFind(root, "locationBox");
        auto* control = box ? box->property("control").value<QQuickItem*>() : nullptr;
        QAccessibleInterface* a11y = control ? QAccessible::queryAccessibleInterface(control) : nullptr;
        return a11y ? a11y->text(QAccessible::Name) + QLatin1Char('|') + a11y->text(QAccessible::Value) : QString();
    };
    auto comboBefore = std::make_shared<QString>();
    steps->push_back([root, comboName, comboBefore] {
        QObject* box = smokeFind(root, "locationBox");
        auto* control = box ? box->property("control").value<QQuickItem*>() : nullptr;
        if (!control) { smokeFail("Post a job: no Location box"); return; }
        *comboBefore = box->property("currentText").toString();
        if (!comboName(root).contains(QLatin1String("Location")) || !comboName(root).contains(*comboBefore))
            smokeFail(qPrintable(QStringLiteral("Post a job: the Location box reads \"%1\", not its label and value").arg(comboName(root))));
        mw::AppContext::instance()->input()->setKeyboard(true);
        control->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Down, control);
    });
    steps->push_back([root, comboName, comboBefore] {
        QObject* box = smokeFind(root, "locationBox");
        const QString now = box ? box->property("currentText").toString() : QString();
        if (now == *comboBefore) smokeFail("Post a job: Down didn't change the Location box, so the check proves nothing");
        else if (!comboName(root).contains(now))
            smokeFail(qPrintable(QStringLiteral("Post a job: after Down the Location box reads \"%1\", not \"%2\"").arg(comboName(root), now)));
        mw::AppContext::instance()->input()->setKeyboard(false);
    });

    // Online ticks and locks "Can be done remotely" and says why; another
    // place gives the employer's own choice back. "Jinde v ČR" reads as
    // "Elsewhere in Czechia".
    auto chooseLocation = [](QObject* root, const QString& value) {
        QObject* box = smokeFind(root, "locationBox");
        QVariant index;
        if (!box || !QMetaObject::invokeMethod(box, "indexOfValue", Q_RETURN_ARG(QVariant, index), Q_ARG(QVariant, value))
            || index.toInt() < 0) {
            smokeFail(qPrintable(QStringLiteral("Post a job: no \"%1\" in the Location box").arg(value)));
            return;
        }
        box->setProperty("currentIndex", index);
    };
    steps->push_back([root, chooseLocation] { chooseLocation(root, QStringLiteral("Online")); });
    steps->push_back([root, chooseLocation] {
        QObject* remote = smokeFind(root, "remoteSwitch");
        QObject* note = smokeFind(root, "onlineNote");
        QObject* page = smokeFind(root, "postJobPage");
        QVariant fields;
        if (!remote || !note || !page || !QMetaObject::invokeMethod(page, "_fields", Q_RETURN_ARG(QVariant, fields))) {
            smokeFail("Post a job: no remote switch, online note or fields");
            return;
        }
        const QVariantMap f = fields.toMap();
        if (!remote->property("checked").toBool() || remote->property("enabled").toBool()
            || !note->property("visible").toBool() || f.value("location").toString() != QLatin1String("Online")
            || !f.value("remote").toBool())
            smokeFail("Post a job: choosing Online didn't tick and lock \"Can be done remotely\"");
        chooseLocation(root, QString::fromUtf8("Jinde v ČR"));
    });
    steps->push_back([root] {
        QObject* remote = smokeFind(root, "remoteSwitch");
        QObject* note = smokeFind(root, "onlineNote");
        QObject* box = smokeFind(root, "locationBox");
        if (!remote || !note || !box) return;
        if (remote->property("checked").toBool() || !remote->property("enabled").toBool() || note->property("visible").toBool())
            smokeFail("Post a job: leaving Online didn't give back the unticked, unlocked switch");
        if (box->property("currentText").toString() != QLatin1String("Elsewhere in Czechia")
            || box->property("currentValue").toString() != QString::fromUtf8("Jinde v ČR"))
            smokeFail(qPrintable(QStringLiteral("Post a job: \"Jinde v ČR\" reads \"%1\"").arg(box->property("currentText").toString())));
    });

    // Regression: Edit job showed seeded demo text with its raw "(Demo) "
    // prefix (saved back as the employer's own words), and no sidebar item
    // was highlighted.
    auto editedJob = std::make_shared<int>(0);
    steps->push_back([root, editedJob] {
        *editedJob = smokeScalar(QStringLiteral(
            "SELECT j.id FROM jobs j JOIN users e ON e.id = j.employer_id WHERE e.email = 'employer1@demo.cz' "
            "AND j.description LIKE '(Demo) %' ORDER BY j.id LIMIT 1"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("editJob:%1").arg(*editedJob)));
    });
    steps->push_back([root, editedJob] {
        QObject* desc = smokeFind(root, "descField");
        if (!desc || desc->property("text").toString().startsWith(QLatin1String("(Demo)")))
            smokeFail("Edit job: the description shows the raw (Demo) prefix");
        QObject* myJobs = smokeItems(root, "sidebarRow_myJobs").value(0);
        if (!myJobs || !myJobs->property("active").toBool())
            smokeFail("Edit job: My jobs isn't highlighted in the sidebar");
        QMetaObject::invokeMethod(smokeFind(root, "postJobPage"), "_saveEdit", Q_ARG(QVariant, QString()));
        QSqlQuery q = mw::Database::prepared(QStringLiteral("SELECT description FROM jobs WHERE id = :id"));
        q.bindValue(QStringLiteral(":id"), *editedJob);
        const QString saved = q.exec() && q.next() ? q.value(0).toString() : QString();
        if (!saved.startsWith(QLatin1String("(Demo) ")) || saved.mid(7).startsWith(QLatin1String("(Demo)")))
            smokeFail("Edit job: saving lost or doubled the demo marking");
    });

    // Regression: long text in Post a job's Description ran flush against
    // the box's scroll bar. The text keeps a gap from it.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    steps->push_back([root] {
        QObject* desc = smokeFind(root, "descField");
        if (!desc) { smokeFail("Post a job: no Description field"); return; }
        QStringList lines;
        for (int i = 0; i < 30; ++i) lines << QStringLiteral("A long description that wraps across the whole width of the box, line %1.").arg(i);
        desc->setProperty("text", lines.join(QLatin1Char(' ')));
    });
    steps->push_back([root] {
        auto* desc = qobject_cast<QQuickItem*>(smokeFind(root, "descField"));
        auto* area = desc ? desc->property("area").value<QQuickItem*>() : nullptr;
        QQuickItem* bar = nullptr;
        std::function<void(QQuickItem*)> findBar = [&](QQuickItem* it) {
            if (it->inherits("QQuickScrollBar")) bar = it;
            for (QQuickItem* c : it->childItems()) if (!bar) findBar(c);
        };
        if (desc) findBar(desc);
        if (!area || !bar || bar->property("size").toReal() >= 1.0) {
            smokeFail("Post a job: long Description text has no scroll bar");
        } else {
            const qreal textRight = area->mapToScene(QPointF(area->width() - area->property("rightPadding").toReal(), 0)).x();
            if (textRight > bar->mapToScene(QPointF(0, 0)).x() - 2)
                smokeFail("Post a job: the Description text runs into its scroll bar");
        }
        if (desc) desc->setProperty("text", QString());
    });

    // Regression: pay typed with digit groups, as the field allows in the
    // system's locale ("1,500" in English, "1 500" in Czech), was read with
    // parseFloat and published as 1 Kč.
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        QObject* pay = smokeFind(root, "paymentField");
        auto* input = pay ? pay->property("field").value<QQuickItem*>() : nullptr;
        if (!page || !input) { smokeFail("Post a job: no pay field"); return; }
        const QString typed = smokeGrouped(1500);
        pay->setProperty("text", QString());
        input->forceActiveFocus();
        smokeType(input, typed);
        QVariant read;
        QMetaObject::invokeMethod(page, "_payment", Q_RETURN_ARG(QVariant, read));
        if (pay->property("text").toString() != typed)
            smokeFail(qPrintable(QStringLiteral("Post a job: the pay field refused \"%1\", so the check proves nothing").arg(typed)));
        else if (read.toDouble() != 1500)
            smokeFail(qPrintable(QStringLiteral("Post a job: \"%1\" typed as the pay reads as %2, not 1500")
                                     .arg(typed).arg(read.toDouble())));
        // A decimal isn't whole crowns: marked as such, not as "greater than zero".
        pay->setProperty("text", QStringLiteral("1") + QLocale().decimalPoint() + QStringLiteral("5"));
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("draft")));
        if (!pay->property("errorText").toString().contains(QLatin1String("whole crowns")))
            smokeFail(qPrintable(QStringLiteral("Post a job: pay \"%1\" is marked \"%2\"")
                                     .arg(pay->property("text").toString(), pay->property("errorText").toString())));
        for (const char* name : { "paymentField", "titleField", "descField", "scheduleField", "skillsField" })
            if (QObject* f = smokeFind(root, name)) { f->setProperty("text", QString()); f->setProperty("errorText", QString()); }
    });

    // Regression: Home's payments, upcoming jobs and figures stayed stale
    // after Accept / Start job / Confirm completion until the page reloaded.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home"))); });
    steps->push_back([] {
        const int appId = smokeScalar(QStringLiteral(
            "SELECT a.id FROM applications a JOIN jobs j ON j.id = a.job_id "
            "JOIN users e ON e.id = j.employer_id "
            "WHERE e.email = 'employer1@demo.cz' AND a.status = 'accepted' ORDER BY a.id DESC LIMIT 1"));
        auto* apps = mw::AppContext::instance()->applications();
        apps->markInProgress(appId);
        apps->markCompleted(appId, 2);
    });
    steps->push_back([root] {
        QObject* home = smokeFind(root, "homePage");
        if (!home) { smokeFail("Home: page not found"); return; }
        const double shown = home->property("earnings").toMap().value(QStringLiteral("spent")).toDouble();
        const double actual = mw::AppContext::instance()->applications()->earningsSummary()
                                  .value(QStringLiteral("spent")).toDouble();
        if (qAbs(shown - actual) > 0.001) smokeFail("Home: payments did not update after Confirm completion");
    });

    // Regression: an incomplete job only got a generic "fill in every
    // required field" toast; the missing field is now marked.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        if (!page) { smokeFail("Post a job: page not found"); return; }
        const int before = smokeScalar(QStringLiteral("SELECT COUNT(*) FROM jobs"));
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("open")));
        QObject* schedule = page->findChild<QObject*>(QStringLiteral("scheduleField"));
        if (!schedule || schedule->property("errorText").toString().isEmpty())
            smokeFail("Post a job: the empty Schedule details field isn't marked");
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM jobs")) != before)
            smokeFail("Post a job: an incomplete job was saved");
    });
    // Regression: Schedule details over the server's 100 characters were
    // accepted here; the server then refused the job and it was deleted.
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        QObject* schedule = page ? page->findChild<QObject*>(QStringLiteral("scheduleField")) : nullptr;
        if (!schedule) { smokeFail("Post a job: no Schedule details field"); return; }
        const int before = smokeScalar(QStringLiteral("SELECT COUNT(*) FROM jobs"));
        schedule->setProperty("text", QString(130, QLatin1Char('x')));
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("draft")));
        if (!schedule->property("errorText").toString().contains(QLatin1String("100")))
            smokeFail("Post a job: Schedule details over 100 characters aren't marked");
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM jobs")) != before)
            smokeFail("Post a job: a job with too long Schedule details was saved");
        schedule->setProperty("text", QString());
    });
    // Regression: the form scrolled so the first marked field's label was
    // cut off under the top bar, and "How long is the job?" dropped out of
    // line with "Schedule details" when the latter showed its error.
    steps->push_back([root] {
        auto* flick = qobject_cast<QQuickItem*>(smokeFind(root, "postJobFlick"));
        auto* title = qobject_cast<QQuickItem*>(smokeFind(root, "titleField"));
        auto* kind = qobject_cast<QQuickItem*>(smokeFind(root, "durationKindBox"));
        auto* schedule = qobject_cast<QQuickItem*>(smokeFind(root, "scheduleField"));
        if (!flick || !title || !kind || !schedule) { smokeFail("Post a job: form fields not found"); return; }
        // Publish from the bottom of the form, as a person would.
        flick->forceActiveFocus();
        flick->setProperty("contentY", flick->property("contentHeight").toReal() - flick->height());
        QMetaObject::invokeMethod(smokeFind(root, "postJobPage"), "_doSubmit", Q_ARG(QVariant, QStringLiteral("open")));
        if (title->mapToItem(flick, QPointF(0, 0)).y() < 0)
            smokeFail("Post a job: the first marked field's label is scrolled out of view");
        // Only side by side: a narrow window stacks the two fields.
        if (qAbs(kind->x() - schedule->x()) > 1 && qAbs(kind->y() - schedule->y()) > 0.5)
            smokeFail("Post a job: \"How long is the job?\" isn't level with \"Schedule details\"");
    });

    // A job posted with a schedule: the kind, a day and the times fill in
    // "Schedule details" and the duration kind, the job page says when the
    // work is, and Find work's Weekend chip is on in the panel and the summary.
    auto scheduledJob = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        QObject* from = smokeFind(root, "startTimeField");
        QObject* to = smokeFind(root, "endTimeField");
        if (!page || !from || !to) { smokeFail("Post a job: no When fields"); return; }
        QMetaObject::invokeMethod(page, "_setKind", Q_ARG(QVariant, QStringLiteral("weekly")));
        QMetaObject::invokeMethod(page, "_toggleDay", Q_ARG(QVariant, 6));
        from->setProperty("text", QStringLiteral("9:00"));
        to->setProperty("text", QStringLiteral("13:00"));
    });
    steps->push_back([root, scheduledJob] {
        QObject* page = smokeFind(root, "postJobPage");
        QObject* schedule = smokeFind(root, "scheduleField");
        QObject* kind = smokeFind(root, "durationKindBox");
        QObject* saturday = smokeItems(root, "whenDay_6").value(0);
        if (!page || !schedule || !kind || !saturday) { smokeFail("Post a job: When fields not found"); return; }
        if (schedule->property("text").toString() != QStringLiteral("Every Saturday, 9:00\u2013" "13:00"))
            smokeFail(qPrintable(QStringLiteral("Post a job: a Saturday 9:00-13:00 schedule reads \"%1\"")
                                     .arg(schedule->property("text").toString())));
        if (kind->property("currentIndex").toInt() != 3 || kind->property("enabled").toBool())
            smokeFail("Post a job: every week isn't an ongoing job, set by the schedule");
        if (!saturday->property("selected").toBool()) smokeFail("Post a job: Saturday isn't shown as chosen");
        smokeFind(root, "titleField")->setProperty("text", QStringLiteral("Smoke Saturday stocktaking"));
        // A description that meets the listing rules (20261229000000_listing_quality.sql).
        smokeFind(root, "descField")->setProperty("text", QStringLiteral(
            "Counting the shelves in our corner shop on Saturday morning and writing the numbers into a "
            "notebook. We show you how on the day. Suits anyone careful with numbers; bring a pen."));
        smokeFind(root, "paymentField")->setProperty("text", QStringLiteral("200"));
        smokeFind(root, "categoryBox")->setProperty("currentIndex", 0);
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("open")));
        *scheduledJob = smokeScalar(QStringLiteral(
            "SELECT id FROM jobs WHERE title = 'Smoke Saturday stocktaking' AND schedule_kind = 'weekly' "
            "AND weekdays = '6' AND start_time = '09:00:00' AND end_time = '13:00:00' AND duration_kind = 'ongoing'"));
        if (*scheduledJob <= 0) smokeFail("Post a job: the job with a schedule wasn't saved with it");
    });
    // Hours only for people 18 or over (youth_hours), in a job open to
    // 15-year-olds: the form marks the end time and saves nothing, and
    // choosing 18+ takes the mark away.
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("post"))); });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        if (!page) { smokeFail("Post a job: page not found"); return; }
        QMetaObject::invokeMethod(page, "_setKind", Q_ARG(QVariant, QStringLiteral("weekly")));
        QMetaObject::invokeMethod(page, "_toggleDay", Q_ARG(QVariant, 5));
        smokeFind(root, "startTimeField")->setProperty("text", QStringLiteral("18:00"));
        smokeFind(root, "endTimeField")->setProperty("text", QStringLiteral("23:00"));
    });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "postJobPage");
        QObject* end = smokeFind(root, "endTimeField");
        QObject* age = smokeFind(root, "ageBox");
        if (!page || !end || !age) { smokeFail("Post a job: no end time or minimum age"); return; }
        age->setProperty("currentIndex", 0);
        smokeFind(root, "titleField")->setProperty("text", QStringLiteral("Smoke late shift"));
        smokeFind(root, "descField")->setProperty("text", QStringLiteral("Closing the bar."));
        smokeFind(root, "paymentField")->setProperty("text", QStringLiteral("200"));
        smokeFind(root, "categoryBox")->setProperty("currentIndex", 0);
        QMetaObject::invokeMethod(page, "_doSubmit", Q_ARG(QVariant, QStringLiteral("open")));
        if (end->property("errorText").toString() != mw::SafetyService::refusalText(QStringLiteral("youth_hours")))
            smokeFail(qPrintable(QStringLiteral("Post a job: an evening till 23:00 open to 15-year-olds marks the end "
                                                "time with \"%1\"").arg(end->property("errorText").toString())));
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM jobs WHERE title = 'Smoke late shift'")) != 0)
            smokeFail("Post a job: a job with hours only for 18 or over was saved open to 15-year-olds");
        age->setProperty("currentIndex", 2);
        if (!end->property("errorText").toString().isEmpty())
            smokeFail("Post a job: choosing 18+ didn't take the end time's mark away");
        // Leaves the form as it came.
        QMetaObject::invokeMethod(page, "_setKind", Q_ARG(QVariant, QStringLiteral("flexible")));
        for (const char* field : { "titleField", "descField", "paymentField", "startTimeField", "endTimeField" })
            smokeFind(root, field)->setProperty("text", QString());
        age->setProperty("currentIndex", 0);
    });
    steps->push_back([root, scheduledJob] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(*scheduledJob)));
    });
    steps->push_back([root] {
        QObject* when = smokeItems(root, "whenLine").value(0);
        if (!when || !when->property("visible").toBool()
            || when->property("text").toString() != QStringLiteral("When: Every Saturday, 9:00\u2013" "13:00"))
            smokeFail("Job page: no When line for a job with a schedule");
        mw::AppContext::instance()->allJobs()->setProperty("when", QStringList{ QStringLiteral("weekend") });
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find")));
    });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "findWorkPage");
        QObject* pill = smokeItems(root, "whenPill_weekend").value(0);
        QObject* panel = smokeFind(root, "filterPanel");
        QVariant summary;
        if (!page || !pill || !panel || !QMetaObject::invokeMethod(page, "_filterSummary", Q_RETURN_ARG(QVariant, summary)))
            smokeFail("Find work: no When chips");
        else if (!pill->property("current").toBool() || !summary.toString().contains(QLatin1String("Weekend"))
                 || !panel->property("_anyFilter").toBool())
            smokeFail(qPrintable(QStringLiteral("Find work: the Weekend chip isn't on (summary \"%1\")").arg(summary.toString())));
        mw::AppContext::instance()->allJobs()->setProperty("when", QStringList());
    });

    // Regression: My jobs built a row for every posted job, and built every
    // one again on each refresh that changed any job, so an employer with a
    // few hundred jobs saw the window freeze for seconds on every sync. Each
    // group builds one page of rows with "Show more jobs" under it, and a
    // job that changes is updated in its row, the other rows kept.
    auto bulkFrom = std::make_shared<int>(0);
    auto keptRow = std::make_shared<QPointer<QObject>>();
    auto bulkRenamed = std::make_shared<int>(0);
    steps->push_back([root, bulkFrom] {
        *bulkFrom = smokeScalar(QStringLiteral("SELECT COALESCE(MAX(id), 0) + 1 FROM jobs"));
        mw::Database::exec(QStringLiteral(
            "WITH RECURSIVE n(v) AS (SELECT 1 UNION ALL SELECT v + 1 FROM n WHERE v < 70) "
            "INSERT INTO jobs(employer_id, title, description, category, location, payment_type, payment, "
            "                 duration, status, created_at) "
            "SELECT (SELECT id FROM users WHERE email = 'employer1@demo.cz'), 'Smoke bulk draft ' || v, "
            "       'A draft in a long list.', 'Gardening', 'Praha', 'hourly', 150, 'Two hours', 'draft', 1000 + v "
            "FROM n"));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    auto bulkRows = [root, bulkFrom] {
        QList<QObject*> out;
        for (QObject* link : smokePageItems(root, "jobTitleLink"))
            if (link->property("jobId").toInt() >= *bulkFrom) out << link;
        return out;
    };
    steps->push_back([root, bulkRows] {
        const auto rows = bulkRows();
        if (rows.isEmpty() || rows.size() > 25)
            smokeFail(qPrintable(QStringLiteral("My jobs: %1 draft rows built at once").arg(rows.size())));
        QObject* more = smokePageItems(root, "showMoreJobs").value(0);
        if (!more) { smokeFail("My jobs: no Show more jobs button under a long group"); return; }
        QMetaObject::invokeMethod(more, "clicked");
    });
    steps->push_back([bulkRows, keptRow, bulkRenamed] {
        const auto rows = bulkRows();
        if (rows.size() <= 25 || rows.size() > 45)
            smokeFail(qPrintable(QStringLiteral("My jobs: Show more jobs left %1 draft rows").arg(rows.size())));
        if (rows.size() < 2) return;
        *keptRow = rows.value(0);
        *bulkRenamed = rows.value(1)->property("jobId").toInt();
        mw::Database::exec(QStringLiteral("UPDATE jobs SET title = 'Smoke bulk draft renamed' WHERE id = %1")
                               .arg(*bulkRenamed));
        mw::AppContext::instance()->refreshAll();
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, bulkRows, keptRow, bulkRenamed] {
        if (!*keptRow) smokeFail("My jobs: a refresh that changed one job built every row again");
        const auto rows = bulkRows();
        if (rows.size() <= 25) smokeFail("My jobs: a refresh folded the rows shown with Show more jobs");
        bool renamed = false;
        for (QObject* link : rows)
            if (link->property("jobId").toInt() == *bulkRenamed && link->parent())
                renamed = link->parent()->property("text").toString() == QLatin1String("Smoke bulk draft renamed");
        if (!renamed) smokeFail("My jobs: a renamed job kept its old title");
        mw::Database::exec(QStringLiteral("DELETE FROM jobs WHERE title LIKE 'Smoke bulk draft %'"));
        mw::AppContext::instance()->refreshAll();
        // Leave, so the steps below open My jobs afresh as before.
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});

    // Regression: Reject and Confirm completion acted on one click, and an
    // hourly job was paid one hour's rate. Both now go through a dialog; an
    // hourly job asks for the hours worked.
    auto stepApp = std::make_shared<int>(0);
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs"))); });
    steps->push_back([root] {
        for (QObject* row : smokeItems(root, "applicantActions")) {
            if (row->property("status").toString() != QLatin1String("pending")) continue;
            const int id = row->property("applicationId").toInt();
            QMetaObject::invokeMethod(row, "rejectRequested", Q_ARG(int, id));
            QObject* dialog = smokeFind(root, "applicationStepDialog");
            if (!dialog || !dialog->property("visible").toBool())
                smokeFail("My jobs: Reject didn't ask first");
            else if (!dialog->property("body").toString().contains(QLatin1String("was declined")))
                smokeFail("My jobs: declining a pending application doesn't say it will be declined");
            if (smokeScalar(QStringLiteral("SELECT status = 'pending' FROM applications WHERE id = %1").arg(id)) != 1)
                smokeFail("My jobs: Reject acted without confirmation");
            if (dialog) QMetaObject::invokeMethod(dialog, "close");
            return;
        }
        smokeFail("My jobs: no pending application to reject");
    });
    steps->push_back([root, stepApp] {
        *stepApp = smokeScalar(QStringLiteral(
            "SELECT a.id FROM applications a JOIN jobs j ON j.id = a.job_id "
            "JOIN users e ON e.id = j.employer_id "
            "WHERE e.email = 'employer1@demo.cz' AND a.status = 'pending' AND j.payment_type = 'hourly' "
            "ORDER BY a.id LIMIT 1"));
        mw::AppContext::instance()->applications()->acceptApplication(*stepApp);
        QObject* dialog = smokeFind(root, "applicationStepDialog");
        if (!dialog || *stepApp <= 0) { smokeFail("My jobs: no step dialog or hourly application"); return; }
        // Regression: declining an accepted worker said they'd be told their
        // application was declined; they are told their place was cancelled.
        QMetaObject::invokeMethod(dialog, "openReject", Q_ARG(QVariant, *stepApp));
        const QString body = dialog->property("body").toString();
        if (!body.contains(QLatin1String("cancelled their place")) || body.contains(QLatin1String("was declined")))
            smokeFail("My jobs: declining an accepted worker doesn't say their place will be cancelled");
        QMetaObject::invokeMethod(dialog, "close");
        mw::AppContext::instance()->applications()->markInProgress(*stepApp);
        QMetaObject::invokeMethod(dialog, "openComplete", Q_ARG(QVariant, *stepApp));
        QObject* hours = dialog->findChild<QObject*>(QStringLiteral("hoursField"));
        if (!hours) { smokeFail("My jobs: no Hours worked field"); return; }
        // Regression: the hours message was one keystroke behind (an error
        // on "3", none on "3000"), and "2abc" counted as 2 hours.
        const struct { const char* text; bool valid; } cases[] = {
            { "3", true }, { "300", true }, { "3000", false }, { "2abc", false }, { "0", false }, { "1,25", true },
        };
        for (const auto& c : cases) {
            hours->setProperty("text", QString::fromLatin1(c.text));
            const bool shownValid = hours->property("errorText").toString().isEmpty();
            if (shownValid != c.valid || dialog->property("hoursValid").toBool() != c.valid)
                smokeFail(qPrintable(QStringLiteral("My jobs: hours \"%1\" judged wrongly").arg(QLatin1String(c.text))));
        }
        hours->setProperty("text", QStringLiteral("2.5"));
        QMetaObject::invokeMethod(dialog, "accepted");
    });
    steps->push_back([root, stepApp] {
        QSqlQuery q = mw::Database::prepared(QStringLiteral(
            "SELECT t.amount, j.payment FROM transactions t JOIN applications a ON a.id = t.application_id "
            "JOIN jobs j ON j.id = a.job_id WHERE a.id = :id"));
        q.bindValue(QStringLiteral(":id"), *stepApp);
        if (!q.exec() || !q.next() || qAbs(q.value(0).toDouble() - q.value(1).toDouble() * 2.5) > 0.01)
            smokeFail("My jobs: an hourly job wasn't paid for the hours entered");
        QObject* dialog = smokeFind(root, "applicationStepDialog");
        if (dialog && dialog->property("visible").toBool()) smokeFail("My jobs: the completion dialog stayed open");
    });

    // Regression: submitting "Review worker" from My jobs crashed the app.
    // Saving the review rebuilds the applicant row, and the dialog used to be
    // owned by that row, so it was destroyed while its Submit handler ran.
    auto reviewApp = std::make_shared<int>(0);
    steps->push_back([root, reviewApp] {
        *reviewApp = smokeScalar(QStringLiteral(
            "SELECT a.id FROM applications a JOIN jobs j ON j.id = a.job_id "
            "JOIN users e ON e.id = j.employer_id "
            "WHERE e.email = 'employer1@demo.cz' AND a.status = 'accepted' ORDER BY a.id LIMIT 1"));
        auto* apps = mw::AppContext::instance()->applications();
        apps->markInProgress(*reviewApp);
        apps->markCompleted(*reviewApp, 2);
        // The employer's review waits for the worker to say the job happened.
        QSqlQuery who = mw::Database::prepared(QStringLiteral("SELECT worker_id, job_id FROM applications WHERE id = :id"));
        who.bindValue(QStringLiteral(":id"), *reviewApp);
        if (who.exec() && who.next()
            && mw::AppContext::instance()->reviews()->canReview(who.value(0).toInt(), who.value(1).toInt()))
            smokeFail("My jobs: the worker can be reviewed before they confirmed the job happened");
        mw::ApplicationsService::markConfirmed(*reviewApp);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    steps->push_back([root, reviewApp] {
        QObject* dialog = smokeFind(root, "reviewDialog");
        if (!dialog || *reviewApp <= 0) { smokeFail("My jobs: no review dialog or completed application"); return; }
        QSqlQuery q = mw::Database::prepared(QStringLiteral(
            "SELECT a.worker_id, a.job_id FROM applications a WHERE a.id = :id"));
        q.bindValue(QStringLiteral(":id"), *reviewApp);
        if (!q.exec() || !q.next()) { smokeFail("My jobs: application vanished"); return; }
        QMetaObject::invokeMethod(dialog, "openFor", Q_ARG(QVariant, q.value(0)), Q_ARG(QVariant, q.value(1)),
                                  Q_ARG(QVariant, QStringLiteral("Worker")));
        // Regression: the star rating was a slider with no value to screen
        // readers, and Up, Down, Home and End did nothing.
        auto* stars = dialog->findChild<QQuickItem*>(QStringLiteral("ratingStars"));
        QAccessibleInterface* a11y = stars ? QAccessible::queryAccessibleInterface(stars) : nullptr;
        QAccessibleValueInterface* value = a11y ? a11y->valueInterface() : nullptr;
        if (!value || a11y->role() != QAccessible::Slider || value->currentValue().toInt() != 5
            || value->minimumValue().toInt() != 1 || value->maximumValue().toInt() != 5) {
            smokeFail("Review: the rating has no value from 1 to 5 for screen readers");
        } else {
            const std::pair<int, int> keys[] = { { Qt::Key_Left, 4 }, { Qt::Key_Down, 3 }, { Qt::Key_Up, 4 },
                                                 { Qt::Key_Home, 1 }, { Qt::Key_End, 5 } };
            for (const auto& [key, expected] : keys) {
                smokeKey(root, key, stars);
                if (value->currentValue().toInt() != expected) {
                    smokeFail(qPrintable(QStringLiteral("Review: a rating key left the value at %1, not %2")
                                             .arg(value->currentValue().toInt()).arg(expected)));
                    break;
                }
            }
        }
        QMetaObject::invokeMethod(dialog, "accepted");
    });
    steps->push_back([reviewApp] {
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM reviews r JOIN applications a "
                                       "ON a.job_id = r.job_id AND a.worker_id = r.target_id WHERE a.id = %1")
                            .arg(*reviewApp)) != 1)
            smokeFail("My jobs: the review was not saved");
    });
    // Work under way can be cancelled by either side: Cancel work asks
    // first and takes a reason, nothing is paid, and the row then says who
    // cancelled it and why.
    auto cancelApp = std::make_shared<int>(0);
    steps->push_back([root, cancelApp] {
        QSqlQuery pick = mw::Database::prepared(QStringLiteral(
            "SELECT j.id, w.id FROM jobs j, users w "
            "WHERE j.employer_id = (SELECT id FROM users WHERE email = 'employer1@demo.cz') AND j.status = 'open' "
            "  AND w.role = 'worker' "
            "  AND NOT EXISTS (SELECT 1 FROM applications a WHERE a.job_id = j.id AND a.worker_id = w.id) "
            "ORDER BY j.id, w.id LIMIT 1"));
        if (!pick.exec() || !pick.next()) { smokeFail("My jobs: no job and worker for the cancel check"); return; }
        QSqlQuery add = mw::Database::prepared(QStringLiteral(
            "INSERT INTO applications(job_id, worker_id, cover_message, status, created_at, updated_at) "
            "VALUES(:job, :worker, 'Smoke: work to cancel', 'in_progress', :now, :now)"));
        add.bindValue(QStringLiteral(":job"), pick.value(0));
        add.bindValue(QStringLiteral(":worker"), pick.value(1));
        add.bindValue(QStringLiteral(":now"), mw::Database::now());
        if (!add.exec()) { smokeFail("My jobs: couldn't add work to cancel"); return; }
        *cancelApp = add.lastInsertId().toInt();
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    steps->push_back([root, cancelApp] {
        QObject* dialog = smokeFind(root, "cancelWorkDialog");
        QObject* row = nullptr;
        for (QObject* r : smokeItems(root, "applicantActions"))
            if (r->property("applicationId").toInt() == *cancelApp) row = r;
        if (!dialog || !row) { smokeFail("My jobs: no cancel dialog, or the work under way isn't listed"); return; }
        bool offered = false;
        for (QObject* b : row->findChildren<QObject*>(QStringLiteral("cancelWorkButton")))
            offered = offered || b->property("visible").toBool();
        if (!offered) smokeFail("My jobs: work under way has no Cancel work");
        QMetaObject::invokeMethod(row, "cancelRequested", Q_ARG(int, *cancelApp));
        if (!dialog->property("visible").toBool()) { smokeFail("My jobs: Cancel work didn't ask first"); return; }
        const QString body = dialog->property("body").toString();
        if (!body.contains(QLatin1String("No payment is recorded")) || !body.contains(QLatin1String("can't be undone")))
            smokeFail("My jobs: the cancel dialog doesn't say what cancelling does");
        if (smokeScalar(QStringLiteral("SELECT status = 'in_progress' FROM applications WHERE id = %1").arg(*cancelApp)) != 1)
            smokeFail("My jobs: Cancel work acted without confirmation");
        QObject* reason = dialog->findChild<QObject*>(QStringLiteral("cancelReasonField"));
        if (!reason) { smokeFail("My jobs: the cancel dialog has no reason field"); return; }
        reason->setProperty("text", QString(151, QLatin1Char('x')));
        if (dialog->property("confirmEnabled").toBool() || reason->property("errorText").toString().isEmpty())
            smokeFail("My jobs: a cancel reason over 150 characters isn't refused in the dialog");
        reason->setProperty("text", QStringLiteral("  Rained\n off "));
        QMetaObject::invokeMethod(dialog, "accepted");
    });
    steps->push_back([root, cancelApp] {
        if (smokeScalar(QStringLiteral("SELECT status = 'cancelled' AND cancelled_by = 'employer' "
                                       "AND cancel_reason = 'Rained off' FROM applications WHERE id = %1").arg(*cancelApp)) != 1)
            smokeFail("My jobs: the work wasn't cancelled with its reason");
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) FROM transactions WHERE application_id = %1").arg(*cancelApp)) != 0)
            smokeFail("My jobs: cancelled work recorded a payment");
        QObject* dialog = smokeFind(root, "cancelWorkDialog");
        if (dialog && dialog->property("visible").toBool()) smokeFail("My jobs: the cancel dialog stayed open");
        if (!smokeToasts(root).join(QLatin1Char('|')).contains(QLatin1String("The work is cancelled")))
            smokeFail("My jobs: Cancel work doesn't say it worked");
        bool noted = false;
        for (QObject* n : smokePageItems(root, "cancelNote"))
            noted = noted || (n->property("visible").toBool()
                              && n->property("text").toString() == QLatin1String("You cancelled this work. Reason: Rained off"));
        if (!noted) smokeFail("My jobs: cancelled work doesn't say who cancelled it and why");
    });

    // Regression: Start job and Close on My jobs hid or moved the focused
    // button, focus dropped to nowhere, and Shift+Tab then went to the last
    // job's Delete. Focus moves to the row's next step or the next job.
    steps->push_back([root] {
        const QString mine = QStringLiteral("FROM applications a JOIN jobs j ON j.id = a.job_id WHERE j.status = 'open' "
                                            "AND j.employer_id = (SELECT id FROM users WHERE email = 'employer1@demo.cz') ");
        if (smokeScalar(QStringLiteral("SELECT COUNT(*) ") + mine + QStringLiteral("AND a.status = 'accepted'")) == 0) {
            const int pending = smokeScalar(QStringLiteral("SELECT a.id ") + mine + QStringLiteral("AND a.status = 'pending' LIMIT 1"));
            if (pending > 0) mw::AppContext::instance()->applications()->acceptApplication(pending);
        }
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    steps->push_back([root] {
        QQuickItem* start = nullptr;
        for (QObject* b : smokePageItems(root, "startJobButton")) { start = qobject_cast<QQuickItem*>(b); break; }
        if (!start) { smokeFail("My jobs: no Start job button"); return; }
        mw::AppContext::instance()->input()->setKeyboard(true);
        start->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, start);
    });
    steps->push_back([root] {
        QQuickItem* focused = smokeFocusedInPage(root);
        if (!focused) smokeFail("My jobs: Start job from the keyboard dropped focus off the page");
        else if (focused->objectName() != QLatin1String("confirmCompletionButton"))
            smokeFail("My jobs: after Start job, focus isn't on Confirm completion");
        // Regression: the step only changed the row, so a screen reader
        // heard nothing; it is said in a toast (an alert).
        if (!smokeToasts(root).join(QLatin1Char('|')).contains(QLatin1String("Job started with")))
            smokeFail("My jobs: Start job doesn't say it worked");
        QQuickItem* close = nullptr;
        for (QObject* b : smokePageItems(root, "closeJobButton")) { close = qobject_cast<QQuickItem*>(b); break; }
        if (!close) { smokeFail("My jobs: no Close button"); return; }
        close->forceActiveFocus(Qt::TabFocusReason);
        smokeKey(root, Qt::Key_Space, close);
    });
    // Regression: after Close, focus landed on the next job's Close, so a
    // second Enter closed another job without asking. Focus follows the
    // closed job to its Reopen.
    steps->push_back([root] {
        QQuickItem* focused = smokeFocusedInPage(root);
        if (!focused) smokeFail("My jobs: closing a job from the keyboard dropped focus off the page");
        else if (focused->objectName() == QLatin1String("closeJobButton"))
            smokeFail("My jobs: after Close, focus is on another job's Close button");
        else if (focused->objectName() != QLatin1String("reopenJobButton")
                 || smokeScalar(QStringLiteral("SELECT status = 'closed' FROM jobs WHERE id = %1")
                                    .arg(focused->property("jobId").toInt())) != 1)
            smokeFail("My jobs: after Close, focus isn't on the closed job's Reopen");
        mw::AppContext::instance()->input()->setKeyboard(false);
    });
    // Regressions from the employer review. A job with applicants of both
    // ages (worker2 is under 18, worker1 is accepted), and a draft.
    auto ageJob = std::make_shared<int>(0);
    auto draftJob = std::make_shared<int>(0);
    steps->push_back([ageJob, draftJob] {
        auto* jobs = mw::AppContext::instance()->jobs();
        QVariantMap f{ { "title", "Smoke review job" }, { "description", "Smoke test job" }, { "category", "Tutoring" },
                       { "location", "Praha 2" }, { "paymentType", "hourly" }, { "payment", 300 },
                       { "duration", "2 h" }, { "remote", false }, { "skills", "" }, { "minAge", 15 } };
        *ageJob = jobs->createJob(f);
        f.insert("title", "Smoke draft job");
        f.insert("status", "draft");
        *draftJob = jobs->createJob(f);
        // Under 18 whatever the year (ages count from the birth year alone).
        mw::Database::exec(QStringLiteral("UPDATE profiles SET birth_year = %1 WHERE user_id = "
                                          "(SELECT id FROM users WHERE email = 'worker2@demo.cz')")
                               .arg(QDate::currentDate().year() - 17));
    });
    for (const char* worker : { "worker2", "worker1" }) {
        steps->push_back([auth, worker] { auth->logout(); auth->loginAsDemo(QString::fromLatin1(worker)); });
        steps->push_back([ageJob, worker] {
            if (!mw::AppContext::instance()->applications()->apply(*ageJob, QStringLiteral("Smoke")))
                smokeFail(qPrintable(QStringLiteral("Smoke review job: %1 couldn't apply").arg(QLatin1String(worker))));
        });
    }
    steps->push_back([auth] { auth->logout(); auth->loginAsDemo(QStringLiteral("employer1")); });
    steps->push_back([root, ageJob] {
        mw::AppContext::instance()->applications()->acceptApplication(smokeScalar(QStringLiteral(
            "SELECT a.id FROM applications a JOIN users u ON u.id = a.worker_id "
            "WHERE a.job_id = %1 AND u.email = 'worker1@demo.cz'").arg(*ageJob)));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("editJob:%1").arg(*ageJob)));
    });
    // Raising the age limit said nothing about younger applicants, and the
    // pay could be cut under an accepted worker.
    steps->push_back([root] {
        QObject* note = smokeFind(root, "underAgeNote");
        QObject* box = smokeFind(root, "ageBox");
        if (!note || !box) { smokeFail("Edit job: no minimum age warning"); return; }
        if (note->property("visible").toBool()) smokeFail("Edit job: the age warning shows before the limit is raised");
        box->setProperty("currentIndex", 2);
        if (!note->property("visible").toBool())
            smokeFail("Edit job: raising the age to 18+ doesn't warn about the younger applicant");
        if (note->property("text").toString()
            != QLatin1String("1 person who applied is younger than this. Saving closes their application "
                             "and tells them why."))
            smokeFail("Edit job: the age warning for a pending applicant is worded wrong");
        box->setProperty("currentIndex", 0);
        QObject* pay = smokeFind(root, "payLockedNote");
        if (!pay || !pay->property("visible").toBool())
            smokeFail("Edit job: no note that an accepted worker's pay can only go up");
        QObject* fixed = smokeFind(root, "fixedButton");
        if (!fixed || fixed->property("enabled").toBool())
            smokeFail("Edit job: hourly pay can still be switched to fixed with someone accepted");
    });
    // With only the under-18 worker accepted, 18+ cancels their place, so the
    // same save may cut the pay or switch its type; it still said the pay was
    // locked. (The statuses are swapped here and put back after.)
    auto swapAccepted = [ageJob](const char* accepted) {
        mw::Database::exec(QStringLiteral(
            "UPDATE applications SET status = CASE WHEN worker_id = (SELECT id FROM users WHERE email = '%1') "
            "THEN 'accepted' ELSE 'pending' END WHERE job_id = %2").arg(QLatin1String(accepted)).arg(*ageJob));
    };
    steps->push_back([root, swapAccepted] {
        swapAccepted("worker2@demo.cz");
        QObject* box = smokeFind(root, "ageBox");
        QObject* pay = smokeFind(root, "payLockedNote");
        QObject* fixed = smokeFind(root, "fixedButton");
        QObject* hourly = smokeFind(root, "hourlyButton");
        QObject* note = smokeFind(root, "underAgeNote");
        if (!box || !pay || !fixed || !hourly || !note) { smokeFail("Edit job: pay or age controls missing"); return; }
        box->setProperty("currentIndex", 2);
        if (pay->property("visible").toBool() || !fixed->property("enabled").toBool())
            smokeFail("Edit job: 18+ cancels the only accepted worker, yet the pay still shows as locked");
        // Only the accepted worker is too young: nobody's application is
        // closed, their place is cancelled.
        if (note->property("text").toString()
            != QLatin1String("1 person you accepted is younger than this. Saving cancels their place "
                             "and tells them why."))
            smokeFail("Edit job: the age warning doesn't say just the accepted worker's place is cancelled");
        // With the pending applicant too young as well, it says what happens to each.
        const int year1 = smokeScalar(QStringLiteral(
            "SELECT birth_year FROM profiles WHERE user_id = (SELECT id FROM users WHERE email = 'worker1@demo.cz')"));
        const QString worker1Year = year1 > 0 ? QString::number(year1) : QStringLiteral("NULL");
        auto setWorker1Year = [](const QString& year) {
            mw::Database::exec(QStringLiteral("UPDATE profiles SET birth_year = %1 WHERE user_id = "
                                              "(SELECT id FROM users WHERE email = 'worker1@demo.cz')").arg(year));
        };
        setWorker1Year(QString::number(QDate::currentDate().year() - 17));
        box->setProperty("currentIndex", 0);
        box->setProperty("currentIndex", 2);
        if (note->property("text").toString()
            != QLatin1String("2 people who applied are younger than this. Saving closes 1 application, cancels "
                             "the place of 1 person you accepted and tells them why."))
            smokeFail(qPrintable(QStringLiteral("Edit job: the age warning for a pending and an accepted applicant "
                                                "reads \"%1\"").arg(note->property("text").toString())));
        setWorker1Year(worker1Year);
        box->setProperty("currentIndex", 0);
        box->setProperty("currentIndex", 2);
        // Switched to fixed, then back to 15+: hourly (the saved type) can still be chosen again.
        QMetaObject::invokeMethod(fixed, "_activate");
        if (!fixed->property("selected").toBool()) smokeFail("Edit job: fixed pay couldn't be chosen at 18+");
        box->setProperty("currentIndex", 0);
        if (!pay->property("visible").toBool())
            smokeFail("Edit job: back at 15+ the accepted worker's pay isn't locked");
        if (!hourly->property("enabled").toBool())
            smokeFail("Edit job: after switching to fixed, the job's own hourly pay can't be chosen again");
        QMetaObject::invokeMethod(hourly, "_activate");
        if (!hourly->property("selected").toBool())
            smokeFail("Edit job: choosing hourly again didn't take");
        swapAccepted("worker1@demo.cz");
    });
    steps->push_back([root, ageJob] {
        smokeCheckLayouts(root, QStringLiteral("edit job with applicants"));
        mw::AppContext::instance()->jobs()->setJobStatus(*ageJob, QStringLiteral("closed"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("editJob:%1").arg(*ageJob)));
    });
    // Editing a closed job said the changes "show up in Find work".
    steps->push_back([root] {
        QObject* intro = smokeFind(root, "postJobIntro");
        const QString text = intro ? intro->property("text").toString() : QString();
        if (!text.contains(QLatin1String("closed")) || text.contains(QLatin1String("show up in Find work")))
            smokeFail("Edit job: a closed job's intro says changes show up in Find work");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    // A closed job's waiting applicant still counted as "waiting on you" and
    // as a new applicant on Home.
    const QString waitingSql = QStringLiteral(
        "SELECT COUNT(*) FROM applications a JOIN jobs j ON j.id = a.job_id WHERE a.status = 'pending' "
        "AND j.status <> 'closed' AND j.employer_id = (SELECT id FROM users WHERE email = 'employer1@demo.cz') "
        "AND a.worker_id NOT IN (SELECT blocked_id FROM blocked_users WHERE blocker_id = j.employer_id) "
        "AND a.worker_id NOT IN (SELECT blocker_id FROM blocked_users WHERE blocked_id = j.employer_id)");
    steps->push_back([root, waitingSql] {
        QObject* stat = smokeFind(root, "waitingOnYouStat");
        if (!stat || stat->property("value").toString() != QString::number(smokeScalar(waitingSql)))
            smokeFail("My jobs: a closed job's applicant counts as waiting on you");
        // Near-billion payments this month and last, for the chart below.
        const int paidApp = smokeScalar(QStringLiteral(
            "SELECT a.id FROM applications a JOIN jobs j ON j.id = a.job_id WHERE a.status = 'completed' "
            "AND j.employer_id = (SELECT id FROM users WHERE email = 'employer1@demo.cz') LIMIT 1"));
        if (paidApp <= 0) { smokeFail("Home: no completed application to pay"); return; }
        const QDateTime now = QDateTime::currentDateTime();
        const QDateTime lastMonth(QDate(now.date().year(), now.date().month(), 1).addDays(-10), QTime(12, 0));
        for (qint64 at : { now.toSecsSinceEpoch(), lastMonth.toSecsSinceEpoch() })
            mw::Database::exec(QStringLiteral("INSERT INTO transactions(application_id, amount, completed_at) "
                                              "VALUES(%1, 999989000.01, %2)").arg(paidApp).arg(at));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("home")));
    });
    steps->push_back([root, waitingSql] {
        QObject* stat = smokeFind(root, "newApplicantsStat");
        if (!stat || stat->property("value").toString() != QString::number(smokeScalar(waitingSql)))
            smokeFail("Home: a closed job's applicant counts as a new applicant");
        // The payments chart wrote its bars as bare numbers ("2000"), and
        // then in full: near-billion amounts ran into each other and off
        // the card. Each value is money, inside the chart, and clear of the
        // others.
        const auto labels = smokeItems(root, "barValueLabel");
        QList<QRectF> shown;
        QRectF chartRect;
        for (QObject* l : labels) {
            auto* label = qobject_cast<QQuickItem*>(l);
            if (!label || !label->isVisible()) continue;
            QQuickItem* chart = label;
            while (chart && chart->objectName() != QLatin1String("paymentsChart")) chart = chart->parentItem();
            if (!chart) continue;
            chartRect = chart->mapRectToScene(QRectF(0, 0, chart->width(), chart->height()));
            const QRectF r = label->mapRectToScene(QRectF(0, 0, label->width(), label->height()));
            const QString text = l->property("text").toString();
            if (!text.endsWith(QStringLiteral("Kč")))
                smokeFail(qPrintable(QStringLiteral("Home: a payments bar reads \"%1\", not an amount in Kč").arg(text)));
            if (r.left() < chartRect.left() - 0.5 || r.right() > chartRect.right() + 0.5)
                smokeFail(qPrintable(QStringLiteral("Home: the payments bar value \"%1\" runs out of the chart").arg(text)));
            for (const QRectF& o : shown)
                if (r.intersects(o))
                    smokeFail(qPrintable(QStringLiteral("Home: the payments bar value \"%1\" overlaps another").arg(text)));
            shown << r;
        }
        if (shown.isEmpty()) smokeFail("Home: the payments chart shows no amounts");
        mw::Database::exec(QStringLiteral("DELETE FROM transactions WHERE amount = 999989000.01"));
    });
    // A draft's page said "Posted ..." and offered See applicants.
    steps->push_back([root, draftJob] {
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(*draftJob)));
    });
    steps->push_back([root] {
        QObject* page = smokeFind(root, "jobDetailPage");
        QVariant parts;
        if (page) QMetaObject::invokeMethod(page, "_metaParts", Q_RETURN_ARG(QVariant, parts));
        const QString meta = QString::fromUtf8(QJsonDocument::fromVariant(parts.toList()).toJson());
        if (!meta.contains(QLatin1String("Draft created")) || meta.contains(QLatin1String("Posted")))
            smokeFail("Job details: a draft says it was posted");
        QObject* see = smokeFind(root, "seeApplicantsButton");
        if (!see || see->property("visible").toBool()) smokeFail("Job details: a draft offers See applicants");
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications")));
    });
    // A cancelled place had the acceptance's green check.
    steps->push_back([root] {
        QObject* page = smokeFind(root, "notificationsPage");
        QVariant cancelled, accepted;
        if (page) {
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, cancelled),
                                      Q_ARG(QVariant, QStringLiteral("application_status")),
                                      Q_ARG(QVariant, QStringLiteral("Place cancelled")));
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, accepted),
                                      Q_ARG(QVariant, QStringLiteral("application_status")),
                                      Q_ARG(QVariant, QStringLiteral("Accepted")));
        }
        if (cancelled.toString() == accepted.toString() || accepted.toString() != QLatin1String("circle-check"))
            smokeFail("Notifications: a cancelled place shows the acceptance's check icon");
        // Age rules no longer met (the server's 20261220000000_age_rechecks.sql):
        // the worker's notice is a warning, not a check, and the employer's
        // opens the job, from where Confirm completion is reached.
        QVariant ageWorker, ageEmployer, ageTarget;
        if (page) {
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, ageWorker),
                                      Q_ARG(QVariant, QStringLiteral("application_status")),
                                      Q_ARG(QVariant, QStringLiteral("Age rules not met")));
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, ageEmployer),
                                      Q_ARG(QVariant, QStringLiteral("job_age_rules")),
                                      Q_ARG(QVariant, QStringLiteral("Age rules not met")));
            QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, ageTarget),
                                      Q_ARG(QVariant, QStringLiteral("job_age_rules")), Q_ARG(QVariant, 7),
                                      Q_ARG(QVariant, QStringLiteral("Age rules not met")));
        }
        if (ageWorker.toString() != QLatin1String("circle-alert") || ageEmployer.toString() != QLatin1String("circle-alert"))
            smokeFail("Notifications: an age rules notice doesn't show the warning icon");
        if (ageTarget.toString() != QLatin1String("jobDetail:7"))
            smokeFail("Notifications: an age rules notice for the employer doesn't open the job");
        // "Your profile is now private" (the server's 20261224100000_minor_privacy.sql)
        // opens Settings, where the switch is.
        QVariant privateIcon, privateTarget;
        if (page) {
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, privateIcon),
                                      Q_ARG(QVariant, QStringLiteral("profile_private")),
                                      Q_ARG(QVariant, QStringLiteral("Your profile is now private")));
            QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, privateTarget),
                                      Q_ARG(QVariant, QStringLiteral("profile_private")), Q_ARG(QVariant, 0),
                                      Q_ARG(QVariant, QStringLiteral("Your profile is now private")));
        }
        if (privateIcon.toString() != QLatin1String("user") || privateTarget.toString() != QLatin1String("settings"))
            smokeFail("Notifications: the notice of a profile made private has no icon of its own or doesn't open Settings");
    });
    // The worker's list showed a closed job's application as plainly pending.
    steps->push_back([auth] { auth->logout(); auth->loginAsDemo(QStringLiteral("worker2")); });
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("applications"))); });
    steps->push_back([root] {
        int shown = 0;
        for (QObject* b : smokePageItems(root, "jobClosedBadge")) shown += b->property("visible").toBool() ? 1 : 0;
        if (shown == 0) smokeFail("My applications: an application to a closed job doesn't say the job is closed");
        smokeCheckLayouts(root, QStringLiteral("applications with a closed job"));
    });
    // A chat between someone under 18 and an adult had no safety note, and
    // nothing pointed out a phone number in it. worker2 (16) writes first
    // to employer1, who answers with a number.
    auto minorChat = std::make_shared<int>(0);
    steps->push_back([root, minorChat] {
        auto* app = mw::AppContext::instance();
        const int employer = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer1@demo.cz'"));
        *minorChat = app->messaging()->openConversation(employer, 0);
        if (*minorChat <= 0 || !app->messaging()->sendMessage(*minorChat, QStringLiteral("Hello, is the tutoring still open?"))) {
            smokeFail("Messages: a 16-year-old couldn't write to an employer first");
            return;
        }
        mw::Database::exec(QStringLiteral(
            "INSERT INTO messages (conversation_id, sender_id, body, read, created_at) "
            "VALUES (%1, %2, 'Text me on WhatsApp +420 777 123 456', 0, %3)")
                               .arg(*minorChat).arg(employer).arg(mw::Database::now() + 1));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("messages:%1").arg(*minorChat)));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        auto shown = [root](const char* name) {
            for (QObject* o : smokePageItems(root, name))
                if (o->property("visible").toBool()) return true;
            return false;
        };
        if (!shown("chatSafetyNote")) smokeFail("Messages: a 16-year-old's chat with an adult shows no safety note");
        if (!shown("contactDetailsWarning"))
            smokeFail("Messages: a phone number from an adult to a 16-year-old isn't pointed out");
        if (QObject* box = smokeFind(root, "composerInput"))
            box->setProperty("text", QStringLiteral("my email is eva@example.com"));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root] {
        bool warned = false;
        for (QObject* o : smokePageItems(root, "composerContactWarning")) warned = warned || o->property("visible").toBool();
        if (!warned) smokeFail("Messages: typing an email to an adult isn't pointed out to a 16-year-old");
        smokeCheckLayouts(root, QStringLiteral("a 16-year-old's chat with an adult"));
        smokeCheckAccessibility(root, QStringLiteral("a 16-year-old's chat with an adult"));
        if (QObject* box = smokeFind(root, "composerInput")) box->setProperty("text", QString());
    });
    // Employer verification, worded as on the website. Demo data has no
    // badges (not known), so they are set here as a sync would: employer1 a
    // verified company, employer2 not verified (the server says so).
    auto badgeTexts = [](QObject* root, bool reasons) {
        QStringList out;
        for (QObject* o : smokePageItems(root, reasons ? "verificationBadgeReason" : "verificationBadge")) {
            auto* item = qobject_cast<QQuickItem*>(o);
            if (item && item->isVisible()) out << o->property("text").toString();
        }
        return out;
    };
    // The first open job of this employer that the signed-in worker may see.
    auto employerJob = [](const char* email) {
        QSqlQuery q = mw::Database::prepared(QStringLiteral(
            "SELECT j.id FROM jobs j JOIN users u ON u.id = j.employer_id WHERE u.email = :e AND j.status = 'open' "
            "ORDER BY j.id"));
        q.bindValue(QStringLiteral(":e"), QLatin1String(email));
        if (q.exec())
            while (q.next())
                if (!mw::AppContext::instance()->jobs()->jobById(q.value(0).toInt()).value(QStringLiteral("unavailable")).toBool())
                    return q.value(0).toInt();
        return 0;
    };
    steps->push_back([auth] {
        mw::Database::exec(QStringLiteral(
            "UPDATE users SET verification = 'company', verified_company_name = 'Prague Language School s.r.o.' "
            "WHERE email = 'employer1@demo.cz'"));
        mw::Database::exec(QStringLiteral("UPDATE users SET verification = '' WHERE email = 'employer2@demo.cz'"));
        auth->logout();
        auth->loginAsDemo(QStringLiteral("worker1"));
        mw::AppContext::instance()->refreshAll();
    });
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("find"))); });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, badgeTexts] {
        const QStringList shown = badgeTexts(root, false);
        if (!shown.contains(QString::fromUtf8("Verified company · Prague Language School s.r.o.")))
            smokeFail("Find work: a verified company's jobs don't show \"Verified company · <name>\"");
        if (!shown.contains(QStringLiteral("Not verified yet")))
            smokeFail("Find work: a job by an employer who isn't verified doesn't say \"Not verified yet\"");
        bool named = false;
        for (QObject* o : smokePageItems(root, "jobCardEmployerLink"))
            named = named || o->property("accessibleName").toString().contains(QStringLiteral(
                                 "Not verified yet. Gigvanta hasn't checked who this employer is yet."));
        if (!named) smokeFail("Find work: a screen reader doesn't hear an employer's badge with the employer");
        smokeCheckLayouts(root, QStringLiteral("Find work with badges"));
        smokeCheckAccessibility(root, QStringLiteral("Find work with badges"));
    });
    // Regression: at the smallest window the badge ran out of the card's
    // text column, past its employer link, and a company's badge was cut
    // inside a word ("Verified comp…"). A badge that doesn't fit beside the
    // employer goes on a line of its own, and a company's name is left out
    // before a word is cut.
    auto badgeSize = std::make_shared<QSize>();
    steps->push_back([root, badgeSize] {
        auto* window = qobject_cast<QQuickWindow*>(root);
        *badgeSize = window->size();
        window->resize(1024, 640);
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, badgeSize] {
        smokeCheckLayouts(root, QStringLiteral("Find work with badges at 1024x640"));
        int checked = 0;
        for (QObject* o : smokePageItems(root, "jobCardEmployerLink")) {
            auto* link = qobject_cast<QQuickItem*>(o);
            if (!link || !link->isVisible()) continue;
            QQuickItem* box = link->parentItem();
            for (QQuickItem* badge : box->findChildren<QQuickItem*>(QStringLiteral("verificationBadge"))) {
                if (!badge->isVisible()) continue;
                ++checked;
                const QRectF r = badge->mapRectToItem(box, QRectF(0, 0, badge->width(), badge->height()));
                const QRectF l = link->mapRectToItem(box, QRectF(0, 0, link->width(), link->height()));
                if (r.right() > box->width() + 0.5 || !l.contains(r.adjusted(0.5, 0.5, -0.5, -0.5)))
                    smokeFail(qPrintable(QStringLiteral("Find work at 1024x640: the badge \"%1\" runs out of its "
                                                        "card or its employer link")
                                             .arg(badge->property("text").toString())));
                auto* label = badge->findChild<QQuickItem*>(QStringLiteral("verificationBadgeLabel"));
                if (label && label->property("truncated").toBool())
                    smokeFail(qPrintable(QStringLiteral("Find work at 1024x640: the badge \"%1\" is cut short")
                                             .arg(badge->property("text").toString())));
            }
        }
        if (checked == 0) smokeFail("Find work at 1024x640: no badges to check");
        qobject_cast<QQuickWindow*>(root)->resize(*badgeSize);
    });
    // The job page says why a badge is missing, and Apply gives the safety tip.
    steps->push_back([root, employerJob] {
        QMetaObject::invokeMethod(root, "navigate",
                                  Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(employerJob("employer2@demo.cz"))));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, badgeTexts, employerJob] {
        if (!badgeTexts(root, false).contains(QStringLiteral("Not verified yet"))
            || !badgeTexts(root, true).contains(QStringLiteral("Gigvanta hasn't checked who this employer is yet.")))
            smokeFail("Job details: an employer who isn't verified doesn't say so with the reason");
        smokeCheckLayouts(root, QStringLiteral("job details, employer not verified"));
        if (QObject* dialog = smokeFind(root, "applyDialog"))
            QMetaObject::invokeMethod(dialog, "openFor", Q_ARG(QVariant, employerJob("employer2@demo.cz")),
                                      Q_ARG(QVariant, QStringLiteral("A job")));
    });
    steps->push_back([root] {
        auto* tip = qobject_cast<QQuickItem*>(smokeFind(root, "applySafetyTip"));
        if (!tip || !tip->isVisible()
            || tip->property("text").toString()
                   != QStringLiteral("This employer isn't verified yet. Meet in public, never pay anything to apply, "
                                     "and tell a parent or another adult you trust where you're going."))
            smokeFail("Apply: no safety tip for an employer who isn't verified");
        smokeCheckLayouts(root, QStringLiteral("apply dialog with the safety tip"));
        if (QObject* dialog = smokeFind(root, "applyDialog")) QMetaObject::invokeMethod(dialog, "close");
    });
    steps->push_back([root, employerJob] {
        QMetaObject::invokeMethod(root, "navigate",
                                  Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(employerJob("employer1@demo.cz"))));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, badgeTexts, employerJob] {
        if (!badgeTexts(root, false).contains(QString::fromUtf8("Verified company · Prague Language School s.r.o.")))
            smokeFail("Job details: a verified company's badge is missing");
        if (QObject* dialog = smokeFind(root, "applyDialog"))
            QMetaObject::invokeMethod(dialog, "openFor", Q_ARG(QVariant, employerJob("employer1@demo.cz")),
                                      Q_ARG(QVariant, QStringLiteral("A job")));
    });
    steps->push_back([root] {
        auto* tip = qobject_cast<QQuickItem*>(smokeFind(root, "applySafetyTip"));
        if (tip && tip->isVisible()) smokeFail("Apply: the safety tip shows for a verified employer");
        if (QObject* dialog = smokeFind(root, "applyDialog")) QMetaObject::invokeMethod(dialog, "close");
        const int employer = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer1@demo.cz'"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("user:%1").arg(employer)));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, badgeTexts] {
        if (!badgeTexts(root, false).contains(QString::fromUtf8("Verified company · Prague Language School s.r.o.")))
            smokeFail("Profile: a verified company's profile has no badge");
        smokeCheckLayouts(root, QStringLiteral("a verified company's profile"));
        auto* app = mw::AppContext::instance();
        const int employer = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer2@demo.cz'"));
        const int chat = app->messaging()->openConversation(employer, 0);
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("messages:%1").arg(chat)));
    });
    for (int i = 0; i < 3; ++i) steps->push_back([] {});
    steps->push_back([root, badgeTexts] {
        if (!badgeTexts(root, false).contains(QStringLiteral("Not verified yet")))
            smokeFail("Messages: the chat header doesn't show that the employer isn't verified");
        smokeCheckLayouts(root, QStringLiteral("chat header with a badge"));
    });
    // The employer's own status, in Settings and My jobs, with the way to
    // the website.
    steps->push_back([auth] {
        auth->logout();
        auth->loginAsDemo(QStringLiteral("employer1"));
        mw::Database::exec(QStringLiteral(
            "INSERT OR REPLACE INTO own_verification(user_id, kind, state, company_name, updated_at) "
            "SELECT id, 'company', 'pending', 'Prague Language School s.r.o.', 0 FROM users "
            "WHERE email = 'employer1@demo.cz'"));
    });
    steps->push_back([root] { QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("settings"))); });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        auto* section = qobject_cast<QQuickItem*>(smokeFind(root, "verificationSection"));
        QObject* status = smokeFind(root, "verificationStatus");
        QObject* button = smokeFind(root, "verificationWebsiteButton");
        if (!section || !section->isVisible() || !status
            || status->property("text").toString() != QLatin1String("Waiting for a moderator"))
            smokeFail("Settings: a waiting verification request isn't shown");
        if (!button || button->property("text").toString() != QLatin1String("Open on the website"))
            smokeFail("Settings: no way to the verification page on the website");
        smokeCheckLayouts(root, QStringLiteral("Settings with a verification status"));
        smokeCheckAccessibility(root, QStringLiteral("Settings with a verification status"));
        mw::Database::exec(QStringLiteral(
            "UPDATE own_verification SET state = 'rejected', rejected_by = 'moderator', "
            "reject_reason = 'The IČO belongs to another company.'"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("myJobs")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        QObject* line = smokeFind(root, "myJobsVerification");
        QObject* button = smokeFind(root, "myJobsVerificationButton");
        if (!line || !line->property("visible").toBool()
            || line->property("text").toString() != QString::fromUtf8("Not approved: The IČO belongs to another company."))
            smokeFail("My jobs: a request that wasn't approved isn't shown with its reason");
        if (!button || button->property("text").toString() != QLatin1String("Open on the website"))
            smokeFail("My jobs: no way to the verification page on the website");
        smokeCheckLayouts(root, QStringLiteral("My jobs with a verification status"));
        mw::Database::exec(QStringLiteral(
            "INSERT INTO notifications(user_id, kind, title, body, read, created_at) "
            "SELECT id, 'verification', 'Verification approved', "
            "'Your account now shows the \"Verified company\" badge.', 0, %1 FROM users "
            "WHERE email = 'employer1@demo.cz'").arg(mw::Database::now()));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("notifications")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    // A verification notification reads as the server wrote it and opens
    // Settings at the verification section.
    steps->push_back([root] {
        QObject* page = smokeFind(root, "notificationsPage");
        QVariant icon, target;
        if (page) {
            QMetaObject::invokeMethod(page, "iconFor", Q_RETURN_ARG(QVariant, icon),
                                      Q_ARG(QVariant, QStringLiteral("verification")),
                                      Q_ARG(QVariant, QStringLiteral("Verification approved")));
            QMetaObject::invokeMethod(page, "targetFor", Q_RETURN_ARG(QVariant, target),
                                      Q_ARG(QVariant, QStringLiteral("verification")), Q_ARG(QVariant, 0),
                                      Q_ARG(QVariant, QStringLiteral("Verification approved")));
        }
        if (icon.toString() != QLatin1String("circle-check") || target.toString() != QLatin1String("settings:verification"))
            smokeFail("Notifications: a verification notification has no icon of its own or doesn't open Settings");
        QObject* row = nullptr;
        for (QObject* o : smokePageItems(root, "notificationRow"))
            if (o->property("kind").toString() == QLatin1String("verification")) row = o;
        if (!row || !row->property("accessibleName").toString().startsWith(QStringLiteral(
                        "Unread: Verification approved: Your account now shows the \"Verified company\" badge.")))
            smokeFail(qPrintable(QStringLiteral("Notifications: the verification notification reads \"%1\"")
                                     .arg(row ? row->property("accessibleName").toString() : QString())));
        if (row) QMetaObject::invokeMethod(row, "clicked");
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root] {
        auto* section = qobject_cast<QQuickItem*>(smokeFind(root, "verificationSection"));
        if (!section || !section->isVisible())
            smokeFail("Notifications: a verification notification didn't open Settings at Verification");
    });
    // Regression: a verified company's status in Settings, with a long name
    // (the server allows 200 characters), ran past its column and the
    // window, and the job page and profile left the name out of the badge
    // though there was room for a second line.
    const QString longCompany = QStringLiteral("Pražská společnost pro letní brigády, víkendové výpomoci a krátkodobé "
                                               "práce mladých lidí v Praze, Brně, Ostravě, Plzni a dalších městech "
                                               "České republiky, s.r.o., organizační složka Dejvice");
    auto longBadgeSize = std::make_shared<QSize>();
    steps->push_back([root, longCompany, longBadgeSize] {
        mw::Database::exec(QStringLiteral("UPDATE own_verification SET state = 'verified', kind = 'company', "
                                          "company_name = '%1', reject_reason = NULL, rejected_by = NULL")
                               .arg(longCompany));
        mw::Database::exec(QStringLiteral("UPDATE users SET verification = 'company', verified_company_name = '%1' "
                                          "WHERE email = 'employer1@demo.cz'").arg(longCompany));
        auto* window = qobject_cast<QQuickWindow*>(root);
        *longBadgeSize = window->size();
        window->resize(1024, 700);
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("settings:verification")));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, longCompany] {
        const QString text = QString::fromUtf8("Verified company · ") + longCompany;
        auto* section = qobject_cast<QQuickItem*>(smokeFind(root, "verificationSection"));
        auto* status = qobject_cast<QQuickItem*>(smokeFind(root, "verificationStatus"));
        if (!section || !status || !status->isVisible() || status->property("text").toString() != text) {
            smokeFail("Settings: a verified company's status with a long name isn't shown");
        } else {
            const QRectF r = status->mapRectToItem(section, QRectF(0, 0, status->width(), status->height()));
            if (r.right() > section->width() + 0.5)
                smokeFail(qPrintable(QStringLiteral("Settings at 1024x700: a verified company's status with a long "
                                                    "name runs %1 px past its section")
                                         .arg(r.right() - section->width())));
        }
        smokeCheckLayouts(root, QStringLiteral("Settings with a long verified company name"));
    });
    // On the job page and the profile the whole badge shows, on two lines
    // if need be, within the page.
    auto wholeBadge = [longCompany](QObject* root, const QString& where) {
        auto* window = qobject_cast<QQuickWindow*>(root);
        const QString text = QString::fromUtf8("Verified company · ") + longCompany;
        int checked = 0;
        for (QObject* o : smokePageItems(root, "verificationBadge")) {
            auto* badge = qobject_cast<QQuickItem*>(o);
            if (!badge || !badge->isVisible() || badge->property("explain").toString() != QLatin1String("text")) continue;
            ++checked;
            auto* label = badge->findChild<QQuickItem*>(QStringLiteral("verificationBadgeLabel"));
            if (!label || label->property("text").toString() != text || label->property("truncated").toBool())
                smokeFail(qPrintable(QStringLiteral("%1: a verified company's badge with a long name reads \"%2\"")
                                         .arg(where, label ? label->property("text").toString() : QString())));
            const QRectF r = badge->mapRectToItem(window->contentItem(), QRectF(0, 0, badge->width(), badge->height()));
            if (r.right() > window->width() + 0.5)
                smokeFail(qPrintable(QStringLiteral("%1: the badge runs past the window").arg(where)));
            if (label) {
                const QRectF l = label->mapRectToItem(badge, QRectF(0, 0, label->width(), label->height()));
                if (l.bottom() > badge->height() + 0.5 || l.right() > badge->width() + 0.5)
                    smokeFail(qPrintable(QStringLiteral("%1: the badge's text runs out of the badge").arg(where)));
            }
        }
        if (checked == 0) smokeFail(qPrintable(QStringLiteral("%1: no badge to check").arg(where)));
        smokeCheckLayouts(root, where);
    };
    steps->push_back([root, auth, employerJob] {
        auth->logout();
        auth->loginAsDemo(QStringLiteral("worker1"));
        mw::AppContext::instance()->refreshAll();
        QMetaObject::invokeMethod(root, "navigate",
                                  Q_ARG(QVariant, QStringLiteral("jobDetail:%1").arg(employerJob("employer1@demo.cz"))));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, wholeBadge] {
        wholeBadge(root, QStringLiteral("job details at 1024x700, long company name"));
        const int employer = smokeScalar(QStringLiteral("SELECT id FROM users WHERE email = 'employer1@demo.cz'"));
        QMetaObject::invokeMethod(root, "navigate", Q_ARG(QVariant, QStringLiteral("user:%1").arg(employer)));
    });
    for (int i = 0; i < 2; ++i) steps->push_back([] {});
    steps->push_back([root, wholeBadge, longBadgeSize] {
        wholeBadge(root, QStringLiteral("profile at 1024x700, long company name"));
        qobject_cast<QQuickWindow*>(root)->resize(*longBadgeSize);
    });
    steps->push_back([] {
        mw::Database::exec(QStringLiteral("DELETE FROM own_verification"));
        mw::Database::exec(QStringLiteral("DELETE FROM notifications WHERE kind = 'verification'"));
        mw::Database::exec(QStringLiteral("UPDATE users SET verification = NULL, verified_company_name = NULL"));
        mw::AppContext::instance()->refreshAll();
    });
    steps->push_back([] {
        const int n = g_smokeWarnings.load();
        fprintf(stderr, "SMOKE TEST %s (%d warning(s))\n", n == 0 ? "PASSED" : "FAILED", n);
        QCoreApplication::exit(n == 0 ? 0 : 3);
    });

    auto index = std::make_shared<std::size_t>(0);
    auto* timer = new QTimer(root);
    timer->setInterval(400);
    QObject::connect(timer, &QTimer::timeout, root, [steps, index, timer] {
        if (*index >= steps->size()) { timer->stop(); return; }
        // As when a screen reader starts (Orca, NVDA): Qt Quick controls
        // change their accessible properties then (a text field makes its
        // placeholder its description), so every check sees what a screen
        // reader gets, not only what the QML bindings say.
        QAccessible::setActive(true);
        (*steps)[(*index)++]();
    });
    timer->start();
}

// Inter for text and Space Grotesk for headings, the same
// open-licence fonts as the website (assets/fonts, OFL). Theme.qml reads them.
// One static file per weight: Qt before 6.7 can't pick a weight off a variable
// font's axis, so 500 and 600 would otherwise draw as Regular
// (assets/fonts/make_static.py cuts these files).
void loadBundledFonts(QGuiApplication& app)
{
    const QStringList files = {
        QStringLiteral(":/fonts/Inter-Regular.ttf"),
        QStringLiteral(":/fonts/Inter-Medium.ttf"),
        QStringLiteral(":/fonts/Inter-SemiBold.ttf"),
        QStringLiteral(":/fonts/Inter-Bold.ttf"),
        QStringLiteral(":/fonts/SpaceGrotesk-Medium.ttf"),
        QStringLiteral(":/fonts/SpaceGrotesk-SemiBold.ttf"),
        QStringLiteral(":/fonts/SpaceGrotesk-Bold.ttf"),
    };
    for (const QString& file : files)
        if (QFontDatabase::addApplicationFont(file) < 0)
            qWarning("Gigvanta: can't load font %s", qUtf8Printable(file));
    if (QFontDatabase::hasFamily(QStringLiteral("Inter"))) {
        QFont font = app.font();
        font.setFamily(QStringLiteral("Inter"));
        app.setFont(font);
    }
}

} // namespace

int main(int argc, char* argv[])
{
    // These names also pick the data folder and settings store
    // (%LOCALAPPDATA%\Gigvanta\Gigvanta, ~/.local/share/Gigvanta/Gigvanta, ...).
    QGuiApplication::setOrganizationName(QStringLiteral("Gigvanta"));
    QGuiApplication::setOrganizationDomain(QStringLiteral("gigvanta.eu"));
    QGuiApplication::setApplicationName(QStringLiteral("Gigvanta"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("Gigvanta"));
    QGuiApplication::setApplicationVersion(QStringLiteral(MW_VERSION_STRING));

    QGuiApplication app(argc, argv);
    app.setWindowIcon(QIcon(QStringLiteral(":/icons/gigvanta.png")));
    // Tab reaches every control, buttons included, on every platform. macOS
    // otherwise stops only on text fields unless Keyboard navigation is on in
    // System Settings, and the app's keyboard paths (focus rings, focus that
    // follows a removed control, Back to the opener) rely on buttons in the
    // Tab order.
    QGuiApplication::styleHints()->setTabFocusBehavior(Qt::TabFocusAllControls);

    // Basic Style; the QML theme overrides nearly everything via Theme singleton.
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    const bool smokeTest = app.arguments().contains(QStringLiteral("--smoke-test"));
    mw::legacy::Notice legacyNotice;
    if (smokeTest) {
        // Count warnings from the start, so a failed load of Main.qml (which
        // happens before the steps run) fails the smoke test too.
        qInstallMessageHandler(smokeMessageHandler);
        // Isolated, always-fresh data dir: never touches the user's real
        // database and exercises first-run migration + seeding every time.
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)).removeRecursively();
    }

    // Make sure the per-user data directory exists; Database uses it.
    const QString dataDir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    QDir().mkpath(dataDir);

    // Windows starting at the same moment take turns from here until the
    // database is open, so one never opens gigvanta.db while another is
    // copying MicroWork's data in or setting databases aside. A window waits
    // for as long as such a copy may be running (see takeStartLock).
    QLockFile startLock(QDir(dataDir).filePath(QStringLiteral("gigvanta-start.lock")));
    mw::legacy::takeStartLock(startLock, smokeTest ? QString() : mw::legacy::legacyDataDir(), dataDir);

    // Held while running so the launcher won't try to install an update over
    // files that are in use. Several windows may run; only the first holds it.
    // Taken before the migration below and held from then on, so no other
    // window can open the databases the migration sets aside.
    QLockFile runningLock(QDir(dataDir).filePath(QStringLiteral("gigvanta.lock")));
    runningLock.setStaleLockTime(0);
    runningLock.tryLock(0);

    if (!smokeTest) {
        // First start after the rename: bring the person's MicroWork data,
        // settings and online session along (copied; the original is kept).
        // What happened is told in the window (see below), not only logged.
        legacyNotice = mw::legacy::noticeFor(mw::legacy::migrateFromMicroWork(&runningLock));
    }

    // A gigvanta:// (or legacy microwork://) link opened while Gigvanta already
    // runs goes to that window.
    mw::LinkController links(dataDir);
    if (links.handOff(smokeTest ? QStringList() : app.arguments()))
        return 0;   // the open window shows it

    loadBundledFonts(app);

    // Open database and run migrations BEFORE constructing services. Services
    // read from it eagerly for initial model population.
    if (!mw::Database::instance().open()) {
        qCritical("Gigvanta: failed to open local database");
        return 1;
    }
    startLock.unlock();   // the next window may start now

    QQmlApplicationEngine engine;
    mw::installLocalOnlyNetwork(engine);   // other people's text can never make us contact a server
    engine.addImportPath(QStringLiteral("qrc:/qt/qml"));   // Qt 6.5+ module layout
    engine.addImportPath(QStringLiteral("qrc:/"));         // Qt 6.4 module layout

    // QML_SINGLETON types register themselves via qt_add_qml_module. On Qt 6.5+
    // we can use loadFromModule which doesn't care about the internal resource
    // path; on 6.4 we fall back to the module-specific URL.
    // Applied before load so Main.qml picks it up on startup.
    const QByteArray theme = qgetenv("MW_THEME");
    if (!theme.isEmpty())
        mw::AppContext::instance()->settings()->setDark(theme != "light");

#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    engine.loadFromModule(QStringLiteral("MicroWork"), QStringLiteral("Main"));
#else
    // Qt 6.4 lays the module out under qrc:/MicroWork/ (some builds under
    // qrc:/qt/qml/MicroWork/). Load the one that exists: a load of a missing
    // file logs "failed to load component" on every start, which buried real
    // QML warnings in the log.
    const QStringList candidates = {
        QStringLiteral(":/MicroWork/qml/Main.qml"),
        QStringLiteral(":/qt/qml/MicroWork/qml/Main.qml"),
    };
    for (const QString& candidate : candidates) {
        if (!QFile::exists(candidate)) continue;
        engine.load(QUrl(QStringLiteral("qrc") + candidate));
        break;
    }
#endif

    if (engine.rootObjects().isEmpty()) {
        qCritical("Gigvanta: no root QML object loaded");
        return 2;
    }

    if (smokeTest) {
        runSmokeTest(engine.rootObjects().constFirst());
        return app.exec();
    }

    // MicroWork still running, a copy that failed, or work set aside after a
    // copy that had to wait: say so on screen.
    if (!legacyNotice.title.isEmpty())
        QMetaObject::invokeMethod(engine.rootObjects().constFirst(), "showNotice",
                                  Q_ARG(QVariant, legacyNotice.title), Q_ARG(QVariant, legacyNotice.body));

    // Reopen the last online account (works offline from its local copy) and
    // handle a gigvanta://job/<id> or gigvanta://profile/<id> link, which the
    // launcher passes on when the app is opened from a shared link.
    auto* online = mw::AppContext::instance()->online();
    if (qEnvironmentVariableIsSet("MW_ONLINE_EMAIL"))   // developer hook, like MW_AUTOLOGIN
        online->signIn(qEnvironmentVariable("MW_ONLINE_EMAIL"), qEnvironmentVariable("MW_ONLINE_PASSWORD"));
    else
        online->resumeOnStartup();
    links.listen(engine, online);

    // Developer hooks for scripted screenshots / demos:
    //   MW_THEME=light|dark  MW_AUTOLOGIN=worker1|employer1|...  MW_START_PAGE=find|jobDetail:3|...
    const QByteArray autoLogin = qgetenv("MW_AUTOLOGIN");
    if (!autoLogin.isEmpty()) {
        auto* auth = mw::AppContext::instance()->auth();
        QObject::connect(auth, &mw::AuthService::loginFailed, &app, [](const QString& reason) {
            qWarning("Gigvanta: auto-login failed: %s", qUtf8Printable(reason));
        });
        auth->loginAsDemo(QString::fromUtf8(autoLogin));
    }
    const QByteArray startPage = qgetenv("MW_START_PAGE");
    if (!startPage.isEmpty()) {
        QObject* root = engine.rootObjects().constFirst();
        QTimer::singleShot(qEnvironmentVariableIntValue("MW_START_DELAY_MS") + 250, root, [root, startPage] {
            QMetaObject::invokeMethod(root, "navigate",
                                      Q_ARG(QVariant, QString::fromUtf8(startPage)));
        });
    }
    //   MW_OPEN_DIALOG=<objectName>: opens that dialog on the start page.
    const QByteArray openDialog = qgetenv("MW_OPEN_DIALOG");
    if (!openDialog.isEmpty()) {
        QObject* root = engine.rootObjects().constFirst();
        QTimer::singleShot(900, root, [root, openDialog] {
            if (QObject* d = root->findChild<QObject*>(QString::fromUtf8(openDialog)))
                QMetaObject::invokeMethod(d, "open");
            else
                qWarning("MW_OPEN_DIALOG: no object named %s", openDialog.constData());
        });
    }

    return app.exec();
}
