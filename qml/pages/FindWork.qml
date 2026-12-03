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

    readonly property int _gutter: Theme.gutter(root.width)

    // Active filters as one plain line beside the result count.
    function _filterSummary() {
        root.modelTick
        const m = App.allJobs
        var parts = []
        if (m.searchTerm !== "") parts.push("\u201C" + m.searchTerm + "\u201D")
        if (m.category !== "") parts.push(m.category)
        if (m.location !== "") parts.push(m.location)
        if (m.remoteOnly) parts.push("Remote only")
        if (m.durationKind !== "") parts.push(Labels.durationLabel(m.durationKind))
        if (m.experienceLevel !== "") parts.push(Labels.experienceLabel(m.experienceLevel))
        if (m.paymentType !== "") {
            var pay = m.paymentType === "fixed" ? "Fixed price" : "Hourly rate"
            if (m.minPayment > 0)
                pay += " from " + Math.round(m.minPayment) + (m.paymentType === "fixed" ? " Kč" : " Kč/h")
            parts.push(pay)
        }
        return parts.length ? parts.join(" · ") : "All open jobs, newest first"
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: root._gutter
        anchors.rightMargin: Math.max(root._gutter - Theme.spacingMD, Theme.spacingSM)
        anchors.topMargin: Theme.spacingXL
        spacing: 0

        // Scrolls on its own when the window is too short for every filter.
        ScrollView {
            id: filterScroll
            Layout.preferredWidth: 248 + Theme.spacingMD
            Layout.minimumWidth: 248 + Theme.spacingMD
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            FilterPanel {
                id: filterPanel
                width: 248
                jobsModel: App.allJobs
            }
        }

        Divider {
            vertical: true
            Layout.leftMargin: Theme.spacingMD
            Layout.rightMargin: root.width >= 1100 ? Theme.spacingXXL : Theme.spacingXL
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumWidth: 0
            Layout.preferredWidth: 0
            Layout.maximumWidth: Theme.contentMaxWidth - 248
            spacing: 0

            // Results header: the count, with the active filters on the right.
            // The page title itself lives in the TopBar.
            ColumnLayout {
                id: summary
                Layout.fillWidth: true
                Layout.rightMargin: Theme.spacingMD
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingLG

                    Text {
                        textFormat: Text.PlainText
                        text: {
                            root.modelTick
                            const n = App.allJobs.count
                            return n === 0 ? "No jobs" : n === 1 ? "1 job" : (n + " jobs")
                        }
                        color: Theme.text
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontLG
                        font.weight: Font.DemiBold
                        Accessible.role: Accessible.Heading
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignRight
                        text: root._filterSummary()
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        elide: Text.ElideRight
                    }
                }
                Divider { Layout.topMargin: Theme.spacingMD }
            }

            ScrollView {
                id: jobsScroll
                Layout.leftMargin: -Theme.spacingSM
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                visible: {
                    root.modelTick
                    return App.allJobs.count > 0
                }

                ColumnLayout {
                    // Room on the left for the row hover tint, on the right for the scrollbar.
                    x: Theme.spacingSM
                    width: jobsScroll.availableWidth - Theme.spacingSM - Theme.spacingMD
                    spacing: 0

                    Repeater {
                        model: App.allJobs
                        delegate: JobCard {
                            Layout.fillWidth: true
                            showDescription: width >= 640 && root.width >= 900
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
                    Item { Layout.preferredHeight: Theme.spacingXXL }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                Layout.alignment: Qt.AlignTop
                visible: {
                    root.modelTick
                    return App.allJobs.count === 0
                }
                icon: "search"
                title: "No jobs match these filters"
                body: "Remove a filter or search for a shorter word."
                actionText: "Reset filters"
                actionStyle: "text"
                onActionClicked: filterPanel.clearAll()
            }
            Item {
                Layout.fillHeight: true
                visible: !jobsScroll.visible
            }
        }
    }
}
