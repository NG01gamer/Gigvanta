import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    property int applyJobId: 0
    property string applyJobTitle: ""

    readonly property int _gutter: Theme.gutter(root.width)

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: root._gutter
        anchors.rightMargin: Math.max(root._gutter - Theme.spacingMD, Theme.spacingSM)
        anchors.topMargin: Theme.spacingXL
        spacing: 0

        ColumnLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: Theme.contentMaxWidth
            Layout.rightMargin: Theme.spacingMD
            spacing: 2
            visible: App.savedJobs.count > 0

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: App.savedJobs.count + (App.savedJobs.count === 1 ? " saved job" : " saved jobs")
                color: Theme.text
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontXXL
                font.weight: Font.Bold
                font.letterSpacing: Theme.tracking(Theme.fontXXL)
                Accessible.role: Accessible.Heading
            }
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: "Jobs you starred. Click the star on a row again to remove it."
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                wrapMode: Text.WordWrap
            }
            Divider { Layout.topMargin: Theme.spacingMD }
        }

        ScrollView {
            id: savedScroll
            Layout.leftMargin: -Theme.spacingSM
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.maximumWidth: Theme.contentMaxWidth + Theme.spacingMD
            visible: App.savedJobs.count > 0
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            ColumnLayout {
                id: savedColumn
                // Room on the left for the row hover tint, on the right for the scrollbar.
                x: Theme.spacingSM
                width: savedScroll.availableWidth - Theme.spacingSM - Theme.spacingMD
                spacing: 0

                Repeater {
                    model: App.savedJobs
                    delegate: JobCard {
                        Layout.fillWidth: true
                        showDescription: width >= 640 && root.width >= 900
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
                Item { Layout.preferredHeight: Theme.spacingXXL }
            }
        }

        EmptyState {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            visible: App.savedJobs.count === 0
            icon: "star"
            title: "Nothing saved yet"
            body: "Click the star on a job to keep it here for later."
            actionText: "Find work"
            actionStyle: "text"
            onActionClicked: root.navigate("find")
        }
        Item {
            Layout.fillHeight: true
            visible: App.savedJobs.count === 0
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
            labelText: "Cover message"
            placeholder: "Hello, I'd love to help with this job because…"
        }
    }
}
