import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Worker: every application they sent, as rows grouped into Active and
// Finished, with a status filter above. Each row offers the next step:
// withdraw, message the employer or review them.
Item {
    id: root

    signal navigate(string page)

    property var _tabs: [
        { label: "All", value: "" },
        { label: "Pending", value: "pending" },
        { label: "Accepted", value: "accepted" },
        { label: "In progress", value: "in_progress" },
        { label: "Completed", value: "completed" },
        { label: "Rejected", value: "rejected" },
        { label: "Withdrawn", value: "withdrawn" }
    ]
    property string currentFilter: ""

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
    function canReview(targetUserId, jobId) {
        root._reviewTick;
        return App.reviews.canReview(targetUserId, jobId);
    }

    // One pass over the (filtered) model, split into work that is still
    // moving and work that has ended.
    readonly property var activeStatuses: ["pending", "accepted", "in_progress"]
    readonly property var grouped: {
        root._appsTick; App.myApplications.count;
        var out = { active: [], finished: [] };
        for (var i = 0; i < App.myApplications.count; ++i) {
            var a = App.myApplications.get(i);
            (activeStatuses.indexOf(a.status) >= 0 ? out.active : out.finished).push(a);
        }
        return out;
    }
    readonly property var groups: [
        { key: "active",   title: "Active",   hint: "Waiting on the employer, or work you have agreed to do." },
        { key: "finished", title: "Finished", hint: "Completed, rejected or withdrawn." }
    ]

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
            Flow {
                id: tabsRow
                Layout.fillWidth: true
                spacing: Theme.spacingXL

                Repeater {
                    model: root._tabs
                    delegate: Item {
                        id: tab
                        required property var modelData
                        readonly property bool current: root.currentFilter === modelData.value
                        implicitWidth: tabLabel.implicitWidth
                        implicitHeight: Theme.controlHeight
                        width: implicitWidth
                        height: implicitHeight

                        activeFocusOnTab: true
                        Accessible.role: Accessible.PageTab
                        Accessible.name: modelData.label
                        Accessible.selected: current
                        Keys.onReturnPressed: select()
                        Keys.onEnterPressed: select()
                        Keys.onSpacePressed: select()
                        function select() {
                            root.currentFilter = modelData.value;
                            App.myApplications.statusFilter = modelData.value;
                        }

                        Text {
                            id: tabLabel
                            textFormat: Text.PlainText
                            anchors.verticalCenter: parent.verticalCenter
                            text: tab.modelData.label
                            color: tab.current ? Theme.accentText
                                 : tabMouse.containsMouse ? Theme.text : Theme.textMuted
                            font.pixelSize: Theme.fontMD
                            font.weight: tab.current ? Font.DemiBold : Font.Medium
                            font.family: Theme.fontFamily
                        }
                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 2
                            color: Theme.accent
                            visible: tab.current
                        }
                        FocusRing { target: tab; radius: Theme.radiusSM }
                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: tab.select()
                        }
                    }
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

                    Layout.fillWidth: true
                    Layout.topMargin: index === 0 || root.grouped.active.length === 0
                                      ? Theme.spacingXXL : Theme.spacing3XL
                    visible: rows.length > 0
                    spacing: 0

                    SectionHeader {
                        width: group.width
                        title: group.modelData.title
                        count: String(group.rows.length)
                    }
                    Item { width: 1; height: Theme.spacingMD }
                    Text {
                        textFormat: Text.PlainText
                        width: group.width
                        text: group.modelData.hint
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: group.rows

                        delegate: Item {
                            id: appRow
                            required property var modelData
                            readonly property int appId: modelData.id
                            readonly property string jobTitle: modelData.jobTitle
                            readonly property string employerName: modelData.employerName
                            readonly property string employerColor: modelData.employerAvatarColor || ""
                            readonly property string status: modelData.status
                            readonly property string paymentDisplay: modelData.paymentDisplay
                            readonly property string paymentType: modelData.paymentType || ""
                            readonly property string createdAtDisplay: modelData.createdAtDisplay
                            readonly property int employerId: modelData.employerId
                            readonly property int jobId: modelData.jobId
                            readonly property bool isDemo: modelData.isDemo
                            readonly property bool talking: status === "accepted" || status === "in_progress"
                            readonly property bool reviewable: status === "completed"
                                                               && root.canReview(employerId, jobId)

                            width: group.width
                            // The rule is anchored to the bottom rather than laid out, so it
                            // stays put while wrapped text settles its height.
                            implicitHeight: appBody.implicitHeight + 1

                            ColumnLayout {
                                id: appBody
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                spacing: 0

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spacingLG
                                    Layout.bottomMargin: Theme.spacingLG
                                    spacing: Theme.spacingXL

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignTop
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spacingSM

                                            Text {
                                                textFormat: Text.PlainText
                                                Layout.fillWidth: true
                                                Layout.maximumWidth: Math.ceil(implicitWidth) + 4   // slack: variable-font metrics round down
                                                text: appRow.jobTitle
                                                color: Theme.text
                                                font.pixelSize: Theme.fontLG
                                                font.weight: Font.DemiBold
                                                font.letterSpacing: Theme.tracking(Theme.fontLG)
                                                font.underline: titleMouse.containsMouse
                                                font.family: Theme.fontFamily
                                                elide: Text.ElideRight
                                                Accessible.role: Accessible.Link
                                                Accessible.name: text
                                                MouseArea {
                                                    id: titleMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.navigate("jobDetail:" + appRow.jobId)
                                                }
                                            }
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
                                            TextButton {
                                                visible: appRow.talking
                                                text: "Message employer"
                                                icon: "message-square"
                                                onClicked: {
                                                    const cid = App.messaging.openConversation(appRow.employerId, appRow.jobId);
                                                    if (cid > 0) root.navigate("messages:" + cid);
                                                }
                                            }
                                            TextButton {
                                                visible: appRow.reviewable
                                                text: "Leave review"
                                                icon: "star"
                                                onClicked: reviewDialog.openFor(appRow.employerId, appRow.jobId, appRow.employerName)
                                            }
                                            RowLayout {
                                                visible: appRow.status === "completed" && !appRow.reviewable
                                                spacing: Theme.spacingXS
                                                Icon { name: "check"; size: 14; color: Theme.textFaint }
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
                                                muted: true
                                                onClicked: App.applications.withdraw(appRow.appId)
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
                }
            }
        }
    }

    ReviewDialog {
        id: reviewDialog
    }
}
