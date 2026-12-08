import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// One job as a full-width row with a hairline below (name kept from when
// it was a card). Left: title + DEMO stamp, a muted meta line with icons,
// an optional one-line description, the required skills and the employer.
// Right: the pay figure, then Save and Apply / "Applied". The whole row
// opens the job. The title is set in the heading face; rows fade and rise
// in when created.
Item {
    id: root
    objectName: "jobCard"

    property var jobData: ({})
    // One-line description under the meta line; hidden on narrow rows.
    property bool showDescription: width >= 800
    // Hairline under the row; turn off for the last row of a section if wanted.
    property bool showDivider: true
    property bool showEmployer: true
    property bool compact: false          // 12px vertical padding instead of 20
    property bool animateIn: true

    signal clicked()
    signal saveToggled()
    signal applyRequested()
    signal employerClicked()

    readonly property int _vpad: compact ? Theme.spacingMD : 20

    implicitWidth: 360
    implicitHeight: content.implicitHeight + _vpad * 2 + (showDivider ? 1 : 0)

    activeFocusOnTab: true
    Accessible.role: Accessible.ListItem
    Accessible.name: (jobData && jobData.title ? jobData.title : "") + (_isDemo() ? ", demo listing" : "")
    Keys.onReturnPressed: root.clicked()
    Keys.onEnterPressed: root.clicked()

    // Live state, so the star and the Apply button update right after a click
    // even where jobData is a one-time snapshot of a model row.
    property int _savedTick: 0
    property int _appliedTick: 0
    Connections {
        target: App ? App.saved : null
        function onChanged() { root._savedTick += 1 }
    }
    Connections {
        target: App ? App.applications : null
        function onApplicationsChanged() { root._appliedTick += 1 }
    }
    readonly property int _jobId: jobData && jobData.id ? jobData.id : 0
    // The ticks are tested, not just read: a bare `root._savedTick;` statement
    // is dropped by the QML compiler, so the binding never re-ran.
    readonly property bool _saved: {
        if (root._savedTick < 0) return false;
        return root._jobId > 0 && App && App.saved ? App.saved.isSaved(root._jobId) : !!(jobData && jobData.savedByMe);
    }
    readonly property bool _applied: {
        if (root._appliedTick < 0) return false;
        return root._jobId > 0 && App && App.applications ? App.applications.hasApplied(root._jobId) : false;
    }
    readonly property bool _open: !(jobData && jobData.status) || jobData.status === "open"
    readonly property bool _employer: !!(App && App.session && App.session.currentUserRole === "employer")

    // [{icon, text}] for MetaLine: location, duration, experience, age, category.
    function _metaParts() {
        if (!jobData) return [];
        var parts = Labels.placeParts(jobData.location, jobData.remote, false);
        var d = Labels.durationLabel(jobData.durationKind);
        if (jobData.duration) d = d ? d + " (" + jobData.duration + ")" : jobData.duration;
        if (d) parts.push({ icon: "clock", text: d });
        var e = Labels.experienceLabel(jobData.experienceLevel);
        if (e) parts.push({ text: e });
        if (jobData.minAge > 15) parts.push({ text: "Age " + jobData.minAge + "+" });
        if (jobData.category) parts.push({ text: jobData.category });
        return parts;
    }
    // Kept for callers of the old card API.
    function _metaLine() {
        return _metaParts().map(function (p) { return p.text; }).join(" · ");
    }

    // Required skills (spec §6), at most five, then "+N more".
    readonly property var _skills: {
        var s = jobData && jobData.skills ? jobData.skills : [];
        if (typeof s === "string") s = s.split(",");
        var out = [];
        for (var i = 0; i < s.length; ++i) {
            var t = String(s[i]).trim();
            if (t.length > 0) out.push(t);
        }
        return out;
    }
    readonly property int _maxSkills: 5

    function _isDemo() {
        if (!jobData) return false;
        if (jobData.isDemo !== undefined) return !!jobData.isDemo;
        return !!jobData.description && String(jobData.description).indexOf("(Demo)") === 0;
    }

    readonly property string _title: jobData && jobData.title ? jobData.title : ""

    function _hideApply() {
        if (!App || !App.session) return false;
        if (App.session.currentUserRole === "employer") return true;
        if (jobData && jobData.employerId !== undefined && jobData.employerId === App.session.currentUserId) return true;
        return false;
    }

    // Entrance: fade and rise, only while the page has just opened
    // (Theme.entering()); rows rebuilt by a model refresh simply appear.
    transform: Translate { id: rise }
    Component.onCompleted: if (animateIn && Theme.entering()) { opacity = 0; rise.y = Theme.motionOffset; enter.start(); }
    ParallelAnimation {
        id: enter
        NumberAnimation { target: root; property: "opacity"; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
        NumberAnimation { target: rise; property: "y"; to: 0; duration: Theme.animMedium; easing.type: Theme.easing }
    }

    // Row hover tint, a little wider than the text column.
    Rectangle {
        anchors.fill: parent
        anchors.leftMargin: -Theme.spacingMD
        anchors.rightMargin: -Theme.spacingMD
        anchors.topMargin: 2
        anchors.bottomMargin: root.showDivider ? 3 : 2
        radius: Theme.radiusSM
        color: rowHover.hovered ? Theme.hover : "transparent"
        Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
    }
    FocusRing { target: root; targetRadius: Theme.radiusSM }

    HoverHandler { id: rowHover; cursorShape: Qt.PointingHandCursor }
    // Background click (buttons swallow their own clicks via MouseArea).
    TapHandler { onTapped: root.clicked() }

    RowLayout {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: root._vpad
        spacing: Theme.spacingXL

        // A Column, not a ColumnLayout: when the title or the meta line wraps,
        // a positioner moves the rows below at once, where Qt 6.4 layouts
        // dropped that re-layout and drew the description over the title.
        Column {
            id: textColumn
            Layout.fillWidth: true
            Layout.preferredWidth: 100
            Layout.alignment: Qt.AlignTop
            spacing: Theme.spacingSM

            // Title row: the title takes what it needs, the stamp follows it
            // directly. In a narrow row the title wraps to a second line
            // instead of being cut short, and the stamps move to the start
            // of the meta line so they never float clear of the text.
            RowLayout {
                id: titleRow
                // As wide as title + stamps, so the stamp follows the title.
                width: Math.min(textColumn.width, implicitWidth)
                spacing: Theme.spacingSM

                // Measured from implicit sizes and the row's own width only
                // (nothing a layout pass assigns), so moving the stamps can't
                // flip the decision back, and the decision never changes in
                // the middle of a layout pass. Qt 6.4 drops the re-layout
                // asked for from inside a pass, which left rows overlapping.
                readonly property real _stampsWidth: (root._isDemo() ? demoStamp.implicitWidth + spacing : 0)
                                                    + (!root._open ? closedBadge.implicitWidth + spacing : 0)
                readonly property bool stampsBelow: _stampsWidth > 0
                                                    && Math.ceil(titleText.implicitWidth) + 4 + _stampsWidth
                                                       > textColumn.width

                // The Item follows the wrapped text's real height; a wrapping
                // Text placed straight in a layout keeps a stale height on 6.4.
                Item {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    Layout.maximumWidth: Math.ceil(titleText.implicitWidth) + 4   // slack: variable-font metrics round down
                    implicitWidth: Layout.maximumWidth
                    implicitHeight: titleText.height

                    Text {
                        id: titleText
                        width: parent.width
                        textFormat: Text.PlainText
                        text: jobData && jobData.title ? jobData.title : ""
                        color: Theme.text
                        font.pixelSize: Theme.fontLG + 2
                        font.weight: Font.DemiBold
                        font.letterSpacing: Theme.tracking(Theme.fontLG + 2)
                        font.family: Theme.headingFamily
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                }
                DemoRibbon {
                    id: demoStamp
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 2
                    visible: root._isDemo() && !titleRow.stampsBelow
                }
                Badge {
                    id: closedBadge
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 2
                    visible: !root._open && !titleRow.stampsBelow
                    text: "Closed"
                    color: Theme.danger
                }
            }

            MetaLine {
                objectName: "jobCardMeta"
                // A long schedule ("A few hours (Every Saturday morning…)")
                // is cut with "…" inside the card, not past its edge.
                width: textColumn.width
                parts: root._metaParts()
                demo: root._isDemo() && titleRow.stampsBelow
                closed: !root._open && titleRow.stampsBelow
            }

            Text {
                textFormat: Text.PlainText
                width: textColumn.width
                visible: root.showDescription && text.length > 0
                text: jobData ? Labels.withoutDemoPrefix(jobData.description) : ""
                color: Theme.textMuted
                font.pixelSize: Theme.fontSM
                font.family: Theme.fontFamily
                maximumLineCount: 1
                elide: Text.ElideRight
            }

            Flow {
                width: textColumn.width
                visible: root._skills.length > 0
                spacing: 6
                Accessible.role: Accessible.List
                Accessible.name: "Required skills"
                Repeater {
                    model: root._skills.slice(0, root._maxSkills)
                    Tag {
                        required property string modelData
                        text: modelData
                        outlined: true
                    }
                }
                Tag {
                    visible: root._skills.length > root._maxSkills
                    text: "+" + (root._skills.length - root._maxSkills) + " more"
                }
            }

            // Employer and rating; opens the employer's profile, not the job.
            // The badge follows them on the same line when the whole line
            // fits, else it takes a line of its own below the name, so it
            // never runs out of the card (or out of the link).
            Item {
                id: employerBox
                visible: root.showEmployer && !!(jobData && jobData.employerName)
                width: textColumn.width
                // From implicit sizes and the box's own width only, so
                // placing the badge can't flip the decision back.
                readonly property bool badgeBelow: employerBadge.known
                                                   && employerRow.implicitWidth + employerRow.spacing
                                                      + employerBadge.implicitWidth > width
                height: employerRow.y + employerRow.implicitHeight
                        + (badgeBelow ? Theme.spacingXS + employerBadge.implicitHeight : 0)
                implicitHeight: height
                RowLayout {
                    id: employerRow
                    y: 2
                    spacing: 6
                    width: Math.min(implicitWidth, parent.width)

                    Avatar {
                        id: employerAvatar
                        name: jobData && jobData.employerName ? jobData.employerName : ""
                        color: jobData && jobData.employerAvatarColor ? jobData.employerAvatarColor : Theme.accent
                        size: 20
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.maximumWidth: Math.ceil(implicitWidth) + 4
                        text: jobData && jobData.employerName ? jobData.employerName : ""
                        color: Theme.text
                        font.underline: employerArea.containsMouse
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                        elide: Text.ElideRight
                    }
                    Icon {
                        readonly property real r: jobData && jobData.employerRating !== undefined ? jobData.employerRating : 0
                        visible: r > 0
                        name: "star"
                        size: 12
                        filled: true
                        color: Theme.textMuted
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: {
                            var r = jobData && jobData.employerRating !== undefined ? jobData.employerRating : 0;
                            return r > 0 ? Number(r).toFixed(1) : "No ratings yet";
                        }
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Theme.fontFamily
                    }
                }
                LinkArea {
                    id: employerArea
                    objectName: "jobCardEmployerLink"
                    y: employerRow.y
                    width: Math.max(employerRow.width, employerBadge.visible ? employerBadge.x + employerBadge.width : 0)
                    height: Math.max(employerRow.height,
                                     employerBadge.visible ? employerBadge.y + employerBadge.height - y : 0)
                    accessibleName: "Employer profile: " + (jobData && jobData.employerName ? jobData.employerName : "")
                                    + (employerBadge.known ? ", " + employerBadge.spokenText : "")
                    onActivated: root.employerClicked()
                }
                // Over the link, so its tooltip (the whole text and the
                // reason) shows; it takes no clicks, which reach the link.
                VerificationBadge {
                    id: employerBadge
                    x: employerBox.badgeBelow ? employerAvatar.width + employerRow.spacing
                                              : employerRow.width + employerRow.spacing
                    y: employerBox.badgeBelow ? employerRow.y + employerRow.height + Theme.spacingXS
                                              : employerRow.y + (employerRow.height - height) / 2
                    width: Math.max(0, Math.min(implicitWidth, employerBox.width - x))
                    kind: jobData && jobData.employerVerification ? jobData.employerVerification : ""
                    companyName: jobData && jobData.employerCompanyName ? jobData.employerCompanyName : ""
                }
            }
        }

        ColumnLayout {
            id: payColumn
            Layout.alignment: Qt.AlignTop | Qt.AlignRight
            Layout.minimumWidth: 140
            spacing: Theme.spacingSM

            PayFigure {
                Layout.alignment: Qt.AlignRight
                Layout.preferredWidth: implicitWidth
                display: jobData && jobData.paymentDisplay ? jobData.paymentDisplay : ""
                paymentType: jobData && jobData.paymentType ? jobData.paymentType : ""
            }

            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: Theme.spacingSM

                // Saving is for workers; employers have no Saved Jobs page.
                IconButton {
                    objectName: "jobCardSaveButton"
                    visible: !root._employer
                    icon: "star"
                    iconFilled: root._saved
                    active: root._saved
                    toolTip: root._saved ? "Remove from saved jobs" : "Save job"
                    // Every card has one: the name says which job.
                    accessibleName: (root._saved ? "Remove from saved jobs: " : "Save job ") + root._title
                    onClicked: root.saveToggled()
                }
                // Fixed-width slot (the Apply button's), right-aligned, so the
                // star sits at the same x whether the row says Apply or Applied.
                Item {
                    visible: !root._hideApply()
                    implicitWidth: applyButton.implicitWidth
                    implicitHeight: applyButton.implicitHeight
                    Badge {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root._applied
                        text: "Applied"
                        color: Theme.accentText
                    }
                    PrimaryButton {
                        id: applyButton
                        anchors.right: parent.right
                        compact: true
                        text: "Apply"
                        accessibleName: "Apply for " + root._title
                        visible: !root._applied && root._open
                        onClicked: root.applyRequested()
                    }
                }
            }
        }
    }

    Rectangle {
        visible: root.showDivider
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Theme.border
    }
}
