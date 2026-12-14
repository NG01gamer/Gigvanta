import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Someone else's public profile: a plain header with actions, one inline
// row of figures, About, then open jobs / reviews / posts behind a flat
// text tab strip.
Item {
    id: root
    objectName: "userProfilePage"

    property int userId: 0
    property var profile: ({})
    property var jobs: []
    // 1 open jobs, 2 reviews, 3 posts (0 was the old About tab; About is
    // now always shown, so 0 falls back to the first tab).
    property int tab: 0

    signal navigate(string page)
    signal back()

    function reload() {
        profile = App.profiles.publicProfile(userId);
        jobs = profile.role === "employer" ? App.profiles.openJobsBy(userId) : [];
    }
    // The completed jobs as the server counts them (this copy holds only
    // what the viewer may read); the figure follows when it answers.
    // So are the rating and review count (also from reviews only their two
    // people see).
    onUserIdChanged: { reload(); App.online.fetchCompletedJobs(userId); App.online.fetchReviewStats(userId); }
    Component.onCompleted: { reload(); App.online.fetchCompletedJobs(userId); App.online.fetchReviewStats(userId); }
    Connections {
        target: App.online
        function onCompletedJobsChanged(changedUserId, count) { if (changedUserId === root.userId) root.reload(); }
        function onReviewStatsChanged(changedUserId) { if (changedUserId === root.userId) root.reload(); }
    }

    Connections { target: App.safety;  function onChanged() { root.reload(); } }
    Connections {
        target: App.online
        function onContactChecked(userId, refusal) {
            if (userId !== root.userId || !root._checkingContact) return;
            root._checkingContact = false;
            if (refusal.length > 0) toast.show(refusal, "danger");
            else root._openChat();
        }
    }
    property bool _checkingContact: false
    function _openChat() {
        const cid = App.messaging.openConversation(root.userId, 0);
        if (cid > 0) root.navigate("messages:" + cid);
    }
    Connections { target: App.reviews; function onChanged() { root.reload(); } }
    Connections { target: App.saved;   function onChanged() { root.reload(); } }
    // A sync may bring a new badge.
    Connections { target: App; function onDataRefreshed() { root.reload(); } }

    readonly property bool unavailable: !!profile.unavailable
    readonly property bool shown: !unavailable && !!profile.id
    readonly property bool isEmployer: profile.role === "employer"
    readonly property int _completed: profile.completedJobs || 0
    readonly property int _reviews: profile.reviewCount || 0
    readonly property var tabs: isEmployer
        ? [{ value: 1, label: "Open jobs", count: profile.openJobs || 0 },
           { value: 2, label: "Reviews", count: _reviews },
           { value: 3, label: "Posts", count: profile.postCount || 0 }]
        : [{ value: 2, label: "Reviews", count: _reviews },
           { value: 3, label: "Posts", count: profile.postCount || 0 }]
    readonly property int currentTab: {
        for (let i = 0; i < tabs.length; ++i) if (tabs[i].value === tab) return tab;
        return tabs[0].value;
    }
    readonly property var skillList: String(profile.skills || "").split(",")
        .map(function(s) { return s.trim(); }).filter(function(s) { return s.length > 0; })

    readonly property int gutter: Theme.gutter(width)
    readonly property bool wide: width >= 1200
    // The name is the page's one big heading; a size smaller when narrow.
    readonly property int nameSize: wide ? Theme.fontHero : Theme.fontXXL

    // Five 12px stars: filled up to the rating, outlined after it.
    component Stars: Row {
        property int rating: 0
        spacing: 2
        Accessible.role: Accessible.StaticText
        Accessible.name: rating + " out of 5 stars"
        Repeater {
            model: 5
            delegate: Icon {
                required property int index
                name: "star"
                size: 12
                filled: index < parent.rating
                color: index < parent.rating ? Theme.accentText : Theme.borderStrong
            }
        }
    }

    // One review: avatar, name + stars + time, the comment and the job.
    // Plain positioners rather than nested layouts, so rows never overlap
    // when the list is rebuilt.
    component ReviewRow: Item {
        id: reviewRow
        property string name: ""
        property string avatarColor: ""
        property int rating: 0
        property string comment: ""
        property string jobTitle: ""
        property string when: ""
        // The worker confirmed the job happened.
        property bool confirmed: false
        // Report: for anyone signed in but the review's writer (the person
        // it is about too). `reported` says so once it is.
        property int reviewId: 0
        property bool canReport: false
        property bool reported: false
        signal reportRequested()

        implicitHeight: reviewBody.implicitHeight + Theme.spacingLG * 2 + 1

        Avatar {
            x: 0
            y: Theme.spacingLG
            name: reviewRow.name || "?"
            color: reviewRow.avatarColor || Theme.accent
            size: 32
        }
        Column {
            id: reviewBody
            x: 32 + Theme.spacingMD
            y: Theme.spacingLG
            width: reviewRow.width - x
            spacing: Theme.spacingXS

            Item {
                width: parent.width
                height: Math.max(nameText.implicitHeight, whenText.implicitHeight)
                Row {
                    id: nameRow
                    spacing: Theme.spacingSM
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        id: nameText
                        textFormat: Text.PlainText
                        anchors.verticalCenter: parent.verticalCenter
                        // A long name is cut short, clear of the stars and the date.
                        width: Math.max(0, Math.min(implicitWidth, nameRow.parent.width - whenText.implicitWidth
                                                    - Theme.spacingMD - nameRow.spacing - stars.width
                                                    - (demoStamp.visible ? nameRow.spacing + demoStamp.width : 0)))
                        elide: Text.ElideRight
                        text: reviewRow.name || "Anonymous"
                        color: Theme.text
                        font.pixelSize: Theme.fontMD
                        font.weight: Font.DemiBold
                        font.family: Theme.fontFamily
                    }
                    Stars { id: stars; anchors.verticalCenter: parent.verticalCenter; rating: reviewRow.rating }
                    DemoRibbon {
                        id: demoStamp
                        anchors.verticalCenter: parent.verticalCenter
                        visible: Labels.isDemoText(reviewRow.comment)
                        accessibleName: "Demo review"
                    }
                }
                Text {
                    id: whenText
                    textFormat: Text.PlainText
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: reviewRow.when
                    color: Theme.textFaint
                    font.pixelSize: Theme.fontXS
                    font.family: Theme.fontFamily
                }
            }
            Text {
                textFormat: Text.PlainText
                width: Math.min(parent.width, Theme.textMaxWidth)
                visible: text.length > 0
                text: Labels.withoutDemoPrefix(reviewRow.comment)
                color: Theme.text
                font.pixelSize: Theme.fontMD
                font.family: Theme.fontFamily
                lineHeight: Theme.lineHeightBody
                wrapMode: Text.Wrap
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width
                visible: reviewRow.jobTitle.length > 0
                text: "For " + reviewRow.jobTitle
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                elide: Text.ElideRight
            }
            Row {
                objectName: "confirmedMark"
                visible: reviewRow.confirmed
                spacing: Theme.spacingXS
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "check"; size: 14; color: Theme.success }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: "Confirmed by both sides"
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                }
            }
            TextButton {
                objectName: "reportReviewButton"
                visible: reviewRow.canReport
                text: reviewRow.reported ? "Reported" : "Report"
                accessibleName: (reviewRow.reported ? "Reported: the review by " : "Report the review by ")
                                + (reviewRow.name || "Anonymous")
                icon: "flag"
                muted: true
                fontSize: Theme.fontSM
                onClicked: reviewRow.reportRequested()
            }
        }
        Divider { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom }
    }

    component BodyText: Text {
        property bool empty: false
        textFormat: Text.PlainText
        Layout.fillWidth: true
        Layout.maximumWidth: Theme.textMaxWidth
        color: empty ? Theme.textFaint : Theme.text
        font.pixelSize: Theme.fontMD
        font.family: Theme.fontFamily
        lineHeight: Theme.lineHeightBody
        wrapMode: Text.Wrap
    }

    ScrollView {
        id: scroll
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true

        ColumnLayout {
            x: root.gutter
            width: Math.min(Theme.contentMaxWidth, scroll.availableWidth - root.gutter * 2)
            spacing: 0

            Item { Layout.preferredHeight: Theme.spacingLG }

            TextButton {
                text: "Back"
                link: true
                icon: "arrow-left"
                onClicked: root.back()
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                visible: !root.shown
                icon: "ban"
                title: root.profile.id ? "This profile isn't available" : "Profile not found"
                body: root.profile.blockedByMe ? "You've blocked " + root.profile.name + (/\.$/.test(root.profile.name || "") ? "" : ".")
                                               : "You can't view this person's profile."
                actionText: root.profile.blockedByMe ? "Unblock" : ""
                onActionClicked: App.safety.unblock(root.userId)
            }

            // ----- HEADER -----
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                visible: root.shown
                spacing: Theme.spacingXL

                Avatar {
                    Layout.alignment: Qt.AlignTop
                    name: root.profile.name || ""
                    color: root.profile.avatarColor || Theme.accent
                    size: root.wide ? 88 : 72
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: Theme.spacingSM
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: root.profile.name || ""
                        // Names are up to 80 characters: wrap rather than cut them off.
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        color: Theme.text
                        font.pixelSize: root.nameSize
                        font.family: Theme.headingFamily
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(root.nameSize)
                        lineHeight: Theme.lineHeightHeading
                        elide: Text.ElideRight
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }
                    // The layout gives the badge its width (no wider than the
                    // badge needs), so a long company name wraps within it and
                    // the row grows to fit, in every Qt version.
                    VerificationBadge {
                        Layout.fillWidth: true
                        Layout.maximumWidth: implicitWidth
                        explain: "text"
                        kind: root.profile.verification || ""
                        companyName: root.profile.companyName || ""
                    }
                    MetaLine {
                        Layout.fillWidth: true
                        parts: [
                            { icon: root.isEmployer ? "briefcase" : "user", text: root.isEmployer ? "Employer" : "Worker" },
                            { icon: "map-pin", text: root.profile.location || "" },
                            root.profile.memberSince ? "Member since " + root.profile.memberSince : ""
                        ]
                    }
                }

                ColumnLayout {
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.spacingSM

                    RowLayout {
                        Layout.alignment: Qt.AlignRight
                        spacing: Theme.spacingSM
                        SecondaryButton {
                            readonly property string link: root.profile !== undefined && App.online.syncing !== undefined ? App.online.shareLink("user", root.userId) : ""
                            visible: link.length > 0
                            text: "Copy link"
                            icon: "link"
                            onClicked: if (App.online.copyShareLink("user", root.userId)) toast.show("Link copied.", "success")
                        }
                        SecondaryButton {
                            text: "Message"
                            icon: "message-square"
                            enabled: !root._checkingContact
                            // Online the server is asked first (this copy
                            // doesn't know other people's ages), so nobody
                            // types into a chat the server then refuses.
                            onClicked: {
                                if (!App.online.active) { root._openChat(); return; }
                                root._checkingContact = true;
                                App.online.checkContact(root.userId);
                            }
                        }
                    }
                    RowLayout {
                        Layout.alignment: Qt.AlignRight
                        spacing: Theme.spacingLG
                        TextButton {
                            // Says so once reported (the dialog then explains it).
                            text: root._reportTick >= 0 && App.safety.hasReported("user", root.userId) ? "Reported" : "Report"
                            icon: "flag"
                            muted: true
                            onClicked: reportDialog.openFor("user", root.userId, root.profile.name)
                        }
                        TextButton {
                            text: "Block"
                            icon: "ban"
                            danger: true
                            onClicked: blockDialog.open()
                        }
                    }
                }
            }

            // ----- FIGURES -----
            Row {
                Layout.topMargin: Theme.spacingXXL
                visible: root.shown
                spacing: Theme.spacingXXL

                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    value: root._reviews > 0 ? Number(root.profile.rating).toFixed(1) : "–"
                    title: root._reviews > 0 ? "average rating" : "no ratings yet"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    leadingRule: true
                    value: String(root._reviews)
                    title: root._reviews === 1 ? "review" : "reviews"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    leadingRule: true
                    value: String(root._completed)
                    title: root._completed === 1 ? "completed job" : "completed jobs"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    visible: root.isEmployer
                    leadingRule: true
                    value: String(root.profile.openJobs || 0)
                    title: (root.profile.openJobs || 0) === 1 ? "open job" : "open jobs"
                }
            }

            // ----- ABOUT -----
            SectionHeader {
                Layout.topMargin: Theme.spacing3XL
                visible: root.shown
                title: "About"
            }
            BodyText {
                Layout.topMargin: Theme.spacingMD
                visible: root.shown
                empty: !root.profile.bio
                text: root.profile.bio || "No bio yet."
            }
            Text {
                textFormat: Text.PlainText
                Layout.topMargin: Theme.spacingLG
                visible: root.shown && root.skillList.length > 0
                text: "Skills"
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.weight: Font.DemiBold
                font.family: Theme.fontFamily
            }
            Flow {
                Layout.fillWidth: true
                Layout.maximumWidth: Theme.textMaxWidth
                Layout.topMargin: Theme.spacingSM
                visible: root.shown && root.skillList.length > 0
                spacing: Theme.spacingSM
                Repeater {
                    model: root.skillList
                    delegate: Tag { required property var modelData; text: modelData; outlined: true }
                }
            }
            Text {
                textFormat: Text.PlainText
                Layout.topMargin: Theme.spacingLG
                visible: root.shown && !!root.profile.experience
                text: "Experience"
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.weight: Font.DemiBold
                font.family: Theme.fontFamily
            }
            BodyText {
                Layout.topMargin: Theme.spacingXS
                visible: root.shown && !!root.profile.experience
                text: root.profile.experience || ""
            }

            // ----- TAB STRIP -----
            Item {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing3XL
                visible: root.shown
                implicitHeight: tabRow.implicitHeight

                Divider { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom }

                UnderlineTabs {
                    id: tabRow
                    width: parent.width
                    model: root.tabs
                    current: root.currentTab
                    onSelected: function (value) { root.tab = value; }
                }
            }

            // Open jobs (employers)
            Repeater {
                model: root.currentTab === 1 && root.shown ? root.jobs : []
                delegate: JobCard {
                    required property var modelData
                    Layout.fillWidth: true
                    jobData: modelData
                    showEmployer: false
                    onClicked: root.navigate("jobDetail:" + modelData.id)
                    onSaveToggled: App.saved.toggle(modelData.id)
                    onApplyRequested: root.navigate("jobDetail:" + modelData.id)
                }
            }
            EmptyState {
                Layout.fillWidth: true
                visible: root.currentTab === 1 && root.shown && root.jobs.length === 0
                icon: "briefcase"
                title: "No open jobs right now"
                body: "Follow along in Community to hear about new work."
            }

            // Reviews
            ReviewsListModel { id: reviews; targetUserId: root.userId }
            Repeater {
                model: root.currentTab === 2 && root.shown ? reviews : null
                delegate: ReviewRow {
                    required property var model
                    Layout.fillWidth: true
                    name: model.reviewerName || ""
                    avatarColor: model.reviewerAvatarColor || ""
                    rating: model.rating || 0
                    comment: model.comment || ""
                    jobTitle: model.jobTitle || ""
                    when: model.createdAtDisplay || ""
                    confirmed: !!model.confirmedJob
                    reviewId: model.id || 0
                    canReport: App.session.loggedIn && model.reviewerId !== App.session.currentUserId
                    reported: root._reportTick >= 0 && App.safety.hasReported("review", model.id || 0)
                    onReportRequested: reportDialog.openFor("review", model.id, "the review by " + (model.reviewerName || "Anonymous"))
                }
            }
            EmptyState {
                Layout.fillWidth: true
                visible: root.currentTab === 2 && root.shown && reviews.count === 0
                icon: "star"
                title: "No reviews yet"
                body: (root.profile.name || "This person") + " hasn't been reviewed yet."
            }

            // Posts
            FeedListModel { id: theirPosts; authorFilter: root.currentTab === 3 ? root.userId : -1 }
            Repeater {
                model: root.currentTab === 3 && root.shown ? theirPosts : null
                delegate: PostCard {
                    required property var model
                    Layout.fillWidth: true
                    Layout.maximumWidth: Theme.textMaxWidth
                    postId: model.id
                    authorId: model.authorId
                    authorName: model.authorName
                    authorRole: model.authorRole
                    authorColor: model.authorColor
                    body: model.body
                    createdAtDisplay: model.createdAtDisplay
                    likeCount: model.likeCount
                    likedByMe: model.likedByMe
                    commentCount: model.commentCount
                    mine: model.mine
                    // A commenter's name opens their profile (yours: your own
                    // Profile page), as in the Community feed.
                    onAuthorClicked: function(userId) { root.navigate("user:" + userId) }
                    onReportRequested: function(kind, targetId, label) { reportDialog.openFor(kind, targetId, label) }
                    onDeleteCommentRequested: function(commentId) {
                        root.pendingCommentId = commentId;
                        deleteCommentDialog.open();
                    }
                    onBlockRequested: blockDialog.open()
                }
            }
            EmptyState {
                Layout.fillWidth: true
                visible: root.currentTab === 3 && root.shown && theirPosts.count === 0
                icon: "message-square"
                title: "No posts yet"
                body: (root.profile.name || "They") + " hasn't posted in Community."
            }

            Item { Layout.preferredHeight: Theme.spacing3XL }
        }
    }

    ReportDialog { id: reportDialog }
    property int _reportTick: 0
    Connections {
        target: App.safety
        // A review three people reported leaves the list and the figures.
        function onReported(kind, id) { root._reportTick++; if (kind === "review") root.reload(); }
    }

    MwDialog {
        id: blockDialog
        objectName: "profileBlockDialog"
        title: "Block " + (root.profile.name || "") + "?"
        body: "You won't see their posts, jobs or messages, and they can't message you. You can unblock them in Settings."
        confirmText: "Block"
        danger: true
        onAccepted: App.safety.block(root.userId)

        // Where to get help at once: blocking stops the contact, not the danger.
        HelpLine {}
    }

    // A comment is deleted only after this confirmation (like a post).
    property int pendingCommentId: 0
    MwDialog {
        id: deleteCommentDialog
        objectName: "deleteCommentDialog"
        title: "Delete this comment?"
        body: "It will be removed from the post."
        confirmText: "Delete"
        danger: true
        onAccepted: App.posts.deleteComment(root.pendingCommentId)
    }
}
