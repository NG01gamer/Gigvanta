import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Worker: every application they sent, as rows grouped into Active and
// Finished, with a status filter above. Each row offers the next step:
// withdraw, message the employer, cancel work under way, say a completed job
// happened, or review the employer. Cancelled work says who cancelled it and why.
Item {
    id: root

    signal navigate(string page)

    property var _tabs: [
        { label: "All", value: "" },
        { label: "Pending", value: "pending" },
        { label: "Accepted", value: "accepted" },
        { label: "In progress", value: "in_progress" },
        { label: "Completed", value: "completed" },
        { label: "Cancelled", value: "cancelled" },
        { label: "Rejected", value: "rejected" },
        { label: "Withdrawn", value: "withdrawn" }
    ]
    property string currentFilter: ""
    // The model is shared (Home charts it too), so the tab chosen here only
    // lasts while this page is open, and the page always starts on "All".
    Component.onCompleted: App.myApplications.statusFilter = ""
    Component.onDestruction: App.myApplications.statusFilter = ""

    readonly property bool isWorker: App.session.currentUserRole === "worker"
    readonly property int gutter: Theme.gutter(root.width)

    // canReview() is a plain call; this re-runs it after a review is posted.
    property int _reviewTick: 0
    Connections {
        target: App.reviews
        function onChanged() { root._reviewTick++; }
    }
    // Status changes keep the row count, so the groups also follow these.
    property int _appsTick: 0
    Connections {
        target: App.applications
        function onApplicationsChanged() { root._appsTick++; }
    }
    Connections {
        target: App
        function onDataRefreshed() { root._reviewTick++; root._appsTick++; }
    }
    // The rows below are read with get(), so "Applied 4 min ago" moves on
    // only when the model says the ages changed (once a minute).
    Connections {
        target: App.myApplications
        function onDataChanged() { root._appsTick++; }
    }
    function canReview(targetUserId, jobId) {
        if (root._reviewTick < 0) return false;   // a bare read would be compiled away
        return App.reviews.canReview(targetUserId, jobId);
    }

    // One pass over the (filtered) model, split into work that is still
    // moving and work that has ended.
    readonly property var activeStatuses: ["pending", "accepted", "in_progress"]
    // The groups hold ids, and each row reads its application from
    // appsById: a refresh that changes one application (or nothing) updates
    // the rows in place instead of building every row again.
    readonly property var _byGroup: {
        var out = { byId: {}, active: [], finished: [] };
        if (root._appsTick < 0) return out;   // a bare read would be compiled away
        for (var i = 0; i < App.myApplications.count; ++i) {
            var a = App.myApplications.get(i);
            out.byId[a.id] = a;
            (activeStatuses.indexOf(a.status) >= 0 ? out.active : out.finished).push(a.id);
        }
        return out;
    }
    readonly property var appsById: _byGroup.byId
    readonly property var grouped: ({ active: _byGroup.active, finished: _byGroup.finished })
    // Rows built per group: one page, and a page more for each "Show more
    // applications". A row for every application froze the window with a
    // few hundred.
    readonly property int pageSize: 20
    readonly property var groups: [
        { key: "active",   title: "Active",   hint: "Waiting on the employer, or work you have agreed to do." },
        { key: "finished", title: "Finished", hint: "Completed, cancelled, rejected or withdrawn." }
    ]

    // Rows fade and rise in when the page opens or the filter changes; rows
    // rebuilt by a status change just appear, so a click doesn't flash the
    // whole list.
    property bool _settled: false
    Timer { id: settleTimer; running: true; interval: 600; onTriggered: root._settled = true }
    function _replayEntrance() { root._settled = false; settleTimer.restart(); }

    // Group heading: Space Grotesk title and count, a muted line saying what
    // the group holds, then the hairline the rows hang from. The first group
    // carries the page's one chevron marker.
    component GroupHeader: ColumnLayout {
        id: gh
        property string title: ""
        property int count: 0
        property string hint: ""
        property bool marker: false
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingSM
            Logo {
                visible: gh.marker
                tile: false
                size: 16
                Layout.preferredWidth: 16
                Layout.preferredHeight: 16
                Layout.rightMargin: 2
                Layout.alignment: Qt.AlignVCenter
            }
            Text {
                textFormat: Text.PlainText
                text: gh.title
                color: Theme.text
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontXL
                font.weight: Font.Bold
                font.letterSpacing: Theme.tracking(Theme.fontXL)
                Layout.alignment: Qt.AlignBaseline
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }
            Text {
                textFormat: Text.PlainText
                text: String(gh.count)
                color: Theme.textFaint
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontMD
                font.weight: Font.Medium
                Layout.alignment: Qt.AlignBaseline
            }
            Item { Layout.fillWidth: true }
        }
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXS
            text: gh.hint
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
        }
        Divider { Layout.fillWidth: true; Layout.topMargin: Theme.spacingLG }
    }

    // The row arrow: a small chevron that slides in beside a hovered title.
    // It keeps its slot when hidden, so nothing after it shifts.
    component RowArrow: Icon {
        id: arrow
        property bool shown: false
        name: "chevron-right"
        size: 16
        color: Theme.accentText
        Layout.leftMargin: -6
        Layout.rightMargin: -4
        opacity: arrow.shown ? 1 : 0
        transform: Translate {
            x: arrow.shown ? 0 : -4
            Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    // ---------- Not a worker ----------
    EmptyState {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: root.gutter
        anchors.rightMargin: root.gutter
        anchors.topMargin: Theme.spacingXXL
        visible: !root.isWorker
        title: "Switch to worker demo to see your applications"
        body: "Only workers can see their application history."
        icon: "file-text"
        actionText: "Switch to worker demo"
        onActionClicked: App.auth.loginAsDemo("worker1")
    }

    Flickable {
        id: flick
        anchors.fill: parent
        visible: root.isWorker
        contentWidth: width
        contentHeight: column.implicitHeight + Theme.spacingXXL + Theme.spacing3XL
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: column
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(flick.width - root.gutter * 2, Theme.contentMaxWidth)
            spacing: 0

            // ----- Status filter: plain text tabs, current one underlined -----
            UnderlineTabs {
                id: tabsRow
                Layout.fillWidth: true
                model: root._tabs
                current: root.currentFilter
                onSelected: function (value) {
                    root._replayEntrance();
                    root.currentFilter = value;
                    App.myApplications.statusFilter = value;
                }
            }
            Divider { Layout.fillWidth: true }

            EmptyState {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                visible: App.myApplications.count === 0
                title: root.currentFilter === "" ? "No applications yet"
                                                 : "Nothing with this status"
                body: root.currentFilter === "" ? "Browse open jobs and apply to get started."
                                                : "Pick another status, or show all your applications."
                icon: "file-text"
                actionText: root.currentFilter === "" ? "Find work" : "Show all"
                actionStyle: "text"
                onActionClicked: {
                    if (root.currentFilter === "") {
                        root.navigate("find");
                    } else {
                        root._replayEntrance();
                        root.currentFilter = "";
                        App.myApplications.statusFilter = "";
                    }
                }
            }

            // ----- Groups -----
            Repeater {
                model: root.groups

                // Plain positioners from here down: rows change height as
                // their text wraps, and a Column follows that immediately.
                delegate: Column {
                    id: group
                    required property var modelData
                    required property int index
                    readonly property var rows: root.grouped[modelData.key] || []
                    property int shownLimit: root.pageSize
                    // Another status tab starts again from one page.
                    Connections {
                        target: root
                        function onCurrentFilterChanged() { group.shownLimit = root.pageSize; }
                    }
                    readonly property var shownRows: rows.length > shownLimit ? rows.slice(0, shownLimit) : rows

                    Layout.fillWidth: true
                    readonly property bool first: index === 0 || root.grouped.active.length === 0
                    Layout.topMargin: first ? Theme.spacingXXL : Theme.spacing3XL
                    visible: rows.length > 0
                    spacing: 0

                    GroupHeader {
                        width: group.width
                        title: group.modelData.title
                        count: group.rows.length
                        hint: group.modelData.hint
                        marker: group.first
                    }

                    Repeater {
                        id: groupRows
                        // Ids only: rows stay put while their applications change.
                        model: group.shownRows

                        delegate: Item {
                            id: appRow
                            objectName: "applicationRow"
                            required property var modelData
                            readonly property int appId: modelData
                            readonly property var app: root.appsById[appId] || ({})
                            readonly property string jobTitle: app.jobTitle || ""
                            readonly property string employerName: app.employerName || ""
                            readonly property string employerColor: app.employerAvatarColor || ""
                            readonly property string status: app.status || ""
                            readonly property string paymentDisplay: app.paymentDisplay || ""
                            readonly property string paymentType: app.paymentType || ""
                            readonly property string createdAtDisplay: app.createdAtDisplay || ""
                            readonly property int employerId: app.employerId || 0
                            readonly property int jobId: app.jobId || 0
                            readonly property bool isDemo: !!app.isDemo
                            readonly property bool jobClosed: app.jobStatus === "closed"
                            // The employer shortlisted it (on the website); pending only.
                            readonly property bool shortlisted: !!app.shortlisted
                            // A completed job waits for the worker to say it happened:
                            // only then may the employer review them.
                            readonly property bool awaitsConfirmation: status === "completed" && !app.workerConfirmed
                            readonly property string cancelNote: status === "cancelled"
                                ? Labels.cancelNote(app.cancelledBy, app.cancelReason, "worker") : ""
                            function focusTitle() { titleMouse.forceActiveFocus(Qt.TabFocusReason); }
                            readonly property bool talking: status === "accepted" || status === "in_progress"
                            readonly property bool reviewable: status === "completed"
                                                               && root.canReview(employerId, jobId)

                            width: group.width
                            // The rule is anchored to the bottom rather than laid out, so it
                            // stays put while wrapped text settles its height.
                            implicitHeight: appBody.implicitHeight + 1

                            // Entrance: fade and rise by the Theme motion tokens.
                            transform: Translate { id: rise }
                            Component.onCompleted: if (!root._settled) { opacity = 0; rise.y = Theme.motionOffset; enter.start(); }
                            ParallelAnimation {
                                id: enter
                                NumberAnimation { target: appRow; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                                NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                            }

                            ColumnLayout {
                                id: appBody
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                spacing: 0

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.topMargin: 20
                                    Layout.bottomMargin: 20
                                    spacing: Theme.spacingXL

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignTop
                                        spacing: Theme.spacingSM

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spacingSM

                                            Text {
                                                textFormat: Text.PlainText
                                                Layout.fillWidth: true
                                                Layout.maximumWidth: Math.ceil(implicitWidth) + 4   // slack: variable-font metrics round down
                                                text: appRow.jobTitle
                                                color: Theme.text
                                                font.pixelSize: Theme.fontLG + 2
                                                font.weight: Font.DemiBold
                                                font.letterSpacing: Theme.tracking(Theme.fontLG + 2)
                                                font.underline: titleMouse.containsMouse
                                                font.family: Theme.headingFamily
                                                elide: Text.ElideRight
                                                LinkArea {
                                                    id: titleMouse
                                                    anchors.fill: parent
                                                    accessibleName: parent.text + (appRow.isDemo ? ", demo listing" : "")
                                                    onActivated: root.navigate("jobDetail:" + appRow.jobId)
                                                }
                                            }
                                            RowArrow { shown: titleMouse.containsMouse }
                                            DemoRibbon { visible: appRow.isDemo }
                                            Item { Layout.fillWidth: true }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spacingSM

                                            Avatar {
                                                name: appRow.employerName
                                                color: appRow.employerColor.length > 0 ? appRow.employerColor : Theme.accent
                                                size: 20
                                            }
                                            MetaLine {
                                                Layout.fillWidth: true
                                                parts: [appRow.employerName, "Applied " + appRow.createdAtDisplay]
                                            }
                                        }

                                        // Status, then the one or two things to do next
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.topMargin: Theme.spacingXS
                                            spacing: Theme.spacingLG

                                            Badge {
                                                Layout.minimumWidth: 96
                                                text: Labels.statusLabel(appRow.status)
                                                color: Labels.statusColor(appRow.status)
                                            }
                                            Badge {
                                                objectName: "shortlistedBadge"
                                                visible: appRow.shortlisted && appRow.status === "pending"
                                                text: "Shortlisted"
                                                color: Theme.success
                                            }
                                            // The employer closed the job while this waited.
                                            Badge {
                                                objectName: "jobClosedBadge"
                                                visible: appRow.jobClosed && appRow.status === "pending"
                                                text: "Job closed"
                                                color: Theme.textMuted
                                            }
                                            TextButton {
                                                visible: appRow.talking
                                                text: "Message employer"
                                                accessibleName: "Message " + appRow.employerName + " about " + appRow.jobTitle
                                                icon: "message-square"
                                                onClicked: {
                                                    const cid = App.messaging.openConversation(appRow.employerId, appRow.jobId);
                                                    if (cid > 0) root.navigate("messages:" + cid);
                                                }
                                            }
                                            TextButton {
                                                visible: appRow.reviewable
                                                text: "Leave review"
                                                accessibleName: "Review " + appRow.employerName + " for " + appRow.jobTitle
                                                icon: "star"
                                                onClicked: reviewDialog.openFor(appRow.employerId, appRow.jobId, appRow.employerName)
                                            }
                                            RowLayout {
                                                visible: appRow.status === "completed" && !appRow.reviewable
                                                         && root._reviewTick >= 0
                                                         && App.reviews.hasReviewed(appRow.employerId, appRow.jobId)
                                                spacing: Theme.spacingXS
                                                Icon { name: "check"; size: 14; color: Theme.success }
                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: "Reviewed"
                                                    color: Theme.textFaint
                                                    font.pixelSize: Theme.fontSM
                                                    font.family: Theme.fontFamily
                                                }
                                            }
                                            TextButton {
                                                visible: appRow.status === "pending"
                                                text: "Withdraw"
                                                accessibleName: "Withdraw application for " + appRow.jobTitle
                                                muted: true
                                                onClicked: withdrawDialog.openFor(appRow.appId, appRow.jobTitle)
                                            }
                                            TextButton {
                                                objectName: "cancelWorkButton"
                                                visible: appRow.status === "in_progress"
                                                text: "Cancel work"
                                                accessibleName: "Cancel work on " + appRow.jobTitle
                                                muted: true
                                                onClicked: cancelDialog.openFor(appRow.appId, "worker")
                                            }
                                            Item { Layout.fillWidth: true }
                                        }

                                        // Cancelled work: who cancelled it, and why.
                                        Text {
                                            objectName: "cancelNote"
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            Layout.maximumWidth: Theme.textMaxWidth
                                            visible: appRow.cancelNote.length > 0
                                            text: appRow.cancelNote
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontSM
                                            font.family: Theme.fontFamily
                                            wrapMode: Text.Wrap
                                        }

                                        // "Did this job happen?": Yes confirms it (the employer may
                                        // then review); otherwise the report form about the employer.
                                        RowLayout {
                                            objectName: "confirmPanel"
                                            visible: appRow.awaitsConfirmation
                                            Layout.fillWidth: true
                                            Layout.topMargin: Theme.spacingXS
                                            spacing: Theme.spacingLG
                                            Text {
                                                textFormat: Text.PlainText
                                                text: "Did this job happen?"
                                                color: Theme.text
                                                font.pixelSize: Theme.fontSM
                                                font.weight: Font.Medium
                                                font.family: Theme.fontFamily
                                            }
                                            TextButton {
                                                objectName: "confirmHappenedButton"
                                                text: "Yes, it happened"
                                                accessibleName: "Yes, " + appRow.jobTitle + " happened"
                                                icon: "check"
                                                onClicked: App.applications.confirmCompleted(appRow.appId)
                                            }
                                            TextButton {
                                                text: "Something went wrong"
                                                accessibleName: "Something went wrong with " + appRow.jobTitle
                                                           + ": report " + appRow.employerName
                                                muted: true
                                                onClicked: reportDialog.openFor("user", appRow.employerId, appRow.employerName)
                                            }
                                            Item { Layout.fillWidth: true }
                                        }
                                    }

                                    PayFigure {
                                        Layout.alignment: Qt.AlignTop | Qt.AlignRight
                                        Layout.minimumWidth: 88
                                        display: appRow.paymentDisplay
                                        paymentType: appRow.paymentType
                                    }
                                }
                            }

                            Divider {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                            }
                        }
                    }

                    // How many of the group are listed, and one more page.
                    Item {
                        width: group.width
                        visible: group.shownRows.length < group.rows.length
                        implicitHeight: visible ? moreColumn.implicitHeight + Theme.spacingXL : 0
                        Column {
                            id: moreColumn
                            anchors.bottom: parent.bottom
                            spacing: Theme.spacingMD
                            Text {
                                textFormat: Text.PlainText
                                text: "Showing " + group.shownRows.length + " of " + group.rows.length + " applications"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            SecondaryButton {
                                objectName: "showMoreApplications"
                                text: "Show more applications"
                                Accessible.description: group.modelData.title
                                onClicked: {
                                    // From the keyboard, focus moves on to the
                                    // first application just added.
                                    const first = group.shownRows.length;
                                    group.shownLimit += root.pageSize;
                                    const row = groupRows.itemAt(first);
                                    if (App.input.keyboard && row) row.focusTitle();
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    MwDialog {
        id: withdrawDialog
        objectName: "withdrawDialog"
        property int appId: 0
        property string jobTitle: ""
        function openFor(appId, jobTitle) {
            withdrawDialog.appId = appId;
            withdrawDialog.jobTitle = jobTitle || "";
            open();
        }
        title: "Withdraw your application?"
        body: "The employer is told you withdrew" + (jobTitle ? " from “" + jobTitle + "”" : "")
              + ". You can apply again while the job is open."
        confirmText: "Withdraw"
        danger: true
        onAccepted: App.applications.withdraw(withdrawDialog.appId)
    }

    ReviewDialog {
        id: reviewDialog
    }

    CancelWorkDialog { id: cancelDialog }
    ReportDialog { id: reportDialog }
}
