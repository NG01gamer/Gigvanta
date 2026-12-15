import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    objectName: "postJobPage"

    signal navigate(string page)

    // Set by the "editJob:<id>" route: the form then edits that job instead
    // of creating a new one.
    property int editJobId: 0
    readonly property bool editing: editJobId > 0
    // The job being edited (jobById), or {} when posting a new one.
    property var job: ({})
    // True when editing a job that doesn't exist or isn't the user's.
    readonly property bool cannotEdit: editing && (!job.id || job.unavailable
                                                   || job.employerId !== App.session.currentUserId)

    property string paymentType: "Hourly"

    // When the work is: "once" | "dates" | "weekly" | "flexible", "" until
    // chosen (a new job needs one; an older job may have none and keeps
    // none until one is chosen). weekdays are ISO numbers, 1 = Monday.
    property string scheduleKind: ""
    property var weekdays: []
    readonly property var _kinds: ["once", "dates", "weekly", "flexible"]
    readonly property var _kindNames: ["One day", "From–to dates", "Every week", "Flexible, no set times"]
    readonly property var _dayNames: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    readonly property var _dayFullNames: ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    readonly property bool _hasDates: scheduleKind === "once" || scheduleKind === "dates" || scheduleKind === "weekly"
    readonly property bool _hasDays: scheduleKind === "dates" || scheduleKind === "weekly"
    // "Schedule details" follows the schedule while it is still the text of
    // the schedule it was made from (as stored, then as chosen here); the
    // employer's own words stay, with a note.
    property var _generatedFrom: ({})
    property bool _ownDetails: false
    property bool _loading: false
    // The schedule problems shown beside the kind buttons and the days.
    property var _whenErrors: ({})

    property string _lastStatus: "open"
    property bool _saving: false
    property bool _failed: false

    // Where the job can be, { text, value, group } in the groups Prague,
    // Outside Prague and Online (JobsService::locationChoices). A job saved
    // with a place the list doesn't have (an older one) keeps it as a choice.
    readonly property var locations: {
        var list = Array.prototype.slice.call(App.jobs.locationChoices());
        // An older place on an edited job comes first, above the group headings.
        if (job.location && _locationIndexIn(list, job.location) < 0)
            list.unshift({ "text": App.jobs.locationLabel(job.location), "value": job.location, "group": "" });
        return list;
    }
    function _locationIndexIn(list, value) {
        for (var i = 0; i < list.length; ++i)
            if (list[i].value === value) return i;
        return -1;
    }
    readonly property string _location: locationBox.currentIndex >= 0 && locationBox.currentIndex < locations.length
                                        ? locations[locationBox.currentIndex].value : ""
    // An online job is always done remotely (the server ticks it as well):
    // "Can be done remotely" is ticked and locked while Online is chosen,
    // and gets the employer's own choice back when they pick a place.
    readonly property bool online: _location === "Online"
    property bool _remoteChoice: false
    onOnlineChanged: remoteSwitch.checked = online || _remoteChoice
    readonly property var minAges: [15, 16, 18]

    // What saving would do to the people who applied (editing only): how many
    // applications the chosen minimum age would close, and whether the pay is
    // locked because someone is accepted or working (and keeps their place:
    // raising the age past the only accepted worker unlocks it).
    readonly property var editWarnings: editing && !cannotEdit && job.id
        ? App.jobs.editWarnings(editJobId, { "minAge": minAges[Math.max(0, ageBox.currentIndex)] })
        : ({})
    readonly property int underAgeApplicants: editWarnings.underAge || 0
    readonly property int underAgeAccepted: editWarnings.underAgeAccepted || 0
    readonly property bool payLocked: !!editWarnings.payLocked

    Component.onCompleted: {
        if (!editing) return;
        job = App.jobs.jobById(editJobId);
        if (cannotEdit) return;
        titleField.text = job.title || "";
        // Seeded demo text starts with "(Demo) ", which lists show as a DEMO
        // stamp instead; edit the text without it (_fields puts it back).
        descField.text = Labels.withoutDemoPrefix(job.description);
        for (var i = 0; i < App.categories.count; ++i) {
            var row = App.categories.get(i);
            if (row && row.name === job.category) { categoryBox.currentIndex = i; break; }
        }
        locationBox.currentIndex = Math.max(0, _locationIndexIn(locations, job.location));
        paymentType = job.paymentType === "fixed" ? "Fixed" : "Hourly";
        paymentField.text = job.payment ? String(Math.round(job.payment)) : "";
        root._loading = true;
        root.scheduleKind = job.scheduleKind || "";
        root.weekdays = Array.prototype.slice.call(job.weekdays || []);
        startDateField.text = job.startDate || "";
        endDateField.text = job.endDate || "";
        startTimeField.text = job.startTime || "";
        endTimeField.text = job.endTime || "";
        root._generatedFrom = root._schedule();
        durationField.text = job.duration || "";
        durationKindBox.currentIndex = Math.max(0, Labels.durationKinds.indexOf(job.durationKind));
        root._loading = false;
        experienceBox.currentIndex = Math.max(0, Labels.experienceLevels.indexOf(job.experienceLevel));
        skillsField.text = (job.skills || []).join(", ");
        var age = job.minAge || 15;
        ageBox.currentIndex = age >= 18 ? 2 : (age >= 16 ? 1 : 0);
        _remoteChoice = !!job.remote;
        remoteSwitch.checked = !!job.remote || online;
    }

    // The field shows whole crowns; an untouched field keeps the job's exact
    // pay, so saving other changes never counts as a pay cut. Read with the
    // locale its validator accepts digit groups in ("1 500" in Czech):
    // parseFloat stopped at the group and published 1 Kč. Anything else is
    // 0, which the pay check marks.
    function _payment() {
        var typed = App.wholeNumber(paymentField.text)
        if (typed === undefined) return 0
        return root.editing && root.job.payment && typed === Math.round(root.job.payment) ? root.job.payment : typed
    }

    // The schedule as chosen, under JobsService's keys.
    function _schedule() {
        return {
            "scheduleKind": root.scheduleKind,
            "startDate": startDateField.text.trim(),
            "endDate": endDateField.text.trim(),
            "weekdays": root.weekdays,
            "startTime": startTimeField.text.trim(),
            "endTime": endTimeField.text.trim()
        }
    }

    function _setKind(kind) {
        root.scheduleKind = kind
        root._whenErrors = ({})
        root._scheduleChanged()
    }
    function _toggleDay(day) {
        var list = Array.prototype.slice.call(root.weekdays)
        var i = list.indexOf(day)
        if (i >= 0) list.splice(i, 1); else list.push(day)
        list.sort()
        root.weekdays = list
        root._scheduleChanged()
    }

    // The schedule changed: "Schedule details" follows it while it is still
    // generated text, and the duration kind follows it (Flexible keeps the
    // employer's choice).
    function _scheduleChanged() {
        if (root._loading) return
        var next = root._schedule()
        var r = App.jobs.scheduleDetails(durationField.text, root._generatedFrom, next)
        if (!r.own && r.text !== durationField.text) durationField.text = r.text
        // Only a schedule with text of its own becomes the reference: One day
        // before its date keeps the earlier text until the date is there.
        if (!r.own && App.jobs.scheduleText(next) !== "") root._generatedFrom = next
        root._ownDetails = r.own
        var chosen = Labels.durationKinds[Math.max(0, durationKindBox.currentIndex)]
        var derived = App.jobs.derivedDurationKind(next, chosen)
        if (derived !== chosen) durationKindBox.currentIndex = Math.max(0, Labels.durationKinds.indexOf(derived))
    }

    function _fields() {
        var categoryKey = ""
        if (categoryBox.currentIndex >= 0 && App.categories && App.categories.count > 0) {
            var catRow = App.categories.get(categoryBox.currentIndex)
            if (catRow && catRow.name !== undefined)
                categoryKey = catRow.name
        }

        var skillsList = []
        var rawSkills = skillsField.text.split(",")
        for (var i = 0; i < rawSkills.length; ++i) {
            var s = rawSkills[i].trim()
            if (s.length > 0)
                skillsList.push(s)
        }

        var out = {
            "title": titleField.text,
            "description": (root.editing && Labels.isDemoText(root.job.description) ? "(Demo) " : "") + descField.text,
            "category": categoryKey,
            "location": root._location,
            "paymentType": root.paymentType.toLowerCase(),
            "payment": root._payment(),
            "duration": durationField.text,
            "durationKind": Labels.durationKinds[Math.max(0, durationKindBox.currentIndex)],
            "experienceLevel": Labels.experienceLevels[Math.max(0, experienceBox.currentIndex)],
            "remote": remoteSwitch.checked || root.online,
            "skills": skillsList,
            "minAge": root.minAges[Math.max(0, ageBox.currentIndex)],
            // An edit's dates may stay as they were, even past (fieldErrors).
            "editJobId": root.editJobId
        }
        // A new job says when the work is; an older job without a schedule
        // keeps none until one is chosen.
        if (!root.editing || root.scheduleKind !== "") {
            var when = root._schedule()
            for (var k in when) out[k] = when[k]
        }
        return out
    }

    // Marks every field that needs fixing (the service's own rules) and
    // moves focus to the first one. Returns true when there is nothing to fix.
    function _markErrors(fields) {
        var errors = App.jobs.fieldErrors(fields)
        // Text that isn't a whole number ("1,5") reads as 0: say what's wrong with it.
        if (errors.payment && paymentField.text.trim() !== "" && App.wholeNumber(paymentField.text) === undefined)
            errors.payment = "Enter the pay in whole crowns, for example 1500"
        var marked = [[titleField, "title"], [descField, "description"], [skillsField, "skills"],
                      [paymentField, "payment"], [startDateField, "startDate"], [endDateField, "endDate"],
                      [startTimeField, "startTime"], [endTimeField, "endTime"], [durationField, "duration"]]
        var first = null
        for (var i = 0; i < marked.length; ++i) {
            var message = errors[marked[i][1]] || ""
            marked[i][0].errorText = message
            if (message.length > 0 && !first) first = marked[i][0]
        }
        // The kind and the days are buttons: their problem shows under them.
        root._whenErrors = { "scheduleKind": errors.scheduleKind || "", "weekdays": errors.weekdays || "" }
        if (!first && (errors.scheduleKind || errors.weekdays)) {
            var button = errors.scheduleKind ? kindButtons.itemAt(0) : dayButtons.itemAt(0)
            if (button) {
                if (button.activeFocus && typeof toast !== "undefined" && toast !== null)
                    toast.announce(errors.scheduleKind || errors.weekdays)
                button.forceActiveFocus()
            }
            return false
        }
        if (first) {
            // The form scrolls to the first marked field and focuses it; a
            // toast as well only covered the fields further down. A screen
            // reader reads the field with its error. Already in that field,
            // focus doesn't move, so the error is said on its own.
            var input = first.field || first.area
            if (input.activeFocus && typeof toast !== "undefined" && toast !== null) toast.announce(first.errorText)
            input.forceActiveFocus()
            return false
        }
        return true
    }

    function _doSubmit(statusValue) {
        root._lastStatus = statusValue
        var fields = root._fields()
        fields.status = statusValue
        if (!root._markErrors(fields)) return
        App.jobs.createJob(fields)
    }

    // Saves the edited job; statusValue "" keeps its current status.
    function _saveEdit(statusValue) {
        var fields = root._fields()
        if (statusValue.length > 0) fields.status = statusValue
        if (!root._markErrors(fields)) return
        root._failed = false
        root._saving = true
        App.jobs.updateJob(root.editJobId, fields)   // jobFailed fires synchronously
        root._saving = false
        if (root._failed) return
        if (typeof toast !== "undefined" && toast !== null)
            toast.show(statusValue === "open" && root.job.status === "draft" ? "Job published"
                                                                            : "Changes saved", "success")
        root.navigate("myJobs")
    }

    Connections {
        target: App.jobs
        function onJobCreated(jobId) {
            if (root.editing) return
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(root._lastStatus === "draft" ? "Draft saved. You can publish it from My jobs."
                                                        : "Job published", "success")
            root.navigate("myJobs")
        }
        function onJobFailed(reason) {
            root._failed = true
            if (typeof toast !== "undefined" && toast !== null)
                toast.show(reason, "danger")
        }
    }

    readonly property int gutter: Theme.gutter(root.width)
    // Two columns of fields once the page is wide enough to hold them
    // (a 1100px window with the sidebar open).
    readonly property bool wide: root.width >= 860

    Item {
        anchors.fill: parent
        visible: App.session.currentUserRole !== "employer"

        EmptyState {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: root.gutter
            anchors.rightMargin: root.gutter
            anchors.topMargin: Theme.spacingXXL
            title: "Only employers can post jobs"
            body: "Switch to the employer demo account to try posting."
            icon: "square-pen"
            actionText: "Switch to employer demo"
            onActionClicked: App.auth.loginAsDemo("employer1")
        }
    }

    Item {
        anchors.fill: parent
        visible: App.session.currentUserRole === "employer" && root.cannotEdit

        EmptyState {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: root.gutter
            anchors.rightMargin: root.gutter
            anchors.topMargin: Theme.spacingXXL
            title: "This job can't be edited"
            body: "It may have been deleted, or it belongs to someone else."
            icon: "square-pen"
            actionText: "Back to my jobs"
            onActionClicked: root.navigate("myJobs")
        }
    }

    // A heading with a hairline, used for each group of fields.
    component FieldGroup: ColumnLayout {
        id: fieldGroup
        property string title: ""
        Layout.fillWidth: true
        spacing: Theme.spacingMD
        Text {
            textFormat: Text.PlainText
            text: fieldGroup.title
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontLG + 2
            font.weight: Font.DemiBold
            font.letterSpacing: Theme.tracking(Theme.fontLG + 2)
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        Divider { Layout.fillWidth: true }
    }

    // One step of "From post to paid": a figure in the heading face, then a
    // short title and a line of explanation.
    component GuideStep: RowLayout {
        id: step
        property string number: ""
        property string title: ""
        property string body: ""
        Layout.fillWidth: true
        spacing: Theme.spacingLG
        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignTop
            Layout.preferredWidth: 28
            text: step.number
            color: Theme.accentText
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontMD
            font.weight: Font.Bold
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingXS
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: step.title
                color: Theme.text
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontMD
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
            }
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: step.body
                color: Theme.textMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSM
                lineHeight: Theme.lineHeightBody
                wrapMode: Text.Wrap
            }
        }
    }

    Flickable {
        id: flick
        objectName: "postJobFlick"
        anchors.fill: parent
        visible: App.session.currentUserRole === "employer" && !root.cannotEdit
        contentWidth: width
        contentHeight: Math.max(formColumn.implicitHeight,
                                guide.visible ? guide.y - formColumn.y + guide.implicitHeight : 0)
                       + Theme.spacingXXL + Theme.spacing4XL + Theme.spacingLG
        // The room at the end keeps Publish job clear of a toast at the
        // bottom of the window when scrolled all the way down.
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        // The form fills the text column; a short guide to what happens next
        // sits beside it once there is room for both.
        readonly property int guideWidth: 280
        readonly property bool showGuide: flick.width - root.gutter * 2
                                          >= Theme.textMaxWidth + Theme.spacing3XL + guideWidth

        ColumnLayout {
            id: formColumn
            x: root.gutter
            y: Theme.spacingXXL
            width: Math.min(flick.width - root.gutter * 2, Theme.textMaxWidth)
            spacing: Theme.spacingXXL

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                objectName: "postJobIntro"
                text: root.editing && root.job.status === "draft"
                      ? "This draft stays private until you publish it. Workers see the title, pay and place first, so make those specific."
                      : root.editing && root.job.reviewState === "pending"
                      ? "This job waits for a Gigvanta moderator, so it isn't in Find work yet. Your changes are checked with it."
                      : root.editing && root.job.reviewState === "declined"
                      ? "A Gigvanta moderator didn't approve this job, so it isn't in Find work. Saving your changes sends it back for review."
                      : root.editing && root.job.status === "closed"
                      ? "This job is closed, so it's hidden from Find work. Your changes show there once you reopen it."
                      : root.editing
                      ? "Changes show up in Find work as soon as you save them."
                      : "Workers see the title, pay and place first, so make those specific. You can save a draft and publish it later."
                color: Theme.textMuted
                font.pixelSize: Theme.fontLG
                font.family: Theme.fontFamily
                lineHeight: Theme.lineHeightBody
                wrapMode: Text.Wrap
            }

            // An employer who must confirm being 18 or over publishes nothing until then.
            AdultConfirm {}

            Card {
                id: formCard
                Layout.fillWidth: true

                // Entrance: the form settles in by the Theme motion tokens.
                transform: Translate { id: cardRise }
                Component.onCompleted: { opacity = 0; cardRise.y = Theme.motionOffset; cardEnter.start(); }
                ParallelAnimation {
                    id: cardEnter
                    NumberAnimation { target: formCard; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                    NumberAnimation { target: cardRise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
                }

                GridLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    columns: root.wide ? 2 : 1
                    columnSpacing: Theme.spacingLG
                    rowSpacing: Theme.spacingLG

                    // ----- The job -----
                    FieldGroup { title: "The job"; Layout.columnSpan: root.wide ? 2 : 1 }

                    MwTextField {
                        id: titleField
                        objectName: "titleField"
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        labelText: "Title"
                        placeholder: "e.g. Math tutoring for high-school students"
                        onTextChanged: errorText = text.length > 120 ? "Keep the title to 120 characters or fewer ("
                                                                       + text.length + " now)." : ""
                    }

                    MwTextArea {
                        id: descField
                        objectName: "descField"
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        labelText: "Description"
                        placeholder: "What needs doing, when, and anything a worker should bring"
                        // Read after the name: how long it is against the minimum.
                        hint: descCount.text
                        onTextChanged: errorText = text.length > 5000 ? "Keep the description to 5000 characters or fewer ("
                                                                        + text.length + " now)." : ""
                    }

                    // The description's count against the listing rules (at
                    // least 120 letters and digits and 20 words), and what to write about.
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        spacing: Theme.spacingXS
                        readonly property var count: App.jobs.descriptionCount(descField.text)

                        Text {
                            id: descCount
                            objectName: "descCount"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: parent.count.chars + " letters and digits, " + parent.count.words + " words (at least "
                                  + parent.count.minChars + " letters and digits and " + parent.count.minWords
                                  + " words; spaces count, punctuation doesn't)"
                            color: parent.count.enough ? Theme.success : Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                        Text {
                            objectName: "descTips"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: "What makes a good description: the tasks (what exactly needs doing), the place "
                                  + "(where the work is and how to get there), who it suits (experience, languages, "
                                  + "physical work), what to bring and what you provide, and how pay works."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                    }

                    MwComboBox {
                        id: categoryBox
                        objectName: "categoryBox"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "Category"
                        model: App.categories
                        textRole: "name"
                    }

                    MwComboBox {
                        id: locationBox
                        objectName: "locationBox"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "Location"
                        model: root.locations
                        textRole: "text"
                        valueRole: "value"
                        sectionRole: "group"
                    }

                    MwTextField {
                        id: skillsField
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        // The only optional field; the others are required.
                        labelText: "Skills (optional, comma-separated)"
                        placeholder: "e.g. math, patience, czech"
                        // The server keeps at most 1000 characters (as saved: "a, b").
                        onTextChanged: errorText = text.length > 1000 ? "Keep the skills to 1000 characters or fewer in all ("
                                                                        + text.length + " now)." : ""
                    }

                    // ----- Pay and time -----
                    FieldGroup {
                        title: "Pay and time"
                        Layout.columnSpan: root.wide ? 2 : 1
                        Layout.topMargin: Theme.spacingXL
                    }

                    ColumnLayout {
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        spacing: Theme.spacingXS

                        Text {
                            textFormat: Text.PlainText
                            text: "Payment type"
                            color: Theme.text
                            font.pixelSize: Theme.fontSM
                            font.weight: Font.Medium
                            font.family: Theme.fontFamily
                        }

                        // Locked pay keeps its type; the saved type stays
                        // clickable so a switch made while unlocked (an 18+
                        // age that cancels the only accepted worker) can be undone.
                        RowLayout {
                            spacing: Theme.spacingSM

                            SecondaryButton {
                                Layout.preferredWidth: 112
                                text: "Hourly"
                                objectName: "hourlyButton"
                                enabled: !root.payLocked || root.paymentType === "Hourly" || root.job.paymentType === "hourly"
                                selected: root.paymentType === "Hourly"
                                onClicked: root.paymentType = "Hourly"
                            }

                            SecondaryButton {
                                Layout.preferredWidth: 112
                                text: "Fixed"
                                objectName: "fixedButton"
                                enabled: !root.payLocked || root.paymentType === "Fixed" || root.job.paymentType === "fixed"
                                selected: root.paymentType === "Fixed"
                                onClicked: root.paymentType = "Fixed"
                            }
                        }
                    }

                    MwTextField {
                        id: paymentField
                        objectName: "paymentField"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: root.paymentType === "Hourly" ? "Pay per hour (Kč)" : "Pay for the whole job (Kč)"
                        placeholder: "e.g. 350"
                        validator: IntValidator { bottom: 1; top: 999999 }
                        hint: payHint.visible ? payHint.text : ""
                        onTextChanged: errorText = ""
                    }

                    // The Czech minimum wage beside hourly pay, and the next one once it is known.
                    Text {
                        id: payHint
                        objectName: "payHint"
                        readonly property var wage: App.jobs.minimumWage()
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        visible: root.paymentType === "Hourly" && wage.now > 0
                        text: "The Czech minimum wage is " + wage.now + " Kč an hour"
                              + (wage.next > 0 ? ", and " + wage.next + " Kč from " + wage.nextFromText : "") + "."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    Text {
                        objectName: "payLockedNote"
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        visible: root.payLocked
                        text: "You've accepted someone for this job, so the pay they agreed to can only go up. "
                              + "They'll be told about a raise."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    // ----- When is the work? -----
                    ColumnLayout {
                        id: whenBlock
                        objectName: "whenBlock"
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        spacing: Theme.spacingSM

                        Text {
                            textFormat: Text.PlainText
                            text: "When is the work?"
                            color: Theme.text
                            font.pixelSize: Theme.fontSM
                            font.weight: Font.Medium
                            font.family: Theme.fontFamily
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.spacingSM
                            Accessible.role: Accessible.Grouping
                            Accessible.name: "When is the work?"
                            Repeater {
                                id: kindButtons
                                model: root._kinds.length
                                delegate: SecondaryButton {
                                    required property int index
                                    objectName: "whenKind_" + root._kinds[index]
                                    text: root._kindNames[index]
                                    selected: root.scheduleKind === root._kinds[index]
                                    onClicked: root._setKind(root._kinds[index])
                                }
                            }
                        }
                        Text {
                            objectName: "whenKindError"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: text.length > 0
                            text: root._whenErrors.scheduleKind || ""
                            color: Theme.danger
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            visible: root._hasDates
                            columns: root.wide ? 2 : 1
                            columnSpacing: Theme.spacingLG
                            rowSpacing: Theme.spacingMD
                            MwTextField {
                                id: startDateField
                                objectName: "startDateField"
                                Layout.fillWidth: true; Layout.preferredWidth: 100
                                Layout.alignment: Qt.AlignTop
                                labelText: root.scheduleKind === "once" ? "Date"
                                           : root.scheduleKind === "dates" ? "First day" : "From (optional)"
                                placeholder: "YYYY-MM-DD"
                                validator: RegularExpressionValidator { regularExpression: /^[0-9]{0,4}(-[0-9]{0,2}(-[0-9]{0,2})?)?$/ }
                                onTextChanged: { errorText = ""; root._scheduleChanged() }
                            }
                            MwTextField {
                                id: endDateField
                                objectName: "endDateField"
                                Layout.fillWidth: true; Layout.preferredWidth: 100
                                Layout.alignment: Qt.AlignTop
                                visible: root._hasDays
                                labelText: root.scheduleKind === "dates" ? "Last day" : "Until (optional)"
                                placeholder: "YYYY-MM-DD"
                                validator: RegularExpressionValidator { regularExpression: /^[0-9]{0,4}(-[0-9]{0,2}(-[0-9]{0,2})?)?$/ }
                                onTextChanged: { errorText = ""; root._scheduleChanged() }
                            }
                        }

                        Text {
                            textFormat: Text.PlainText
                            visible: root._hasDays
                            text: "On these days"
                            color: Theme.text
                            font.pixelSize: Theme.fontSM
                            font.weight: Font.Medium
                            font.family: Theme.fontFamily
                        }
                        Flow {
                            Layout.fillWidth: true
                            visible: root._hasDays
                            spacing: Theme.spacingXS
                            Accessible.role: Accessible.Grouping
                            Accessible.name: "On these days"
                            Repeater {
                                id: dayButtons
                                model: 7
                                delegate: SecondaryButton {
                                    required property int index
                                    objectName: "whenDay_" + (index + 1)
                                    compact: true
                                    text: root._dayNames[index]
                                    accessibleName: root._dayFullNames[index]
                                    selected: root.weekdays.indexOf(index + 1) >= 0
                                    onClicked: root._toggleDay(index + 1)
                                }
                            }
                        }
                        Text {
                            objectName: "whenDaysError"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root._hasDays && text.length > 0
                            text: root._whenErrors.weekdays || ""
                            color: Theme.danger
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            visible: root._hasDates
                            columns: root.wide ? 2 : 1
                            columnSpacing: Theme.spacingLG
                            rowSpacing: Theme.spacingMD
                            MwTextField {
                                id: startTimeField
                                objectName: "startTimeField"
                                Layout.fillWidth: true; Layout.preferredWidth: 100
                                Layout.alignment: Qt.AlignTop
                                labelText: "Starts"
                                placeholder: "e.g. 9:00"
                                validator: RegularExpressionValidator { regularExpression: /^[0-9]{0,2}(:[0-9]{0,2})?$/ }
                                onTextChanged: { errorText = ""; root._scheduleChanged() }
                            }
                            MwTextField {
                                id: endTimeField
                                objectName: "endTimeField"
                                Layout.fillWidth: true; Layout.preferredWidth: 100
                                Layout.alignment: Qt.AlignTop
                                labelText: "Ends"
                                placeholder: "e.g. 13:00"
                                validator: RegularExpressionValidator { regularExpression: /^[0-9]{0,2}(:[0-9]{0,2})?$/ }
                                onTextChanged: { errorText = ""; root._scheduleChanged() }
                            }
                        }
                        Text {
                            objectName: "whenPublicNote"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root._hasDates
                            text: "Everyone can see these times. For a job at your home, you can choose "
                                  + "\u201CFlexible\u201D and agree the times in chat."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                        Text {
                            objectName: "whenEndedNote"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root.editing && !!root.job.ended
                            text: "This job's last day has passed. Change the dates before you open it again."
                            color: Theme.danger
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                    }

                    MwComboBox {
                        id: durationKindBox
                        objectName: "durationKindBox"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "How long is the job?"
                        model: Labels.durationNames
                        // Set by the schedule, except for Flexible (or none yet).
                        enabled: !root._hasDates
                    }

                    MwTextField {
                        id: durationField
                        objectName: "scheduleField"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "Schedule details"
                        placeholder: "e.g. 2 h / week, Saturday morning"
                        onTextChanged: errorText = text.length > 100 ? "Keep the schedule details to 100 characters or fewer ("
                                                                       + text.length + " now)." : ""
                    }

                    Text {
                        objectName: "ownDetailsNote"
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        visible: root._ownDetails
                        text: "You wrote your own schedule details. Check they still match."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    // Held for a moderator whoever posts it (server:
                    // private.listing_youth_review), said before Publish.
                    Text {
                        objectName: "youthReviewNote"
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        visible: App.online.active && App.jobs.youthReviewed(root._fields())
                        text: "This job is open to people under 18, so a Gigvanta moderator checks it before anyone "
                              + "else sees it, and again after any change to its words, schedule or age."
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    // ----- Who can apply -----
                    FieldGroup {
                        title: "Who can apply"
                        Layout.columnSpan: root.wide ? 2 : 1
                        Layout.topMargin: Theme.spacingXL
                    }

                    MwComboBox {
                        id: experienceBox
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "Experience level"
                        model: Labels.experienceNames
                    }

                    MwComboBox {
                        id: ageBox
                        objectName: "ageBox"
                        Layout.fillWidth: true; Layout.preferredWidth: 100   // equal columns
                        Layout.alignment: Qt.AlignTop   // an error under the field beside it must not shift this one
                        labelText: "Minimum age"
                        model: ["15+ (anyone)", "16+", "18+ (alcohol, late evenings)"]
                        // Hours only for people 18 or over are marked on the
                        // end time; a new age marks it again or clears it.
                        onCurrentIndexChanged: {
                            if (endTimeField.errorText.length > 0)
                                endTimeField.errorText = App.jobs.fieldErrors(root._fields()).endTime || ""
                        }
                    }

                    Text {
                        objectName: "underAgeNote"
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        visible: root.underAgeApplicants > 0
                        // Pending applications are closed, accepted places cancelled.
                        readonly property int closing: root.underAgeApplicants - root.underAgeAccepted
                        readonly property int cancelling: root.underAgeAccepted
                        text: closing > 0 && cancelling > 0
                              ? root.underAgeApplicants + " people who applied are younger than this. Saving closes "
                                + (closing === 1 ? "1 application" : closing + " applications") + ", cancels "
                                + (cancelling === 1 ? "the place of 1 person" : "the places of " + cancelling + " people")
                                + " you accepted and tells them why."
                              : cancelling > 0
                              ? (cancelling === 1 ? "1 person you accepted is" : cancelling + " people you accepted are")
                                + " younger than this. Saving cancels " + (cancelling === 1 ? "their place" : "their places")
                                + " and tells them why."
                              : (closing === 1 ? "1 person who applied is" : closing + " people who applied are")
                                + " younger than this. Saving closes " + (closing === 1 ? "their application" : "their applications")
                                + " and tells them why."
                        color: Theme.danger
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        wrapMode: Text.Wrap
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        spacing: Theme.spacingXS

                        MwSwitch {
                            id: remoteSwitch
                            objectName: "remoteSwitch"
                            text: "Can be done remotely"
                            enabled: !root.online
                            onToggled: root._remoteChoice = checked
                            Accessible.description: root.online ? onlineNote.text : ""
                        }
                        Text {
                            id: onlineNote
                            objectName: "onlineNote"
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            visible: root.online
                            text: "An online job is always done remotely."
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                            wrapMode: Text.Wrap
                        }
                    }

                    // ----- Actions, bottom-left -----
                    Divider {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        Layout.topMargin: Theme.spacingSM
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.columnSpan: root.wide ? 2 : 1
                        spacing: Theme.spacingMD

                        PrimaryButton {
                            visible: !root.editing
                            text: "Publish job"
                            onClicked: root._doSubmit("open")
                        }

                        SecondaryButton {
                            visible: !root.editing
                            text: "Save as draft"
                            onClicked: root._doSubmit("draft")
                        }

                        PrimaryButton {
                            visible: root.editing
                            text: root.job.status === "draft" ? "Publish job" : "Save changes"
                            onClicked: root._saveEdit(root.job.status === "draft" ? "open" : "")
                        }

                        SecondaryButton {
                            visible: root.editing && root.job.status === "draft"
                            text: "Save draft"
                            onClicked: root._saveEdit("")
                        }

                        TextButton {
                            Layout.leftMargin: Theme.spacingXS
                            text: "Cancel"
                            muted: true
                            onClicked: root.navigate("myJobs")
                        }

                        Item { Layout.fillWidth: true }
                    }
                }
            }
        }

        ColumnLayout {
            id: guide
            visible: flick.showGuide
            x: formColumn.x + formColumn.width + Theme.spacing3XL
            y: formColumn.y + formCard.y
            width: flick.guideWidth
            spacing: 0

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingSM
                Logo {
                    tile: false
                    size: 16
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    Layout.rightMargin: 2
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: "From post to paid"
                    color: Theme.text
                    font.family: Theme.headingFamily
                    font.pixelSize: Theme.fontXL
                    font.weight: Font.Bold
                    font.letterSpacing: Theme.tracking(Theme.fontXL)
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
            }
            Divider { Layout.fillWidth: true; Layout.topMargin: Theme.spacingLG; Layout.bottomMargin: Theme.spacingXL }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingXL

                GuideStep {
                    number: "01"
                    title: "Publish"
                    body: "The job shows up in Find work straight away. A draft stays private until you publish it."
                }
                GuideStep {
                    number: "02"
                    title: "Choose who does it"
                    body: "Applications arrive in My jobs. Accept the person who fits and message them to agree the details."
                }
                GuideStep {
                    number: "03"
                    title: "Start the job"
                    body: "Mark it started when the work begins. You can keep messaging each other."
                }
                GuideStep {
                    number: "04"
                    title: "Confirm and review"
                    body: "Confirming completion records the payment, which you pay the worker directly. Then you review each other."
                }
            }
        }
    }
}
