import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    property int jobId: 0
    property var job: ({})

    signal navigate(string page)
    signal back()

    // Re-evaluated whenever `job` is reloaded (on save / application changes).
    readonly property bool saved: { root.job; return !!(root.job && root.job.id) && App.saved.isSaved(root.job.id); }
    readonly property bool isOwnJob: !!(root.job && root.job.employerId) && root.job.employerId === App.session.currentUserId
    // jobById() returns {} for an unknown id and { id, unavailable: true } for a
    // job this person may not see (age limit, blocked employer, hidden by reports).
    readonly property bool loaded: !!(root.job && root.job.id) && !root.job.unavailable
    readonly property bool isOpen: !root.job || !root.job.status || root.job.status === "open"


    ReportDialog { id: reportDialog; objectName: "reportDialog" }

    MwDialog {
        id: blockDialog
        objectName: "blockDialog"
        title: "Block " + (root.job.employerName || "this employer") + "?"
        body: "You won't see their jobs, and neither of you will be able to message the other. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: {
            if (App.safety.block(root.job.employerId)) root.back()
        }
    }

    Connections {
        target: App.safety
        function onReported(kind, id) {
            if (kind === "job" && id === root.job.id) root.back()
        }
    }

    onJobIdChanged: job = App.jobs.jobById(jobId)
    Component.onCompleted: {
        if (jobId > 0 && (!job || !job.id))
            job = App.jobs.jobById(jobId)
    }

    Connections {
        target: App.applications
        function onApplicationsChanged() {
            // Force the apply button's visibility binding to re-evaluate.
            root.job = App.jobs.jobById(root.jobId)
        }
    }
    Connections {
        target: App.saved
        function onChanged() {
            root.job = App.jobs.jobById(root.jobId)
        }
    }

    MwDialog {
        id: applyDialog
        objectName: "applyDialog"
        title: "Apply for this job"
        body: "Send a short cover message to the employer."
        confirmText: "Send application"
        cancelText: "Cancel"

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            MwTextArea {
                id: coverField
                Layout.fillWidth: true
                labelText: "Cover message"
                placeholder: "Introduce yourself and explain why you're a fit."
            }
        }

        onAccepted: {
            App.applications.apply(root.job.id, coverField.text)
            coverField.text = ""
        }
        onRejected: coverField.text = ""
    }

    // Shown instead of the job when it can't be opened.
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spacingLG
        spacing: Theme.spacingLG
        visible: !root.loaded

        RowLayout {
            Layout.fillWidth: true
            SecondaryButton {
                text: "Back"
                icon: "arrow-left"
                onClicked: root.back()
            }
            Item { Layout.fillWidth: true }
        }

        EmptyState {
            objectName: "jobUnavailable"
            Layout.fillWidth: true
            Layout.fillHeight: true
            icon: "ban"
            title: root.job && root.job.unavailable ? "This job isn't available" : "This job no longer exists"
            body: root.job && root.job.unavailable
                  ? "It may have an age limit, be in a category you hid in Settings, come from someone you blocked, or have been hidden after reports."
                  : "The employer may have removed it."
            actionText: "Browse jobs"
            onActionClicked: root.navigate("find")
        }
    }

    ScrollView {
        anchors.fill: parent
        clip: true
        visible: root.loaded

        ColumnLayout {
            width: root.width
            spacing: Theme.spacingLG

            // Back button row
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingLG
                Layout.rightMargin: Theme.spacingLG
                Layout.topMargin: Theme.spacingLG
                SecondaryButton {
                    text: "Back"
                    icon: "arrow-left"
                    onClicked: root.back()
                }
                Item { Layout.fillWidth: true }
            }

            // Hero card
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingLG
                Layout.rightMargin: Theme.spacingLG

                RowLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingLG

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        RowLayout {
                            spacing: Theme.spacingSM
                            Tag { text: root.job.category ? root.job.category : "" ; visible: text.length > 0 }
                            Tag {
                                text: root.job.remote ? "Remote" : "In person"
                                visible: root.loaded
                            }
                            Tag {
                                text: root.job.status === "draft" ? "Draft" : "Closed"
                                visible: root.loaded && !root.isOpen
                            }
                            Tag {
                                text: (root.job.minAge || 15) + "+"
                                visible: (root.job.minAge || 15) > 15
                            }
                            DemoRibbon {
                                visible: root.job.description !== undefined
                                         && typeof root.job.description === "string"
                                         && root.job.description.indexOf("(Demo)") === 0
                            }
                            Item { Layout.fillWidth: true }
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: root.job.title ? root.job.title : ""
                            font.pixelSize: Theme.fontHero
                            font.family: Theme.headingFamily
                            font.bold: true
                            color: Theme.text
                            wrapMode: Text.WordWrap
                        }

                        RowLayout {
                            spacing: Theme.spacingSM
                            Avatar {
                                name: root.job.employerName ? root.job.employerName : "?"
                                color: root.job.employerAvatarColor || Theme.accent
                                size: 40
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.navigate("user:" + root.job.employerId)
                                }
                            }
                            ColumnLayout {
                                spacing: 2
                                Text {
                                    textFormat: Text.PlainText
                                    text: root.job.employerName ? root.job.employerName : ""
                                    color: Theme.text
                                    font.pixelSize: Theme.fontMD
                                    font.bold: true
                                    font.underline: employerNameArea.containsMouse
                                    MouseArea {
                                        id: employerNameArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.navigate("user:" + root.job.employerId)
                                    }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: {
                                        const r = root.job.employerRating ? Number(root.job.employerRating) : 0
                                        return r > 0 ? ("★ " + r.toFixed(1)) : "No ratings yet"
                                    }
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSM
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                    }

                    ColumnLayout {
                        Layout.alignment: Qt.AlignTop
                        Layout.preferredWidth: 220
                        spacing: Theme.spacingSM

                        Badge {
                            text: root.job.paymentDisplay ? root.job.paymentDisplay : ""
                            color: Theme.accent
                        }

                        PrimaryButton {
                            Layout.fillWidth: true
                            readonly property bool applied: { root.job; return App.applications.hasApplied(root.job.id ? root.job.id : 0); }
                            text: applied ? "Already applied" : root.isOpen ? "Apply now" : "Not taking applications"
                            enabled: visible && !applied && root.isOpen
                            visible: {
                                if (!root.loaded) return false
                                if (App.session.currentUserRole === "employer") return false
                                if (root.job.employerId === App.session.currentUserId) return false
                                return true
                            }
                            onClicked: applyDialog.open()
                        }

                        // Saving is for workers; employers have no Saved Jobs page.
                        SecondaryButton {
                            Layout.fillWidth: true
                            visible: root.loaded && App.session.currentUserRole !== "employer"
                            text: root.saved ? "Saved" : "Save"
                            icon: "star"
                            iconFilled: root.saved
                            onClicked: {
                                if (root.job && root.job.id)
                                    App.saved.toggle(root.job.id)
                            }
                        }

                        // The employer's own job: manage it instead.
                        PrimaryButton {
                            Layout.fillWidth: true
                            visible: root.loaded && root.isOwnJob
                            text: "Edit job"
                            icon: "square-pen"
                            onClicked: root.navigate("editJob:" + root.job.id)
                        }
                        SecondaryButton {
                            Layout.fillWidth: true
                            visible: root.loaded && root.isOwnJob
                            text: "See applicants"
                            icon: "users"
                            onClicked: root.navigate("myJobs")
                        }

                        SecondaryButton {
                            Layout.fillWidth: true
                            readonly property string link: { root.job; App.online.syncing; return root.job && root.job.id ? App.online.shareLink("job", root.job.id) : ""; }
                            visible: link.length > 0
                            text: "Copy link to share"
                            icon: "link"
                            onClicked: if (App.online.copyShareLink("job", root.job.id)) toast.show("Link copied. Paste it anywhere to share this job.", "success")
                        }

                        SecondaryButton {
                            Layout.fillWidth: true
                            text: "Message employer"
                            icon: "message-square"
                            visible: !!(root.job && root.job.employerId)
                                     && root.job.employerId !== App.session.currentUserId
                            onClicked: {
                                const cid = App.messaging.openConversation(root.job.employerId, root.job.id)
                                if (cid > 0) root.navigate("messages:" + cid)
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingXS
                            visible: !!(root.job && root.job.id) && !root.isOwnJob
                            spacing: Theme.spacingLG

                            Text {
                                textFormat: Text.PlainText
                                text: "Report job"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.underline: reportHover.hovered
                                HoverHandler { id: reportHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: reportDialog.openFor("job", root.job.id, "this job") }
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: "Block employer"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.underline: blockHover.hovered
                                HoverHandler { id: blockHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: blockDialog.open() }
                            }
                            Item { Layout.fillWidth: true }
                        }
                    }
                }
            }

            // Description
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingLG
                Layout.rightMargin: Theme.spacingLG

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "About this job"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.job.description ? root.job.description : ""
                        color: Theme.text
                        font.pixelSize: Theme.fontMD
                        wrapMode: Text.WordWrap
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.spacingLG
                        Text {
                            textFormat: Text.PlainText
                            text: root.job.location ? ("📍 " + root.job.location) : ""
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            visible: text.length > 0
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: {
                                var d = Labels.durationLabel(root.job.durationKind);
                                if (root.job.duration) d = d ? d + " (" + root.job.duration + ")" : root.job.duration;
                                return d ? "⏱ " + d : "";
                            }
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            visible: text.length > 0
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: Labels.experienceLabel(root.job.experienceLevel)
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            visible: text.length > 0
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: "Age " + (root.job.minAge || 15) + "+"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: root.job.createdAtDisplay ? ("Posted " + root.job.createdAtDisplay) : ""
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            visible: text.length > 0
                        }
                    }
                }
            }

            // Skills
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingLG
                Layout.rightMargin: Theme.spacingLG
                visible: root.job.skills !== undefined && root.job.skills && root.job.skills.length > 0

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Skills"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM
                        Repeater {
                            model: root.job.skills ? root.job.skills : []
                            delegate: Tag { text: modelData }
                        }
                    }
                }
            }

            // Reviews of employer
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingLG
                Layout.rightMargin: Theme.spacingLG
                Layout.bottomMargin: Theme.spacingLG

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Employer reputation"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                    }

                    RowLayout {
                        spacing: Theme.spacingMD
                        property double avg: root.job.employerId ? App.reviews.averageRating(root.job.employerId) : 0

                        Text {
                            textFormat: Text.PlainText
                            text: {
                                const avg = root.job.employerId ? App.reviews.averageRating(root.job.employerId) : 0
                                return avg > 0 ? ("★ " + avg.toFixed(1)) : "—"
                            }
                            color: Theme.text
                            font.pixelSize: Theme.fontXXL
                            font.family: Theme.headingFamily
                            font.bold: true
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: {
                                const avg = root.job.employerId ? App.reviews.averageRating(root.job.employerId) : 0
                                return avg > 0 ? "Rated by past workers" : "No reviews yet"
                            }
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                        }
                        Item { Layout.fillWidth: true }
                    }
                }
            }
        }
    }
}
