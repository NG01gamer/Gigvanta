import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root

    signal navigate(string page)

    // Set by the "editJob:<id>" route: the form then edits that job instead
    // of creating a new one.
    property int editJobId: 0
    readonly property bool editing: editJobId > 0
    // The job being edited (jobById), or {} when posting a new one.
    property var job: ({})
    // True when editing a job that doesn't exist or isn't the user's.
    readonly property bool cannotEdit: editing && (!job.id || job.unavailable
                                                   || job.employerId !== App.session.currentUserId)

    property string paymentType: "Hourly"

    property string _lastStatus: "open"
    property bool _saving: false
    property bool _failed: false

    readonly property var locations: {
        var list = ["Praha 1", "Praha 2", "Praha 3", "Praha 4", "Praha 5",
                    "Praha 6", "Praha 7", "Praha 8", "Praha 9", "Praha 10"];
        if (job.location && list.indexOf(job.location) < 0) list.push(job.location);
        return list;
    }
    readonly property var durationKinds: ["hours", "day", "days", "ongoing"]
    readonly property var durationLabels: ["A few hours", "One day", "Several days", "Ongoing"]
    readonly property var experienceLevels: ["none", "some", "experienced"]
    readonly property var experienceLabels: ["No experience needed", "Some experience", "Experienced"]
    readonly property var minAges: [15, 16, 18]

    Component.onCompleted: {
        if (!editing) return;
        job = App.jobs.jobById(editJobId);
        if (cannotEdit) return;
        titleField.text = job.title || "";
        descField.text = job.description || "";
        for (var i = 0; i < App.categories.count; ++i) {
            var row = App.categories.get(i);
            if (row && row.name === job.category) { categoryBox.currentIndex = i; break; }
        }
        locationBox.currentIndex = Math.max(0, locations.indexOf(job.location));
        paymentType = job.paymentType === "fixed" ? "Fixed" : "Hourly";
        paymentField.text = job.payment ? String(Math.round(job.payment)) : "";
        durationField.text = job.duration || "";
        durationKindBox.currentIndex = Math.max(0, durationKinds.indexOf(job.durationKind));
        experienceBox.currentIndex = Math.max(0, experienceLevels.indexOf(job.experienceLevel));
        skillsField.text = (job.skills || []).join(", ");
        var age = job.minAge || 15;
        ageBox.currentIndex = age >= 18 ? 2 : (age >= 16 ? 1 : 0);
        remoteSwitch.checked = !!job.remote;
    }

    function _fields() {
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

        return {
            "title": titleField.text,
            "description": descField.text,
            "category": categoryKey,
            "location": locationBox.currentText,
            "paymentType": root.paymentType.toLowerCase(),
            "payment": parseFloat(paymentField.text),
            "duration": durationField.text,
            "durationKind": root.durationKinds[Math.max(0, durationKindBox.currentIndex)],
            "experienceLevel": root.experienceLevels[Math.max(0, experienceBox.currentIndex)],
            "remote": remoteSwitch.checked,
            "skills": skillsList,
            "minAge": root.minAges[Math.max(0, ageBox.currentIndex)]
        }
    }

    function _doSubmit(statusValue) {
        root._lastStatus = statusValue
        var fields = root._fields()
        fields.status = statusValue
        App.jobs.createJob(fields)
    }

    // Saves the edited job; statusValue "" keeps its current status.
    function _saveEdit(statusValue) {
        var fields = root._fields()
        if (statusValue.length > 0) fields.status = statusValue
        root._failed = false
        root._saving = true
        App.jobs.updateJob(root.editJobId, fields)   // jobFailed fires synchronously
        root._saving = false
        if (root._failed) return
        if (typeof toast !== "undefined" && toast !== null)
            toast.show(statusValue === "open" && root.job.status === "draft" ? "Job published"
                                                                            : "Changes saved", "success")
        root.navigate("myJobs")
    }

    Connections {
        target: App.jobs
        function onJobCreated(jobId) {
            if (root.editing) return
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(root._lastStatus === "draft" ? "Draft saved. You can publish it from My jobs."
                                                        : "Job published", "success")
            root.navigate("myJobs")
        }
        function onJobFailed(reason) {
            root._failed = true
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

    Item {
        anchors.fill: parent
        visible: App.session.currentUserRole === "employer" && root.cannotEdit

        EmptyState {
            anchors.centerIn: parent
            title: "This job can't be edited"
            body: "It may have been deleted, or it belongs to someone else."
            iconText: "✎"
            actionText: "Back to my jobs"
            onActionClicked: root.navigate("myJobs")
        }
    }

    Flickable {
        anchors.fill: parent
        visible: App.session.currentUserRole === "employer" && !root.cannotEdit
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
                text: root.editing ? "Edit job" : "Post a new job"
                color: Theme.text
                font.pixelSize: Theme.fontXXL
                font.family: Theme.headingFamily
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
                            labelText: "Schedule details"
                            placeholder: "e.g. 2 h / week, Saturday morning"
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingLG

                        MwComboBox {
                            id: durationKindBox
                            Layout.fillWidth: true
                            labelText: "How long is the job?"
                            model: root.durationLabels
                        }

                        MwComboBox {
                            id: experienceBox
                            Layout.fillWidth: true
                            labelText: "Experience level"
                            model: root.experienceLabels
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
                            visible: !root.editing
                            text: "Save as draft"
                            onClicked: root._doSubmit("draft")
                        }

                        PrimaryButton {
                            visible: !root.editing
                            text: "Publish job"
                            onClicked: root._doSubmit("open")
                        }

                        SecondaryButton {
                            visible: root.editing
                            text: "Cancel"
                            onClicked: root.navigate("myJobs")
                        }

                        SecondaryButton {
                            visible: root.editing && root.job.status === "draft"
                            text: "Save draft"
                            onClicked: root._saveEdit("")
                        }

                        PrimaryButton {
                            visible: root.editing
                            text: root.job.status === "draft" ? "Publish job" : "Save changes"
                            onClicked: root._saveEdit(root.job.status === "draft" ? "open" : "")
                        }
                    }
                }
            }
        }
    }
}
