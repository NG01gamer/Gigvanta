import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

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

    function _formatCzk(amount) {
        return Math.round(amount).toLocaleString(Qt.locale(), "f", 0) + " Kč";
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

    ScrollView {
        id: scroller
        anchors.fill: parent
        clip: true
        contentWidth: availableWidth

        ColumnLayout {
            id: mainCol
            width: scroller.availableWidth
            spacing: Theme.spacingXL

            // Outer margin spacer via Item wrappers
            Item { Layout.fillWidth: true; implicitHeight: Theme.spacingXL - Theme.spacingXL /* 0 */ }

            // ---------------- Section 1 — Hero greeting ----------------
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "Hi, " + root.userName
                        color: Theme.text
                        font.pixelSize: Theme.fontHero
                        font.bold: true
                        font.family: Theme.headingFamily
                        wrapMode: Text.Wrap
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.isWorker
                              ? "Find small jobs around Prague that fit your schedule."
                              : "Post a job and pick from the people who apply."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontLG
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD

                        PrimaryButton {
                            text: root.isWorker ? "Explore jobs" : "Post a job"
                            icon: root.isWorker ? "search" : "square-pen"
                            onClicked: root.navigate(root.isWorker ? "find" : "post")
                        }

                        SecondaryButton {
                            visible: root.isWorker
                            text: "My applications"
                            onClicked: root.navigate("applications")
                        }

                        SecondaryButton {
                            visible: root.isEmployer
                            text: "My jobs"
                            onClicked: root.navigate("myJobs")
                        }

                        Item { Layout.fillWidth: true }
                    }
                }
            }

            // ---------------- Section 2 — Stat cards ----------------
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL
                spacing: Theme.spacingLG

                // Worker stats
                StatCard {
                    visible: root.isWorker
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "Applications"
                    value: (root._applicationsTick, String(App.myApplications.count))
                    sub: "Sent to employers"
                    trend: "neutral"
                }
                StatCard {
                    visible: root.isWorker
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "Completed"
                    value: (root._applicationsTick, String(root._completedCount()))
                    sub: "Jobs delivered"
                    trend: root._completedCount() > 0 ? "up" : "neutral"
                }
                StatCard {
                    visible: root.isWorker
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "Upcoming"
                    value: String(root.upcoming.length)
                    sub: "Accepted or in progress"
                    trend: root.upcoming.length > 0 ? "up" : "neutral"
                }

                // Employer stats
                StatCard {
                    visible: root.isEmployer
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "Active jobs"
                    value: (root._jobsTick, String(App.myPostedJobs.count))
                    sub: "Currently posted"
                    trend: "neutral"
                }
                StatCard {
                    visible: root.isEmployer
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "New applicants"
                    value: (root._applicationsTick, String(root._pendingReceived()))
                    sub: "Awaiting review"
                    trend: root._pendingReceived() > 0 ? "up" : "neutral"
                }
                StatCard {
                    visible: root.isEmployer
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    title: "Avg rating"
                    value: {
                        root._reviewsTick;
                        var avg = App.reviews.averageRating(App.session.currentUserId);
                        return avg > 0 ? ("★ " + avg.toFixed(1)) : "—";
                    }
                    sub: "From workers"
                    trend: "neutral"
                }
            }

            // ---------------- Upcoming jobs + earnings overview ----------------
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL
                spacing: Theme.spacingLG

                Card {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 3
                    Layout.fillHeight: true

                    ColumnLayout {
                        anchors.fill: parent
                        spacing: Theme.spacingMD

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "Upcoming jobs"
                            color: Theme.text
                            font.pixelSize: Theme.fontXL
                            font.bold: true
                            font.family: Theme.headingFamily
                        }

                        Repeater {
                            model: root.upcoming
                            delegate: Rectangle {
                                id: upRow
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: upLayout.implicitHeight + Theme.spacingSM * 2
                                radius: Theme.radiusMD
                                color: upHover.hovered ? Theme.surfaceAlt : "transparent"
                                HoverHandler { id: upHover; cursorShape: Qt.PointingHandCursor }
                                TapHandler { onTapped: root.navigate("jobDetail:" + upRow.modelData.jobId) }

                                RowLayout {
                                    id: upLayout
                                    anchors.fill: parent
                                    anchors.margins: Theme.spacingSM
                                    spacing: Theme.spacingMD

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            text: upRow.modelData.jobTitle
                                            color: Theme.text
                                            font.pixelSize: Theme.fontMD
                                            font.bold: true
                                            font.family: Theme.fontFamily
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            text: "With " + upRow.modelData.otherName + "  ·  " + upRow.modelData.paymentDisplay
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontSM
                                            font.family: Theme.fontFamily
                                            elide: Text.ElideRight
                                        }
                                    }
                                    DemoRibbon { visible: !!upRow.modelData.isDemo }
                                    Badge {
                                        text: Labels.statusLabel(upRow.modelData.status)
                                        color: Labels.statusColor(upRow.modelData.status)
                                    }
                                }
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root.upcoming.length === 0
                            text: root.isWorker
                                  ? "Nothing scheduled yet. Jobs you're accepted for will show up here."
                                  : "Nothing scheduled yet. Workers you accept will show up here."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                        Item { Layout.fillHeight: true }
                    }
                }

                Card {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 2
                    Layout.fillHeight: true

                    ColumnLayout {
                        anchors.fill: parent
                        spacing: Theme.spacingMD

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacingSM
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: root.isWorker ? "Earnings" : "Payments"
                                color: Theme.text
                                font.pixelSize: Theme.fontXL
                                font.bold: true
                                font.family: Theme.headingFamily
                                elide: Text.ElideRight
                            }
                            Tag {
                                visible: root.demoMode
                                text: root.isWorker ? "Demo earnings" : "Demo payments"
                            }
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            columns: 2
                            columnSpacing: Theme.spacingLG
                            rowSpacing: Theme.spacingXS

                            Text {
                                textFormat: Text.PlainText
                                text: "This month"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: root.isWorker ? "Total earned" : "Total paid"
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: root.earnings.thisMonthDisplay || root._formatCzk(0)
                                color: Theme.text
                                font.pixelSize: Theme.fontXXL
                                font.bold: true
                                font.family: Theme.headingFamily
                                elide: Text.ElideRight
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.fillWidth: true
                                text: (root.isWorker ? root.earnings.totalDisplay : root.earnings.spentDisplay) || root._formatCzk(0)
                                color: Theme.text
                                font.pixelSize: Theme.fontXXL
                                font.bold: true
                                font.family: Theme.headingFamily
                                elide: Text.ElideRight
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: {
                                var n = root.earnings.completedCount || 0;
                                var jobs = n === 1 ? "1 completed job" : n + " completed jobs";
                                return "From " + jobs + ". MicroWork doesn't handle real money; employers pay workers directly.";
                            }
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                        Item { Layout.fillHeight: true }
                    }
                }
            }

            // ---------------- Section 3 — Popular categories ----------------
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "Popular categories"
                        color: Theme.text
                        font.pixelSize: Theme.fontXL
                        font.bold: true
                        font.family: Theme.headingFamily
                    }

                    // Horizontal strip: arrows and edge fades show there's more,
                    // and a normal mouse wheel scrolls it sideways.
                    Item {
                        Layout.fillWidth: true
                        implicitHeight: catRow.implicitHeight + Theme.spacingSM
                        visible: App.categories.count > 0

                        readonly property bool canLeft: catFlick.contentX > 1
                        readonly property bool canRight: catFlick.contentX < catFlick.contentWidth - catFlick.width - 1

                        function scrollBy(dx) {
                            var maxX = Math.max(0, catFlick.contentWidth - catFlick.width);
                            catFlick.contentX = Math.max(0, Math.min(maxX, catFlick.contentX + dx));
                        }

                        Flickable {
                            id: catFlick
                            anchors.fill: parent
                            contentWidth: catRow.implicitWidth
                            contentHeight: catRow.implicitHeight
                            clip: true
                            flickableDirection: Flickable.HorizontalFlick
                            boundsBehavior: Flickable.StopAtBounds

                            Row {
                                id: catRow
                                spacing: Theme.spacingSM
                                anchors.verticalCenter: parent.verticalCenter

                                Repeater {
                                    model: App.categories

                                    delegate: Tag {
                                        required property string name
                                        required property string key
                                        required property string icon
                                        text: (icon ? icon + "  " : "") + name
                                        interactive: true
                                        onClicked: {
                                            App.allJobs.category = name;
                                            root.navigate("find");
                                        }
                                    }
                                }
                            }
                        }

                        // Turns a vertical wheel into sideways scrolling; at either end
                        // the wheel goes back to scrolling the page.
                        MouseArea {
                            anchors.fill: parent
                            acceptedButtons: Qt.NoButton
                            onWheel: function(wheel) {
                                var d = Math.abs(wheel.angleDelta.x) > Math.abs(wheel.angleDelta.y) ? wheel.angleDelta.x : wheel.angleDelta.y;
                                var before = catFlick.contentX;
                                parent.scrollBy(-d);
                                wheel.accepted = catFlick.contentX !== before;
                            }
                        }

                        // Edge fades
                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 56
                            visible: parent.canLeft
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: Theme.surface }
                                GradientStop { position: 1.0; color: Qt.rgba(Theme.surface.r, Theme.surface.g, Theme.surface.b, 0) }
                            }
                        }
                        Rectangle {
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 56
                            visible: parent.canRight
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: Qt.rgba(Theme.surface.r, Theme.surface.g, Theme.surface.b, 0) }
                                GradientStop { position: 1.0; color: Theme.surface }
                            }
                        }

                        IconButton {
                            objectName: "categoriesLeft"
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            diameter: 32
                            raised: true
                            icon: "chevron-left"
                            visible: parent.canLeft
                            onClicked: parent.scrollBy(-catFlick.width * 0.7)
                        }
                        IconButton {
                            objectName: "categoriesRight"
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            diameter: 32
                            raised: true
                            icon: "chevron-right"
                            visible: parent.canRight
                            onClicked: parent.scrollBy(catFlick.width * 0.7)
                        }
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        visible: App.categories.count === 0
                        title: "No categories yet"
                        body: "Categories will appear once the catalog is seeded."
                        icon: "users"
                    }
                }
            }

            // ---------------- Section 4 — Recommended / Received ----------------
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: root.isWorker ? "Recommended for you" : "Latest applications"
                            color: Theme.text
                            font.pixelSize: Theme.fontXL
                            font.bold: true
                            font.family: Theme.headingFamily
                        }
                        SecondaryButton {
                            visible: root.isWorker
                            text: "See all"
                            onClicked: root.navigate("find")
                        }
                        SecondaryButton {
                            visible: root.isEmployer
                            text: "Open inbox"
                            onClicked: root.navigate("messages")
                        }
                    }

                    // Worker: Recommended jobs list
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingMD
                        visible: root.isWorker

                        Repeater {
                            model: root.isWorker ? App.recommended : null
                            delegate: JobCard {
                                Layout.fillWidth: true
                                visible: index < 3   // "See all" opens the full list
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
                            visible: root.isWorker && App.recommended.count === 0
                            title: "Nothing recommended yet"
                            body: "Browse the full marketplace to find jobs that fit."
                            icon: "users"
                            actionText: "Browse jobs"
                            onActionClicked: root.navigate("find")
                        }
                    }

                    // Employer: received applications
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacingSM
                        visible: root.isEmployer

                        Repeater {
                            model: root.isEmployer ? App.receivedApps : null
                            delegate: Card {
                                Layout.fillWidth: true
                                required property int index
                                required property int id
                                required property string workerName
                                required property int workerId
                                required property string jobTitle
                                required property string status
                                required property string coverMessage
                                required property int jobId
                                // Distinct names for the actions row, whose own
                                // properties would shadow the role names.
                                readonly property int appId: id
                                readonly property int appJobId: jobId
                                readonly property int appWorkerId: workerId
                                readonly property string appWorkerName: workerName
                                readonly property string appStatus: status

                                RowLayout {
                                    anchors.fill: parent
                                    spacing: Theme.spacingMD

                                    Avatar {
                                        name: workerName
                                        size: 44
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.navigate("user:" + workerId)
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: Theme.spacingXS
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            text: workerName
                                            color: Theme.text
                                            font.pixelSize: Theme.fontMD
                                            font.bold: true
                                            font.family: Theme.fontFamily
                                            elide: Text.ElideRight
                                        }
                                        // Own line, so the action buttons can't squeeze it away.
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            text: jobTitle
                                            color: Theme.text
                                            font.pixelSize: Theme.fontSM
                                            font.family: Theme.fontFamily
                                            wrapMode: Text.Wrap
                                            maximumLineCount: 2
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            textFormat: Text.PlainText
                                            Layout.fillWidth: true
                                            text: coverMessage
                                            color: Theme.textMuted
                                            font.pixelSize: Theme.fontSM
                                            font.family: Theme.fontFamily
                                            elide: Text.ElideRight
                                            maximumLineCount: 2
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Badge {
                                        text: Labels.statusLabel(status)
                                        color: Labels.statusColor(status)
                                    }

                                    ApplicantActions {
                                        applicationId: appId
                                        jobId: appJobId
                                        workerId: appWorkerId
                                        workerName: appWorkerName
                                        status: appStatus
                                        onNavigate: function(page) { root.navigate(page); }
                                    }
                                }
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            visible: root.isEmployer && App.receivedApps.count === 0
                            title: "No applications yet"
                            body: "Once workers apply to your jobs they'll show up here."
                            icon: "message-square"
                            actionText: "Post another job"
                            onActionClicked: root.navigate("post")
                        }
                    }
                }
            }

            // ---------------- Section 5 — Activity chart ----------------
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingMD

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.isWorker ? "Applications per day" : "Received per day"
                        color: Theme.text
                        font.pixelSize: Theme.fontXL
                        font.bold: true
                        font.family: Theme.headingFamily
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: "Last 7 days"
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                    }

                    BarChart {
                        Layout.fillWidth: true
                        chartHeight: 160
                        barColor: Theme.accent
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

            // ---------------- Recently published ----------------
            Card {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.spacingXL
                Layout.rightMargin: Theme.spacingXL

                ColumnLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingSM

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "Recently published"
                            color: Theme.text
                            font.pixelSize: Theme.fontXL
                            font.bold: true
                            font.family: Theme.headingFamily
                        }
                        SecondaryButton {
                            text: "See all jobs"
                            onClicked: root.navigate("find")
                        }
                    }

                    Repeater {
                        model: App.recentJobs
                        delegate: Rectangle {
                            id: recentRow
                            required property int index
                            required property var model
                            visible: index < 5
                            Layout.fillWidth: true
                            implicitHeight: visible ? recentLayout.implicitHeight + Theme.spacingSM * 2 : 0
                            radius: Theme.radiusMD
                            color: recentHover.hovered ? Theme.surfaceAlt : "transparent"
                            HoverHandler { id: recentHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: root.navigate("jobDetail:" + recentRow.model.id) }

                            RowLayout {
                                id: recentLayout
                                anchors.fill: parent
                                anchors.margins: Theme.spacingSM
                                spacing: Theme.spacingMD

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        text: recentRow.model.title
                                        color: Theme.text
                                        font.pixelSize: Theme.fontMD
                                        font.bold: true
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.fillWidth: true
                                        text: recentRow.model.category + "  ·  " + (recentRow.model.location || "Remote")
                                              + (recentRow.model.remote ? "  ·  Remote" : "  ·  In person")
                                              + "  ·  " + recentRow.model.createdAtDisplay
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSM
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                    }
                                }
                                DemoRibbon { visible: !!recentRow.model.isDemo }
                                Badge {
                                    text: recentRow.model.paymentDisplay
                                    color: Theme.accent
                                }
                            }
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        visible: App.recentJobs.count === 0
                        text: "No jobs have been published yet."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                    }
                }
            }

            // Bottom spacer
            Item { Layout.fillWidth: true; implicitHeight: Theme.spacingXL }
        }
    }
}
