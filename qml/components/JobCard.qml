import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Card {
    id: root
    hoverable: true

    property var jobData: ({})

    signal clicked()
    signal saveToggled()
    signal applyRequested()
    signal employerClicked()

    // Small enough that cards shrink with the window (1024 px minimum).
    implicitWidth: 360
    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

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
    readonly property bool _saved: {
        root._savedTick;
        return root._jobId > 0 && App && App.saved ? App.saved.isSaved(root._jobId) : !!(jobData && jobData.savedByMe);
    }
    readonly property bool _applied: {
        root._appliedTick;
        return root._jobId > 0 && App && App.applications ? App.applications.hasApplied(root._jobId) : false;
    }
    readonly property bool _open: !(jobData && jobData.status) || jobData.status === "open"

    readonly property var _durationLabels: ({ hours: "A few hours", day: "One day", days: "Several days", ongoing: "Ongoing" })
    readonly property var _experienceLabels: ({ none: "No experience needed", some: "Some experience", experienced: "Experienced" })

    function _metaLine() {
        if (!jobData) return "";
        var parts = [];
        parts.push("📍 " + (jobData.location ? jobData.location : "Remote"));
        var d = _durationLabels[jobData.durationKind] || "";
        if (jobData.duration) d = d ? d + " (" + jobData.duration + ")" : jobData.duration;
        if (d) parts.push("⏱ " + d);
        var e = _experienceLabels[jobData.experienceLevel] || "";
        if (e) parts.push(e);
        return parts.join("   ·   ");
    }

    function _initials(name) {
        if (!name) return "?";
        var parts = String(name).trim().split(/\s+/);
        var r = "";
        for (var i = 0; i < Math.min(2, parts.length); ++i) {
            if (parts[i].length > 0) r += parts[i].charAt(0).toUpperCase();
        }
        return r.length ? r : "?";
    }

    function _isDemo() {
        return !!(jobData) && !!jobData.description && jobData.description && String(jobData.description).indexOf("(Demo)") === 0;
    }

    function _hideApply() {
        if (!App || !App.session) return false;
        if (App.session.currentUserRole === "employer") return true;
        if (jobData && jobData.employerId !== undefined && jobData.employerId === App.session.currentUserId) return true;
        return false;
    }

    // Background click: card-level tap handler (children swallow their own clicks via MouseArea).
    TapHandler {
        onTapped: root.clicked()
    }

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: Theme.spacingSM

        // Chips row (wraps on narrow cards)
        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingSM

            Tag {
                text: jobData && jobData.category ? jobData.category : ""
                visible: !!(jobData && jobData.category)
            }
            Tag {
                text: jobData && jobData.remote ? "Remote" : "In person"
                visible: !!(jobData && jobData.id)
            }
            Tag {
                text: "Closed"
                visible: !root._open
            }
            Tag {
                text: (jobData && jobData.minAge ? jobData.minAge : 15) + "+"
                visible: !!(jobData && jobData.minAge > 15)
            }
            DemoRibbon {
                visible: root._isDemo()
            }
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: jobData && jobData.title ? jobData.title : ""
            color: Theme.text
            font.pixelSize: Theme.fontLG
            font.bold: true
            font.family: Qt.application.font.family
            elide: Text.ElideRight
        }

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: jobData && jobData.description ? jobData.description : ""
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }

        // Location, estimated duration and experience level (spec: every listing).
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root._metaLine()
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }

        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingXS
            visible: !!(jobData && jobData.skills && jobData.skills.length > 0)

            Repeater {
                model: jobData && jobData.skills ? jobData.skills : []
                delegate: Tag { text: modelData }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMD

            // Employer name and rating; shrinks and elides on narrow cards.
            Item {
                Layout.fillWidth: true
                Layout.minimumWidth: 60
                implicitWidth: employerRow.implicitWidth
                implicitHeight: employerRow.implicitHeight
                RowLayout {
                    id: employerRow
                    width: parent.width
                    spacing: Theme.spacingSM

                    Avatar {
                        name: jobData && jobData.employerName ? jobData.employerName : ""
                        color: Theme.accent
                        size: 32
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: jobData && jobData.employerName ? jobData.employerName : ""
                            color: Theme.text
                            font.underline: employerArea.containsMouse
                            font.pixelSize: Theme.fontMD
                            font.family: Qt.application.font.family
                            elide: Text.ElideRight
                        }
                        Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            text: {
                                var r = jobData && jobData.employerRating !== undefined ? jobData.employerRating : 0;
                                return r > 0 ? "★ " + Number(r).toFixed(1) : "No reviews yet";
                            }
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontXS
                            font.family: Qt.application.font.family
                            elide: Text.ElideRight
                        }
                    }
                }
                // Opens the employer's profile without opening the job.
                MouseArea {
                    id: employerArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.employerClicked()
                }
            }

            Badge {
                text: jobData && jobData.paymentDisplay ? jobData.paymentDisplay : ""
                color: Theme.accent
                textColor: "white"
            }

            IconButton {
                glyph: root._saved ? "★" : "☆"
                diameter: 34
                onClicked: root.saveToggled()
            }

            SecondaryButton {
                text: root._applied ? "Applied" : "Apply"
                enabled: !root._applied
                visible: !root._hideApply() && (root._applied || root._open)
                onClicked: root.applyRequested()
            }
        }
    }
}
