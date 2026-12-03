import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    property int activeTab: 0  // 0 = Overview, 1 = Reviews, 2 = Jobs (employer)
    readonly property bool isEmployer: App.session.currentUserRole === "employer"
    readonly property bool isWorker:   App.session.currentUserRole === "worker"

    // Loaded from the database; reloaded after edits and account switches.
    property var profile: ({})
    function reload() { profile = App.auth.profile(); }
    Component.onCompleted: reload()
    Connections {
        target: App.auth
        function onProfileUpdated() { root.reload(); }
    }
    Connections {
        target: App.session
        function onChanged() { root.reload(); }
    }

    readonly property string bio: profile.bio || ""
    readonly property string skills: profile.skills || ""
    readonly property string location: profile.location || ""
    readonly property string phone: profile.phone || ""
    readonly property string experience: profile.experience || ""

    function _avg() {
        try {
            return App.reviews.averageRating(App.session.currentUserId);
        } catch (e) {
            return 0;
        }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: outer.implicitHeight + Theme.spacingXL * 2
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: outer
            x: Theme.spacingXL
            y: Theme.spacingXL
            width: flick.width - Theme.spacingXL * 2
            spacing: Theme.spacingLG

            // ----- HERO CARD -----
            Card {
                Layout.fillWidth: true

                RowLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingLG

                    Avatar {
                        name: App.session.currentUserName
                        size: 72
                        color: Theme.accent
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingXS

                        Text {
                            textFormat: Text.PlainText
                            text: App.session.currentUserName || "Guest"
                            color: Theme.text
                            font.pixelSize: Theme.fontXXL
                            font.bold: true
                            font.family: Qt.application.font.family
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }

                        RowLayout {
                            spacing: Theme.spacingSM

                            Badge {
                                text: root.isEmployer ? "Employer" : "Worker"
                                color: root.isEmployer ? Theme.warning : Theme.accent
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: root.profile.memberSince ? "Member since " + root.profile.memberSince : "Member of MicroWork"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Qt.application.font.family
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: App.session.currentUserEmail
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Qt.application.font.family
                        }
                    }

                    RowLayout {
                        spacing: Theme.spacingSM
                        Layout.alignment: Qt.AlignTop

                        SecondaryButton {
                            text: "Edit profile"
                            onClicked: editDialog.openWithCurrent()
                        }

                        SecondaryButton {
                            text: "Logout"
                            onClicked: App.auth.logout()
                        }
                    }
                }
            }

            // ----- TAB STRIP -----
            Row {
                spacing: Theme.spacingSM
                Repeater {
                    model: root.isEmployer
                           ? [{ key: 0, label: "Overview" }, { key: 1, label: "Reviews" }, { key: 2, label: "Posted jobs" }]
                           : [{ key: 0, label: "Overview" }, { key: 1, label: "Reviews" }]
                    delegate: Tag {
                        required property var modelData
                        text: modelData.label
                        interactive: true
                        selected: root.activeTab === modelData.key
                        onClicked: root.activeTab = modelData.key
                    }
                }
            }

            // ----- OVERVIEW TAB -----
            Card {
                Layout.fillWidth: true
                visible: root.activeTab === 0

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "About"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: root.bio.length > 0 ? root.bio
                              : (root.isEmployer ? "Add a short description so workers know who you are."
                                                 : "Add a short bio so employers know what you're good at.")
                        font.italic: root.bio.length === 0
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: "Skills"
                        color: Theme.text
                        font.pixelSize: Theme.fontMD
                        font.bold: true
                        font.family: Qt.application.font.family
                        Layout.topMargin: Theme.spacingSM
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        Repeater {
                            model: root.skills.length > 0 ? root.skills.split(",") : ["No skills added yet"]
                            delegate: Tag {
                                text: (modelData + "").trim()
                            }
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        visible: root.isWorker || root.experience.length > 0
                        text: "Experience"
                        color: Theme.text
                        font.pixelSize: Theme.fontMD
                        font.bold: true
                        font.family: Qt.application.font.family
                        Layout.topMargin: Theme.spacingSM
                    }

                    Text {
                        textFormat: Text.PlainText
                        visible: root.isWorker || root.experience.length > 0
                        text: root.experience.length > 0 ? root.experience
                              : "Add past jobs, volunteering or anything else you've done."
                        font.italic: root.experience.length === 0
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingSM
                        spacing: Theme.spacingXL

                        ColumnLayout {
                            spacing: Theme.spacingXS
                            Text {
                                textFormat: Text.PlainText
                                text: "Location"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: root.location || "Not set"
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                        }

                        ColumnLayout {
                            spacing: Theme.spacingXS
                            Text {
                                textFormat: Text.PlainText
                                text: "Phone"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: root.phone || "Not set"
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                        }

                        ColumnLayout {
                            spacing: Theme.spacingXS
                            Text {
                                textFormat: Text.PlainText
                                text: "Average rating"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontXS
                                font.family: Qt.application.font.family
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: {
                                    var avg = root._avg();
                                    var count = aggregateCounter.count;
                                    if (!avg || avg <= 0) return "No ratings yet";
                                    return "★ " + avg.toFixed(1) + " (" + count + " review" + (count === 1 ? "" : "s") + ")";
                                }
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.family: Qt.application.font.family
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }
                }
            }

            // Tiny silent model used only to count reviews for the header line.
            ReviewsListModel {
                id: reviewsAggregate
                targetUserId: App.session.currentUserId
            }
            Repeater {
                id: aggregateCounter
                model: reviewsAggregate
                delegate: Item {}
                visible: false
            }

            // ----- REVIEWS TAB -----
            Card {
                Layout.fillWidth: true
                Layout.minimumHeight: 240
                visible: root.activeTab === 1

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        text: "Reviews received"
                        color: Theme.text
                        font.pixelSize: Theme.fontLG
                        font.bold: true
                        font.family: Qt.application.font.family
                    }

                    ReviewsListModel {
                        id: reviewsModel
                        targetUserId: App.session.currentUserId
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        Layout.minimumHeight: 180
                        visible: reviewsRepeater.count === 0
                        title: "No reviews yet"
                        body: root.isWorker
                            ? "Finish a job to receive your first rating from an employer."
                            : "Reviews from workers you have hired will appear here."
                        iconText: "★"
                    }

                    Repeater {
                        id: reviewsRepeater
                        model: reviewsModel
                        delegate: Item {
                            width: parent ? parent.width : 0
                            implicitHeight: row.implicitHeight + Theme.spacingMD * 2

                            Rectangle {
                                anchors.fill: parent
                                color: "transparent"
                                border.color: Theme.border
                                border.width: 1
                                radius: Theme.radiusMD
                            }

                            RowLayout {
                                id: row
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: Theme.spacingMD
                                anchors.rightMargin: Theme.spacingMD
                                spacing: Theme.spacingMD

                                Avatar {
                                    name: model.reviewerName || "?"
                                    size: 40
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingXS

                                    RowLayout {
                                        spacing: Theme.spacingSM
                                        Text {
                                            textFormat: Text.PlainText
                                            text: model.reviewerName || "Anonymous"
                                            color: Theme.text
                                            font.pixelSize: Theme.fontMD
                                            font.bold: true
                                            font.family: Qt.application.font.family
                                        }
                                        Text {
                                            textFormat: Text.PlainText
                                            text: "★ " + (model.rating || 0)
                                            color: Theme.warning
                                            font.pixelSize: Theme.fontSM
                                            font.family: Qt.application.font.family
                                        }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            textFormat: Text.PlainText
                                            text: model.createdAtDisplay || ""
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontXS
                                            font.family: Qt.application.font.family
                                        }
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: model.comment || ""
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSM
                                        font.family: Qt.application.font.family
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        visible: (model.jobTitle || "").length > 0
                                        text: "Job: " + (model.jobTitle || "")
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontXS
                                        font.family: Qt.application.font.family
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ----- POSTED JOBS TAB (employer) -----
            Card {
                Layout.fillWidth: true
                Layout.minimumHeight: 240
                visible: root.activeTab === 2 && root.isEmployer

                ColumnLayout {
                    width: parent ? parent.width : 0
                    spacing: Theme.spacingMD

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "Jobs you have posted"
                            color: Theme.text
                            font.pixelSize: Theme.fontLG
                            font.bold: true
                            font.family: Qt.application.font.family
                        }
                        SecondaryButton {
                            visible: postedRepeater.count > 0
                            text: "Manage in My jobs"
                            onClicked: root.navigate("myJobs")
                        }
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        Layout.minimumHeight: 180
                        visible: postedRepeater.count === 0
                        title: "No posted jobs"
                        body: "Post your first job and it will show up here."
                        iconText: "✎"
                        actionText: "Post a job"
                        onActionClicked: root.navigate("post")
                    }

                    Repeater {
                        id: postedRepeater
                        model: App.myPostedJobs
                        delegate: Item {
                            width: parent ? parent.width : 0
                            implicitHeight: 72

                            Rectangle {
                                anchors.fill: parent
                                color: postedMouse.containsMouse ? Theme.surfaceAlt : "transparent"
                                border.color: Theme.border
                                border.width: 1
                                radius: Theme.radiusMD
                            }

                            MouseArea {
                                id: postedMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.navigate("jobDetail:" + model.id)
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingMD
                                anchors.rightMargin: Theme.spacingMD
                                spacing: Theme.spacingMD

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        textFormat: Text.PlainText
                                        text: model.title || ""
                                        color: Theme.text
                                        font.pixelSize: Theme.fontMD
                                        font.bold: true
                                        font.family: Qt.application.font.family
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: (model.category || "") + " · " + (model.location || "")
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontXS
                                        font.family: Qt.application.font.family
                                    }
                                }

                                Badge {
                                    visible: model.status === "draft" || model.status === "closed"
                                    text: model.status === "draft" ? "Draft" : "Closed"
                                    color: Theme.textMuted
                                }

                                Badge {
                                    text: model.paymentDisplay || ""
                                    color: Theme.accent
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    text: model.createdAtDisplay || ""
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontXS
                                    font.family: Qt.application.font.family
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ----- EDIT PROFILE DIALOG -----
    MwDialog {
        id: editDialog
        objectName: "editDialog"
        title: "Edit profile"
        body: root.isEmployer ? "Shown to workers who view your jobs and messages."
                              : "Shown to employers when you apply."
        confirmText: "Save"
        confirmEnabled: nameField.text.trim().length >= 2

        function openWithCurrent() {
            nameField.text = root.profile.fullName || App.session.currentUserName;
            bioField.text = root.bio;
            skillsField.text = root.skills.split(",").join(", ");
            locationField.text = root.location;
            phoneField.text = root.phone;
            experienceField.text = root.experience;
            open();
        }

        onAccepted: App.auth.updateProfile({
            "fullName": nameField.text,
            "bio": bioField.text,
            "skills": skillsField.text,
            "location": locationField.text,
            "phone": phoneField.text,
            "experience": experienceField.text
        })

        MwTextField {
            id: nameField
            Layout.fillWidth: true
            labelText: root.isEmployer ? "Name or organisation" : "Full name"
        }
        MwTextArea {
            id: bioField
            Layout.fillWidth: true
            labelText: "Bio"
            placeholder: root.isEmployer ? "What you do and what kind of help you hire for"
                                         : "What you're studying, what you enjoy, when you're free"
        }
        MwTextField {
            id: skillsField
            Layout.fillWidth: true
            labelText: "Skills (comma-separated)"
            placeholder: "maths, english, dog walking"
        }
        MwTextArea {
            id: experienceField
            Layout.fillWidth: true
            minLines: 2
            maxLines: 5
            labelText: "Experience"
            placeholder: root.isEmployer ? "Anything workers should know about past jobs with you"
                                         : "Past jobs, volunteering, school projects…"
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            MwTextField {
                id: locationField
                Layout.fillWidth: true
                labelText: "Location"
                placeholder: "Praha 2"
            }
            MwTextField {
                id: phoneField
                Layout.fillWidth: true
                labelText: "Phone"
                placeholder: "+420 777 123 456"
            }
        }
    }
}
