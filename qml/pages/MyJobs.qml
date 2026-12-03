import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Employer: every job they posted, grouped Open / Drafts / Closed, with
// edit / publish / close / reopen / delete and each job's applicants with
// the workflow actions (accept, start, confirm completion, review).
Item {
    id: root

    signal navigate(string page)

    readonly property bool isEmployer: App.session.currentUserRole === "employer"

    // Applicant lists the user opened or closed: { jobId: bool }. Jobs not in
    // here start open while someone is waiting on the employer (pending,
    // accepted or in progress).
    property var expanded: ({})
    function toggle(jobId, current) {
        var e = Object.assign({}, expanded);
        e[jobId] = !current;
        expanded = e;
    }

    // Status changes keep the row count, so counts also follow these ticks.
    property int _jobsTick: 0
    property int _appsTick: 0
    Connections {
        target: App.jobs
        function onJobsChanged() { root._jobsTick++; }
        function onJobFailed(reason) {
            if (typeof toast !== "undefined" && toast !== null) toast.show(reason, "danger");
        }
    }
    Connections {
        target: App.applications
        function onApplicationsChanged() { root._appsTick++; }
    }

    function jobCount(status) {
        root._jobsTick; App.myPostedJobs.count;
        var n = 0;
        for (var i = 0; i < App.myPostedJobs.count; ++i)
            if (App.myPostedJobs.get(i).status === status) n++;
        return n;
    }
    function applicantCount(jobId) {
        root._appsTick; App.receivedApps.count;
        var n = 0;
        for (var i = 0; i < App.receivedApps.count; ++i)
            if (App.receivedApps.get(i).jobId === jobId) n++;
        return n;
    }
    // Applications for jobId whose status is one of `statuses`.
    function countWith(jobId, statuses) {
        root._appsTick; App.receivedApps.count;
        var n = 0;
        for (var i = 0; i < App.receivedApps.count; ++i) {
            var a = App.receivedApps.get(i);
            if (a.jobId === jobId && statuses.indexOf(a.status) >= 0) n++;
        }
        return n;
    }

    // True when a finished job still waits for the employer's review.
    property int _reviewTick: 0
    Connections {
        target: App.reviews
        function onChanged() { root._reviewTick++; }
    }
    function reviewPending(jobId) {
        root._reviewTick; root._appsTick; App.receivedApps.count;
        for (var i = 0; i < App.receivedApps.count; ++i) {
            var a = App.receivedApps.get(i);
            if (a.jobId === jobId && a.status === "completed" && App.reviews.canReview(a.workerId, jobId))
                return true;
        }
        return false;
    }

    function setStatus(jobId, status, message) {
        if (App.jobs.setJobStatus(jobId, status)
                && typeof toast !== "undefined" && toast !== null)
            toast.show(message, "success");
    }

    readonly property var durationLabels: ({ "hours": "A few hours", "day": "One day",
                                             "days": "Several days", "ongoing": "Ongoing" })
    function statusLabel(s) {
        return { "pending": "Pending", "accepted": "Accepted", "in_progress": "In progress",
                 "completed": "Completed", "rejected": "Rejected", "withdrawn": "Withdrawn" }[s] || s;
    }
    function statusColor(s) {
        return s === "pending" ? Theme.warning
             : s === "accepted" || s === "in_progress" ? Theme.accent
             : s === "completed" ? Theme.success
             : s === "rejected" ? Theme.danger
             : Theme.textMuted;
    }

    readonly property var groups: [
        { status: "open",   title: "Open",   hint: "Visible to workers and taking applications." },
        { status: "draft",  title: "Drafts", hint: "Only you can see these until you publish them." },
        { status: "closed", title: "Closed", hint: "Hidden from Find Work. Reopen a job to take new applications." }
    ]

    // ---------- Not an employer ----------
    EmptyState {
        anchors.centerIn: parent
        visible: !root.isEmployer
        title: "My jobs is for employers"
        body: "Switch to the employer demo account to manage posted jobs."
        iconText: "☰"
        actionText: "Switch to employer demo"
        onActionClicked: App.auth.loginAsDemo("employer1")
    }

    Flickable {
        id: flick
        anchors.fill: parent
        visible: root.isEmployer
        contentWidth: width
        contentHeight: column.implicitHeight + Theme.spacingXL * 2
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: column
            x: Theme.spacingXL
            y: Theme.spacingXL
            width: flick.width - Theme.spacingXL * 2
            spacing: Theme.spacingLG

            // ----- Header -----
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingMD

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS
                    Text {
                        textFormat: Text.PlainText
                        text: "My jobs"
                        color: Theme.text
                        font.pixelSize: Theme.fontXXL
                        font.bold: true
                        font.family: Qt.application.font.family
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "Edit your jobs, see who applied and move each job from accepted to done."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        wrapMode: Text.WordWrap
                    }
                }

                PrimaryButton {
                    text: "Post a job"
                    iconText: "✎"
                    onClicked: root.navigate("post")
                }
            }

            EmptyState {
                Layout.fillWidth: true
                visible: App.myPostedJobs.count === 0
                title: "You haven't posted any jobs yet"
                body: "Post a job and the applications will show up here."
                iconText: "✎"
                actionText: "Post a job"
                onActionClicked: root.navigate("post")
            }

            // ----- Groups -----
            Repeater {
                model: root.groups

                delegate: ColumnLayout {
                    id: group
                    required property var modelData
                    readonly property int count: root.jobCount(modelData.status)

                    Layout.fillWidth: true
                    visible: count > 0
                    spacing: Theme.spacingSM

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingSM
                        spacing: Theme.spacingSM
                        Text {
                            textFormat: Text.PlainText
                            text: group.modelData.title + " (" + group.count + ")"
                            color: Theme.text
                            font.pixelSize: Theme.fontLG
                            font.bold: true
                            font.family: Qt.application.font.family
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: group.modelData.hint
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Qt.application.font.family
                            elide: Text.ElideRight
                        }
                    }

                    Repeater {
                        model: App.myPostedJobs

                        delegate: Card {
                            id: jobCard
                            // Roles copied to plain names (a delegate can't have a property called "id").
                            readonly property int jobId: model.id
                            readonly property string title: model.title
                            readonly property string category: model.category
                            readonly property string location: model.location
                            readonly property string paymentDisplay: model.paymentDisplay
                            readonly property string durationKind: model.durationKind
                            readonly property string createdAtDisplay: model.createdAtDisplay
                            readonly property string status: model.status
                            readonly property bool remote: model.remote

                            readonly property int applicants: root.applicantCount(jobId)
                            readonly property int pending: root.countWith(jobId, ["pending"])
                            readonly property bool hasWork: root.countWith(jobId, ["in_progress", "completed"]) > 0
                            readonly property bool isExpanded: root.expanded[jobId] !== undefined
                                ? root.expanded[jobId]
                                : (root.countWith(jobId, ["pending", "accepted", "in_progress"]) > 0
                                   || root.reviewPending(jobId))

                            Layout.fillWidth: true
                            visible: status === group.modelData.status

                            ColumnLayout {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: Theme.spacingMD

                                // Title row
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM

                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        text: jobCard.title
                                        color: titleMouse.containsMouse ? Theme.accent : Theme.text
                                        font.pixelSize: Theme.fontLG
                                        font.bold: true
                                        font.family: Qt.application.font.family
                                        elide: Text.ElideRight
                                        MouseArea {
                                            id: titleMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.navigate("jobDetail:" + jobCard.jobId)
                                        }
                                    }

                                    Badge {
                                        visible: jobCard.pending > 0
                                        text: jobCard.pending + " new"
                                        color: Theme.warning
                                    }
                                    Badge {
                                        text: jobCard.paymentDisplay
                                        color: Theme.accent
                                    }
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    Layout.fillWidth: true
                                    text: [jobCard.category,
                                           jobCard.remote ? "Remote" : jobCard.location,
                                           root.durationLabels[jobCard.durationKind] || "",
                                           "Posted " + jobCard.createdAtDisplay]
                                          .filter(function(s) { return s.length > 0; }).join(" · ")
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSM
                                    font.family: Qt.application.font.family
                                    elide: Text.ElideRight
                                }

                                // Actions
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM

                                    Text {
                                        textFormat: Text.PlainText
                                        visible: jobCard.applicants === 0
                                        text: jobCard.status === "draft"
                                              ? "Publish this job to start receiving applications."
                                              : "No applicants yet"
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSM
                                        font.family: Qt.application.font.family
                                    }

                                    SecondaryButton {
                                        visible: jobCard.applicants > 0
                                        text: (jobCard.isExpanded ? "▾ " : "▸ ")
                                              + (jobCard.applicants === 1 ? "1 applicant"
                                                                          : jobCard.applicants + " applicants")
                                        onClicked: root.toggle(jobCard.jobId, jobCard.isExpanded)
                                    }

                                    Item { Layout.fillWidth: true }

                                    SecondaryButton {
                                        text: "Edit"
                                        onClicked: root.navigate("editJob:" + jobCard.jobId)
                                    }
                                    SecondaryButton {
                                        visible: jobCard.status === "open"
                                        text: "Close"
                                        onClicked: root.setStatus(jobCard.jobId, "closed",
                                                                  "Job closed. It no longer takes applications.")
                                    }
                                    SecondaryButton {
                                        visible: jobCard.status === "closed"
                                        text: "Reopen"
                                        onClicked: root.setStatus(jobCard.jobId, "open", "Job reopened")
                                    }
                                    PrimaryButton {
                                        visible: jobCard.status === "draft"
                                        text: "Publish"
                                        onClicked: root.setStatus(jobCard.jobId, "open", "Job published")
                                    }
                                    // Jobs with work under way or done keep their reviews, so
                                    // they can only be closed, not deleted.
                                    SecondaryButton {
                                        visible: !jobCard.hasWork
                                        text: "Delete"
                                        onClicked: deleteDialog.openFor(jobCard.jobId, jobCard.title, jobCard.applicants)
                                    }
                                }

                                // Applicants
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    visible: jobCard.isExpanded && jobCard.applicants > 0
                                    spacing: Theme.spacingSM

                                    Divider { Layout.fillWidth: true }

                                    Repeater {
                                        model: jobCard.isExpanded ? App.receivedApps : null

                                        delegate: Rectangle {
                                            id: appRow
                                            readonly property int appId: model.id
                                            readonly property int jobId: model.jobId
                                            readonly property int workerId: model.workerId
                                            readonly property string workerName: model.workerName
                                            readonly property string coverMessage: model.coverMessage
                                            readonly property string status: model.status
                                            readonly property string updatedAtDisplay: model.updatedAtDisplay

                                            Layout.fillWidth: true
                                            visible: jobId === jobCard.jobId
                                            implicitHeight: appCol.implicitHeight + Theme.spacingMD * 2
                                            radius: Theme.radiusMD
                                            color: "transparent"
                                            border.width: 1
                                            border.color: Theme.border

                                            ColumnLayout {
                                                id: appCol
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.margins: Theme.spacingMD
                                                spacing: Theme.spacingSM

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: Theme.spacingMD

                                                    Avatar {
                                                        name: appRow.workerName
                                                        size: 36
                                                        MouseArea {
                                                            anchors.fill: parent
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: root.navigate("user:" + appRow.workerId)
                                                        }
                                                    }

                                                    ColumnLayout {
                                                        Layout.fillWidth: true
                                                        spacing: 2
                                                        Text {
                                                            textFormat: Text.PlainText
                                                            Layout.fillWidth: true
                                                            text: appRow.workerName
                                                            color: nameMouse.containsMouse ? Theme.accent : Theme.text
                                                            font.pixelSize: Theme.fontMD
                                                            font.bold: true
                                                            font.family: Qt.application.font.family
                                                            elide: Text.ElideRight
                                                            MouseArea {
                                                                id: nameMouse
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: root.navigate("user:" + appRow.workerId)
                                                            }
                                                        }
                                                        Text {
                                                            textFormat: Text.PlainText
                                                            text: "Updated " + appRow.updatedAtDisplay
                                                            color: Theme.textMuted
                                                            font.pixelSize: Theme.fontXS
                                                            font.family: Qt.application.font.family
                                                        }
                                                    }

                                                    Badge {
                                                        text: root.statusLabel(appRow.status)
                                                        color: root.statusColor(appRow.status)
                                                    }
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    Layout.fillWidth: true
                                                    visible: appRow.coverMessage.length > 0
                                                    text: appRow.coverMessage
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSM
                                                    font.family: Qt.application.font.family
                                                    wrapMode: Text.WordWrap
                                                    maximumLineCount: 4
                                                    elide: Text.ElideRight
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: Theme.spacingSM
                                                    Item { Layout.fillWidth: true }
                                                    ApplicantActions {
                                                        applicationId: appRow.appId
                                                        jobId: appRow.jobId
                                                        workerId: appRow.workerId
                                                        workerName: appRow.workerName
                                                        status: appRow.status
                                                        onNavigate: function(page) { root.navigate(page); }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ---------- Delete confirmation ----------
    MwDialog {
        id: deleteDialog
        objectName: "deleteJobDialog"

        property int jobId: 0
        property string jobTitle: ""
        property int applicants: 0

        function openFor(jobId, title, applicants) {
            deleteDialog.jobId = jobId;
            deleteDialog.jobTitle = title;
            deleteDialog.applicants = applicants;
            open();
        }

        title: "Delete \"" + jobTitle + "\"?"
        body: applicants > 0
              ? "This also removes its " + (applicants === 1 ? "application" : applicants + " applications")
                + ". This can't be undone. If you only want to stop new applications, close the job instead."
              : "This can't be undone."
        confirmText: "Delete job"
        danger: true

        onAccepted: {
            var before = App.myPostedJobs.count;
            App.jobs.deleteJob(deleteDialog.jobId);
            if (App.myPostedJobs.count < before && typeof toast !== "undefined" && toast !== null)
                toast.show("Job deleted", "success");
        }
    }
}
