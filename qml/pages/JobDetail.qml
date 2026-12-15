import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    objectName: "jobDetailPage"

    property int jobId: 0
    property var job: ({})

    signal navigate(string page)
    signal back()

    // Re-evaluated whenever `job` is reloaded (on save / application changes).
    readonly property bool saved: { root.job; return !!(root.job && root.job.id) && App.saved.isSaved(root.job.id); }
    readonly property bool isOwnJob: !!(root.job && root.job.employerId) && root.job.employerId === App.session.currentUserId
    // jobById() returns {} for an unknown id and { id, unavailable: true } for a
    // job this person may not see (age limit, blocked employer, hidden by reports).
    readonly property bool loaded: !!(root.job && root.job.id) && !root.job.unavailable
    readonly property bool isOpen: !root.job || !root.job.status || root.job.status === "open"
    // An open job whose last day has passed (the night closes it) takes no
    // more applications.
    readonly property bool takingApplications: root.isOpen && !(root.job && root.job.ended)


    ReportDialog { id: reportDialog; objectName: "reportDialog" }
    property int _reportTick: 0
    Connections {
        target: App.safety
        function onReported(kind, id) { root._reportTick++; }
    }

    MwDialog {
        id: blockDialog
        objectName: "blockDialog"
        title: "Block " + (root.job.employerName || "this employer") + "?"
        body: "You won't see their jobs, and neither of you will be able to message the other. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: {
            if (App.safety.block(root.job.employerId)) root.back()
        }

        // Where to get help at once: blocking stops the contact, not the danger.
        HelpLine {}
    }

    Connections {
        target: App.safety
        function onReported(kind, id) {
            if (kind === "job" && id === root.job.id) root.back()
        }
    }

    onJobIdChanged: job = App.jobs.jobById(jobId)
    Component.onCompleted: {
        if (jobId > 0 && (!job || !job.id))
            job = App.jobs.jobById(jobId)
    }

    Connections {
        target: App.applications
        function onApplicationsChanged() {
            // Force the apply button's visibility binding to re-evaluate.
            root.job = App.jobs.jobById(root.jobId)
        }
    }
    Connections {
        target: App.saved
        function onChanged() {
            root.job = App.jobs.jobById(root.jobId)
        }
    }
    // The employer may close, edit or delete the job meanwhile (here, or on
    // another device, which a sync brings in): show it as it is now.
    Connections {
        target: App.jobs
        function onJobsChanged() { root.job = App.jobs.jobById(root.jobId) }
    }
    Connections {
        target: App
        function onDataRefreshed() { root.job = App.jobs.jobById(root.jobId) }
    }

    ApplyDialog { id: applyDialog }

    readonly property int _gutter: Theme.gutter(root.width)
    // Main column + 300px aside side by side when there is room; otherwise
    // the aside becomes a row of actions under the title.
    readonly property bool _wide: root.width - 2 * _gutter >= 960
    // Width of the main column, worked out from the page rather than read
    // back from the layout: wrapped text whose height changes while a layout
    // is arranging it leaves that layout with a stale height.
    readonly property real _mainWidth: Math.max(0, Math.min(720,
        scroll.availableWidth - 2 * _gutter - (_wide ? 300 + Theme.spacing3XL : 0)))
    readonly property bool _isDemo: !!root.job && typeof root.job.description === "string"
                                    && root.job.description.indexOf("(Demo)") === 0
    readonly property real _rating: root.job && root.job.employerId ? App.reviews.averageRating(root.job.employerId) : 0
    readonly property bool _canApply: root.loaded
                                      && App.session.currentUserRole !== "employer"
                                      && root.job.employerId !== App.session.currentUserId

    function _metaParts() {
        if (!root.job) return [];
        var parts = Labels.placeParts(root.job.location, root.job.remote, true);
        // A job with a schedule says when on a line of its own (whenLine).
        if (!root.job.scheduleText) {
            var d = Labels.durationLabel(root.job.durationKind);
            if (root.job.duration) d = d ? d + " (" + root.job.duration + ")" : root.job.duration;
            if (d) parts.push({ icon: "clock", text: d });
        }
        var e = Labels.experienceLabel(root.job.experienceLevel);
        if (e) parts.push({ text: e });
        parts.push({ text: "Age " + (root.job.minAge || 15) + "+" });
        // A draft isn't posted yet (My jobs says the same).
        if (root.job.createdAtDisplay)
            parts.push({ icon: "calendar",
                         text: (root.job.status === "draft" ? "Draft created " : "Posted ") + root.job.createdAtDisplay });
        return parts;
    }

    // Pay figure, actions and the quieter text links; shown beside the job
    // on wide windows and under the title on narrow ones.
    Component {
        id: asideComponent
        ColumnLayout {
            id: aside
            spacing: Theme.spacingMD

            // The pay figure with a quiet caption saying what kind of pay it is.
            ColumnLayout {
                spacing: 2
                Layout.bottomMargin: Theme.spacingXS
                visible: !!root.job.paymentDisplay

                Text {
                    textFormat: Text.PlainText
                    text: root.job.paymentType === "fixed" ? "Fixed price" : "Hourly rate"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.weight: Font.Medium
                    font.family: Theme.fontFamily
                }
                PayFigure {
                    id: payFigure
                    display: root.job.paymentDisplay ? root.job.paymentDisplay : ""
                    paymentType: root.job.paymentType ? root.job.paymentType : ""
                    size: Theme.fontXXL
                    inline: true
                    alignment: Qt.AlignLeft
                }
            }

            // A full-width stack in the aside; one row under the title.
            GridLayout {
                id: actions
                Layout.fillWidth: root._wide
                columns: root._wide ? 1 : 6
                columnSpacing: Theme.spacingSM
                rowSpacing: Theme.spacingSM

                PrimaryButton {
                    Layout.fillWidth: root._wide
                    objectName: "applyButton"
                    // Where the worker's application stands, not just that
                    // there is one (an accepted one said "Already applied").
                    readonly property string status: { root.job; return App.applications.myApplicationStatus(root.job.id ? root.job.id : 0); }
                    readonly property bool applied: status !== ""
                    text: {
                        switch (status) {
                        case "pending": return "Already applied";
                        case "accepted": return "Application accepted";
                        case "in_progress": return "Job in progress";
                        case "completed": return "Job completed";
                        case "rejected": return "Application not accepted";
                        case "cancelled": return "Work cancelled";
                        }
                        return root.takingApplications ? "Apply" : "Not taking applications";
                    }
                    enabled: visible && !applied && root.takingApplications
                    visible: root._canApply
                    onClicked: applyDialog.openFor(root.job.id, root.job.title)
                }

                // Saving is for workers; employers have no Saved Jobs page.
                SecondaryButton {
                    objectName: "saveJobButton"
                    Layout.fillWidth: root._wide
                    visible: root.loaded && App.session.currentUserRole !== "employer"
                    text: root.saved ? "Saved" : "Save"
                    icon: "star"
                    iconFilled: root.saved
                    onClicked: {
                        if (root.job && root.job.id)
                            App.saved.toggle(root.job.id)
                    }
                }

                // The employer's own job: manage it instead.
                PrimaryButton {
                    Layout.fillWidth: root._wide
                    visible: root.loaded && root.isOwnJob
                    text: "Edit job"
                    icon: "square-pen"
                    onClicked: root.navigate("editJob:" + root.job.id)
                }
                SecondaryButton {
                    Layout.fillWidth: root._wide
                    objectName: "seeApplicantsButton"
                    // A draft can't have applicants until it's published.
                    visible: root.loaded && root.isOwnJob && root.job.status !== "draft"
                    text: "See applicants"
                    icon: "users"
                    onClicked: root.navigate("myJobs")
                }

                SecondaryButton {
                    Layout.fillWidth: root._wide
                    text: "Message employer"
                    icon: "message-square"
                    visible: !!(root.job && root.job.employerId)
                             && root.job.employerId !== App.session.currentUserId
                    onClicked: {
                        const cid = App.messaging.openConversation(root.job.employerId, root.job.id)
                        if (cid > 0) root.navigate("messages:" + cid)
                    }
                }
            }

            // Quieter actions as text links, under a hairline in the aside.
            Divider {
                Layout.topMargin: Theme.spacingSM
                Layout.fillWidth: true
                visible: root._wide && quietLinks.visible
            }
            RowLayout {
                id: quietLinks
                Layout.topMargin: root._wide ? 0 : Theme.spacingXS
                spacing: Theme.spacingLG
                visible: copyLink.visible || !root.isOwnJob

                TextButton {
                    id: copyLink
                    readonly property string link: root.job && root.job.id && App.online.syncing !== undefined ? App.online.shareLink("job", root.job.id) : ""
                    visible: link.length > 0
                    text: "Copy link"
                    icon: "link"
                    fontSize: Theme.fontSM
                    onClicked: if (App.online.copyShareLink("job", root.job.id)) toast.show("Link copied. Paste it anywhere to share this job.", "success")
                }
                TextButton {
                    visible: !!(root.job && root.job.id) && !root.isOwnJob
                    text: root._reportTick >= 0 && !!(root.job && root.job.id) && App.safety.hasReported("job", root.job.id)
                          ? "Reported" : "Report job"
                    icon: "flag"
                    danger: true
                    fontSize: Theme.fontSM
                    onClicked: reportDialog.openFor("job", root.job.id, "this job")
                }
                TextButton {
                    visible: !!(root.job && root.job.id) && !root.isOwnJob
                    text: "Block employer"
                    icon: "ban"
                    danger: true
                    fontSize: Theme.fontSM
                    onClicked: blockDialog.open()
                }
            }
        }
    }

    // Shown instead of the job when it can't be opened.
    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: root._gutter
        anchors.rightMargin: root._gutter
        anchors.topMargin: Theme.spacingLG
        spacing: Theme.spacingLG
        visible: !root.loaded

        TextButton {
            text: "Back"
            link: true
            icon: "arrow-left"
            onClicked: root.back()
        }

        EmptyState {
            objectName: "jobUnavailable"
            Layout.fillWidth: true
            icon: "ban"
            title: root.job && root.job.unavailable ? "This job isn't available" : "This job is no longer listed"
            body: root.job && root.job.unavailable
                  ? "It may have an age limit, be in a category you hid in Settings, come from someone you blocked, or have been hidden after reports."
                  : "The employer may have closed or removed it."
            actionText: "Browse jobs"
            actionStyle: "text"
            onActionClicked: root.navigate("find")
        }
        Item { Layout.fillHeight: true }
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        clip: true
        visible: root.loaded
        contentWidth: availableWidth
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        ColumnLayout {
            x: root._gutter
            width: Math.min(scroll.availableWidth - 2 * root._gutter, Theme.contentMaxWidth)
            spacing: 0

            TextButton {
                Layout.topMargin: Theme.spacingLG
                text: "Back"
                link: true
                icon: "arrow-left"
                onClicked: root.back()
            }

            RowLayout {
                id: detailBody
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                spacing: Theme.spacing3XL

                // Entrance: the job fades and rises into place once.
                opacity: 0
                transform: Translate { id: detailRise; y: Theme.motionOffset }
                Component.onCompleted: detailEnter.start()
                ParallelAnimation {
                    id: detailEnter
                    NumberAnimation { target: detailBody; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                    NumberAnimation { target: detailRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 720
                    Layout.alignment: Qt.AlignTop
                    spacing: 0

                    // ---- Header: category line, title, employer, meta --------
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 720
                        Layout.alignment: Qt.AlignTop
                        Layout.fillHeight: false
                        spacing: 0

                        RowLayout {
                            spacing: Theme.spacingSM
                            Text {
                                textFormat: Text.PlainText
                                text: root.job.category ? root.job.category : ""
                                visible: text.length > 0
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.weight: Font.Medium
                                font.family: Theme.fontFamily
                            }
                            DemoRibbon { visible: root._isDemo }
                            Badge {
                                visible: root.loaded && !root.isOpen
                                text: root.job.status === "draft" ? "Draft" : "Closed"
                                color: root.job.status === "draft" ? Theme.textMuted : Theme.danger
                            }
                            // The employer's own first listing, waiting for a moderator or
                            // declined (server: 20261229000100_listing_review.sql).
                            Badge {
                                objectName: "reviewBadge"
                                visible: root.loaded && root.isOwnJob
                                         && ((root.job.reviewState === "pending" && root.job.status !== "draft")
                                             || root.job.reviewState === "declined")
                                text: root.job.reviewState === "declined" ? "Not approved" : "Waiting for review"
                                color: root.job.reviewState === "declined" ? Theme.danger : Theme.textMuted
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            Layout.maximumWidth: root._mainWidth
                            visible: root.loaded && root.isOwnJob && text !== ""
                            wrapMode: Text.Wrap
                            text: root.job.reviewState === "declined"
                                  ? "A Gigvanta moderator didn't approve this job, so nobody else sees it. "
                                    + (root.job.reviewReason ? "Reason: " + root.job.reviewReason + " " : "")
                                    + "Edit it and save: it goes back for review."
                                  : root.job.reviewState === "pending" && root.job.status !== "draft"
                                    ? (root.job.youthReview
                                       ? "Only you see this job for now. A Gigvanta moderator checks every job for people under 18 whose schedule is described in your own words before it is shown to anyone; you'll get a notice when it's done."
                                       : "Only you see this job for now. A Gigvanta moderator checks a new employer's listings, and bigger changes to their first approved one, before anyone sees them; you'll get a notice when it's done.")
                                    : ""
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                        }

                        // The Item follows the wrapped text's real height; a
                        // wrapping Text placed straight in the layout kept a
                        // stale multi-line height.
                        Item {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingSM
                            implicitHeight: titleText.height

                            Text {
                                id: titleText
                                readonly property int titleSize: root._wide ? Theme.fontHero : Theme.fontXXL + 4
                                width: root._mainWidth
                                textFormat: Text.PlainText
                                text: root.job.title ? root.job.title : ""
                                color: Theme.text
                                font.family: Theme.headingFamily
                                font.pixelSize: titleSize
                                font.weight: Font.Bold
                                font.letterSpacing: Theme.tracking(titleSize)
                                lineHeightMode: Text.FixedHeight
                                lineHeight: Math.round(titleSize * Theme.lineHeightHeading)
                                wrapMode: Text.Wrap
                                Accessible.role: Accessible.Heading
                                Accessible.name: text
                            }
                        }

                        // Employer: avatar, name (opens their profile), rating.
                        RowLayout {
                            Layout.topMargin: Theme.spacingMD
                            Layout.fillWidth: true
                            Layout.maximumWidth: root._mainWidth
                            spacing: Theme.spacingSM

                            Avatar {
                                name: root.job.employerName ? root.job.employerName : "?"
                                color: root.job.employerAvatarColor || Theme.accent
                                size: 24
                                // Mouse only: the name beside it is the keyboard stop.
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.navigate("user:" + root.job.employerId)
                                }
                            }
                            Text {
                                textFormat: Text.PlainText
                                // A long name is cut short to keep the rating beside it.
                                Layout.fillWidth: true
                                Layout.maximumWidth: Math.ceil(implicitWidth) + 1
                                elide: Text.ElideRight
                                text: root.job.employerName ? root.job.employerName : ""
                                color: Theme.text
                                font.pixelSize: Theme.fontMD
                                font.weight: Font.DemiBold
                                font.family: Theme.fontFamily
                                font.underline: employerNameArea.containsMouse
                                LinkArea {
                                    id: employerNameArea
                                    anchors.fill: parent
                                    accessibleName: "Employer profile: " + parent.text
                                    onActivated: root.navigate("user:" + root.job.employerId)
                                }
                            }
                            Icon {
                                readonly property real r: root.job.employerRating ? Number(root.job.employerRating) : 0
                                visible: r > 0
                                name: "star"
                                filled: true
                                size: 12
                                color: Theme.textMuted
                            }
                            Text {
                                textFormat: Text.PlainText
                                text: {
                                    const r = root.job.employerRating ? Number(root.job.employerRating) : 0
                                    return r > 0 ? r.toFixed(1) : "no ratings yet"
                                }
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            Item { Layout.fillWidth: true }
                        }

                        // The employer's badge, and why there isn't one.
                        VerificationBadge {
                            Layout.topMargin: Theme.spacingSM
                            Layout.preferredWidth: Math.min(implicitWidth, root._mainWidth)
                            explain: "text"
                            kind: root.job.employerVerification || ""
                            companyName: root.job.employerCompanyName || ""
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingSM
                            implicitHeight: metaLine.height
                            MetaLine {
                                id: metaLine
                                width: root._mainWidth
                                // The whole address and schedule, however long.
                                wrapParts: true
                                parts: root._metaParts()
                            }
                        }

                        // When the work is; the employer's own schedule
                        // details under it when they say something else;
                        // and a job whose last day has passed says so.
                        Column {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingSM
                            visible: !!root.job.scheduleText
                            spacing: Theme.spacingXS
                            Row {
                                spacing: Theme.spacingXS
                                Icon {
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: "clock"
                                    size: 14
                                    color: Theme.textMuted
                                }
                                Text {
                                    objectName: "whenLine"
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.min(implicitWidth, Math.max(0, root._mainWidth - 14 - Theme.spacingXS))
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    text: "When: " + (root.job.scheduleText || "")
                                    color: Theme.text
                                    font.pixelSize: Theme.fontSM
                                    font.weight: Font.Medium
                                    font.family: Theme.fontFamily
                                }
                            }
                            Text {
                                objectName: "scheduleDetailsLine"
                                width: root._mainWidth
                                visible: !!root.job.durationDiffers
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                text: root.job.duration || ""
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                            Text {
                                objectName: "endedLine"
                                width: root._mainWidth
                                visible: !!root.job.ended
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                text: root.job.employerId === App.session.currentUserId
                                      ? "This job's last day has passed. Change the dates before you open it again."
                                      : "This job has ended."
                                color: Theme.danger
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                        }
                    }

                    // Narrow windows: pay and actions as a row under the title.
                    Loader {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        active: !root._wide
                        visible: active
                        sourceComponent: asideComponent
                    }

                    // ---- Body: description, skills, reputation ---------------
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 720
                        Layout.alignment: Qt.AlignTop
                        Layout.fillHeight: false
                        Layout.topMargin: Theme.spacing3XL
                        spacing: 0

                        SectionHeader { title: "About this job"; marker: true }
                        Item {
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingMD
                            implicitHeight: descriptionText.height
                            Text {
                                id: descriptionText
                                width: root._mainWidth
                                textFormat: Text.PlainText
                                // The DEMO stamp by the title already says so.
                                text: Labels.withoutDemoPrefix(root.job.description)
                                color: Theme.text
                                font.pixelSize: Theme.fontLG - 1
                                font.family: Theme.fontFamily
                                lineHeightMode: Text.FixedHeight
                                lineHeight: Math.round(font.pixelSize * (Theme.lineHeightBody + 0.1))
                                wrapMode: Text.Wrap
                            }
                        }

                        SectionHeader {
                            Layout.topMargin: Theme.spacingXXL + Theme.spacingSM
                            visible: skillsFlow.visible
                            title: "Skills"
                        }
                        Flow {
                            id: skillsFlow
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingMD
                            spacing: Theme.spacingSM
                            visible: root.job.skills !== undefined && !!root.job.skills && root.job.skills.length > 0
                            Repeater {
                                model: root.job.skills ? root.job.skills : []
                                delegate: Tag { text: modelData; outlined: true }
                            }
                        }

                        SectionHeader {
                            Layout.topMargin: Theme.spacingXXL + Theme.spacingSM
                            title: "Employer reputation"
                            actionText: reviews.count > 0 ? "All reviews" : ""
                            onActionClicked: root.navigate("user:" + root.job.employerId)
                        }

                        RowLayout {
                            Layout.topMargin: Theme.spacingMD
                            spacing: Theme.spacingMD

                            RowLayout {
                                visible: root._rating > 0
                                spacing: Theme.spacingXS
                                Text {
                                    textFormat: Text.PlainText
                                    text: root._rating.toFixed(1)
                                    color: Theme.text
                                    font.family: Theme.headingFamily
                                    font.pixelSize: Theme.fontXXL
                                    font.weight: Font.Bold
                                    font.letterSpacing: Theme.tracking(Theme.fontXXL)
                                }
                                Icon {
                                    name: "star"
                                    filled: true
                                    size: 20
                                    color: Theme.text
                                }
                            }
                            Text {
                                textFormat: Text.PlainText
                                Layout.alignment: Qt.AlignVCenter
                                text: root._rating > 0
                                      ? "average from " + reviews.count + (reviews.count === 1 ? " review" : " reviews")
                                      : "No reviews yet. Reviews appear after a finished job."
                                color: Theme.textMuted
                                font.pixelSize: Theme.fontSM
                                font.family: Theme.fontFamily
                            }
                        }

                        ReviewsListModel {
                            id: reviews
                            targetUserId: root.job && root.job.employerId ? root.job.employerId : 0
                        }

                        // The latest few reviews as rows.
                        Repeater {
                            model: reviews
                            delegate: ColumnLayout {
                                id: reviewRow
                                required property var model
                                required property int index
                                readonly property int stars: model.rating
                                visible: index < 3
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingMD
                                spacing: Theme.spacingXS

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Repeater {
                                        model: 5
                                        delegate: Icon {
                                            required property int index
                                            name: "star"
                                            size: 12
                                            filled: index < reviewRow.stars
                                            color: index < reviewRow.stars ? Theme.text : Theme.textFaint
                                        }
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        Layout.leftMargin: Theme.spacingSM
                                        // A long name is cut short, not run past the column.
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: Math.ceil(implicitWidth) + 1
                                        elide: Text.ElideMiddle
                                        text: reviewRow.model.reviewerName + " · " + reviewRow.model.createdAtDisplay
                                        color: Theme.textMuted
                                        font.pixelSize: Theme.fontSM
                                        font.family: Theme.fontFamily
                                    }
                                    DemoRibbon {
                                        Layout.leftMargin: Theme.spacingSM
                                        visible: Labels.isDemoText(reviewRow.model.comment)
                                        accessibleName: "Demo review"
                                    }
                                }
                                Item {
                                    Layout.fillWidth: true
                                    visible: commentText.text.length > 0
                                    implicitHeight: commentText.height
                                    Text {
                                        id: commentText
                                        width: root._mainWidth
                                        textFormat: Text.PlainText
                                        text: Labels.withoutDemoPrefix(reviewRow.model.comment)
                                        color: Theme.text
                                        font.pixelSize: Theme.fontMD
                                        font.family: Theme.fontFamily
                                        lineHeightMode: Text.FixedHeight
                                        lineHeight: Math.round(font.pixelSize * Theme.lineHeightBody)
                                        wrapMode: Text.Wrap
                                    }
                                }
                                Divider { Layout.topMargin: Theme.spacingSM }
                            }
                        }

                        Item { Layout.preferredHeight: Theme.spacing4XL }
                    }
                }

                // Wide windows: pay and actions in a 300px column at the right.
                Loader {
                    Layout.preferredWidth: 300
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: Theme.spacingXS
                    active: root._wide
                    visible: active
                    sourceComponent: asideComponent
                }
            }
        }
    }
}
