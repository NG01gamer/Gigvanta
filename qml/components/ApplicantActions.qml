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
    property string jobTitle: ""
    // Whose application, for which job: every applicant row has the same
    // buttons, so their names say which one they act on.
    readonly property string _who: workerName + (jobTitle ? " for " + jobTitle : "")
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

    // Takes a workflow step and says it worked: the row only changed on
    // screen, so a screen reader heard nothing. The row can be rebuilt by
    // the step itself, so everything it needs is read beforehand.
    function _step(take, status, message) {
        const apps = App.applications, id = root.applicationId;
        const shown = typeof toast !== "undefined" ? toast : null;
        take(apps, id);
        if (shown && apps.applicationSummary(id).status === status) shown.show(message, "success");
    }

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
        accessibleName: "Message " + root.workerName + (root.jobTitle ? " about " + root.jobTitle : "")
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
        accessibleName: "Reject " + root._who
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
        accessibleName: "Accept " + root._who
        Layout.preferredWidth: root._nextStepWidth
        onClicked: root._step((apps, id) => apps.acceptApplication(id), "accepted",
                              "Accepted " + root.workerName + ". They'll be told.")
    }

    SecondaryButton {
        id: startButton
        objectName: "startJobButton"
        visible: root.status === "accepted"
        compact: true
        icon: "arrow-right"
        Layout.preferredWidth: root._nextStepWidth
        text: "Start job"
        accessibleName: "Start job with " + root._who
        onClicked: root._step((apps, id) => apps.markInProgress(id), "in_progress",
                              "Job started with " + root.workerName + ".")
    }

    SecondaryButton {
        objectName: "confirmCompletionButton"
        visible: root.status === "in_progress"
        compact: true
        icon: "circle-check"
        text: "Confirm completion"
        accessibleName: "Confirm completion: " + root._who
        onClicked: root.completeRequested(root.applicationId)
    }

    SecondaryButton {
        visible: root._canReview
        compact: true
        icon: "star"
        text: "Review worker"
        accessibleName: "Review " + root._who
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
