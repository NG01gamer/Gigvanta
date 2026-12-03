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

    implicitWidth: 520
    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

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

        // Chips row
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingSM

            Tag {
                text: jobData && jobData.category ? jobData.category : ""
                visible: !!(jobData && jobData.category)
            }
            Tag {
                text: "Remote"
                visible: !!(jobData && jobData.remote)
            }
            Tag {
                text: (jobData && jobData.minAge ? jobData.minAge : 15) + "+"
                visible: !!(jobData && jobData.minAge > 15)
            }
            DemoRibbon {
                visible: root._isDemo()
            }
            Item { Layout.fillWidth: true }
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

        Row {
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

            Item {
                implicitWidth: employerRow.implicitWidth
                implicitHeight: employerRow.implicitHeight
                Row {
                    id: employerRow
                    spacing: Theme.spacingSM


                    Avatar {
                        name: jobData && jobData.employerName ? jobData.employerName : ""
                        color: Theme.accent
                        size: 32
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: jobData && jobData.employerName ? jobData.employerName : ""
                        color: Theme.text
                        font.underline: employerArea.containsMouse
                        font.pixelSize: Theme.fontMD
                        font.family: Qt.application.font.family
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        textFormat: Text.PlainText
                        text: {
                            var r = jobData && jobData.employerRating !== undefined ? jobData.employerRating : 0;
                            return r > 0 ? " ★ " + Number(r).toFixed(1) : "No reviews yet";
                        }
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontSM
                        font.family: Qt.application.font.family
                        anchors.verticalCenter: parent.verticalCenter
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

            Item { Layout.fillWidth: true }

            Row {
                spacing: Theme.spacingSM

                Badge {
                    text: jobData && jobData.paymentDisplay ? jobData.paymentDisplay : ""
                    color: Theme.accent
                    textColor: "white"
                    anchors.verticalCenter: parent.verticalCenter
                }

                IconButton {
                    glyph: jobData && jobData.savedByMe ? "★" : "☆"
                    diameter: 34
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.saveToggled()
                }

                SecondaryButton {
                    text: "Apply"
                    visible: !root._hideApply()
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: root.applyRequested()
                }
            }
        }
    }
}
