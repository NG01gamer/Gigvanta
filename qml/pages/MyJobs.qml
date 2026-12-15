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
        root._openedJob = current ? 0 : jobId;
        openedTimer.restart();
    }
    // Keeps a job's applicant list open once the employer acts on one of its
    // rows, where it would otherwise close by itself: completed work that
    // waits for the worker's confirmation, or cancelled work, stays in view.
    function keepOpen(jobId) {
        if (expanded[jobId] !== undefined) return;
        var e = Object.assign({}, expanded);
        e[jobId] = true;
        expanded = e;
    }
    // The job whose applicant list was just opened: only those rows fade in,
    // not every list that rebuilds after a status change.
    property int _openedJob: 0
    Timer { id: openedTimer; interval: 400; onTriggered: root._openedJob = 0 }

    // Rows fade and rise in when the page opens; rows rebuilt later (after an
    // action) just appear, so the list doesn't flash on every click.
    property bool _settled: false
    Timer { running: true; interval: 600; onTriggered: root._settled = true }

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
    // Jobs and applications are read with get(), so "Posted 4 min ago" and
    // "Updated 1 h ago" move on only when the models say the ages changed
    // (once a minute).
    Connections {
        target: App.myPostedJobs
        function onDataChanged() { root._jobsTick++; }
    }
    Connections {
        target: App.receivedApps
        function onDataChanged() { root._appsTick++; }
    }

    // One pass over the posted jobs: each job by id, and the ids split by
    // status. The groups below repeat over the ids, and each row reads its
    // job from jobsById: a refresh that changes a job (or nothing) then
    // updates the rows in place instead of building every row again, which
    // froze the window for seconds on each sync with a few hundred jobs.
    readonly property var postedJobs: {
        var out = { byId: {}, byStatus: { open: [], draft: [], closed: [] } };
        if (root._jobsTick < 0) return out;   // a bare read would be compiled away
        for (var i = 0; i < App.myPostedJobs.count; ++i) {
            var j = App.myPostedJobs.get(i);
            out.byId[j.id] = j;
            if (out.byStatus[j.status]) out.byStatus[j.status].push(j.id);
        }
        return out;
    }
    readonly property var jobsById: postedJobs.byId
    readonly property int pageSize: 20
    readonly property var jobsByStatus: postedJobs.byStatus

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
        // Jobs too: closing one changes what counts as new.
        if (root._appsTick < 0 || root._jobsTick < 0 || root._reviewTick < 0) return out;   // a bare read would be compiled away
        for (var i = 0; i < App.receivedApps.count; ++i) {
            var a = App.receivedApps.get(i);
            var s = out[a.jobId];
            if (!s) s = out[a.jobId] = { apps: [], pending: 0, waiting: 0, hasWork: false, reviewPending: false };
            s.apps.push(a);
            // A closed job's applicants aren't "new": the job no longer takes
            // applications (they were told, and can still be accepted).
            if (a.status === "pending" && a.jobStatus !== "closed") s.pending++;
            if (a.status === "pending" || a.status === "accepted" || a.status === "in_progress") s.waiting++;
            if (a.status === "in_progress" || a.status === "completed") s.hasWork = true;
            if (a.status === "completed" && !s.reviewPending && App.reviews.canReview(a.workerId, a.jobId))
                s.reviewPending = true;
        }
        return out;
    }
    readonly property var _noApps: ({ apps: [], pending: 0, waiting: 0, hasWork: false, reviewPending: false })

    // Figures for the summary above the lists.
    readonly property var appTotals: {
        var t = { pending: 0, underway: 0 };
        if (root._appsTick < 0 || root._jobsTick < 0) return t;   // a bare read would be compiled away
        for (var i = 0; i < App.receivedApps.count; ++i) {
            var a = App.receivedApps.get(i);
            var s = a.status;
            if (s === "pending" && a.jobStatus !== "closed") t.pending++;
            else if (s === "accepted" || s === "in_progress") t.underway++;
        }
        return t;
    }

    function setStatus(jobId, status, message) {
        if (!App.jobs.setJobStatus(jobId, status)) return;
        if (typeof toast !== "undefined" && toast !== null) toast.show(message, "success");
        // The job moves to another group, and from the keyboard focus would
        // fall on the control now in its place: the next job's Close, which
        // a second Enter would use without asking. Focus follows the job
        // instead: a closed job to its Reopen, a published or reopened one
        // to its title.
        if (App.input.keyboard)
            Qt.callLater(root._focusJob, jobId, status === "closed" ? "reopenJobButton" : "jobTitleLink");
    }
    function _focusJob(jobId, name) {
        // A job past the rows its group lists (a closed job joins Closed in
        // date order) gets its group listed down to it first.
        for (let g = 0; g < groupRepeater.count; ++g) {
            const group = groupRepeater.itemAt(g);
            const at = group ? group.jobs.indexOf(jobId) : -1;
            if (at >= group.shownLimit)
                group.shownLimit = (Math.floor(at / root.pageSize) + 1) * root.pageSize;
        }
        const find = function(item) {
            if (!item.visible) return null;
            if (item.objectName === name && item.jobId === jobId) return item;
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) {
                const found = find(kids[i]);
                if (found) return found;
            }
            return null;
        };
        const target = find(root);
        if (target) target.forceActiveFocus(Qt.TabFocusReason);
    }


    readonly property var groups: [
        { status: "open",   title: "Open",   hint: "Visible to workers and taking applications." },
        { status: "draft",  title: "Drafts", hint: "Only you can see these until you publish them." },
        { status: "closed", title: "Closed", hint: "Hidden from Find work. Reopen a job to take new applications." }
    ]
    // The first group on screen carries the page's one chevron marker.
    readonly property string firstGroup: jobsByStatus.open.length > 0 ? "open"
                                       : jobsByStatus.draft.length > 0 ? "draft" : "closed"

    // Group heading: Space Grotesk title and count, a muted line saying what
    // the group holds, then the hairline the rows hang from.
    component GroupHeader: ColumnLayout {
        id: gh
        property string title: ""
        property int count: 0
        property string hint: ""
        property bool marker: false
        spacing: 0

        // A Row, not a RowLayout: on Qt 6.4 the nested layout didn't move the
        // title over when the marker appeared while the group was hidden (a
        // new employer's first job), so the chevron sat on the "O" of "Open".
        Row {
            Layout.fillWidth: true
            spacing: Theme.spacingSM
            Item {
                visible: gh.marker
                width: 16 + 2
                height: 16
                anchors.verticalCenter: titleText.verticalCenter
                Logo { tile: false; size: 16 }
            }
            Text {
                id: titleText
                textFormat: Text.PlainText
                text: gh.title
                color: Theme.text
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontXL
                font.weight: Font.Bold
                font.letterSpacing: Theme.tracking(Theme.fontXL)
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }
            Text {
                textFormat: Text.PlainText
                anchors.baseline: titleText.baseline
                text: String(gh.count)
                color: Theme.textFaint
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontMD
                font.weight: Font.Medium
            }
        }
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXS
            text: gh.hint
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
        }
        Divider { Layout.fillWidth: true; Layout.topMargin: Theme.spacingLG }
    }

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

            // ----- Intro: what the page is for, and its one primary action -----
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingXL

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: Theme.textMaxWidth
                    Layout.alignment: Qt.AlignVCenter
                    text: "Edit your jobs, see who applied and move each job from accepted to done."
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontLG
                    font.family: Theme.fontFamily
                    lineHeight: Theme.lineHeightBody
                    wrapMode: Text.Wrap
                }
                Item { Layout.fillWidth: true }
                PrimaryButton {
                    Layout.alignment: Qt.AlignVCenter
                    text: "Post a job"
                    icon: "plus"
                    onClicked: root.navigate("post")
                }
            }

            // ----- An employer who must confirm being 18 or over first -----
            AdultConfirm {
                Layout.topMargin: Theme.spacingLG
            }

            // ----- Verification: the employer's own status, as in Settings -----
            RowLayout {
                id: verificationLine
                property var status: ({ known: false })
                function reload() { status = App.profiles.ownVerification(); }
                Component.onCompleted: reload()
                Connections { target: App; function onDataRefreshed() { verificationLine.reload(); } }
                readonly property string page: App.online.websitePage("verification")

                visible: root.isEmployer && status.known === true
                Layout.fillWidth: true
                Layout.maximumWidth: Theme.textMaxWidth
                Layout.topMargin: Theme.spacingLG
                spacing: Theme.spacingSM

                Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignVCenter
                    text: "Verification:"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontMD
                    font.family: Theme.fontFamily
                }
                Text {
                    objectName: "myJobsVerification"
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.maximumWidth: Math.ceil(implicitWidth) + 2
                    Layout.alignment: Qt.AlignVCenter
                    text: verificationLine.status.text || ""
                    color: verificationLine.status.verified === true ? Theme.success : Theme.text
                    font.pixelSize: Theme.fontMD
                    font.weight: Font.Medium
                    font.family: Theme.fontFamily
                    wrapMode: Text.Wrap
                }
                TextButton {
                    objectName: "myJobsVerificationButton"
                    Layout.alignment: Qt.AlignVCenter
                    visible: verificationLine.page.length > 0
                    text: verificationLine.status.actionText || ""
                    link: true
                    onClicked: Qt.openUrlExternally(verificationLine.page)
                }
                Item { Layout.fillWidth: true }
            }

            // ----- Figures: where things stand, at a glance -----
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXXL
                visible: App.myPostedJobs.count > 0
                spacing: Theme.spacingXXL
                Accessible.role: Accessible.Grouping
                Accessible.name: "Summary"

                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    title: "open"
                    value: String(root.jobsByStatus.open.length)
                }
                StatCard {
                    width: implicitWidth + 6
                    leadingRule: true
                    title: root.jobsByStatus.draft.length === 1 ? "draft" : "drafts"
                    value: String(root.jobsByStatus.draft.length)
                }
                StatCard {
                    width: implicitWidth + 6
                    leadingRule: true
                    objectName: "waitingOnYouStat"
                    title: "waiting on you"
                    value: String(root.appTotals.pending)
                }
                StatCard {
                    width: implicitWidth + 6
                    leadingRule: true
                    title: "accepted or under way"
                    value: String(root.appTotals.underway)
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
                id: groupRepeater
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
                    // Rows built: one page, and a page more for each "Show
                    // more jobs".
                    property int shownLimit: root.pageSize
                    readonly property var shownJobs: jobs.length > shownLimit ? jobs.slice(0, shownLimit) : jobs

                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing3XL
                    visible: count > 0
                    spacing: 0

                    GroupHeader {
                        width: group.width
                        title: group.modelData.title
                        count: group.count
                        hint: group.modelData.hint
                        marker: root.firstGroup === group.modelData.status
                    }

                    Repeater {
                        id: groupRows
                        // Ids only: rows stay put while their jobs change.
                        model: group.shownJobs

                        delegate: Item {
                            id: jobRow
                            required property var modelData
                            readonly property int jobId: modelData
                            readonly property var job: root.jobsById[jobId] || ({})
                            readonly property string title: job.title || ""
                            readonly property string category: job.category || ""
                            readonly property string location: job.location || ""
                            readonly property string paymentDisplay: job.paymentDisplay || ""
                            readonly property string paymentType: job.paymentType || ""
                            readonly property string durationKind: job.durationKind || ""
                            readonly property string createdAtDisplay: job.createdAtDisplay || ""
                            readonly property string status: job.status || ""
                            readonly property bool remote: !!job.remote
                            readonly property bool isDemo: !!job.isDemo
                            // A new employer's first listing (server: 20261229000100_listing_review.sql).
                            readonly property string reviewState: job.reviewState || "approved"
                            readonly property string reviewReason: job.reviewReason || ""
                            // Held whoever posts it: for people under 18, schedule details in own words.
                            readonly property bool youthReview: !!job.youthReview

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

                            // Entrance: fade and rise by the Theme motion tokens (none with
                            // Reduce motion, none for rows rebuilt after an action).
                            transform: Translate { id: jobRise }
                            Component.onCompleted: if (!root._settled) { opacity = 0; jobRise.y = Theme.motionOffset; jobEnter.start(); }
                            ParallelAnimation {
                                id: jobEnter
                                NumberAnimation { target: jobRow; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                                NumberAnimation { target: jobRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                            }

                            ColumnLayout {
                                id: jobBody
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                spacing: 0

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.topMargin: 20
                                    Layout.bottomMargin: 20
                                    spacing: Theme.spacingXL

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignTop
                                        spacing: Theme.spacingSM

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
                                                font.pixelSize: Theme.fontLG + 2
                                                font.weight: Font.DemiBold
                                                font.letterSpacing: Theme.tracking(Theme.fontLG + 2)
                                                font.underline: titleMouse.containsMouse
                                                font.family: Theme.headingFamily
                                                elide: Text.ElideRight
                                                LinkArea {
                                                    id: titleMouse
                                                    objectName: "jobTitleLink"
                                                    readonly property int jobId: jobRow.jobId
                                                    anchors.fill: parent
                                                    accessibleName: parent.text + (jobRow.isDemo ? ", demo listing" : "")
                                                    onActivated: root.navigate("jobDetail:" + jobRow.jobId)
                                                }
                                            }
                                            RowArrow { shown: titleMouse.containsMouse }
                                            DemoRibbon { visible: jobRow.isDemo }
                                            Badge {
                                                objectName: "reviewBadge"
                                                visible: (jobRow.reviewState === "pending" && jobRow.status !== "draft")
                                                         || jobRow.reviewState === "declined"
                                                Layout.leftMargin: Theme.spacingXS
                                                text: jobRow.reviewState === "declined" ? "Not approved" : "Waiting for review"
                                                color: jobRow.reviewState === "declined" ? Theme.danger : Theme.textMuted
                                            }
                                            Badge {
                                                visible: jobRow.pending > 0
                                                Layout.leftMargin: Theme.spacingXS
                                                text: jobRow.pending + " new"
                                                color: Theme.indicator
                                            }
                                            Item { Layout.fillWidth: true }
                                        }

                                        // Why a first listing isn't shown to anyone yet.
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            visible: text !== ""
                                            wrapMode: Text.Wrap
                                            text: jobRow.reviewState === "declined"
                                                  ? "A Gigvanta moderator didn't approve this job, so nobody else sees it. "
                                                    + (jobRow.reviewReason !== "" ? "Reason: " + jobRow.reviewReason + " " : "")
                                                    + "Edit it and save: it goes back for review."
                                                  : jobRow.reviewState === "pending" && jobRow.status !== "draft"
                                                    ? (jobRow.youthReview
                                                       ? "A Gigvanta moderator checks every job for people under 18 whose schedule is described in your own words before it is shown to anyone. You'll get a notice when it's done."
                                                       : "A Gigvanta moderator checks a new employer's listings, and bigger changes to their first approved one, before anyone sees them. You'll get a notice when it's done.")
                                                    : ""
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontSM
                                            font.family: Theme.fontFamily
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
                                                accessibleName: text + " for " + jobRow.title
                                                Accessible.checkable: true
                                                Accessible.checked: jobRow.isExpanded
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
                                                accessibleName: "Publish " + jobRow.title
                                                onClicked: root.setStatus(jobRow.jobId, "open", "Job published")
                                            }
                                            TextButton {
                                                text: "Edit"
                                                accessibleName: "Edit " + jobRow.title
                                                onClicked: root.navigate("editJob:" + jobRow.jobId)
                                            }
                                            TextButton {
                                                objectName: "closeJobButton"
                                                readonly property int jobId: jobRow.jobId
                                                visible: jobRow.status === "open"
                                                text: "Close"
                                                accessibleName: "Close " + jobRow.title
                                                onClicked: root.setStatus(jobRow.jobId, "closed",
                                                                          "Job closed. It no longer takes applications.")
                                            }
                                            TextButton {
                                                objectName: "reopenJobButton"
                                                readonly property int jobId: jobRow.jobId
                                                visible: jobRow.status === "closed"
                                                text: "Reopen"
                                                accessibleName: "Reopen " + jobRow.title
                                                onClicked: root.setStatus(jobRow.jobId, "open", "Job reopened")
                                            }
                                            // Jobs with work under way or done keep their reviews, so
                                            // they can only be closed, not deleted.
                                            TextButton {
                                                visible: !jobRow.hasWork
                                                text: "Delete"
                                                accessibleName: "Delete " + jobRow.title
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
                                    Layout.leftMargin: Theme.spacingXXL
                                    Layout.bottomMargin: Theme.spacingMD
                                    visible: jobRow.isExpanded && jobRow.applicants > 0

                                    Repeater {
                                        // Built only once the list is shown: a Badge made while hidden measures
                                        // itself without its dot and overlaps the text after it.
                                        model: applicantList.visible ? jobRow.stats.apps : []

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

                                            // Fades in when its list is opened.
                                            transform: Translate { id: appRise }
                                            Component.onCompleted: if (root._openedJob === jobRow.jobId) { opacity = 0; appRise.y = Theme.motionOffset; appEnter.start(); }
                                            ParallelAnimation {
                                                id: appEnter
                                                NumberAnimation { target: appRow; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                                                NumberAnimation { target: appRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                                            }

                                            Divider { Layout.fillWidth: true }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.topMargin: Theme.spacingLG
                                                Layout.bottomMargin: Theme.spacingLG
                                                spacing: Theme.spacingLG

                                                Avatar {
                                                    Layout.alignment: Qt.AlignTop
                                                    name: appRow.workerName
                                                    color: appRow.workerColor.length > 0 ? appRow.workerColor : Theme.accent
                                                    size: 36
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

                                                    // Cancelled work: who cancelled it, and why.
                                                    Text {
                                                        objectName: "cancelNote"
                                                        textFormat: Text.PlainText
                                                        Layout.fillWidth: true
                                                        Layout.maximumWidth: Theme.textMaxWidth
                                                        visible: appRow.status === "cancelled" && text.length > 0
                                                        text: Labels.cancelNote(appRow.modelData.cancelledBy, appRow.modelData.cancelReason, "employer")
                                                        color: Theme.textMuted
                                                        font.pixelSize: Theme.fontSM
                                                        font.family: Theme.fontFamily
                                                        wrapMode: Text.Wrap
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
                                                        wrapMode: Text.Wrap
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
                                                    jobTitle: jobRow.title
                                                    status: appRow.status
                                                    onNavigate: function(page) { root.navigate(page); }
                                                    onReviewRequested: function(workerId, jobId, name) { reviewDialog.openFor(workerId, jobId, name); }
                                                    onRejectRequested: function(appId) { stepDialog.openReject(appId); }
                                                    onCompleteRequested: function(appId) { root.keepOpen(appRow.jobId); stepDialog.openComplete(appId); }
                                                    onCancelRequested: function(appId) { root.keepOpen(appRow.jobId); cancelDialog.openFor(appId, "employer"); }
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

                    // How many of the group are listed, and one more page.
                    Item {
                        width: group.width
                        visible: group.shownJobs.length < group.count
                        implicitHeight: visible ? moreColumn.implicitHeight + Theme.spacingXL : 0
                        Column {
                            id: moreColumn
                            anchors.bottom: parent.bottom
                            spacing: Theme.spacingMD
                            Text {
                                textFormat: Text.PlainText
                                text: "Showing " + group.shownJobs.length + " of " + group.count + " jobs"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            SecondaryButton {
                                objectName: "showMoreJobs"
                                text: "Show more jobs"
                                Accessible.description: group.modelData.title
                                onClicked: {
                                    // From the keyboard, focus moves on to the
                                    // first job just added.
                                    const first = group.shownJobs.length;
                                    group.shownLimit += root.pageSize;
                                    if (App.input.keyboard)
                                        Qt.callLater(root._focusJob, group.jobs[first], "jobTitleLink");
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // The row arrow: a small chevron that slides in beside a hovered title.
    // It keeps its slot when hidden, so nothing after it shifts.
    component RowArrow: Icon {
        id: arrow
        property bool shown: false
        name: "chevron-right"
        size: 16
        color: Theme.accentText
        Layout.leftMargin: -6
        Layout.rightMargin: -4
        opacity: arrow.shown ? 1 : 0
        transform: Translate {
            x: arrow.shown ? 0 : -4
            Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }

    // ---------- Dialogs: review, reject / complete, delete ----------
    ReviewDialog { id: reviewDialog }
    ApplicationStepDialog { id: stepDialog }
    CancelWorkDialog { id: cancelDialog }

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

        title: "Delete “" + jobTitle + "”?"
        // Its conversations stay as general ones, except with someone there
        // already is a general one with: those go (here as on the server).
        readonly property string conversationsNote: "Conversations about it are kept, except with anyone you "
                                                    + "already have a conversation with that isn't about a job."
        body: applicants > 0
              ? "This also removes its " + (applicants === 1 ? "application" : applicants + " applications")
                + ". " + conversationsNote + " This can't be undone. If you only want to stop new applications, close the job instead."
              : conversationsNote + " This can't be undone."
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
