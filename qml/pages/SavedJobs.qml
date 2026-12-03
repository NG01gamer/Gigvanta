import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    property int applyJobId: 0
    property string applyJobTitle: ""

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingXL
        spacing: Theme.spacingLG


        Text {
            textFormat: Text.PlainText
            text: App.savedJobs.count + " saved opportunit" + (App.savedJobs.count === 1 ? "y" : "ies")
            font.pixelSize: Theme.fontSM
            color: Theme.textMuted
            visible: App.savedJobs.count > 0
        }

        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: width
            contentHeight: savedColumn.implicitHeight
            clip: true

            Column {
                id: savedColumn
                width: parent.width
                spacing: Theme.spacingMD

                Repeater {
                    model: App.savedJobs
                    delegate: JobCard {
                        width: savedColumn.width
                        jobData: App.savedJobs.get(index)
                        onClicked: root.navigate("jobDetail:" + jobData.id)
                        onEmployerClicked: root.navigate("user:" + jobData.employerId)
                        onSaveToggled: {
                            App.saved.toggle(jobData.id)
                        }
                        onApplyRequested: {
                            root.applyJobId = jobData.id
                            root.applyJobTitle = jobData.title
                            applyDialog.open()
                        }
                    }
                }
            }
        }

        EmptyState {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: App.savedJobs.count === 0
            title: "Nothing saved yet"
            body: "Tap the bookmark on a job to save it for later."
            actionText: "Explore jobs"
            iconText: "★"
            onActionClicked: root.navigate("find")
        }
    }

    // Apply dialog (factored inside this page)
    MwDialog {
        id: applyDialog
        title: "Apply to: " + root.applyJobTitle
        body: "Write a short cover message to the employer."
        confirmText: "Send application"
        cancelText: "Cancel"
        onAccepted: {
            App.applications.apply(root.applyJobId, coverField.text)
            coverField.text = ""
        }
        onRejected: {
            coverField.text = ""
        }

        MwTextArea {
            id: coverField
            Layout.fillWidth: true
            placeholder: "Hello, I'd love to help with this job because…"
        }
    }
}
