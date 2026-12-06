import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// The employer confirms the two steps that can't be undone: declining an
// application (the worker is told) and confirming completion (a payment is
// recorded). An hourly job asks for the hours worked, and the payment is the
// rate times those hours. Declare it in a page and call openReject(appId) or
// openComplete(appId); ApplicantActions asks the page to (its row is rebuilt
// when the status changes, so it can't own the dialog).
MwDialog {
    id: root
    objectName: "applicationStepDialog"

    property int applicationId: 0
    property string step: ""          // "reject" | "complete"
    property var summary: ({})
    property bool _waiting: false

    readonly property bool hourly: step === "complete" && summary.paymentType === "hourly"
    // A plain number with at most two decimals (the payment is worked out to
    // the hundredth of an hour); anything else, like "2abc", is no hours.
    readonly property real hours: {
        const t = String(hoursField.text).trim().replace(",", ".");
        return /^(\d+(\.\d{0,2})?|\.\d{1,2})$/.test(t) ? Number(t) : 0;
    }
    readonly property bool hoursValid: hours > 0 && hours <= 1000

    title: step === "reject"
           ? "Decline " + (summary.workerName || "this applicant") + "?"
           : "Confirm the job is complete?"
    body: step === "reject"
          ? (summary.status === "accepted"
             // An accepted worker was told "Accepted": they hear their place was cancelled.
             ? (summary.workerName || "They") + " was accepted for “" + (summary.jobTitle || "this job")
               + "”. They will be told you cancelled their place. This can't be undone."
             : (summary.workerName || "They") + " will be told their application for “"
               + (summary.jobTitle || "this job") + "” was declined. This can't be undone.")
          : hourly
            ? "Enter the hours " + (summary.workerName || "the worker") + " worked on “"
              + (summary.jobTitle || "this job") + "”. The payment recorded is "
              + (summary.paymentDisplay || "the hourly rate") + " × hours."
            : "This records the payment of " + (summary.paymentDisplay || "the agreed price") + " for “"
              + (summary.jobTitle || "this job") + "”. It can't be undone."
    confirmText: step === "reject" ? "Decline" : "Confirm completion"
    danger: step === "reject"
    confirmEnabled: !hourly || hoursValid
    closeOnAccept: false

    function openReject(appId) { _openFor(appId, "reject"); }
    function openComplete(appId) { _openFor(appId, "complete"); }
    function _openFor(appId, which) {
        root.applicationId = appId;
        root.step = which;
        root.summary = App.applications.applicationSummary(appId);
        hoursField.text = "";
        open();
    }

    onAccepted: {
        root._waiting = true;
        root.errorText = "";
        if (root.step === "reject") App.applications.rejectApplication(root.applicationId);
        else App.applications.markCompleted(root.applicationId, root.hourly ? root.hours : 0);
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
            // Said, not only shown by the row changing (KBD: a screen reader
            // heard nothing after a step).
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(root.step === "reject"
                           ? "Declined " + (root.summary.workerName || "the applicant") + ". They'll be told."
                           : "Completion confirmed and the payment recorded.", "success");
        }
    }

    MwTextField {
        id: hoursField
        objectName: "hoursField"
        visible: root.hourly
        Layout.fillWidth: true
        labelText: "Hours worked"
        placeholder: "e.g. 3.5"
        // A binding, not onTextChanged: that handler ran before hoursValid
        // caught up with the new text, so the message was one keystroke behind.
        errorText: text.trim().length > 0 && !root.hoursValid ? "Enter hours up to 1000, with at most 2 decimals, like 3.5" : ""
    }

    // The payment that will be recorded, set as a figure.
    RowLayout {
        visible: root.hourly && root.hoursValid
        Layout.fillWidth: true
        Layout.topMargin: Theme.spacingXS
        spacing: Theme.spacingMD

        Accessible.role: Accessible.StaticText
        Accessible.name: "Payment " + amount.text

        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignBaseline
            text: "Payment"
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
        }
        Text {
            id: amount
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignBaseline
            text: App.applications.formatMoney(Math.round((root.summary.payment || 0) * root.hours * 100) / 100)
            color: Theme.text
            font.pixelSize: Theme.fontXL
            font.weight: Font.Bold
            font.letterSpacing: Theme.tracking(Theme.fontXL)
            font.family: Theme.headingFamily
        }
        Item { Layout.fillWidth: true }
    }
}
