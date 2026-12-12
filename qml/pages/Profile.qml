import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Your own profile: a plain header (avatar, name, muted meta line), one
// inline row of figures, then sections divided by hairlines. Details sit in
// a narrow right column on wide windows and drop below the main column at
// 1024.
Item {
    id: root

    signal navigate(string page)

    readonly property bool isEmployer: App.session.currentUserRole === "employer"
    readonly property bool isWorker:   App.session.currentUserRole === "worker"

    // Loaded from the database; reloaded after edits and account switches.
    property var profile: ({})
    // Public figures (rating, review count, completed jobs) for this account.
    property var stats: ({})
    function reload() {
        profile = App.auth.profile();
        stats = App.profiles.publicProfile(App.session.currentUserId);
    }
    Component.onCompleted: reload()
    // Qt 6.4 workaround: the main column, a layout inside the body grid,
    // could keep the sizes of its first pass, made before the page had its
    // width. A wrapped text was then many lines tall, leaving a gap above
    // Reviews and "No reviews yet" past the end of the page. Re-run it once
    // the page is in place.
    StackView.onActivated: { mainCol.spacing = 1; mainCol.spacing = 0; }
    Connections {
        target: App.auth
        function onProfileUpdated() { root.reload(); }
    }
    Connections {
        target: App.session
        function onChanged() { root.reload(); }
    }
    Connections {
        target: App.reviews
        function onChanged() { root.reload(); }
    }
    // Report on a review of me says "Reported" once sent; a review three
    // people reported leaves the list and the figures.
    property int _reportTick: 0
    Connections {
        target: App.safety
        function onReported(kind, id) { root._reportTick++; if (kind === "review") root.reload(); }
    }

    readonly property string bio: profile.bio || ""
    readonly property string skills: profile.skills || ""
    readonly property string location: profile.location || ""
    readonly property string phone: profile.phone || ""
    readonly property string experience: profile.experience || ""
    readonly property var skillList: skills.split(",").map(function(s) { return s.trim(); })
                                           .filter(function(s) { return s.length > 0; })

    readonly property int reviewCount: stats.reviewCount || 0
    readonly property real rating: stats.rating || 0
    readonly property int completedJobs: stats.completedJobs || 0

    readonly property int gutter: Theme.gutter(width)
    readonly property bool wide: width >= 1200
    // The name is the page's one big heading; it steps down a size when the
    // window is narrow so it doesn't crowd the actions beside it.
    readonly property int nameSize: wide ? Theme.fontHero : Theme.fontXXL

    // ----- Local building blocks -----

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

    // Label above a value, used in the Details column.
    component DetailItem: ColumnLayout {
        property string label: ""
        property string value: ""
        property bool placeholder: false
        spacing: 2
        Layout.fillWidth: true
        Text {
            textFormat: Text.PlainText
            text: parent.label
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
        }
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: parent.value
            color: parent.placeholder ? Theme.textFaint : Theme.text
            font.pixelSize: Theme.fontMD
            font.family: Theme.fontFamily
            wrapMode: Text.WrapAnywhere
        }
    }

    // Body copy, or a faint prompt when the field is empty.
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

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: outer.implicitHeight + Theme.spacingXXL + Theme.spacing3XL
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        ColumnLayout {
            id: outer
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(Theme.contentMaxWidth, flick.width - root.gutter * 2)
            spacing: 0

            // ----- HEADER -----
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingXL

                Avatar {
                    Layout.alignment: Qt.AlignTop
                    name: App.session.currentUserName
                    size: root.wide ? 88 : 72
                    color: App.session.currentUserAvatarColor || Theme.accent
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: Theme.spacingSM

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        text: App.session.currentUserName || "Guest"
                        // Names are up to 80 characters: wrap rather than cut them off.
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        color: Theme.text
                        font.pixelSize: root.nameSize
                        font.weight: Font.Bold
                        font.family: Theme.headingFamily
                        font.letterSpacing: Theme.tracking(root.nameSize)
                        lineHeight: Theme.lineHeightHeading
                        elide: Text.ElideRight
                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    MetaLine {
                        Layout.fillWidth: true
                        parts: [
                            { icon: root.isEmployer ? "briefcase" : "user", text: root.isEmployer ? "Employer" : "Worker" },
                            { icon: "map-pin", text: root.location },
                            root.profile.memberSince ? "Member since " + root.profile.memberSince : ""
                        ]
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.spacingLG

                    TextButton {
                        text: "Sign out"
                        icon: "log-out"
                        muted: true
                        onClicked: root.navigate("signOut")
                    }
                    SecondaryButton {
                        objectName: "editProfileButton"
                        text: "Edit profile"
                        icon: "square-pen"
                        onClicked: editDialog.openWithCurrent()
                    }
                }
            }

            // ----- FIGURES -----
            Row {
                Layout.topMargin: Theme.spacingXXL
                spacing: Theme.spacingXXL

                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    value: root.reviewCount > 0 ? root.rating.toFixed(1) : "–"
                    title: root.reviewCount > 0 ? "average rating" : "no ratings yet"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    leadingRule: true
                    value: String(root.reviewCount)
                    title: root.reviewCount === 1 ? "review" : "reviews"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    leadingRule: true
                    value: String(root.completedJobs)
                    title: root.completedJobs === 1 ? "completed job" : "completed jobs"
                }
                StatCard {
                    width: Math.ceil(implicitWidth) + 2   // layouts round down; avoids eliding the label
                    visible: root.isEmployer
                    leadingRule: true
                    value: String(root.stats.openJobs || 0)
                    title: (root.stats.openJobs || 0) === 1 ? "open job" : "open jobs"
                }
            }

            // ----- BODY: main column + details -----
            GridLayout {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacing3XL
                columns: root.wide ? 2 : 1
                columnSpacing: Theme.spacing3XL
                rowSpacing: Theme.spacing3XL

                // Main column
                ColumnLayout {
                    id: mainCol
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: 0

                    SectionHeader { title: "About" }
                    BodyText {
                        Layout.topMargin: Theme.spacingMD
                        empty: root.bio.length === 0
                        text: !empty ? root.bio
                              : (root.isEmployer ? "Add a short description so workers know who you are."
                                                 : "Add a short bio so employers know what you're good at.")
                    }

                    SectionHeader {
                        Layout.topMargin: Theme.spacingXXL
                        title: "Skills"
                        count: root.skillList.length > 0 ? String(root.skillList.length) : ""
                    }
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingMD
                        spacing: Theme.spacingSM
                        visible: root.skillList.length > 0
                        Repeater {
                            model: root.skillList
                            delegate: Tag { required property var modelData; text: modelData; outlined: true }
                        }
                    }
                    BodyText {
                        Layout.topMargin: Theme.spacingMD
                        visible: root.skillList.length === 0
                        empty: true
                        text: "No skills added yet. Use Edit profile to list what you can do."
                    }

                    SectionHeader {
                        Layout.topMargin: Theme.spacingXXL
                        visible: root.isWorker || root.experience.length > 0
                        title: "Experience"
                    }
                    BodyText {
                        Layout.topMargin: Theme.spacingMD
                        visible: root.isWorker || root.experience.length > 0
                        empty: root.experience.length === 0
                        text: !empty ? root.experience
                              : "Add past jobs, volunteering or anything else you've done."
                    }

                    // ----- Reviews -----
                    SectionHeader {
                        Layout.topMargin: Theme.spacingXXL
                        title: "Reviews"
                        count: reviewsModel.count > 0 ? String(reviewsModel.count) : ""
                    }

                    ReviewsListModel {
                        id: reviewsModel
                        targetUserId: App.session.currentUserId
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        visible: reviewsModel.count === 0
                        title: "No reviews yet"
                        body: root.isWorker
                            ? "Finish a job to receive your first rating from an employer."
                            : "Reviews from workers you have hired will appear here."
                        icon: "star"
                    }

                    Repeater {
                        model: reviewsModel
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
                    // Every review here is about me, written by someone else.
                    reviewId: model.id || 0
                    canReport: model.reviewerId !== App.session.currentUserId
                    reported: root._reportTick >= 0 && App.safety.hasReported("review", model.id || 0)
                    onReportRequested: reportDialog.openFor("review", model.id, "the review by " + (model.reviewerName || "Anonymous"))
                }
                    }

                    // ----- Posted jobs (employer) -----
                    SectionHeader {
                        Layout.topMargin: Theme.spacingXXL
                        visible: root.isEmployer
                        title: "Jobs you have posted"
                        count: postedRepeater.count > 0 ? String(postedRepeater.count) : ""
                        actionText: postedRepeater.count > 0 ? "Manage in My jobs" : ""
                        onActionClicked: root.navigate("myJobs")
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        visible: root.isEmployer && postedRepeater.count === 0
                        title: "No posted jobs"
                        body: "Post your first job and it will show up here."
                        icon: "square-pen"
                        actionText: "Post a job"
                        actionStyle: "primary"
                        onActionClicked: root.navigate("post")
                    }

                    Repeater {
                        id: postedRepeater
                        model: root.isEmployer ? App.myPostedJobs : null
                        // Hairline rows with the rounded hover tint and the
                        // chevron that slides in, like every other list.
                        delegate: ListRow {
                            required property var model
                            Layout.fillWidth: true
                            clickable: true
                            showChevron: true
                            rightPadding: Theme.spacingXL + Theme.spacingSM
                            accessibleName: (model.title || "") + (model.isDemo ? ", demo listing" : "")
                            onClicked: root.navigate("jobDetail:" + model.id)

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacingXS
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingSM
                                    Text {
                                        textFormat: Text.PlainText
                                        // Shrinks (and elides) only when the row is too narrow.
                                        Layout.fillWidth: true
                                        Layout.maximumWidth: Math.ceil(implicitWidth) + 1
                                        text: model.title || ""
                                        color: Theme.text
                                        font.pixelSize: Theme.fontLG
                                        font.weight: Font.DemiBold
                                        font.letterSpacing: Theme.tracking(Theme.fontLG)
                                        font.family: Theme.fontFamily
                                        elide: Text.ElideRight
                                    }
                                    DemoRibbon { visible: !!model.isDemo }
                                    Item { Layout.fillWidth: true }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingMD
                                    Badge {
                                        visible: model.status === "draft" || model.status === "closed"
                                        text: Labels.statusLabel(model.status)
                                        color: Labels.statusColor(model.status)
                                    }
                                    MetaLine {
                                        Layout.fillWidth: true
                                        parts: [model.category || ""]
                                            .concat(Labels.placeParts(model.location, model.remote, false))
                                            .concat([model.createdAtDisplay ? "Posted " + model.createdAtDisplay : ""])
                                    }
                                }
                            }

                            PayFigure {
                                Layout.alignment: Qt.AlignTop
                                display: model.paymentDisplay || ""
                                paymentType: model.paymentType || ""
                            }
                        }
                    }
                }

                // Details column
                ColumnLayout {
                    Layout.alignment: Qt.AlignTop
                    Layout.fillWidth: !root.wide
                    Layout.preferredWidth: root.wide ? 280 : -1
                    spacing: 0

                    SectionHeader { title: "Details" }

                    GridLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingLG
                        columns: root.wide ? 1 : 3
                        columnSpacing: Theme.spacingXXL
                        rowSpacing: Theme.spacingLG

                        DetailItem {
                            label: "Email"
                            value: App.session.currentUserEmail || ""
                        }
                        DetailItem {
                            label: "Phone"
                            value: root.phone || "Not set"
                            placeholder: root.phone.length === 0
                        }
                        DetailItem {
                            label: "Location"
                            value: root.location || "Not set"
                            placeholder: root.location.length === 0
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingLG
                        text: "Your email and phone are not shown on your public profile."
                        color: Theme.textFaint
                        font.pixelSize: Theme.fontXS
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }
                }
            }
        }
    }

    ReportDialog { id: reportDialog }

    // ----- EDIT PROFILE DIALOG -----
    MwDialog {
        id: editDialog
        objectName: "editDialog"
        title: "Edit profile"
        body: root.isEmployer ? "Shown to workers who view your jobs and messages."
                              : "Shown to employers when you apply."
        confirmText: "Save"
        // Every field shows its own problem; Save waits until there are none,
        // so the save can't be refused with the same message again below.
        confirmEnabled: nameField.errorText === "" && bioField.errorText === "" && skillsField.errorText === ""
                        && experienceField.errorText === "" && locationField.errorText === ""
                        && phoneField.errorText === ""
        // A refused save keeps the dialog open with everything as typed.
        closeOnAccept: false

        function openWithCurrent() {
            nameField.text = root.profile.fullName || App.session.currentUserName;
            bioField.text = root.bio;
            skillsField.text = root.skills.split(",").join(", ");
            locationField.text = root.location;
            phoneField.text = root.phone;
            experienceField.text = root.experience;
            open();
        }

        property bool _saving: false
        onAccepted: {
            editDialog._saving = true;
            const ok = App.auth.updateProfile({
                "fullName": nameField.text,
                "bio": bioField.text,
                "skills": skillsField.text,
                "location": locationField.text,
                "phone": phoneField.text,
                "experience": experienceField.text
            });
            editDialog._saving = false;
            if (ok) editDialog.finish();
        }
        Connections {
            target: App.auth
            function onProfileFailed(reason) { if (editDialog._saving) editDialog.errorText = reason; }
        }

        MwTextField {
            id: nameField
            objectName: "nameField"
            Layout.fillWidth: true
            labelText: root.isEmployer ? "Name or organisation" : "Full name"
            // Same limits as AuthService::updateProfile (2 to 80 characters).
            errorText: {
                const n = text.trim().length;
                if (n < 2) return root.isEmployer ? "Enter your name or your organisation's name." : "Enter your name.";
                if (n > 80) return "Keep your name to 80 characters or fewer (" + (n - 80) + " over).";
                return "";
            }
        }
        MwTextArea {
            id: bioField
            Layout.fillWidth: true
            labelText: "Bio"
            // Same limit as AuthService::kMaxBioLength.
            errorText: text.trim().length > 1000
                       ? "Keep your bio to 1000 characters or fewer (" + (text.trim().length - 1000) + " over)." : ""
            placeholder: root.isEmployer ? "What you do and what kind of help you hire for"
                                         : "What you're studying, what you enjoy, when you're free"
        }
        MwTextField {
            id: skillsField
            objectName: "skillsField"
            Layout.fillWidth: true
            labelText: "Skills (comma-separated)"
            placeholder: "maths, english, dog walking"
            // Same limits as AuthService (kMaxSkillLength, 15 skills), counted
            // as they save: a skill repeated ("Maths, maths") is kept once.
            errorText: {
                var parts = App.auth.distinctSkills(text);
                if (parts.some(function (s) { return s.length > 40; })) return "Keep each skill to 40 characters or fewer.";
                if (parts.length > 15) return "List at most 15 skills.";
                return "";
            }
        }
        MwTextArea {
            id: experienceField
            Layout.fillWidth: true
            minLines: 2
            maxLines: 5
            labelText: "Experience"
            // Same limit as AuthService::kMaxExperienceLength.
            errorText: text.trim().length > 2000
                       ? "Keep this to 2000 characters or fewer (" + (text.trim().length - 2000) + " over)." : ""
            placeholder: root.isEmployer ? "Anything workers should know about past jobs with you"
                                         : "Past jobs, volunteering, school projects…"
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD
            MwTextField {
                id: locationField
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                labelText: "Location"
                placeholder: "Praha 2"
                // Same limit as AuthService::kMaxLocationLength.
                errorText: text.trim().length > 80 ? "Keep it to 80 characters or fewer." : ""
            }
            MwTextField {
                id: phoneField
                objectName: "phoneField"
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                labelText: "Phone"
                placeholder: "+420 777 123 456"
                onTextChanged: editDialog.errorText = ""
                errorText: /^[+0-9 ()-]{0,20}$/.test(text.trim()) ? ""
                           : "Use digits, spaces, +, - and brackets (up to 20)."
            }
        }
    }
}
