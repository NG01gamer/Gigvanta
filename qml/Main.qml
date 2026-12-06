import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

ApplicationWindow {
    id: root

    title: "Gigvanta"
    width: 1280
    height: 800
    minimumWidth: 1024
    minimumHeight: 640
    visible: true
    color: Theme.background

    property bool showRegister: false
    property int signedInUserId: 0

    function showToast(message, kind) {
        toast.show(message, kind);
    }

    // Qt Quick doesn't scroll a Flickable/ScrollView to the item that takes
    // keyboard focus, so tabbing past the fold left the focused control out
    // of sight. Every Flickable around the focused item scrolls just enough
    // to show it (an item taller than the view only needs to overlap it, so
    // a long text area isn't pulled back to its top).
    onActiveFocusItemChanged: {
        ensureFocusVisible(activeFocusItem);
        _trackFocus(activeFocusItem);
    }
    function ensureFocusVisible(item) {
        if (!item || !item.visible) return;
        // A form field's input sits under its label: bring the whole field
        // into view, label included (it was cut off under the top bar).
        for (let p = item.parent, depth = 0; p && depth < 6; p = p.parent, ++depth) {
            if (p.labelText !== undefined) { item = p; break; }
        }
        const margin = Theme.spacingLG;
        for (let p = item.parent; p; p = p.parent) {
            const isFlickable = p.contentY !== undefined && p.contentItem !== undefined
                                && p.flickableDirection !== undefined;
            if (!isFlickable || !p.contentItem) continue;
            if (p.contentHeight <= p.height) continue;
            const r = item.mapToItem(p.contentItem, 0, 0, item.width, item.height);
            const top = p.contentY, bottom = p.contentY + p.height;
            let y = top;
            if (r.height + margin * 2 > p.height) {
                if (r.y + r.height < top || r.y > bottom) y = r.y - margin;   // no overlap at all
            } else if (r.y < top) {
                y = r.y - margin;
            } else if (r.y + r.height > bottom) {
                y = r.y + r.height + margin - p.height;
            }
            const minY = p.originY !== undefined ? p.originY - p.topMargin : 0;
            const maxY = minY + Math.max(0, p.contentHeight + p.topMargin + p.bottomMargin - p.height);
            y = Math.max(minY, Math.min(maxY, y));
            if (Math.abs(y - top) > 0.5) p.contentY = y;
        }
    }

    // Targets are "page" or "page:id" (e.g. "jobDetail:12", "messages:3").
    property string currentTarget: "home"
    property string previousTarget: "home"
    // Search term from the top bar, handed to Find work on its next load.
    property string pendingSearch: ""

    function searchJobs(term) {
        pendingSearch = String(term).trim();
        navigate("find");
    }

    // Sign out, from the account menu, Settings or Profile. Changes of an
    // online account that haven't reached Gigvanta yet (made offline) are
    // only sent once this account signs in here again, online, so it warns
    // first.
    function signOut() {
        if (App.online.active && App.online.unsyncedChanges() > 0) warnBeforeSignOut();
        else App.auth.logout();
    }
    function warnBeforeSignOut() { signOutDialog.open(); }

    function navigate(target) {
        var parts = String(target).split(":");
        var page = parts[0];
        var arg = parts.length > 1 ? parseInt(parts[1]) : 0;
        if (page === "signOut") {
            signOut();
            return;
        }
        // Signed out, "register" opens the sign-up form (also for MW_START_PAGE).
        if (page === "register") {
            if (!App.session.loggedIn)
                showRegister = true;
            return;
        }
        var map = {
            "home":         Qt.resolvedUrl("pages/Home.qml"),
            "find":         Qt.resolvedUrl("pages/FindWork.qml"),
            "post":         Qt.resolvedUrl("pages/PostJob.qml"),
            "applications": Qt.resolvedUrl("pages/MyApplications.qml"),
            "saved":        Qt.resolvedUrl("pages/SavedJobs.qml"),
            "messages":     Qt.resolvedUrl("pages/Messages.qml"),
            "profile":      Qt.resolvedUrl("pages/Profile.qml"),
            "settings":     Qt.resolvedUrl("pages/Settings.qml"),
            "jobDetail":    Qt.resolvedUrl("pages/JobDetail.qml"),
            "feed":         Qt.resolvedUrl("pages/Feed.qml"),
            "user":         Qt.resolvedUrl("pages/UserProfile.qml"),
            "notifications": Qt.resolvedUrl("pages/Notifications.qml"),
            "myJobs":       Qt.resolvedUrl("pages/MyJobs.qml"),
            "editJob":      Qt.resolvedUrl("pages/PostJob.qml")
        };
        // Your own public profile is the editable Profile page.
        if (page === "user" && arg === App.session.currentUserId) {
            page = "profile";
            target = "profile";
        }
        var src = map[page];
        if (!src) return;

        var props = {};
        if (page === "jobDetail") props.jobId = arg;
        if (page === "user") props.userId = arg;
        if (page === "editJob") props.editJobId = arg;
        if (page === "messages" && arg > 0) props.activeConvId = arg;
        if (page === "settings" && parts.length > 1) props.focusSection = parts[1];
        if (page === "feed" && parts[1] === "post") props.focusPostId = parseInt(parts[2]) || 0;
        if (page === "find" && pendingSearch !== "") props.initialSearch = pendingSearch;
        pendingSearch = "";

        // Opened from the page itself (a job card, a link, Back) with the
        // keyboard, the control that had focus goes away with the old page.
        // Focus then moves to the start of the new page (see _focusNewPage), so
        // the next Tab doesn't start over at the sidebar.
        const backPlace = root._goingBack && root._backPlace && root._backPlace.target === target
                          ? root._backPlace : null;
        root._goingBack = false;
        // A stored place is used once, and only for the page opened right
        // after it was stored: kept, Back after a page opened with the mouse
        // returned focus and scroll to an older opener.
        root._backPlace = null;
        const oldPage = contentStack.currentItem;
        const focused = root.activeFocusItem;
        const intoPage = root._openIntoPage;
        root._openIntoPage = false;
        const fromPage = App.input.keyboard && !!oldPage
                         && (intoPage || !focused || !focused.activeFocusOnTab || _inside(focused, oldPage));
        if (fromPage && focused && focused.activeFocusOnTab && _inside(focused, oldPage)) {
            // Where the opener was, so Back can return focus to it.
            const place = _placeOf(focused, oldPage);
            const controls = _pageControls(oldPage);
            root._backPlace = { target: currentTarget, x: place.x, y: place.y, w: place.w, h: place.h,
                                index: controls.indexOf(focused), count: controls.length,
                                flickIndex: place.flick ? _flickables(oldPage).indexOf(place.flick) : -1,
                                contentY: place.flick ? place.flick.contentY : 0 };
        }

        if (target !== currentTarget) previousTarget = currentTarget;
        currentTarget = String(target);
        contentStack.currentPage = page;

        Theme.openEntrance();   // the new page's rows may fade in
        var item = contentStack.replace(null, src, props);
        if (!item) return;
        if (item.navigate) item.navigate.connect(root.navigate);
        if (item.back) item.back.connect(root.goBack);
        if (page === "messages" && arg > 0) App.messaging.markRead(arg);
        if (fromPage) {
            root._pageFocusPage = item;
            root._pageFocusBack = backPlace;
            root._pageFocusOpener = intoPage ? focused : null;
            Qt.callLater(root._focusNewPage);
        }
    }

    function goBack() {
        root._goingBack = true;
        navigate(root.previousTarget);
    }

    // ---------- Keyboard focus on the page ----------
    property bool _goingBack: false
    // Set by a control outside the page whose only job is to open one page
    // (the top bar's bell): from the keyboard, focus moves into that page.
    property bool _openIntoPage: false
    property var _backPlace: null

    function _inside(item, ancestor) {
        for (let p = item; p; p = p.parent)
            if (p === ancestor) return true;
        return false;
    }
    function _isFlickable(p) {
        return p.contentY !== undefined && p.contentItem !== undefined && p.flickableDirection !== undefined;
    }
    function _flickables(page) {
        const out = [];
        const visit = function(item) {
            if (_isFlickable(item)) out.push(item);
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) visit(kids[i]);
        };
        visit(page);
        return out;
    }
    // Where a control sits: in the content of the Flickable that scrolls it,
    // so scrolling doesn't change it, else in page coordinates.
    function _placeOf(item, page) {
        let flick = null;
        for (let p = item.parent; p && p !== page; p = p.parent)
            if (_isFlickable(p)) { flick = p; break; }
        const r = item.mapToItem(flick ? flick.contentItem : page, 0, 0, item.width, item.height);
        return { flick: flick, x: r.x, y: r.y, w: r.width, h: r.height };
    }
    // The controls Tab reaches on the page, in Tab order.
    function _pageControls(page) {
        const out = [];
        let item = page.nextItemInFocusChain(true);
        for (let n = 0; item && n < 5000 && _inside(item, page) && out.indexOf(item) < 0; ++n) {
            if (item.visible && item.enabled) out.push(item);
            item = item.nextItemInFocusChain(true);
        }
        return out;
    }
    // The control nearest to where another one was (place, from _placeOf):
    // one on the same row, nearest across; else the first one below it;
    // else the last one on the page.
    function _nearestControl(page, place) {
        const ref = place.flick ? place.flick.contentItem : page;
        const centre = place.x + place.w / 2;
        let row = null, rowDist = 0, below = null, belowRect = null, last = null;
        const controls = _pageControls(page);
        for (let i = 0; i < controls.length; ++i) {
            const c = controls[i];
            const r = c.mapToItem(ref, 0, 0, c.width, c.height);
            last = c;
            if (r.y < place.y + place.h && r.y + r.height > place.y) {
                const d = Math.abs(r.x + r.width / 2 - centre);
                if (!row || d < rowDist) { row = c; rowDist = d; }
            } else if (r.y >= place.y && (!below || r.y < belowRect.y - 0.5
                                          || (Math.abs(r.y - belowRect.y) <= 0.5 && r.x < belowRect.x))) {
                below = c;
                belowRect = r;
            }
        }
        return row || below || last;
    }

    // The control on the page that last had focus, and where it was. Kept
    // in typed properties: a JS object holding an item that is then
    // destroyed can't be read any more.
    property Item _lastControl: null
    property Item _lastPage: null
    property Item _lastFlick: null
    property var _lastPlace: null
    function _trackFocus(item) {
        const page = contentStack.currentItem;
        if (item && item.activeFocusOnTab && page && _inside(item, page)) {
            const place = _placeOf(item, page);
            _lastControl = item;
            _lastPage = page;
            _lastFlick = place.flick;
            _lastPlace = { x: place.x, y: place.y, w: place.w, h: place.h };
        } else if (!(item && item.activeFocusOnTab) && _lastPage && App.input.keyboard) {
            Qt.callLater(root._keepFocus);
        }
    }

    // An action that removes or hides the focused control (Start job turns
    // into Confirm completion, Close moves the job to Closed, unsaving or
    // unblocking removes the row) left focus nowhere, and the next Tab
    // started over at the sidebar. Focus moves to the control that took its
    // place, or the next one on the page.
    function _keepFocus() {
        const page = contentStack.currentItem;
        if (!page || _lastPage !== page || !_lastPlace || !App.input.keyboard || _pageFocusPage) return;
        const f = activeFocusItem;
        if (f && f.activeFocusOnTab) return;                // focus went somewhere on purpose
        if (f && _inside(f, root.overlay)) return;          // a popup or dialog has it
        const gone = _lastControl;
        if (gone && gone.visible && gone.enabled && _inside(gone, page)) return;
        _layoutNow(page);
        const p = _lastPlace;
        const target = _nearestControl(page, { flick: _lastFlick, x: p.x, y: p.y, w: p.w, h: p.h });
        if (target) target.forceActiveFocus(Qt.TabFocusReason);
    }

    // Layouts place their rows on the next frame; positions are needed now.
    // Twice, as an outer layout resizing an inner one sends it round again.
    function _layoutNow(page) {
        const visit = function(item) {
            if (!item.visible) return;
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) visit(kids[i]);
            item.ensurePolished();
        };
        visit(page);
        visit(page);
    }

    // Focus for a page opened from the previous page's content: its first
    // control, or after Back the control that opened the page left, scrolled
    // back to where it was. A page that focuses a control itself (the
    // message box) keeps it. A page opened on one part of it (Community on
    // a post) names that part with keyboardStart(): focus goes to its first
    // control instead of the top of the page.
    property Item _pageFocusPage: null
    property var _pageFocusBack: null
    property Item _pageFocusOpener: null   // the bell, still focused, gives way
    function _focusNewPage() {
        const page = _pageFocusPage, back = _pageFocusBack, opener = _pageFocusOpener;
        _pageFocusPage = null;
        _pageFocusBack = null;
        _pageFocusOpener = null;
        if (!page || page !== contentStack.currentItem || !App.input.keyboard) return;
        const f = activeFocusItem;
        if (f && f !== opener && f.activeFocusOnTab && f.visible
                && (_inside(f, page) || !_inside(f, contentStack))) return;
        _layoutNow(page);
        let target = null;
        const controls = _pageControls(page);
        if (back) {
            const flick = back.flickIndex >= 0 ? _flickables(page)[back.flickIndex] : null;
            if (flick) {
                const maxY = Math.max(0, flick.contentHeight - flick.height);
                flick.contentY = Math.max(0, Math.min(maxY, back.contentY));
            }
            // The same page rebuilt has the same controls in the same order.
            if (back.index >= 0 && controls.length === back.count)
                target = controls[back.index];
            else
                target = _nearestControl(page, { flick: flick || null, x: back.x, y: back.y, w: back.w, h: back.h });
        } else {
            const start = typeof page.keyboardStart === "function" ? page.keyboardStart() : null;
            if (start)
                for (let i = 0; i < controls.length && !target; ++i)
                    if (_inside(controls[i], start)) target = controls[i];
            if (!target) target = controls.length ? controls[0] : null;
        }
        if (target) target.forceActiveFocus(Qt.TabFocusReason);
        else page.forceActiveFocus(Qt.TabFocusReason);
    }

    Component.onCompleted: {
        Theme.dark = App.settings.dark;
        Theme.reduceMotion = App.settings.reduceMotion;
        if (App.session.loggedIn) {
            signedInUserId = App.session.currentUserId;
            navigate("home");
        }
    }

    // Theme and the saved setting follow each other, so the switch in the
    // top bar, the one in Settings and "Reset preferences" all repaint at once.
    Connections {
        target: Theme
        function onDarkChanged() {
            App.settings.dark = Theme.dark;
        }
    }
    Connections {
        target: App.settings
        function onDarkChanged() {
            Theme.dark = App.settings.dark;
        }
    }
    // The same for Reduce motion (Settings > Appearance).
    Connections {
        target: Theme
        function onReduceMotionChanged() {
            App.settings.reduceMotion = Theme.reduceMotion;
        }
    }
    Connections {
        target: App.settings
        function onReduceMotionChanged() {
            Theme.reduceMotion = App.settings.reduceMotion;
        }
    }

    Connections {
        target: App.session
        // Fires on login/logout and also when the user edits their name, so
        // only a change of account resets navigation.
        function onChanged() {
            if (!App.session.loggedIn) {
                root.showRegister = false;
                root.signedInUserId = 0;
                authLoader.active = true;
            } else if (App.session.currentUserId !== root.signedInUserId) {
                root.signedInUserId = App.session.currentUserId;
                // Sign in offers this account's email after it signs out,
                // however it signed in (a new account, a demo row, switching
                // demo accounts), not that of whoever last typed theirs.
                if (App.session.currentUserEmail)
                    App.settings.lastEmail = App.session.currentUserEmail;
                authLoader.active = false;
                root.navigate("home");
                clickShield.start();
                // Signed in from the keyboard, focus goes to Home's first
                // control (it was left on nothing, so a screen reader said
                // nothing about the new page).
                if (App.input.keyboard && !root._pageFocusPage) {
                    root._pageFocusPage = contentStack.currentItem;
                    root._pageFocusBack = null;
                    root._pageFocusOpener = null;
                    Qt.callLater(root._focusNewPage);
                }
            }
        }
    }

    Connections {
        target: App.auth
        function onLoginFailed(reason) { toast.show(reason, "danger"); }
        // A failed attempt's error toast is dropped, so it doesn't sit next
        // to "Signed in as ..." on Home.
        function onLoginSucceeded(userId) {
            toast.clear();
            toast.show("Signed in as " + App.session.currentUserName, "success");
        }
        function onRegisterSucceeded(userId) {
            toast.clear();
            toast.show("Account created. Signed in as " + App.session.currentUserName, "success");
        }
    }

    // ---------- Auth layer ----------
    // The Sign in or Create account form that just opened (at start, after
    // signing out, or from the link between them) takes focus in its first
    // field to fill in. Focus used to stay on the hidden app, or on the
    // form's Loader, so a screen reader said nothing about the new form.
    function _focusAuthForm(loader) {
        if (loader && loader.item && loader.active && !App.session.loggedIn) loader.item.focusStart();
    }
    Loader {
        id: authLoader
        anchors.fill: parent
        active: !App.session.loggedIn
        sourceComponent: authComp
    }

    Component {
        id: authComp
        Item {
            anchors.fill: parent

            Loader {
                id: loginPage
                anchors.fill: parent
                active: !root.showRegister
                visible: active
                source: Qt.resolvedUrl("pages/Login.qml")
                onLoaded: {
                    if (item) {
                        if (App.settings.lastEmail && item.emailField)
                            item.emailField.text = App.settings.lastEmail;
                        item.gotoRegister.connect(function() { root.showRegister = true; });
                        Qt.callLater(root._focusAuthForm, loginPage);
                    }
                }
            }

            Loader {
                id: registerPage
                anchors.fill: parent
                active: root.showRegister
                visible: active
                source: Qt.resolvedUrl("pages/Register.qml")
                onLoaded: {
                    if (item) {
                        item.gotoLogin.connect(function() { root.showRegister = false; });
                        Qt.callLater(root._focusAuthForm, registerPage);
                    }
                }
            }
        }
    }

    // ---------- Main app layer ----------
    Row {
        id: appLayer
        anchors.fill: parent
        visible: App.session.loggedIn
        // Hidden is not enough: focus stayed on the account menu button after
        // signing out, and Return opened the menu over the Sign in screen.
        // Disabled, nothing in it keeps focus or takes keys.
        enabled: App.session.loggedIn

        Sidebar {
            id: sidebar
            objectName: "sidebar"
            height: parent.height
            currentPage: contentStack.currentPage
            notificationCount: App.notifications ? App.notifications.unreadCount : 0
            unreadMessageCount: App.messaging ? App.messaging.unreadCount : 0
            onNavigate: function(page) { root.navigate(page); }
        }

        ColumnLayout {
            height: parent.height
            width: parent.width - sidebar.width
            spacing: 0

            TopBar {
                id: topBar
                Layout.fillWidth: true
                pageTitle: {
                    switch (contentStack.currentPage) {
                        case "home": return "Home";
                        case "find": return "Find work";
                        case "post": return "Post a job";
                        case "applications": return "My applications";
                        case "saved": return "Saved jobs";
                        case "messages": return "Messages";
                        case "profile": return "Profile";
                        case "settings": return "Settings";
                        case "jobDetail": return "Job details";
                        case "feed": return "Community";
                        case "user": return "Profile";
                        case "notifications": return "Notifications";
                        case "myJobs": return "My jobs";
                        case "editJob": return "Edit job";
                        default: return "";
                    }
                }
                unreadNotifications: App.notifications ? App.notifications.unreadCount : 0
                onNavigate: function(page) { root.navigate(page); }
                onLogout: root.signOut()
                // The bell has one page, so from the keyboard focus goes
                // into it (the sidebar keeps focus on its item instead).
                onOpenNotifications: {
                    root._openIntoPage = true;
                    root.navigate("notifications");
                }
                onSearchSubmitted: function(term) { root.searchJobs(term); }
            }

            StackView {
                id: contentStack
                objectName: "contentStack"
                property string currentPage: "home"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true

                // Page change: the new page fades in and rises by
                // motionOffset while the old one fades out a little faster.
                // Both read the motion tokens, so Reduce motion makes the
                // change instant.
                replaceEnter: Transition {
                    ParallelAnimation {
                        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                        NumberAnimation { property: "y"; from: Theme.motionOffset; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                    }
                }
                replaceExit: Transition {
                    NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                }
            }
        }
    }

    // Outcome of user actions, shown once whichever page started them.
    Connections {
        target: App.applications
        function onApplicationCreated(id) { toast.show("Application sent", "success"); }
        function onApplicationFailed(reason) { toast.show(reason, "danger"); }
    }
    Connections {
        target: App.messaging
        function onMessagingFailed(reason) { toast.show(reason, "danger"); }
    }
    Connections {
        target: App.reviews
        function onReviewFailed(reason) { toast.show(reason, "danger"); }
    }
    Connections {
        target: App.auth
        function onProfileUpdated() { toast.show("Profile saved", "success"); }
        // A refused profile save is shown in the Edit profile dialog itself.
    }
    Connections {
        target: App.online
        function onRejected(reason) { toast.show(reason, "danger"); }
        function onNavigateRequested(target) { root.navigate(target); }
        // Online accounts sign in through OnlineService, not App.auth.
        function onSignedIn(newAccount) {
            toast.clear();
            toast.show((newAccount ? "Account created. Signed in as " : "Signed in as ")
                       + App.session.currentUserName, "success");
        }
        // An account made without a server (as in MicroWork 1.0.0): signed in
        // here ("Signed in as ..." comes from App.auth), but say it isn't online.
        function onSignedInLocally() {
            toast.show("This account is kept only on this computer, as it was in MicroWork. "
                       + "It isn't an online account, so it works only here.", "info");
        }
    }
    // Deleting the account signs out, so the page that asked is gone.
    Connections {
        target: App.account
        function onDone(action, message) {
            if (action === "delete") toast.show(message, "success");
        }
    }
    Connections {
        target: App.safety
        function onReported(kind, id) { toast.show("Thanks. Your report has been sent.", "success"); }
        function onBlocked(userId) { toast.show("User blocked. You won't see their jobs or messages.", "success"); }
        function onFailed(reason) { toast.show(reason, "danger"); }
    }

    Connections {
        target: App.notifications
        function onUnreadCountChanged() {
            sidebar.notificationCount = App.notifications.unreadCount;
            topBar.unreadNotifications = App.notifications.unreadCount;
        }
    }

    Connections {
        target: App.messaging
        function onUnreadCountChanged() {
            sidebar.unreadMessageCount = App.messaging.unreadCount;
        }
    }

    // Signing in swaps the whole window for Home in one click, so the second
    // click of a double-click on "Sign in" or "Create account" landed on
    // whatever Home has under the pointer (a category row, which opened Find
    // work filtered to it). For a double-click's length after the swap,
    // clicks are swallowed.
    MouseArea {
        id: clickShield
        objectName: "clickShield"
        anchors.fill: parent
        z: 999
        enabled: shieldTimer.running
        visible: enabled
        acceptedButtons: Qt.AllButtons
        function start() { shieldTimer.restart(); }
        Timer { id: shieldTimer; interval: Math.max(400, Qt.styleHints.mouseDoubleClickInterval) }
    }

    // A one-off message from start-up (e.g. MicroWork's data is waiting for
    // MicroWork to close), on top of whatever page or sign-in form shows.
    function showNotice(title, body) {
        noticeDialog.title = title;
        noticeDialog.body = body;
        noticeDialog.open();
    }
    MwDialog {
        id: noticeDialog
        objectName: "noticeDialog"
        cancelText: ""
        confirmText: "OK"
    }

    MwDialog {
        id: signOutDialog
        objectName: "signOutDialog"
        title: "Sign out before your changes are sent?"
        body: (App.online.offline
               ? "You're offline, so some of your changes haven't reached Gigvanta yet. "
               : "Some of your changes haven't reached Gigvanta yet. ")
              + "If you sign out now, they stay on this computer and are sent the next time you sign in "
              + "to this account here while online. Signing in needs an internet connection."
        cancelText: "Stay signed in"
        confirmText: "Sign out anyway"
        danger: true
        onAccepted: App.auth.logout()
        // Online, staying lets them go now.
        onRejected: if (App.online.active && !App.online.offline) App.online.syncNow()
    }

    // ---------- Toast layer ----------
    Toast {
        id: toast
        objectName: "toast"
        anchors.fill: parent
        z: 1000
        leftInset: appLayer.visible ? sidebar.width : 0
        // A page with a control pinned to the bottom (the message composer)
        // says how tall it is, so toasts stack above it instead of on it.
        bottomInset: appLayer.visible && contentStack.currentItem
                     && contentStack.currentItem.toastClearance !== undefined
                     ? contentStack.currentItem.toastClearance : 0
    }
}
