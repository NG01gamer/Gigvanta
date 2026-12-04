import QtQuick
import QtQuick.Layouts
import MicroWork

// Employer-side buttons for one application, by its status (spec §9):
// pending -> Reject / Accept, accepted -> Start job, in_progress ->
// Confirm completion, completed -> Review worker (once). Message is offered
// while the job is accepted or under way.
RowLayout {
    id: root
    objectName: "applicantActions"

    property int applicationId: 0
    property int jobId: 0
    property int workerId: 0
    property string workerName: ""
    property string status: ""
    property bool showMessage: true

    signal navigate(string page)
    // The page owns the review dialog: saving a review rebuilds the list this
    // row sits in, so a dialog owned by the row would be destroyed (with its
    // QML context) while its own Submit handler is still running.
    signal reviewRequested(int workerId, int jobId, string workerName)
    // Declining and confirming completion can't be undone, so the page asks
    // first (ApplicationStepDialog), for the same reason it owns the review.
    signal rejectRequested(int applicationId)
    signal completeRequested(int applicationId)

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
        onClicked: root.rejectRequested(root.applicationId)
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
        onClicked: root.completeRequested(root.applicationId)
    }

    PrimaryButton {
        visible: root._canReview
        compact: true
        text: "Review worker"
        onClicked: root.reviewRequested(root.workerId, root.jobId, root.workerName)
    }

    RowLayout {
        visible: root.status === "completed" && !root._canReview && root._reviewTick >= 0
                 && App.reviews.hasReviewed(root.workerId, root.jobId)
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
