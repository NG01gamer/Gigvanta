import QtQuick
import QtQuick.Layouts
import MicroWork

// Employer-side buttons for one application, by its status (spec §9):
// pending -> Reject / Accept, accepted -> Start job (from the job's first
// day), in_progress -> Confirm completion or Cancel work, completed -> Review
// worker (once, after the worker confirmed the job happened). Message is
// offered while the job is accepted or under way.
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
    // Cancelling work under way asks first too, and takes a reason
    // (CancelWorkDialog).
    signal cancelRequested(int applicationId)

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
    readonly property bool _reviewed: root._reviewTick >= 0 && root.status === "completed" && !root._canReview
                                      && App.reviews.hasReviewed(root.workerId, root.jobId)
    // The employer's review waits for the worker to say the job happened.
    readonly property bool _awaitsConfirmation: root._reviewTick >= 0 && root.status === "completed"
                                                && !root._canReview && !root._reviewed
                                                && !App.applications.confirmedByWorker(root.applicationId)
    // Work starts on the job's first day: until then there is no Start job.
    readonly property bool _startsLater: root._reviewTick >= 0 && root.status === "accepted"
                                         && App.applications.startsLater(root.applicationId)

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
        visible: root.status === "accepted" && !root._startsLater
        compact: true
        icon: "arrow-right"
        Layout.preferredWidth: root._nextStepWidth
        text: "Start job"
        accessibleName: "Start job with " + root._who
        onClicked: root._step((apps, id) => apps.markInProgress(id), "in_progress",
                              "Job started with " + root.workerName + ".")
    }

    Text {
        objectName: "startsOnNote"
        textFormat: Text.PlainText
        visible: root._startsLater
        text: "Starts " + App.applications.firstDayText(root.applicationId)
        color: Theme.textMuted
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
        Accessible.role: Accessible.StaticText
        Accessible.name: "The job starts on " + App.applications.firstDayText(root.applicationId)
                         + ". You can start it from that day."
    }

    TextButton {
        objectName: "cancelWorkButton"
        visible: root.status === "in_progress"
        Layout.leftMargin: Theme.spacingSM
        Layout.rightMargin: Theme.spacingXS
        text: "Cancel work"
        accessibleName: "Cancel work with " + root._who
        muted: true
        onClicked: root.cancelRequested(root.applicationId)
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

    Text {
        objectName: "reviewWaitsNote"
        textFormat: Text.PlainText
        visible: root._awaitsConfirmation
        text: "Review once they confirm the job"
        color: Theme.textMuted
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
        Accessible.role: Accessible.StaticText
        Accessible.name: "You can review " + root.workerName + " once they confirm the job happened."
    }

    RowLayout {
        visible: root._reviewed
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
