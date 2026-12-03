import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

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

    function _statusColor(s) {
        if (s === "pending") return Theme.accent
        if (s === "accepted") return Theme.success
        if (s === "in_progress") return Theme.warning
        if (s === "completed") return Theme.success
        if (s === "rejected") return Theme.danger
        if (s === "withdrawn") return Theme.textMuted
        return Theme.textMuted
    }

    Item {
        anchors.fill: parent
        visible: App.session.currentUserRole !== "worker"

        EmptyState {
            anchors.centerIn: parent
            title: "Switch to worker demo to see your applications"
            body: "Only workers can see their application history."
            iconText: "⎘"
            actionText: "Switch to worker demo"
            onActionClicked: App.auth.loginAsDemo("worker1")
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingXL
        spacing: Theme.spacingLG
        visible: App.session.currentUserRole === "worker"


        Flickable {
            Layout.fillWidth: true
            implicitHeight: tabsRow.implicitHeight
            contentWidth: tabsRow.implicitWidth
            contentHeight: tabsRow.implicitHeight
            clip: true

            RowLayout {
                id: tabsRow
                spacing: Theme.spacingSM

                Repeater {
                    model: root._tabs
                    delegate: SecondaryButton {
                        required property var modelData
                        text: (root.currentFilter === modelData.value ? "● " : "") + modelData.label
                        onClicked: {
                            root.currentFilter = modelData.value
                            App.myApplications.statusFilter = modelData.value
                        }
                    }
                }
            }
        }

        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            ColumnLayout {
                width: root.width - Theme.spacingXL * 2
                spacing: Theme.spacingMD

                EmptyState {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 240
                    visible: appsRepeater.count === 0
                    title: "No applications yet"
                    body: "Browse open jobs and apply to get started."
                    iconText: "⎘"
                    actionText: "Find work"
                    onActionClicked: root.navigate("find")
                }

                Repeater {
                    id: appsRepeater
                    model: App.myApplications
                    delegate: Card {
                        id: appCard
                        required property int index
                        required property int id
                        required property string jobTitle
                        required property string employerName
                        required property string status
                        required property string paymentDisplay
                        required property string createdAtDisplay
                        required property int employerId
                        required property int jobId

                        Layout.fillWidth: true

                        RowLayout {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: Theme.spacingLG

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacingXS

                                Text {
                                    textFormat: Text.PlainText
                                    text: appCard.jobTitle
                                    color: Theme.text
                                    font.pixelSize: Theme.fontLG
                                    font.bold: true
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    text: appCard.employerName
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSM
                                }

                                RowLayout {
                                    spacing: Theme.spacingSM

                                    Badge {
                                        text: { const s = String(appCard.status).replace("_", " "); return s.charAt(0).toUpperCase() + s.slice(1); }
                                        color: root._statusColor(appCard.status)
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: appCard.paymentDisplay
                                        color: Theme.text
                                        font.pixelSize: Theme.fontSM
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: "· " + appCard.createdAtDisplay
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontXS
                                    }
                                }
                            }

                            RowLayout {
                                spacing: Theme.spacingSM

                                SecondaryButton {
                                    text: "Withdraw"
                                    visible: appCard.status === "pending"
                                    onClicked: App.applications.withdraw(appCard.id)
                                }

                                PrimaryButton {
                                    text: "Open conversation"
                                    visible: appCard.status === "accepted"
                                    onClicked: {
                                        const cid = App.messaging.openConversation(appCard.employerId, appCard.jobId)
                                        root.navigate("messages:" + cid)
                                    }
                                }

                                PrimaryButton {
                                    text: "Leave review"
                                    visible: appCard.status === "completed"
                                    onClicked: reviewDialog.open()
                                }
                            }
                        }

                        MwDialog {
                            id: reviewDialog
                            title: "Leave a review"
                            confirmText: "Submit"
                            cancelText: "Cancel"

                            property int _rating: 5

                            ColumnLayout {
                                spacing: Theme.spacingMD
                                Layout.fillWidth: true

                                Text {
                                    textFormat: Text.PlainText
                                    text: "Rate your experience"
                                    color: Theme.text
                                    font.pixelSize: Theme.fontMD
                                }

                                RowLayout {
                                    spacing: Theme.spacingXS

                                    Repeater {
                                        model: 5
                                        delegate: Text {
                                            textFormat: Text.PlainText
                                            required property int index
                                            text: (index < reviewDialog._rating) ? "★" : "☆"
                                            color: Theme.warning
                                            font.pixelSize: Theme.fontXL

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: reviewDialog._rating = parent.index + 1
                                            }
                                        }
                                    }
                                }

                                MwTextArea {
                                    id: reviewComment
                                    Layout.fillWidth: true
                                    labelText: "Comment"
                                    placeholder: "How did it go?"
                                }
                            }

                            onAccepted: {
                                App.reviews.addReview(appCard.employerId, appCard.jobId,
                                                      reviewDialog._rating, reviewComment.text)
                            }
                        }
                    }
                }
            }
        }
    }
}
