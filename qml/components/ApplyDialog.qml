import QtQuick
import QtQuick.Layouts
import MicroWork

// The one "Apply for this job" dialog, used wherever a job offers Apply.
// Call openFor(jobId, title). A refused application (too long, already
// applied, job closed...) keeps the dialog open with the message and the
// cover letter as typed.
MwDialog {
    id: root
    objectName: "applyDialog"

    property int jobId: 0
    property string jobTitle: ""
    // Same limit as ApplicationsService::kMaxCoverMessageLength.
    readonly property int maxLength: 2000
    readonly property int _length: coverField.text.trim().length

    // The employer's badge (fmt::verificationKind). Anyone not verified,
    // including when it isn't known, gets the safety tip, as on the website.
    property string employerVerification: ""
    readonly property bool _verified: employerVerification === "company" || employerVerification === "person"

    function openFor(jobId, title) {
        if (jobId !== root.jobId) coverField.text = "";
        root.jobId = jobId;
        root.jobTitle = title || "";
        root.employerVerification = App.jobs.jobById(jobId).employerVerification || "";
        open();
    }

    title: jobTitle.length > 0 ? "Apply for " + jobTitle : "Apply for this job"
    body: "Introduce yourself and say why you're a fit."
    confirmText: "Send application"
    cancelText: "Cancel"
    closeOnAccept: false
    confirmEnabled: _length <= maxLength

    property bool _sending: false
    onAccepted: {
        root._sending = true;
        const ok = App.applications.apply(root.jobId, coverField.text);
        root._sending = false;
        if (ok) {
            coverField.text = "";
            root.finish();
        }
    }
    Connections {
        target: App.applications
        function onApplicationFailed(reason) { if (root._sending) root.errorText = reason; }
    }

    Rectangle {
        id: safetyTip
        objectName: "applySafetyTip"
        readonly property string text: "This employer isn't verified yet. Meet in public, never pay anything to apply, "
                                       + "and tell a parent or another adult you trust where you're going."
        visible: !root._verified
        Layout.fillWidth: true
        implicitHeight: tipText.implicitHeight + Theme.spacingMD * 2
        radius: Theme.radiusSM
        color: Theme.surfaceAlt
        Accessible.role: Accessible.StaticText
        Accessible.name: text

        RowLayout {
            anchors.fill: parent
            anchors.margins: Theme.spacingMD
            spacing: Theme.spacingMD
            Icon {
                Layout.alignment: Qt.AlignTop
                name: "circle-alert"
                size: 16
                color: Theme.warning
            }
            Text {
                id: tipText
                textFormat: Text.PlainText
                Layout.fillWidth: true
                Accessible.ignored: true
                text: safetyTip.text
                wrapMode: Text.Wrap
                lineHeight: Theme.lineHeightBody
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSM
                color: Theme.text
            }
        }
    }
    MwTextArea {
        id: coverField
        Layout.fillWidth: true
        labelText: "Cover message"
        placeholder: "Hi there, I'd like to help with your project because…"
        errorText: root._length > root.maxLength
                   ? "Keep it to " + root.maxLength + " characters or fewer (" + (root._length - root.maxLength) + " over)."
                   : ""
    }
    Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        visible: root._length <= root.maxLength
        text: (root.maxLength - root._length) + " characters left"
        color: Theme.textFaint
        font.pixelSize: Theme.fontXS
        font.family: Theme.fontFamily
        horizontalAlignment: Text.AlignRight
    }
}
