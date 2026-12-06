import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)


    readonly property int _gutter: Theme.gutter(root.width)

    // Cards built: one page, and a page more for each "Show more jobs". A
    // card for every saved job froze the window with a few hundred.
    readonly property int pageSize: 20
    property int shownLimit: pageSize
    function showMore() {
        const first = shownSaved.count;
        root.shownLimit += root.pageSize;
        if (App.input.keyboard && savedRepeater.count > first)
            savedRepeater.itemAt(first).forceActiveFocus(Qt.TabFocusReason);
    }
    FirstRowsModel { id: shownSaved; source: App.savedJobs; limit: root.shownLimit }

    // Unsaving removes the row, and from the keyboard focus would fall on
    // the control now in its place: the next job's star, which a second
    // Space would unsave without asking. Focus goes to the card that took
    // the row's place instead (the last one if the row was last), where
    // Space does nothing and Enter only opens the job.
    function unsave(jobId, index) {
        App.saved.toggle(jobId);
        if (App.input.keyboard && App.savedJobs.count > 0)
            Qt.callLater(root._focusCard, index);
    }
    function _focusCard(index) {
        const card = savedRepeater.itemAt(Math.min(index, savedRepeater.count - 1));
        if (card && card.visible) card.forceActiveFocus(Qt.TabFocusReason);
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: root._gutter
        anchors.rightMargin: Math.max(root._gutter - Theme.spacingMD, Theme.spacingSM)
        anchors.topMargin: Theme.spacingXL + Theme.spacingSM
        spacing: 0

        ColumnLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: Theme.contentMaxWidth
            Layout.rightMargin: Theme.spacingMD
            spacing: 0
            visible: App.savedJobs.count > 0

            // The count as a figure, then one muted hint; the page title
            // lives in the TopBar.
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingSM

                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignBaseline
                    text: String(App.savedJobs.count)
                    color: Theme.text
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontXXL
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontXXL)
                    Accessible.role: Accessible.Heading
                    Accessible.name: App.savedJobs.count === 1 ? "1 saved job" : App.savedJobs.count + " saved jobs"
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignBaseline
                    Layout.fillWidth: true
                    text: App.savedJobs.count === 1 ? "saved job" : "saved jobs"
                    color: Theme.textMuted
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontXL
                    font.weight: Font.Medium
                    font.letterSpacing: Theme.tracking(Theme.fontXL)
                    elide: Text.ElideRight
                    Accessible.ignored: true
                }
            }
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXS
                text: "Click a star again to remove a job from this list."
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                wrapMode: Text.Wrap
            }
            Divider { Layout.topMargin: Theme.spacingLG }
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
                    id: savedRepeater
                    model: shownSaved
                    delegate: JobCard {
                        Layout.fillWidth: true
                        showDescription: width >= 640 && root.width >= 900
                        jobData: App.savedJobs.get(index)
                        onClicked: root.navigate("jobDetail:" + jobData.id)
                        onEmployerClicked: root.navigate("user:" + jobData.employerId)
                        onSaveToggled: root.unsave(jobData.id, index)
                        onApplyRequested: {
                            applyDialog.openFor(jobData.id, jobData.title)
                        }
                    }
                }

                // How many are listed, and one more page of them.
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingXL
                    spacing: Theme.spacingMD
                    visible: shownSaved.count < App.savedJobs.count

                    Text {
                        textFormat: Text.PlainText
                        text: "Showing " + shownSaved.count + " of " + App.savedJobs.count + " saved jobs"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                    }
                    SecondaryButton {
                        objectName: "showMoreSaved"
                        text: "Show more jobs"
                        onClicked: root.showMore()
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
    ApplyDialog { id: applyDialog }
}
