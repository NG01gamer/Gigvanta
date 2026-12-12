import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Home: a greeting line, one row of figures, then two columns of sections
// (rows divided by hairlines) that fold into one column on narrow windows.
Item {
    id: root
    objectName: "homePage"

    signal navigate(string page)

    readonly property bool isWorker: App.session.currentUserRole === "worker"
    readonly property bool isEmployer: App.session.currentUserRole === "employer"
    readonly property string userName: App.session.currentUserName

    // -------- Buckets for the activity chart --------
    function _dayBucket(unixSecs) {
        // Returns offset in days from today (0 = today, 6 = six days ago). -1 if out of range.
        // Calendar days between the two local dates: anything since midnight
        // is today, anything yesterday is 1 (rounded, as a day the clocks
        // change on is 23 or 25 hours long).
        var now = new Date();
        var today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
        var then = new Date(unixSecs * 1000);
        var thatDay = new Date(then.getFullYear(), then.getMonth(), then.getDate());
        var diff = Math.round((today.getTime() - thatDay.getTime()) / 86400000);
        if (diff < 0) diff = 0;
        return diff;
    }

    function _bucketModel(model) {
        var out = [0, 0, 0, 0, 0, 0, 0];
        if (!model) return out;
        var n = model.rowCount();
        for (var i = 0; i < n; ++i) {
            var row = model.get(i);
            var when = row ? Number(row.createdAt || 0) : 0;
            if (!when) continue;
            var b = _dayBucket(when);
            if (b >= 0 && b < 7) out[6 - b] += 1;
        }
        return out;
    }

    function _dayLabels() {
        var days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
        var now = new Date();
        var labels = [];
        for (var i = 6; i >= 0; --i) {
            var d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
            labels.push(days[d.getDay()]);
        }
        return labels;
    }

    // "Thursday 4 December", in English like the rest of the app.
    readonly property string _todayLabel: {
        var days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
        var months = ["January", "February", "March", "April", "May", "June", "July",
                      "August", "September", "October", "November", "December"];
        var d = new Date();
        return days[d.getDay()] + " " + d.getDate() + " " + months[d.getMonth()];
    }

    // Entrance: the greeting, then the figures, fade and rise into place
    // (Theme.motionOffset; durations are 0 under Reduce motion).
    Component.onCompleted: pageEnter.start()
    SequentialAnimation {
        id: pageEnter
        ParallelAnimation {
            NumberAnimation { target: greeting; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
            NumberAnimation { target: greetingRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
        }
        ParallelAnimation {
            NumberAnimation { target: figures; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
            NumberAnimation { target: figuresRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
        }
    }

    // Accepted / in-progress jobs and the payment totals (from transactions).
    // The tick (and the user) must be tested, not just read: a bare
    // `root._applicationsTick;` statement is dropped by the QML compiler, so
    // these never re-ran after Accept, Start job or Confirm completion.
    // (Each binding tests the tick itself: a property derived from it would
    // keep the same value and so not trigger anything.)
    readonly property var upcoming: root._applicationsTick >= 0 && App.session.currentUserId >= 0
                                    ? App.applications.upcomingJobs() : []
    readonly property var earnings: root._applicationsTick >= 0 && App.session.currentUserId >= 0
                                    ? App.applications.earningsSummary() : ({})
    readonly property var monthly: root._applicationsTick >= 0 && App.session.currentUserId >= 0
                                   ? App.applications.earningsByMonth(6) : []
    // Counted by the service, not from App.myApplications, which My
    // applications filters by the tab chosen there.
    readonly property var appCounts: root._applicationsTick >= 0 && App.session.currentUserId >= 0
                                     ? App.applications.applicationCounts() : ({})
    // Seeded demo accounts show sample figures; an account kept only on this
    // computer (made without a server, as in MicroWork) is real.
    readonly property bool demoMode: App.session.demoAccount

    function _pendingReceived() {
        var n = App.receivedApps.count;
        var c = 0;
        for (var i = 0; i < n; ++i) {
            var r = App.receivedApps.get(i);
            // Applicants to a closed job aren't new: it no longer takes applications.
            if (r && String(r.status) === "pending" && r.jobStatus !== "closed") c += 1;
        }
        return c;
    }

    // Posted jobs still open (not closed or drafts).
    function _activeJobs() {
        var n = App.myPostedJobs.count;
        var c = 0;
        for (var i = 0; i < n; ++i) {
            var j = App.myPostedJobs.get(i);
            if (j && String(j.status) === "open") c += 1;
        }
        return c;
    }

    function _formatCzk(amount) {
        return Math.round(amount).toLocaleString(Qt.locale(), "f", 0) + " Kč";
    }

    // Open jobs per category name, counted from the unfiltered open-jobs list.
    readonly property var categoryCounts: {
        if (root._jobsTick < 0) return {};   // a bare read would be compiled away
        return App.recentJobs.countByCategory();
    }

    // Repaint tickers so computed values react to service changes
    property int _applicationsTick: 0
    property int _jobsTick: 0
    property int _reviewsTick: 0

    Connections {
        target: App.applications
        function onApplicationsChanged() { root._applicationsTick += 1 }
    }
    Connections {
        target: App.jobs
        function onJobsChanged() { root._jobsTick += 1 }
    }
    Connections {
        target: App.recentJobs
        function onCountChanged() { root._jobsTick += 1 }
    }
    Connections {
        target: App.reviews
        function onChanged() { root._reviewsTick += 1 }
    }
    // A sync brings in other people's changes without the signals above.
    Connections {
        target: App
        function onDataRefreshed() { root._applicationsTick += 1; root._jobsTick += 1; root._reviewsTick += 1; }
    }

    FirstRowsModel { id: latestApps; source: App.receivedApps; limit: 5 }
    FirstRowsModel { id: topRecommended; source: App.recommended; limit: 3 }
    FirstRowsModel { id: latestJobs; source: App.recentJobs; limit: 5 }

    ReviewDialog { id: reviewDialog }
    ApplicationStepDialog { id: stepDialog }
    CancelWorkDialog { id: cancelDialog }

    // Same apply flow as Find Work and Job details, without leaving Home.
    ApplyDialog { id: applyDialog }

    // ---------- Row pieces ----------

    // A list row (components/ListRow.qml) that opens `target` on click.
    component PageRow: ListRow {
        property string target: ""
        clickable: target.length > 0
        onClicked: root.navigate(target)
    }

    // Title followed directly by the DEMO stamp; elides only when narrow.
    component TitleLine: RowLayout {
        property string title: ""
        property bool demo: false
        Layout.fillWidth: true
        spacing: Theme.spacingSM
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.maximumWidth: Math.ceil(implicitWidth) + 4
            text: parent.title
            color: Theme.text
            font.pixelSize: Theme.fontLG
            font.weight: Font.DemiBold
            font.letterSpacing: Theme.tracking(Theme.fontLG)
            font.family: Theme.fontFamily
            elide: Text.ElideRight
        }
        DemoRibbon { visible: parent.demo }
        Item { Layout.fillWidth: true }
    }

    component Caption: Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        color: Theme.textMuted
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
        lineHeight: Theme.lineHeightBody
        wrapMode: Text.Wrap
    }

    // ---------- Page ----------

    readonly property int gutter: Theme.gutter(root.width)
    readonly property real contentWidth: Math.min(Theme.contentMaxWidth, scroller.availableWidth - 2 * gutter)
    readonly property bool wide: contentWidth >= 960
    readonly property int columnGap: Theme.spacing3XL
    readonly property real asideWidth: wide ? Math.max(300, Math.round((contentWidth - columnGap) / 3)) : contentWidth

    ScrollView {
        id: scroller
        anchors.fill: parent
        clip: true
        contentWidth: availableWidth
        contentHeight: page.implicitHeight + Theme.spacingXXL + Theme.spacing3XL

        ColumnLayout {
            id: page
            x: root.gutter
            y: Theme.spacingXXL
            width: root.contentWidth
            spacing: 0

            // ---------------- Greeting ----------------
            // Date line and a large greeting, then one sentence with the
            // page's one lime action at its right.
            ColumnLayout {
                id: greeting
                Layout.fillWidth: true
                spacing: 0
                opacity: 0
                transform: Translate { id: greetingRise; y: Theme.motionOffset }

                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root._todayLabel + "  ·  " + (root.isWorker ? "Worker" : "Employer")
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.weight: Font.Medium
                    font.family: Theme.fontFamily
                    elide: Text.ElideRight
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingMD
                    // First name for people; organisations keep their full name.
                    text: "Hi, " + (root.isWorker ? root.userName.split(" ")[0] : root.userName)
                    color: Theme.text
                    font.pixelSize: Theme.fontHero
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontHero)
                    font.family: Theme.headingFamily
                    lineHeight: Theme.lineHeightHeading
                    elide: Text.ElideRight
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingMD
                    spacing: Theme.spacingXL
                    Caption {
                        Layout.alignment: Qt.AlignVCenter
                        font.pixelSize: Theme.fontLG
                        // One short line; a wrapping text here gets a stale
                        // two-line height from the row's first layout pass.
                        wrapMode: Text.NoWrap
                        elide: Text.ElideRight
                        lineHeight: 1.0   // centre on the buttons, not on the extra leading
                        text: root.isWorker
                              ? "Small jobs across Czechia that fit around school."
                              : "Post a job and pick from the people who apply."
                    }
                    PrimaryButton {
                        Layout.alignment: Qt.AlignVCenter
                        text: root.isWorker ? "Find work" : "Post a job"
                        icon: root.isWorker ? "search" : "plus"
                        onClicked: root.navigate(root.isWorker ? "find" : "post")
                    }
                    TextButton {
                        Layout.alignment: Qt.AlignVCenter
                        text: root.isWorker ? "My applications" : "My jobs"
                        link: true
                        trailingIcon: "arrow-right"
                        onClicked: root.navigate(root.isWorker ? "applications" : "myJobs")
                    }
                }
            }

            // ---------------- Figures ----------------
            // A hairline above the stats separates the greeting from the
            // working part of the page.
            Divider {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXXL
                opacity: figures.opacity
            }
            Flow {
                id: figures
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                spacing: Theme.spacingXXL
                opacity: 0
                transform: Translate { id: figuresRise; y: Theme.motionOffset }
                Accessible.role: Accessible.Grouping
                Accessible.name: "Summary"

                // Worker
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isWorker
                    title: "applications"
                    value: String(root.appCounts.total || 0)
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isWorker
                    leadingRule: true
                    title: "completed"
                    value: String(root.appCounts.completed || 0)
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isWorker
                    leadingRule: true
                    title: "upcoming"
                    value: String(root.upcoming.length)
                }
                // Employer
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isEmployer
                    title: "active jobs"
                    value: root._jobsTick >= 0 ? String(root._activeJobs()) : ""
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isEmployer
                    leadingRule: true
                    objectName: "newApplicantsStat"
                    title: "new applicants"
                    value: root._applicationsTick >= 0 && root._jobsTick >= 0 ? String(root._pendingReceived()) : ""
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isEmployer
                    leadingRule: true
                    title: "average rating"
                    value: {
                        if (root._reviewsTick < 0) return "—";
                        var avg = App.reviews.averageRating(App.session.currentUserId);
                        return avg > 0 ? avg.toFixed(1) : "—";
                    }
                    sub: {
                        if (root._reviewsTick < 0) return "";
                        return App.reviews.averageRating(App.session.currentUserId) > 0 ? "from workers" : "no ratings yet";
                    }
                }
                // Both
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    leadingRule: true
                    title: root.isWorker ? "earned this month" : "paid this month"
                    value: root.earnings.thisMonthDisplay || root._formatCzk(0)
                    sub: root.demoMode ? "demo figures, no real payments" : "paid directly, not through Gigvanta"
                }
            }

            // ---------------- Columns ----------------
            GridLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing3XL
                columns: root.wide ? 2 : 1
                columnSpacing: root.columnGap
                rowSpacing: Theme.spacing3XL

                // ===== Main column =====
                ColumnLayout {
                    Layout.alignment: Qt.AlignTop
                    Layout.fillWidth: true
                    Layout.preferredWidth: root.wide ? root.contentWidth - root.asideWidth - root.columnGap : root.contentWidth
                    spacing: 0

                    // ---- Employer: latest applications ----
                    SectionHeader {
                        visible: root.isEmployer
                        marker: true
                        title: "Latest applications"
                        count: App.receivedApps.count > 0 ? String(App.receivedApps.count) : ""
                        // Applications are handled in My jobs (Messages has none).
                        actionText: "Manage in My jobs"
                        onActionClicked: root.navigate("myJobs")
                    }
                    // Rows for the five shown only: the lists hold every
                    // application and every open job, and a hidden row for
                    // each froze Home for minutes with a few thousand jobs.
                    Repeater {
                        model: root.isEmployer ? latestApps : null
                        delegate: PageRow {
                            id: appRow
                            required property int index
                            required property int id
                            required property string workerName
                            required property int workerId
                            required property string workerAvatarColor
                            required property string jobTitle
                            required property bool isDemo
                            required property string status
                            required property string coverMessage
                            required property string updatedAtDisplay
                            required property int jobId
                            // Distinct names for the actions row, whose own
                            // properties would shadow the role names.
                            readonly property int appId: id
                            readonly property int appJobId: jobId
                            readonly property int appWorkerId: workerId
                            readonly property string appWorkerName: workerName
                            readonly property string appStatus: status
                            target: "user:" + workerId
                            accessibleName: workerName + ", " + Labels.statusLabel(status) + ", " + jobTitle

                            Avatar {
                                Layout.alignment: Qt.AlignTop
                                name: appRow.workerName
                                color: appRow.workerAvatarColor || Theme.accent
                                size: 32
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignTop
                                spacing: 4
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingMD
                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: Math.ceil(implicitWidth) + 4
                                        text: appRow.workerName
                                        color: Theme.text
                                        font.pixelSize: Theme.fontMD
                                        font.weight: Font.DemiBold
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                    }
                                    Badge {
                                        text: Labels.statusLabel(appRow.status)
                                        color: Labels.statusColor(appRow.status)
                                    }
                                    Item { Layout.fillWidth: true }
                                }
                                // Own line, so the action buttons can't squeeze it away.
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM
                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: Math.ceil(implicitWidth) + 4
                                        text: appRow.jobTitle
                                        color: Theme.text
                                        font.pixelSize: Theme.fontSM
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                    }
                                    DemoRibbon { visible: appRow.isDemo }
                                    Item { Layout.fillWidth: true }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    Layout.fillWidth: true
                                    visible: text.length > 0
                                    text: appRow.coverMessage
                                    color: Theme.textMuted
                                    font.pixelSize: Theme.fontSM
                                    font.family: Theme.fontFamily
                                    elide: Text.ElideRight
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: appRow.updatedAtDisplay
                                    color: Theme.textFaint
                                    font.pixelSize: Theme.fontXS
                                    font.family: Theme.fontFamily
                                }
                            }
                            ApplicantActions {
                                Layout.alignment: Qt.AlignTop
                                applicationId: appRow.appId
                                jobId: appRow.appJobId
                                workerId: appRow.appWorkerId
                                workerName: appRow.appWorkerName
                                jobTitle: appRow.jobTitle
                                status: appRow.appStatus
                                onNavigate: function(page) { root.navigate(page); }
                                onReviewRequested: function(workerId, jobId, name) { reviewDialog.openFor(workerId, jobId, name); }
                                onRejectRequested: function(appId) { stepDialog.openReject(appId); }
                                onCompleteRequested: function(appId) { stepDialog.openComplete(appId); }
                                onCancelRequested: function(appId) { cancelDialog.openFor(appId, "employer"); }
                            }
                        }
                    }
                    TextButton {
                        visible: root.isEmployer && App.receivedApps.count > 5
                        Layout.topMargin: Theme.spacingSM
                        text: "All " + App.receivedApps.count + " applications in My jobs"
                        link: true
                        trailingIcon: "arrow-right"
                        onClicked: root.navigate("myJobs")
                    }
                    EmptyState {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        visible: root.isEmployer && App.receivedApps.count === 0
                        title: "No applications yet"
                        body: "When workers apply to your jobs, they show up here."
                        icon: "inbox"
                        actionText: App.myPostedJobs.count > 0 ? "Post another job" : "Post a job"
                        actionStyle: "text"
                        onActionClicked: root.navigate("post")
                    }

                    Item { visible: root.isEmployer; implicitHeight: Theme.spacing3XL }

                    // ---- Upcoming jobs (both roles) ----
                    SectionHeader {
                        marker: root.isWorker   // the page's one section marker
                        title: "Upcoming jobs"
                        count: root.upcoming.length > 0 ? String(root.upcoming.length) : ""
                    }
                    Repeater {
                        model: root.upcoming
                        delegate: PageRow {
                            id: upRow
                            required property var modelData
                            target: "jobDetail:" + modelData.jobId
                            showChevron: true
                            rightPadding: Theme.spacingXL
                            accessibleName: modelData.jobTitle + ", with " + modelData.otherName
                                            + (modelData.isDemo ? ", demo listing" : "")

                            Avatar {
                                Layout.alignment: Qt.AlignTop
                                name: upRow.modelData.otherName
                                color: upRow.modelData.otherAvatarColor || Theme.accent
                                size: 32
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignTop
                                spacing: 6
                                TitleLine {
                                    title: upRow.modelData.jobTitle
                                    demo: !!upRow.modelData.isDemo
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingLG
                                    // The status badge follows the name; a long
                                    // name is cut short to leave room for it.
                                    Text {
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: Math.ceil(implicitWidth) + 1
                                        textFormat: Text.PlainText
                                        text: (root.isWorker ? "With " : "Worker: ") + upRow.modelData.otherName
                                        elide: Text.ElideRight
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSM
                                        font.family: Theme.fontFamily
                                    }
                                    Badge {
                                        text: Labels.statusLabel(upRow.modelData.status)
                                        color: Labels.statusColor(upRow.modelData.status)
                                    }
                                    Item { Layout.fillWidth: true }
                                }
                            }
                            PayFigure {
                                Layout.alignment: Qt.AlignTop
                                Layout.minimumWidth: 96
                                display: upRow.modelData.paymentDisplay || ""
                                paymentType: upRow.modelData.paymentType || ""
                            }
                        }
                    }
                    EmptyState {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        visible: root.upcoming.length === 0
                        title: "Nothing scheduled"
                        body: root.isWorker
                              ? "Jobs you're accepted for show up here."
                              : "Workers you accept show up here."
                        icon: "calendar"
                    }

                    // ---- Worker: recommended ----
                    Item { visible: root.isWorker; implicitHeight: Theme.spacing3XL }
                    SectionHeader {
                        visible: root.isWorker
                        title: "Recommended for you"
                        actionText: "See all"
                        actionIcon: ""
                        onActionClicked: root.navigate("find")
                    }
                    Repeater {
                        model: root.isWorker ? topRecommended : null   // "See all" opens the full list
                        delegate: JobCard {
                            required property int index
                            Layout.fillWidth: true
                            showDescription: false
                            showDivider: index < topRecommended.count - 1
                            jobData: App.recommended.get(index)
                            onClicked: root.navigate("jobDetail:" + jobData.id)
                            onEmployerClicked: root.navigate("user:" + jobData.employerId)
                            onSaveToggled: App.saved.toggle(jobData.id)
                            onApplyRequested: {
                                applyDialog.openFor(jobData.id, jobData.title)
                            }
                        }
                    }
                    EmptyState {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        visible: root.isWorker && App.recommended.count === 0
                        title: "Nothing recommended yet"
                        body: "Browse all open jobs to find one that fits."
                        icon: "search"
                        actionText: "Browse jobs"
                        actionStyle: "text"
                        onActionClicked: root.navigate("find")
                    }

                    // ---- Recently published ----
                    Item { implicitHeight: Theme.spacing3XL }
                    SectionHeader {
                        title: "Recently published"
                        actionText: "See all jobs"
                        onActionClicked: root.navigate("find")
                    }
                    Repeater {
                        model: latestJobs
                        delegate: PageRow {
                            id: recentRow
                            objectName: "recentJobRow"
                            required property int index
                            required property var model
                            showDivider: index < latestJobs.count - 1
                            target: "jobDetail:" + model.id
                            showChevron: true
                            rightPadding: Theme.spacingXL
                            accessibleName: model.title + (model.isDemo ? ", demo listing" : "")

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignTop
                                spacing: 6
                                TitleLine {
                                    title: recentRow.model.title
                                    demo: !!recentRow.model.isDemo
                                }
                                MetaLine {
                                    Layout.fillWidth: true
                                    parts: Labels.placeParts(recentRow.model.location, recentRow.model.remote, false)
                                        .concat([recentRow.model.category,
                                                 { icon: "clock", text: recentRow.model.createdAtDisplay }])
                                }
                            }
                            PayFigure {
                                Layout.alignment: Qt.AlignTop
                                Layout.minimumWidth: 96
                                display: recentRow.model.paymentDisplay || ""
                                paymentType: recentRow.model.paymentType || ""
                            }
                        }
                    }
                    EmptyState {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        visible: App.recentJobs.count === 0
                        title: "No jobs yet"
                        body: "No jobs have been published yet."
                        icon: "briefcase"
                    }
                }

                // ===== Aside =====
                ColumnLayout {
                    Layout.alignment: Qt.AlignTop
                    Layout.fillWidth: !root.wide
                    Layout.preferredWidth: root.asideWidth
                    // Stacked under the main column it stays a readable width.
                    Layout.maximumWidth: root.wide ? root.asideWidth : Math.min(root.contentWidth, 520)
                    spacing: 0

                    // ---- Categories (workers only; employers get Payments) ----
                    SectionHeader {
                        visible: root.isWorker
                        title: "Categories"
                        count: "open jobs"
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingSM
                        spacing: 0
                        visible: root.isWorker && App.categories.count > 0

                        Repeater {
                            model: App.categories
                            delegate: Item {
                                id: catRow
                                objectName: "homeCategoryRow"
                                required property string name
                                required property int index
                                readonly property int jobs: root.categoryCounts[name] || 0
                                // A category hidden in Settings has no jobs to show here.
                                visible: App.settings.prohibitedCategories.indexOf(name) < 0
                                Layout.fillWidth: true
                                implicitHeight: 38
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Link
                                Accessible.name: name + ", " + jobs + " open jobs"

                                // Opens Find work on this category alone: a search
                                // or filter left there turned "4 open jobs" here
                                // into "0 open jobs" there.
                                function activate() {
                                    App.allJobs.resetFilters();
                                    App.allJobs.category = catRow.name;
                                    root.navigate("find");
                                }
                                Keys.onReturnPressed: activate()
                                Keys.onEnterPressed: activate()
                                Keys.onSpacePressed: activate()

                                readonly property bool lit: catHover.hovered || catRow.activeFocus

                                HoverHandler { id: catHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: catRow.activate() }
                                FocusRing { target: catRow; targetRadius: Theme.radiusSM }

                                // Same translucent hover tint as the list rows.
                                Rectangle {
                                    anchors.fill: parent
                                    anchors.leftMargin: -Theme.spacingMD
                                    anchors.rightMargin: -Theme.spacingMD
                                    anchors.topMargin: 1
                                    anchors.bottomMargin: 1
                                    radius: Theme.radiusSM
                                    color: catHover.hovered ? Theme.hover : "transparent"
                                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    anchors.left: parent.left
                                    anchors.right: catChevron.left
                                    anchors.rightMargin: Theme.spacingMD
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: catRow.name
                                    color: catRow.lit ? Theme.accentText : Theme.text
                                    font.pixelSize: Theme.fontMD
                                    font.weight: catRow.lit ? Font.DemiBold : Font.Normal
                                    font.family: Theme.fontFamily
                                    elide: Text.ElideRight
                                    Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                                }
                                // Forward chevron that slides in on hover / focus.
                                Icon {
                                    id: catChevron
                                    name: "chevron-right"
                                    size: 14
                                    color: Theme.accentText
                                    anchors.right: catCount.left
                                    anchors.rightMargin: Theme.spacingXS
                                    anchors.verticalCenter: parent.verticalCenter
                                    opacity: catRow.lit ? 1 : 0
                                    transform: Translate {
                                        x: catRow.lit ? 0 : -Theme.motionOffset / 2
                                        Behavior on x { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                                    }
                                    Behavior on opacity { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                                }
                                Text {
                                    id: catCount
                                    textFormat: Text.PlainText
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 32
                                    horizontalAlignment: Text.AlignRight
                                    text: String(catRow.jobs)
                                    color: catRow.jobs > 0 ? Theme.text : Theme.textFaint
                                    font.pixelSize: Theme.fontLG
                                    font.weight: Font.Medium
                                    font.family: Theme.headingFamily
                                }
                            }
                        }
                    }
                    TextButton {
                        visible: root.isWorker && App.settings.prohibitedCategories.length > 0
                        Layout.topMargin: Theme.spacingSM
                        text: App.settings.prohibitedCategories.length
                              + (App.settings.prohibitedCategories.length === 1 ? " category" : " categories")
                              + " hidden in Settings"
                        fontSize: Theme.fontSM
                        muted: true
                        onClicked: root.navigate("settings")
                    }
                    EmptyState {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        visible: root.isWorker && App.categories.count === 0
                        title: "No categories yet"
                        body: "Categories appear once the catalogue is loaded."
                        icon: "briefcase"
                    }

                    // ---- Earnings / payments ----
                    Item { visible: root.isWorker; implicitHeight: Theme.spacing3XL }
                    SectionHeader {
                        title: root.isWorker ? "Earnings" : "Payments"
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingMD
                        spacing: Theme.spacingLG
                        ColumnLayout {
                            spacing: 0
                            Text {
                                textFormat: Text.PlainText
                                text: (root.isWorker ? root.earnings.totalDisplay : root.earnings.spentDisplay) || root._formatCzk(0)
                                color: Theme.text
                                font.pixelSize: Theme.fontXXL
                                font.weight: Font.Bold
                                font.letterSpacing: Theme.tracking(Theme.fontXXL)
                                font.family: Theme.headingFamily
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: root.isWorker ? "earned in total" : "paid in total"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                        }
                        Item { Layout.fillWidth: true }
                    }
                    BarChart {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 420
                        Layout.topMargin: Theme.spacingLG
                        objectName: "paymentsChart"
                        chartHeight: 96
                        values: root.monthly.map(function (m) { return m.amount; })
                        // Money, shortened to fit a bar ("12,5 tis. Kč"); the
                        // headline above has the exact total.
                        formatValue: function (v) { return App.applications.formatMoneyShort(v); }
                        labels: root.monthly.map(function (m) { return m.label; })
                        Accessible.name: (root.isWorker ? "Earnings" : "Payments") + " per month, last six months"
                    }
                    Caption {
                        Layout.topMargin: Theme.spacingMD
                        text: {
                            var n = root.earnings.completedCount || 0;
                            var jobs = n === 1 ? "1 completed job" : n + " completed jobs";
                            return "Per month, from " + jobs + ". Gigvanta doesn't handle money; employers pay workers directly."
                                   + (root.demoMode ? " Demo figures." : "");
                        }
                    }

                    // ---- Activity ----
                    Item { implicitHeight: Theme.spacing3XL }
                    SectionHeader {
                        title: root.isWorker ? "Applications sent" : "Applications received"
                        count: "last 7 days"
                    }
                    BarChart {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 420
                        Layout.topMargin: Theme.spacingLG
                        chartHeight: 80
                        values: {
                            if (root._applicationsTick < 0) return [];
                            return root.isWorker
                                   ? root._bucketModel(App.myApplications)
                                   : root._bucketModel(App.receivedApps);
                        }
                        labels: root._dayLabels()
                    }

                }
            }
        }
    }
}
