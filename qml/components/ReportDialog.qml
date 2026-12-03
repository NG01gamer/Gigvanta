import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Report a job, user or message. Call openFor("job", id, "this job").
MwDialog {
    id: dialog

    property string targetKind: "job"
    property int targetId: 0
    property string subject: "this job"
    property int reasonIndex: -1

    readonly property var reasons: [
        "Scam, or asks me to pay money",
        "Unsafe or unsuitable for young people",
        "Inappropriate or offensive",
        "Pay or details are misleading",
        "Something else"
    ]

    function openFor(kind, id, what) {
        targetKind = kind;
        targetId = id;
        subject = what;
        reasonIndex = -1;
        details.text = "";
        open();
    }

    title: "Report " + subject
    body: "Reports are stored with your account. A job reported by three different people is hidden until it has been reviewed."
    confirmText: "Send report"
    danger: true
    confirmEnabled: reasonIndex >= 0

    onAccepted: App.safety.report(targetKind, targetId, reasons[reasonIndex], details.text)

    ButtonGroup { id: reasonGroup }

    Repeater {
        model: dialog.reasons
        delegate: RadioButton {
            id: option
            required property string modelData
            required property int index
            Layout.fillWidth: true
            ButtonGroup.group: reasonGroup
            checked: dialog.reasonIndex === index
            onClicked: dialog.reasonIndex = index
            text: modelData
            padding: 2

            indicator: Rectangle {
                x: option.leftPadding
                y: (option.height - height) / 2
                width: 18; height: 18; radius: 9
                color: "transparent"
                border.width: 2
                border.color: option.checked ? Theme.danger : Theme.border
                Rectangle {
                    anchors.centerIn: parent
                    width: 8; height: 8; radius: 4
                    color: Theme.danger
                    visible: option.checked
                }
            }
            contentItem: Text {
                textFormat: Text.PlainText
                leftPadding: option.indicator.width + Theme.spacingSM
                text: option.text
                color: Theme.text
                font.pixelSize: Theme.fontMD
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.WordWrap
            }
        }
    }

    MwTextArea {
        id: details
        Layout.fillWidth: true
        labelText: "Details (optional)"
        placeholder: "What happened?"
    }
}
