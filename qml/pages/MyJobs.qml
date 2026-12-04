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
        var out = { open: [], draft: [], closed: [] };
        if (root._jobsTick < 0) return out;   // a bare read would be compiled away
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
        var out = {};
        if (root._appsTick < 0 || root._reviewTick < 0) return out;   // a bare read would be compiled away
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

    readonly property int gutter: Theme.gutter(root.width)

    // ---------- Not an employer ----------
    EmptyState {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: root.gutter
        anchors.rightMargin: root.gutter
        anchors.topMargin: Theme.spacingXXL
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
        contentHeight: column.implicitHeight + Theme.spacingXXL + Theme.spacing3XL
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: column
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(flick.width - root.gutter * 2, Theme.contentMaxWidth)
            spacing: 0

            // ----- Intro line -----
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingXL

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: Theme.textMaxWidth
                    text: "Edit your jobs, see who applied and move each job from accepted to done."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                    wrapMode: Text.WordWrap
                    verticalAlignment: Text.AlignVCenter
                }
                Item { Layout.fillWidth: true }
                PrimaryButton {
                    text: "Post a job"
                    icon: "plus"
                    onClicked: root.navigate("post")
                }
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                visible: App.myPostedJobs.count === 0
                title: "You haven't posted any jobs yet"
                body: "Post a job and the applications will show up here."
                icon: "square-pen"
                actionText: "Post a job"
                actionStyle: "primary"
                onActionClicked: root.navigate("post")
            }

            // ----- Groups: heading + hairline, then job rows -----
            Repeater {
                model: root.groups

                // Plain positioners for the rows: they change height as text
                // wraps and applicant lists open, and a Column follows that
                // immediately.
                delegate: Column {
                    id: group
                    required property var modelData
                    required property int index
                    readonly property var jobs: root.jobsByStatus[modelData.status] || []
                    readonly property int count: jobs.length

                    Layout.fillWidth: true
                    Layout.topMargin: index === 0 ? Theme.spacingXXL : Theme.spacing3XL
                    visible: count > 0
                    spacing: 0

                    SectionHeader {
                        width: group.width
                        title: group.modelData.title
                        count: String(group.count)
                    }
                    Item { width: 1; height: Theme.spacingMD }
                    Text {
                        textFormat: Text.PlainText
                        width: group.width
                        text: group.modelData.hint
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: group.jobs

                        delegate: Item {
                            id: jobRow
                            required property var modelData
                            readonly property int jobId: modelData.id
                            readonly property string title: modelData.title
                            readonly property string category: modelData.category
                            readonly property string location: modelData.location
                            readonly property string paymentDisplay: modelData.paymentDisplay
                            readonly property string paymentType: modelData.paymentType || ""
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

                            width: group.width
                            // The rule is anchored to the bottom rather than laid out, so it
                            // stays put while wrapped text settles its height.
                            implicitHeight: jobBody.implicitHeight + 1

                            ColumnLayout {
                                id: jobBody
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                spacing: 0

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spacingLG
                                    Layout.bottomMargin: Theme.spacingLG
                                    spacing: Theme.spacingXL

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignTop
                                        spacing: 6

                                        // Title, DEMO stamp, new-applicant label
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spacingSM

                                            Text {
                                                textFormat: Text.PlainText
                                                Layout.fillWidth: true
                                                Layout.maximumWidth: Math.ceil(implicitWidth) + 4   // slack: variable-font metrics round down
                                                text: jobRow.title
                                                color: Theme.text
                                                font.pixelSize: Theme.fontLG
                                                font.weight: Font.DemiBold
                                                font.letterSpacing: Theme.tracking(Theme.fontLG)
                                                font.underline: titleMouse.containsMouse
                                                font.family: Theme.fontFamily
                                                elide: Text.ElideRight
                                                LinkArea {
                                                    id: titleMouse
                                                    anchors.fill: parent
                                                    accessibleName: parent.text + (jobRow.isDemo ? ", demo listing" : "")
                                                    onActivated: root.navigate("jobDetail:" + jobRow.jobId)
                                                }
                                            }
                                            DemoRibbon { visible: jobRow.isDemo }
                                            Badge {
                                                visible: jobRow.pending > 0
                                                Layout.leftMargin: Theme.spacingXS
                                                text: jobRow.pending + " new"
                                                color: Theme.dangerFill
                                            }
                                            Item { Layout.fillWidth: true }
                                        }

                                        MetaLine {
                                            Layout.fillWidth: true
                                            parts: [jobRow.category]
                                                .concat(Labels.placeParts(jobRow.location, jobRow.remote, false))
                                                .concat([{ icon: "clock", text: Labels.durationLabel(jobRow.durationKind) },
                                                         (jobRow.status === "draft" ? "Draft created " : "Posted ") + jobRow.createdAtDisplay])
                                        }

                                        // Applicants toggle on the left, job actions on the right
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.topMargin: Theme.spacingXS
                                            spacing: Theme.spacingLG

                                            TextButton {
                                                visible: jobRow.applicants > 0
                                                text: jobRow.applicants === 1 ? "1 applicant"
                                                                              : jobRow.applicants + " applicants"
                                                icon: jobRow.isExpanded ? "chevron-down" : "chevron-right"
                                                onClicked: root.toggle(jobRow.jobId, jobRow.isExpanded)
                                            }
                                            Text {
                                                textFormat: Text.PlainText
                                                visible: jobRow.applicants === 0
                                                text: jobRow.status === "draft"
                                                      ? "Publish this job to start receiving applications."
                                                      : "No applicants yet"
                                                color: Theme.textFaint
                                                font.pixelSize: Theme.fontSM
                                                font.family: Theme.fontFamily
                                            }

                                            Item { Layout.fillWidth: true }

                                            PrimaryButton {
                                                visible: jobRow.status === "draft"
                                                compact: true
                                                text: "Publish"
                                                onClicked: root.setStatus(jobRow.jobId, "open", "Job published")
                                            }
                                            TextButton {
                                                text: "Edit"
                                                onClicked: root.navigate("editJob:" + jobRow.jobId)
                                            }
                                            TextButton {
                                                visible: jobRow.status === "open"
                                                text: "Close"
                                                onClicked: root.setStatus(jobRow.jobId, "closed",
                                                                          "Job closed. It no longer takes applications.")
                                            }
                                            TextButton {
                                                visible: jobRow.status === "closed"
                                                text: "Reopen"
                                                onClicked: root.setStatus(jobRow.jobId, "open", "Job reopened")
                                            }
                                            // Jobs with work under way or done keep their reviews, so
                                            // they can only be closed, not deleted.
                                            TextButton {
                                                visible: !jobRow.hasWork
                                                text: "Delete"
                                                danger: true
                                                onClicked: deleteDialog.openFor(jobRow.jobId, jobRow.title, jobRow.applicants)
                                            }
                                        }
                                    }

                                    PayFigure {
                                        Layout.alignment: Qt.AlignTop | Qt.AlignRight
                                        Layout.minimumWidth: 88
                                        display: jobRow.paymentDisplay
                                        paymentType: jobRow.paymentType
                                    }
                                }

                                // Applicants, indented under the job, one row each
                                Column {
                                    id: applicantList
                                    Layout.fillWidth: true
                                    Layout.leftMargin: Theme.spacing3XL
                                    Layout.bottomMargin: Theme.spacingSM
                                    visible: jobRow.isExpanded && jobRow.applicants > 0

                                    Repeater {
                                        model: jobRow.isExpanded ? jobRow.stats.apps : []

                                        delegate: ColumnLayout {
                                            id: appRow
                                            required property var modelData
                                            readonly property int appId: modelData.id
                                            readonly property int jobId: modelData.jobId
                                            readonly property int workerId: modelData.workerId
                                            readonly property string workerName: modelData.workerName
                                            readonly property string workerColor: modelData.workerAvatarColor || ""
                                            readonly property string coverMessage: modelData.coverMessage
                                            readonly property string status: modelData.status
                                            readonly property string updatedAtDisplay: modelData.updatedAtDisplay

                                            width: applicantList.width
                                            spacing: 0

                                            Divider { Layout.fillWidth: true }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.topMargin: Theme.spacingMD
                                                Layout.bottomMargin: Theme.spacingMD
                                                spacing: Theme.spacingMD

                                                Avatar {
                                                    Layout.alignment: Qt.AlignTop
                                                    name: appRow.workerName
                                                    color: appRow.workerColor.length > 0 ? appRow.workerColor : Theme.accent
                                                    size: 32
                                                    // Mouse only: the name beside it is the keyboard stop.
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: root.navigate("user:" + appRow.workerId)
                                                    }
                                                }

                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    Layout.alignment: Qt.AlignTop
                                                    spacing: Theme.spacingXS

                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        spacing: Theme.spacingMD

                                                        Text {
                                                            textFormat: Text.PlainText
                                                            Layout.fillWidth: true
                                                            Layout.maximumWidth: Math.ceil(implicitWidth) + 4   // slack: variable-font metrics round down
                                                            text: appRow.workerName
                                                            color: Theme.text
                                                            font.pixelSize: Theme.fontMD
                                                            font.weight: Font.DemiBold
                                                            font.underline: nameMouse.containsMouse
                                                            font.family: Theme.fontFamily
                                                            elide: Text.ElideRight
                                                            LinkArea {
                                                                id: nameMouse
                                                                anchors.fill: parent
                                                                accessibleName: "Profile of " + parent.text
                                                                onActivated: root.navigate("user:" + appRow.workerId)
                                                            }
                                                        }
                                                        Badge {
                                                            text: Labels.statusLabel(appRow.status)
                                                            color: Labels.statusColor(appRow.status)
                                                        }
                                                        Text {
                                                            textFormat: Text.PlainText
                                                            Layout.fillWidth: true
                                                            text: "Updated " + appRow.updatedAtDisplay
                                                            color: Theme.textFaint
                                                            font.pixelSize: Theme.fontXS
                                                            font.family: Theme.fontFamily
                                                            elide: Text.ElideRight
                                                        }
                                                    }

                                                    Text {
                                                        textFormat: Text.PlainText
                                                        Layout.fillWidth: true
                                                        Layout.maximumWidth: Theme.textMaxWidth
                                                        visible: appRow.coverMessage.length > 0
                                                        text: appRow.coverMessage
                                                        color: Theme.textMuted
                                                        font.pixelSize: Theme.fontSM
                                                        font.family: Theme.fontFamily
                                                        lineHeight: Theme.lineHeightBody
                                                        wrapMode: Text.WordWrap
                                                        maximumLineCount: 3
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                ApplicantActions {
                                                    Layout.alignment: Qt.AlignTop | Qt.AlignRight
                                                    applicationId: appRow.appId
                                                    jobId: appRow.jobId
                                                    workerId: appRow.workerId
                                                    workerName: appRow.workerName
                                                    status: appRow.status
                                                    onNavigate: function(page) { root.navigate(page); }
                                                    onReviewRequested: function(workerId, jobId, name) { reviewDialog.openFor(workerId, jobId, name); }
                                                    onRejectRequested: function(appId) { stepDialog.openReject(appId); }
                                                    onCompleteRequested: function(appId) { stepDialog.openComplete(appId); }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Divider {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                            }
                        }
                    }
                }
            }
        }
    }

    // ---------- Delete confirmation ----------
    ReviewDialog { id: reviewDialog }
    ApplicationStepDialog { id: stepDialog }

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
