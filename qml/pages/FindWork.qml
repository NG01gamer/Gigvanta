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

            FilterPanel {
                id: filterPanel
                Layout.preferredWidth: 320
                Layout.alignment: Qt.AlignTop
                jobsModel: App.allJobs
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Theme.spacingMD

                Text {
                    textFormat: Text.PlainText
                    id: summary
                    Layout.fillWidth: true
                    text: {
                        root.modelTick
                        const n = App.allJobs.count
                        return n === 0 ? "No results" : (n + " opportunities")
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
                    body: "Try broadening your search or clearing filters to see more opportunities."
                    actionText: "Reset filters"
                    onActionClicked: {
                        App.allJobs.searchTerm = ""
                        App.allJobs.category = ""
                        App.allJobs.location = ""
                        App.allJobs.minPayment = 0
                        App.allJobs.remoteOnly = false
                    }
                }
            }
        }
    }
}
