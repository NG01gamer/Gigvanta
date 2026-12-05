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

    // Compact controls in a row: Message as a text link, Reject as a quiet
    // muted link, the next step of the workflow as an outlined button with
    // its icon. No lime fill here: a list of applicants would otherwise
    // carry one per row, and the page keeps lime for its one main action.
    TextButton {
        visible: root.showMessage && (root.status === "accepted" || root.status === "in_progress")
        text: "Message"
        icon: "message-square"
        onClicked: {
            const cid = App.messaging.openConversation(root.workerId, root.jobId);
            if (cid > 0) root.navigate("messages:" + cid);
        }
    }

    TextButton {
        visible: root.status === "pending" || root.status === "accepted"
        Layout.leftMargin: Theme.spacingSM
        Layout.rightMargin: Theme.spacingXS
        text: "Reject"
        muted: true
        onClicked: root.rejectRequested(root.applicationId)
    }

    // Accept and Start job share one width so Reject stays put between a
    // pending row and an accepted one.
    readonly property real _nextStepWidth: Math.max(acceptButton.implicitWidth, startButton.implicitWidth)

    SecondaryButton {
        id: acceptButton
        visible: root.status === "pending"
        compact: true
        icon: "check"
        text: "Accept"
        Layout.preferredWidth: root._nextStepWidth
        onClicked: App.applications.acceptApplication(root.applicationId)
    }

    SecondaryButton {
        id: startButton
        objectName: "startJobButton"
        visible: root.status === "accepted"
        compact: true
        icon: "arrow-right"
        Layout.preferredWidth: root._nextStepWidth
        text: "Start job"
        onClicked: App.applications.markInProgress(root.applicationId)
    }

    SecondaryButton {
        objectName: "confirmCompletionButton"
        visible: root.status === "in_progress"
        compact: true
        icon: "circle-check"
        text: "Confirm completion"
        onClicked: root.completeRequested(root.applicationId)
    }

    SecondaryButton {
        visible: root._canReview
        compact: true
        icon: "star"
        text: "Review worker"
        onClicked: root.reviewRequested(root.workerId, root.jobId, root.workerName)
    }

    RowLayout {
        visible: root.status === "completed" && !root._canReview && root._reviewTick >= 0
                 && App.reviews.hasReviewed(root.workerId, root.jobId)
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
}
