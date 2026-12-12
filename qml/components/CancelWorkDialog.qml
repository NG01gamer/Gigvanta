import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Either side cancels work under way (in progress): it says what happens (no
// payment, no reviews, the other side is told, it can't be undone) and takes
// an optional reason the other side reads. Declare it in a page and call
// openFor(appId, "worker" | "employer"); the rows it acts on are rebuilt when
// the status changes, so they can't own it. A refusal stays in the dialog.
MwDialog {
    id: root
    objectName: "cancelWorkDialog"

    property int applicationId: 0
    property string side: "worker"      // who is cancelling
    property var summary: ({})
    property bool _waiting: false
    readonly property int maxReason: 150
    // As the server keeps it: spaces and line breaks folded.
    readonly property string reason: String(reasonField.text).replace(/\s+/g, " ").trim()

    title: "Cancel the work?"
    body: "You're cancelling the work on “" + (summary.jobTitle || "this job") + "”. No payment is recorded, "
          + "nobody can review it, and "
          + (side === "worker" ? "the employer" : (summary.workerName || "the worker"))
          + " is told. This can't be undone."
    confirmText: "Cancel the work"
    cancelText: "Keep it"
    danger: true
    confirmEnabled: reason.length <= maxReason
    closeOnAccept: false

    function openFor(appId, who) {
        root.applicationId = appId;
        root.side = who;
        root.summary = App.applications.applicationSummary(appId);
        reasonField.text = "";
        open();
    }

    onAccepted: {
        root._waiting = true;
        root.errorText = "";
        App.applications.cancelWork(root.applicationId, root.reason);
        // Success arrives as applicationsChanged (finish); a refusal as
        // applicationFailed, which keeps the dialog open with the reason.
        if (root._waiting) root._waiting = false;
    }

    Connections {
        target: App.applications
        function onApplicationFailed(reason) { if (root._waiting) root.errorText = reason; }
        function onApplicationsChanged() {
            if (!root._waiting) return;
            root._waiting = false;
            root.finish();
            // Said, not only shown by the row changing.
            if (typeof toast !== "undefined" && toast !== null)
                toast.show("The work is cancelled. The other side was told.", "success");
        }
    }

    MwTextArea {
        id: reasonField
        objectName: "cancelReasonField"
        Layout.fillWidth: true
        minLines: 2
        maxLines: 4
        labelText: "Reason (optional)"
        placeholder: "The other side reads it in their notice."
        errorText: root.reason.length > root.maxReason
                   ? "Keep the reason to " + root.maxReason + " characters or fewer (" + root.reason.length + " now)."
                   : ""
    }
}
