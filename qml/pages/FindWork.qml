import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    // Set by the top-bar search; applied to the job list when the page opens.
    property string initialSearch: ""
    Component.onCompleted: if (initialSearch !== "") App.allJobs.searchTerm = initialSearch

    // Dummy tick to force Repeater re-evaluation when filters change.
    property int modelTick: 0
    Connections {
        target: App.allJobs
        function onFilterChanged() { root.modelTick++ }
    }

    MwDialog {
        id: applyDialog
        title: "Apply for this job"
        body: "Introduce yourself and say why you're a fit."
        confirmText: "Send application"
        cancelText: "Cancel"
        property int targetJobId: 0

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            MwTextArea {
                id: coverField
                Layout.fillWidth: true
                labelText: "Cover message"
                placeholder: "Hi there, I'd like to help with your project because…"
            }
        }

        onAccepted: {
            App.applications.apply(applyDialog.targetJobId, coverField.text)
            coverField.text = ""
        }
        onRejected: coverField.text = ""
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingLG
        spacing: Theme.spacingLG


        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Theme.spacingLG

            // Scrolls on its own when the window is too short for every filter;
            // a little narrower near the 1024 px minimum so job cards keep room.
            ScrollView {
                id: filterScroll
                readonly property int panelWidth: root.width < 1000 ? 280 : 320
                Layout.preferredWidth: panelWidth
                Layout.minimumWidth: panelWidth
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                FilterPanel {
                    id: filterPanel
                    width: filterScroll.availableWidth
                    jobsModel: App.allJobs
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumWidth: 0
                Layout.preferredWidth: 0
                spacing: Theme.spacingMD

                Text {
                    textFormat: Text.PlainText
                    id: summary
                    Layout.fillWidth: true
                    text: {
                        root.modelTick
                        const n = App.allJobs.count
                        return n === 0 ? "No results" : n === 1 ? "1 job" : (n + " jobs")
                    }
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                }

                ScrollView {
                    id: jobsScroll
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: availableWidth
                    visible: {
                        root.modelTick
                        return App.allJobs.count > 0
                    }

                    ColumnLayout {
                        width: jobsScroll.availableWidth
                        spacing: Theme.spacingMD

                        Repeater {
                            model: App.allJobs
                            delegate: JobCard {
                                Layout.fillWidth: true
                                jobData: {
                                    root.modelTick
                                    return App.allJobs.get(index)
                                }
                                onClicked: root.navigate("jobDetail:" + jobData.id)
                                onEmployerClicked: root.navigate("user:" + jobData.employerId)
                                onSaveToggled: App.saved.toggle(jobData.id)
                                onApplyRequested: {
                                    applyDialog.targetJobId = jobData.id
                                    applyDialog.open()
                                }
                            }
                        }
                    }
                }

                EmptyState {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    visible: {
                        root.modelTick
                        return App.allJobs.count === 0
                    }
                    title: "No jobs match your filters"
                    body: "Try a broader search or clear some filters to see more jobs."
                    actionText: "Clear filters"
                    onActionClicked: filterPanel.clearAll()
                }
            }
        }
    }
}
