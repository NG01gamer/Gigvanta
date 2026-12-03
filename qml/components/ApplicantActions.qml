import QtQuick
import QtQuick.Window
import QtQuick.Layouts
import MicroWork

// Employer-side buttons for one application, by its status (spec §9):
// pending -> Reject / Accept, accepted -> Start job, in_progress ->
// Confirm completion, completed -> Review worker (once). Message is offered
// while the job is accepted or under way.
RowLayout {
    id: root

    property int applicationId: 0
    property int jobId: 0
    property int workerId: 0
    property string workerName: ""
    property string status: ""
    property bool showMessage: true

    signal navigate(string page)

    spacing: Theme.spacingSM

    // canReview() is a plain call, so re-evaluate it when reviews change.
    property int _reviewTick: 0
    Connections {
        target: App.reviews
        function onChanged() { root._reviewTick++; }
    }
    Connections {
        target: App
        function onDataRefreshed() { root._reviewTick++; }
    }
    // The tick must be part of the expression for the binding to track it.
    readonly property bool _canReview: root._reviewTick >= 0 && root.status === "completed"
                                       && App.reviews.canReview(root.workerId, root.jobId)

    // The dialog covers the whole window, so it lives on the window's content
    // item rather than inside the (small, often clipped) row.
    property var _dialog: null
    Component { id: reviewComp; ReviewDialog {} }
    function _openReview() {
        if (!root._dialog)
            root._dialog = reviewComp.createObject(root.Window.contentItem || root);
        root._dialog.openFor(root.workerId, root.jobId, root.workerName);
    }
    Component.onDestruction: if (root._dialog) root._dialog.destroy()

    // Compact controls in a row: Message as a text link, Reject as an
    // outline, the next step of the workflow as the one solid button.
    TextButton {
        visible: root.showMessage && (root.status === "accepted" || root.status === "in_progress")
        text: "Message"
        icon: "message-square"
        onClicked: {
            const cid = App.messaging.openConversation(root.workerId, root.jobId);
            if (cid > 0) root.navigate("messages:" + cid);
        }
    }

    SecondaryButton {
        visible: root.status === "pending" || root.status === "accepted"
        compact: true
        text: "Reject"
        onClicked: App.applications.rejectApplication(root.applicationId)
    }

    // Accept and Start job share one width so Reject stays put between a
    // pending row and an accepted one.
    readonly property real _nextStepWidth: Math.max(acceptButton.implicitWidth, startButton.implicitWidth)

    PrimaryButton {
        id: acceptButton
        visible: root.status === "pending"
        compact: true
        text: "Accept"
        Layout.preferredWidth: root._nextStepWidth
        onClicked: App.applications.acceptApplication(root.applicationId)
    }

    PrimaryButton {
        id: startButton
        visible: root.status === "accepted"
        compact: true
        Layout.preferredWidth: root._nextStepWidth
        text: "Start job"
        onClicked: App.applications.markInProgress(root.applicationId)
    }

    PrimaryButton {
        visible: root.status === "in_progress"
        compact: true
        text: "Confirm completion"
        onClicked: App.applications.markCompleted(root.applicationId)
    }

    PrimaryButton {
        visible: root._canReview
        compact: true
        text: "Review worker"
        onClicked: root._openReview()
    }

    RowLayout {
        visible: root.status === "completed" && !root._canReview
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
}
