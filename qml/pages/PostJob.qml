import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    property string paymentType: "Hourly"

    property string _lastStatus: "open"

    function _doSubmit(statusValue) {
        root._lastStatus = statusValue
        var categoryKey = ""
        if (categoryBox.currentIndex >= 0 && App.categories && App.categories.count > 0) {
            var catRow = App.categories.get(categoryBox.currentIndex)
            if (catRow && catRow.name !== undefined)
                categoryKey = catRow.name
        }

        var skillsList = []
        var rawSkills = skillsField.text.split(",")
        for (var i = 0; i < rawSkills.length; ++i) {
            var s = rawSkills[i].trim()
            if (s.length > 0)
                skillsList.push(s)
        }

        var fields = {
            "title": titleField.text,
            "description": descField.text,
            "category": categoryKey,
            "location": locationBox.currentText,
            "paymentType": root.paymentType.toLowerCase(),
            "payment": parseFloat(paymentField.text),
            "duration": durationField.text,
            "remote": remoteSwitch.checked,
            "skills": skillsList,
            "minAge": [15, 16, 18][ageBox.currentIndex],
            "status": statusValue
        }
        App.jobs.createJob(fields)
    }

    Connections {
        target: App.jobs
        function onJobCreated(jobId) {
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(root._lastStatus === "draft" ? "Draft saved" : "Job published", "success")
            root.navigate("find")
        }
        function onJobFailed(reason) {
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(reason, "danger")
        }
    }

    Item {
        anchors.fill: parent
        visible: App.session.currentUserRole !== "employer"

        EmptyState {
            anchors.centerIn: parent
            title: "Only employers can post jobs"
            body: "Switch to the employer demo account to try posting."
            iconText: "✎"
            actionText: "Switch to employer demo"
            onActionClicked: App.auth.loginAsDemo("employer1")
        }
    }

    Flickable {
        anchors.fill: parent
        visible: App.session.currentUserRole === "employer"
        contentWidth: width
        contentHeight: formColumn.implicitHeight + Theme.spacingXXL * 2
        clip: true

        ColumnLayout {
            id: formColumn
            x: Theme.spacingXL
            y: Theme.spacingXL
            width: parent.width - Theme.spacingXL * 2
            spacing: Theme.spacingLG

            Text {
                textFormat: Text.PlainText
                text: "Post a new job"
                color: Theme.text
                font.pixelSize: Theme.fontXXL
                font.bold: true
            }

            Card {
                Layout.fillWidth: true

                ColumnLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: Theme.spacingLG

                    MwTextField {
                        id: titleField
                        Layout.fillWidth: true
                        labelText: "Title"
                        placeholder: "e.g. Math tutoring for high-school students"
                    }

                    MwTextArea {
                        id: descField
                        Layout.fillWidth: true
                        labelText: "Description"
                        placeholder: "Describe the job, required skills, schedule…"
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingLG

                        MwComboBox {
                            id: categoryBox
                            Layout.fillWidth: true
                            labelText: "Category"
                            model: App.categories
                            textRole: "name"
                        }

                        MwComboBox {
                            id: locationBox
                            Layout.fillWidth: true
                            labelText: "Location"
                            model: ["Praha 1", "Praha 2", "Praha 3", "Praha 4", "Praha 5",
                                    "Praha 6", "Praha 7", "Praha 8", "Praha 9", "Praha 10"]
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM

                        Text {
                            textFormat: Text.PlainText
                            text: "Payment type"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                        }

                        RowLayout {
                            spacing: Theme.spacingSM

                            SecondaryButton {
                                text: (root.paymentType === "Hourly" ? "● " : "○ ") + "Hourly"
                                onClicked: root.paymentType = "Hourly"
                            }

                            SecondaryButton {
                                text: (root.paymentType === "Fixed" ? "● " : "○ ") + "Fixed"
                                onClicked: root.paymentType = "Fixed"
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingLG

                        MwTextField {
                            id: paymentField
                            Layout.fillWidth: true
                            labelText: "Payment (CZK)"
                            placeholder: "e.g. 350"
                            validator: IntValidator { bottom: 1; top: 999999 }
                        }

                        MwTextField {
                            id: durationField
                            Layout.fillWidth: true
                            labelText: "Duration"
                            placeholder: "e.g. 2 h / week, one off"
                        }
                    }

                    MwTextField {
                        id: skillsField
                        Layout.fillWidth: true
                        labelText: "Skills (comma-separated)"
                        placeholder: "e.g. math, patience, czech"
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        MwComboBox {
                            id: ageBox
                            Layout.preferredWidth: 220
                            labelText: "Minimum age"
                            model: ["15+ (anyone)", "16+", "18+ (alcohol, late evenings)"]
                        }

                        MwSwitch {
                            id: remoteSwitch
                            Layout.alignment: Qt.AlignBottom
                            Layout.bottomMargin: Theme.spacingSM
                            text: "Remote"
                        }

                        Item { Layout.fillWidth: true }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        Item { Layout.fillWidth: true }

                        SecondaryButton {
                            text: "Save as draft"
                            onClicked: root._doSubmit("draft")
                        }

                        PrimaryButton {
                            text: "Publish job"
                            onClicked: root._doSubmit("open")
                        }
                    }
                }
            }
        }
    }
}
