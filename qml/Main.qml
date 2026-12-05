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
    onActiveFocusItemChanged: ensureFocusVisible(activeFocusItem)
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

    function navigate(target) {
        var parts = String(target).split(":");
        var page = parts[0];
        var arg = parts.length > 1 ? parseInt(parts[1]) : 0;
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

        if (target !== currentTarget) previousTarget = currentTarget;
        currentTarget = String(target);
        contentStack.currentPage = page;

        Theme.openEntrance();   // the new page's rows may fade in
        var item = contentStack.replace(null, src, props);
        if (!item) return;
        if (item.navigate) item.navigate.connect(root.navigate);
        if (item.back) item.back.connect(function() { root.navigate(root.previousTarget); });
        if (page === "messages" && arg > 0) App.messaging.markRead(arg);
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
                authLoader.active = false;
                root.navigate("home");
                clickShield.start();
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

        Sidebar {
            id: sidebar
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
                onLogout: App.auth.logout()
                onOpenNotifications: root.navigate("notifications")
                onSearchSubmitted: function(term) { root.searchJobs(term); }
            }

            StackView {
                id: contentStack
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
