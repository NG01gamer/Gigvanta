import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Home: a greeting line, one row of figures, then two columns of sections
// (rows divided by hairlines) that fold into one column on narrow windows.
Item {
    id: root

    signal navigate(string page)

    readonly property bool isWorker: App.session.currentUserRole === "worker"
    readonly property bool isEmployer: App.session.currentUserRole === "employer"
    readonly property string userName: App.session.currentUserName

    // -------- Buckets for the activity chart --------
    function _dayBucket(unixSecs) {
        // Returns offset in days from today (0 = today, 6 = six days ago). -1 if out of range.
        var now = new Date();
        var midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000;
        var diff = Math.floor((midnight - unixSecs) / 86400);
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

    function _completedCount() {
        var n = App.myApplications.count;
        var c = 0;
        for (var i = 0; i < n; ++i) {
            var r = App.myApplications.get(i);
            if (r && String(r.status) === "completed") c += 1;
        }
        return c;
    }

    // Accepted / in-progress jobs and the payment totals (from transactions).
    readonly property var upcoming: { root._applicationsTick; App.session.currentUserId; return App.applications.upcomingJobs(); }
    readonly property var earnings: { root._applicationsTick; App.session.currentUserId; return App.applications.earningsSummary(); }
    readonly property var monthly: { root._applicationsTick; App.session.currentUserId; return App.applications.earningsByMonth(6); }
    readonly property bool demoMode: !App.online.active

    function _pendingReceived() {
        var n = App.receivedApps.count;
        var c = 0;
        for (var i = 0; i < n; ++i) {
            var r = App.receivedApps.get(i);
            if (r && String(r.status) === "pending") c += 1;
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
        root._jobsTick;
        var counts = {};
        var n = App.recentJobs.count;
        for (var i = 0; i < n; ++i) {
            var r = App.recentJobs.get(i);
            if (r && r.category) counts[r.category] = (counts[r.category] || 0) + 1;
        }
        return counts;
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

    // Same apply flow as Find Work and Job details, without leaving Home.
    MwDialog {
        id: applyDialog
        objectName: "homeApplyDialog"
        property int targetJobId: 0
        property string targetTitle: ""
        title: "Apply for " + (targetTitle || "this job")
        body: "Introduce yourself and say why you're a fit."
        confirmText: "Send application"
        cancelText: "Cancel"

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            MwTextArea {
                id: coverField
                Layout.fillWidth: true
                labelText: "Cover message"
                placeholder: "Hi there, I'd like to help with your project because…"
            }
        }

        onAccepted: {
            App.applications.apply(applyDialog.targetJobId, coverField.text)
            coverField.text = ""
        }
        onRejected: coverField.text = ""
    }

    // ---------- Row pieces ----------

    // A plain list row on the page: hover tint a little wider than the
    // text column, a hairline below, the whole row opens `target`.
    component ListRow: Item {
        id: listRow
        property string target: ""
        property bool showDivider: true
        default property alias content: rowBody.data
        Layout.fillWidth: true
        implicitHeight: rowBody.implicitHeight + 28 + (showDivider ? 1 : 0)
        activeFocusOnTab: target.length > 0
        Keys.onReturnPressed: if (target) root.navigate(target)
        Keys.onEnterPressed: if (target) root.navigate(target)

        Rectangle {
            anchors.fill: parent
            anchors.leftMargin: -Theme.spacingSM
            anchors.rightMargin: -Theme.spacingSM
            anchors.bottomMargin: listRow.showDivider ? 1 : 0
            color: Theme.surfaceAlt
            visible: rowHover.hovered && listRow.target.length > 0
        }
        FocusRing { target: listRow; radius: Theme.radiusSM }
        HoverHandler { id: rowHover; cursorShape: listRow.target ? Qt.PointingHandCursor : Qt.ArrowCursor }
        TapHandler { enabled: listRow.target.length > 0; onTapped: root.navigate(listRow.target) }

        RowLayout {
            id: rowBody
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 14
            spacing: Theme.spacingLG
        }
        Divider {
            visible: listRow.showDivider
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
        }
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
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingLG

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        // First name for people; organisations keep their full name.
                        text: "Hi, " + (root.isWorker ? root.userName.split(" ")[0] : root.userName)
                        color: Theme.text
                        font.pixelSize: Theme.fontXXL
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(Theme.fontXXL)
                        font.family: Theme.headingFamily
                        elide: Text.ElideRight
                        Accessible.role: Accessible.Heading
                    }
                    Caption {
                        font.pixelSize: Theme.fontMD
                        wrapMode: Text.NoWrap
                        elide: Text.ElideRight
                        text: root.isWorker
                              ? "Small jobs around Prague that fit around school."
                              : "Post a job and pick from the people who apply."
                    }
                }

                PrimaryButton {
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: Theme.spacingXS
                    text: root.isWorker ? "Find work" : "Post a job"
                    icon: root.isWorker ? "search" : "plus"
                    onClicked: root.navigate(root.isWorker ? "find" : "post")
                }
                TextButton {
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: Theme.spacingXS + 2
                    text: root.isWorker ? "My applications" : "My jobs"
                    onClicked: root.navigate(root.isWorker ? "applications" : "myJobs")
                }
            }

            // ---------------- Figures ----------------
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXXL
                spacing: Theme.spacingXXL
                Accessible.role: Accessible.Grouping
                Accessible.name: "Summary"

                // Worker
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isWorker
                    title: "applications"
                    value: (root._applicationsTick, String(App.myApplications.count))
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isWorker
                    leadingRule: true
                    title: "completed"
                    value: (root._applicationsTick, String(root._completedCount()))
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
                    value: (root._jobsTick, String(root._activeJobs()))
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isEmployer
                    leadingRule: true
                    title: "new applicants"
                    value: (root._applicationsTick, String(root._pendingReceived()))
                }
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    visible: root.isEmployer
                    leadingRule: true
                    title: "average rating"
                    value: {
                        root._reviewsTick;
                        var avg = App.reviews.averageRating(App.session.currentUserId);
                        return avg > 0 ? avg.toFixed(1) : "—";
                    }
                    sub: {
                        root._reviewsTick;
                        return App.reviews.averageRating(App.session.currentUserId) > 0 ? "from workers" : "no ratings yet";
                    }
                }
                // Both
                StatCard {
                    width: implicitWidth + 6   // variable-font metrics round down
                    leadingRule: true
                    title: root.isWorker ? "earned this month" : "paid this month"
                    value: root.earnings.thisMonthDisplay || root._formatCzk(0)
                    sub: root.demoMode ? "demo figures, no real payments" : "paid directly, not through MicroWork"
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
                        title: "Latest applications"
                        count: App.receivedApps.count > 0 ? String(App.receivedApps.count) : ""
                        actionText: "Open inbox"
                        onActionClicked: root.navigate("messages")
                    }
                    Repeater {
                        model: root.isEmployer ? App.receivedApps : null
                        delegate: ListRow {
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
                            visible: index < 5
                            target: "user:" + workerId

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
                                status: appRow.appStatus
                                onNavigate: function(page) { root.navigate(page); }
                            }
                        }
                    }
                    TextButton {
                        visible: root.isEmployer && App.receivedApps.count > 5
                        Layout.topMargin: Theme.spacingSM
                        text: "All " + App.receivedApps.count + " applications in My jobs"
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
                        actionText: "Post another job"
                        actionStyle: "text"
                        onActionClicked: root.navigate("post")
                    }

                    Item { visible: root.isEmployer; implicitHeight: Theme.spacing3XL }

                    // ---- Upcoming jobs (both roles) ----
                    SectionHeader {
                        title: "Upcoming jobs"
                        count: root.upcoming.length > 0 ? String(root.upcoming.length) : ""
                    }
                    Repeater {
                        model: root.upcoming
                        delegate: ListRow {
                            id: upRow
                            required property var modelData
                            target: "jobDetail:" + modelData.jobId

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
                                    MetaLine {
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: implicitWidth
                                        parts: [ (root.isWorker ? "With " : "Worker: ") + upRow.modelData.otherName ]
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
                        model: root.isWorker ? App.recommended : null
                        delegate: JobCard {
                            required property int index
                            Layout.fillWidth: true
                            visible: index < 3   // "See all" opens the full list
                            showDescription: false
                            showDivider: index < Math.min(3, App.recommended.count) - 1
                            jobData: App.recommended.get(index)
                            onClicked: root.navigate("jobDetail:" + jobData.id)
                            onEmployerClicked: root.navigate("user:" + jobData.employerId)
                            onSaveToggled: App.saved.toggle(jobData.id)
                            onApplyRequested: {
                                applyDialog.targetJobId = jobData.id
                                applyDialog.targetTitle = jobData.title
                                applyDialog.open()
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
                        model: App.recentJobs
                        delegate: ListRow {
                            id: recentRow
                            required property int index
                            required property var model
                            visible: index < 5
                            showDivider: index < Math.min(5, App.recentJobs.count) - 1
                            target: "jobDetail:" + model.id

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
                                    parts: [
                                        { icon: "map-pin", text: recentRow.model.location || "Remote" },
                                        recentRow.model.category,
                                        recentRow.model.remote ? "Remote" : "In person",
                                        { icon: "clock", text: recentRow.model.createdAtDisplay }
                                    ]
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
                                required property string name
                                required property int index
                                readonly property int jobs: root.categoryCounts[name] || 0
                                Layout.fillWidth: true
                                implicitHeight: 32
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Link
                                Accessible.name: name + ", " + jobs + " open jobs"

                                function activate() {
                                    App.allJobs.category = catRow.name;
                                    root.navigate("find");
                                }
                                Keys.onReturnPressed: activate()
                                Keys.onEnterPressed: activate()
                                Keys.onSpacePressed: activate()

                                HoverHandler { id: catHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: catRow.activate() }
                                FocusRing { target: catRow; radius: Theme.radiusSM }

                                Text {
                                    textFormat: Text.PlainText
                                    anchors.left: parent.left
                                    anchors.right: catCount.left
                                    anchors.rightMargin: Theme.spacingMD
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: catRow.name
                                    color: catHover.hovered ? Theme.accentText : Theme.text
                                    font.pixelSize: Theme.fontMD
                                    font.family: Theme.fontFamily
                                    font.underline: catHover.hovered
                                    elide: Text.ElideRight
                                }
                                Text {
                                    id: catCount
                                    textFormat: Text.PlainText
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 32
                                    horizontalAlignment: Text.AlignRight
                                    text: String(catRow.jobs)
                                    color: catRow.jobs > 0 ? Theme.textMuted : Theme.textFaint
                                    font.pixelSize: Theme.fontMD
                                    font.family: Theme.fontFamily
                                }
                            }
                        }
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
                        chartHeight: 96
                        values: root.monthly.map(function (m) { return Math.round(m.amount); })
                        labels: root.monthly.map(function (m) { return m.label; })
                        Accessible.name: (root.isWorker ? "Earnings" : "Payments") + " per month, last six months"
                    }
                    Caption {
                        Layout.topMargin: Theme.spacingMD
                        text: {
                            var n = root.earnings.completedCount || 0;
                            var jobs = n === 1 ? "1 completed job" : n + " completed jobs";
                            return "Per month, from " + jobs + ". MicroWork doesn't handle money; employers pay workers directly."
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
                            root._applicationsTick;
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
