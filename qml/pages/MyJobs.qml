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
    // A sync brings in other people's changes without the signals above.
    Connections {
        target: App
        function onDataRefreshed() { root._jobsTick++; root._appsTick++; root._reviewTick++; }
    }

    // One pass over the posted jobs, split by status. The groups below show
    // these arrays directly instead of filtering every job in every group.
    readonly property var jobsByStatus: {
        root._jobsTick; App.myPostedJobs.count;
        var out = { open: [], draft: [], closed: [] };
        for (var i = 0; i < App.myPostedJobs.count; ++i) {
            var j = App.myPostedJobs.get(i);
            if (out[j.status]) out[j.status].push(j);
        }
        return out;
    }

    // canReview() is a plain call; this re-runs it after a review is posted.
    property int _reviewTick: 0
    Connections {
        target: App.reviews
        function onChanged() { root._reviewTick++; }
    }

    // One pass over the received applications: each job's applicants plus the
    // counts its card needs. reviewPending is true when a finished job still
    // waits for the employer's review.
    readonly property var appsByJob: {
        root._appsTick; root._reviewTick; App.receivedApps.count;
        var out = {};
        for (var i = 0; i < App.receivedApps.count; ++i) {
            var a = App.receivedApps.get(i);
            var s = out[a.jobId];
            if (!s) s = out[a.jobId] = { apps: [], pending: 0, waiting: 0, hasWork: false, reviewPending: false };
            s.apps.push(a);
            if (a.status === "pending") s.pending++;
            if (a.status === "pending" || a.status === "accepted" || a.status === "in_progress") s.waiting++;
            if (a.status === "in_progress" || a.status === "completed") s.hasWork = true;
            if (a.status === "completed" && !s.reviewPending && App.reviews.canReview(a.workerId, a.jobId))
                s.reviewPending = true;
        }
        return out;
    }
    readonly property var _noApps: ({ apps: [], pending: 0, waiting: 0, hasWork: false, reviewPending: false })

    function setStatus(jobId, status, message) {
        if (App.jobs.setJobStatus(jobId, status)
                && typeof toast !== "undefined" && toast !== null)
            toast.show(message, "success");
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
        icon: "briefcase"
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
                        font.family: Theme.headingFamily
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "Edit your jobs, see who applied and move each job from accepted to done."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.WordWrap
                    }
                }

                PrimaryButton {
                    text: "Post a job"
                    icon: "square-pen"
                    onClicked: root.navigate("post")
                }
            }

            EmptyState {
                Layout.fillWidth: true
                visible: App.myPostedJobs.count === 0
                title: "You haven't posted any jobs yet"
                body: "Post a job and the applications will show up here."
                icon: "square-pen"
                actionText: "Post a job"
                onActionClicked: root.navigate("post")
            }

            // ----- Groups -----
            Repeater {
                model: root.groups

                delegate: ColumnLayout {
                    id: group
                    required property var modelData
                    readonly property var jobs: root.jobsByStatus[modelData.status] || []
                    readonly property int count: jobs.length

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
                            font.family: Theme.fontFamily
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: group.modelData.hint
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            elide: Text.ElideRight
                        }
                    }

                    Repeater {
                        model: group.jobs

                        delegate: Card {
                            id: jobCard
                            required property var modelData
                            readonly property int jobId: modelData.id
                            readonly property string title: modelData.title
                            readonly property string category: modelData.category
                            readonly property string location: modelData.location
                            readonly property string paymentDisplay: modelData.paymentDisplay
                            readonly property string durationKind: modelData.durationKind
                            readonly property string createdAtDisplay: modelData.createdAtDisplay
                            readonly property string status: modelData.status
                            readonly property bool remote: modelData.remote
                            readonly property bool isDemo: modelData.isDemo

                            readonly property var stats: root.appsByJob[jobId] || root._noApps
                            readonly property int applicants: stats.apps.length
                            readonly property int pending: stats.pending
                            readonly property bool hasWork: stats.hasWork
                            readonly property bool isExpanded: root.expanded[jobId] !== undefined
                                ? root.expanded[jobId]
                                : (stats.waiting > 0 || stats.reviewPending)

                            Layout.fillWidth: true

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
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                        MouseArea {
                                            id: titleMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.navigate("jobDetail:" + jobCard.jobId)
                                        }
                                    }

                                    DemoRibbon { visible: jobCard.isDemo }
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
                                           Labels.durationLabel(jobCard.durationKind),
                                           "Posted " + jobCard.createdAtDisplay]
                                          .filter(function(s) { return s.length > 0; }).join(" · ")
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSM
                                    font.family: Theme.fontFamily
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
                                        font.family: Theme.fontFamily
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
                                        model: jobCard.isExpanded ? jobCard.stats.apps : []

                                        delegate: Rectangle {
                                            id: appRow
                                            required property var modelData
                                            readonly property int appId: modelData.id
                                            readonly property int jobId: modelData.jobId
                                            readonly property int workerId: modelData.workerId
                                            readonly property string workerName: modelData.workerName
                                            readonly property string coverMessage: modelData.coverMessage
                                            readonly property string status: modelData.status
                                            readonly property string updatedAtDisplay: modelData.updatedAtDisplay

                                            Layout.fillWidth: true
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
                                                            font.family: Theme.fontFamily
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
                                                            font.family: Theme.fontFamily
                                                        }
                                                    }

                                                    Badge {
                                                        text: Labels.statusLabel(appRow.status)
                                                        color: Labels.statusColor(appRow.status)
                                                    }
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    Layout.fillWidth: true
                                                    visible: appRow.coverMessage.length > 0
                                                    text: appRow.coverMessage
                                                    color: Theme.textMuted
                                                    font.pixelSize: Theme.fontSM
                                                    font.family: Theme.fontFamily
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
