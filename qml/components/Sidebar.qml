import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Rectangle {
    id: root

    // Public API
    property string currentPage: "home"
    property int notificationCount: 0
    property int unreadMessageCount: 0
    property bool collapsed: false

    signal navigate(string page)

    width: collapsed ? 72 : 240
    color: Theme.surface

    Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

    // Right 1px border
    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: Theme.border
    }

    readonly property var items: [
        { key: "home",         label: "Home",            glyph: "⌂" },
        { key: "find",         label: "Find Work",       glyph: "⌕" },
        { key: "feed",         label: "Community",       glyph: "✦" },
        { key: "post",         label: "Post a Job",      glyph: "✎" },
        { key: "myJobs",       label: "My Jobs",         glyph: "☰" },
        { key: "applications", label: "My Applications", glyph: "⎘" },
        { key: "saved",        label: "Saved Jobs",      glyph: "★" },
        { key: "messages",     label: "Messages",        glyph: "✉" },
        { key: "profile",      label: "Profile",         glyph: "◉" },
        { key: "settings",     label: "Settings",        glyph: "⚙" }
    ]

    function _hidden(key) {
        if (!App || !App.session) return false;
        var role = App.session.currentUserRole;
        if (key === "post" && role === "worker") return true;
        if (key === "applications" && role === "employer") return true;
        if (key === "saved" && role === "employer") return true;
        if (key === "myJobs" && role !== "employer") return true;
        return false;
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 0
        spacing: 0

        // Logo header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 60
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spacingLG
                anchors.rightMargin: Theme.spacingLG
                spacing: Theme.spacingMD

                Logo {
                    size: 32
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                }
                Text {
                    textFormat: Text.PlainText
                    text: "MicroWork"
                    color: Theme.text
                    font.family: Qt.application.font.family
                    font.pixelSize: Theme.fontLG
                    font.bold: true
                    opacity: root.collapsed ? 0 : 1
                    Behavior on opacity { NumberAnimation { duration: 180 } }
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Theme.border
        }

        // Nav items
        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingMD
            spacing: Theme.spacingXS

            Repeater {
                model: root.items

                delegate: Item {
                    id: row
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 44 : 0
                    Layout.leftMargin: Theme.spacingSM
                    Layout.rightMargin: Theme.spacingSM

                    visible: !root._hidden(modelData.key)

                    readonly property bool active: root.currentPage === modelData.key
                    readonly property bool isMessages: modelData.key === "messages"
                    readonly property int badgeValue: isMessages ? root.unreadMessageCount : 0

                    Rectangle {
                        id: bg
                        anchors.fill: parent
                        radius: Theme.radiusMD
                        color: row.active
                               ? Theme.accentSoft
                               : (hover.hovered ? Qt.darker(Theme.surfaceAlt, 0.9) : "transparent")

                        Behavior on color { ColorAnimation { duration: 150; easing.type: Easing.OutCubic } }

                        // Left active indicator
                        Rectangle {
                            width: 3
                            height: parent.height - 12
                            radius: 1.5
                            anchors.left: parent.left
                            anchors.leftMargin: 2
                            anchors.verticalCenter: parent.verticalCenter
                            color: Theme.accent
                            visible: row.active
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingMD
                            anchors.rightMargin: Theme.spacingMD
                            spacing: Theme.spacingMD

                            Text {
                                textFormat: Text.PlainText
                                text: row.modelData.glyph
                                color: row.active ? Theme.accent : Theme.text
                                font.family: Qt.application.font.family
                                font.pixelSize: Theme.fontLG
                                Layout.preferredWidth: 24
                                horizontalAlignment: Text.AlignHCenter
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            Text {
                                textFormat: Text.PlainText
                                text: row.modelData.label
                                color: row.active ? Theme.accent : Theme.text
                                font.family: Qt.application.font.family
                                font.pixelSize: Theme.fontMD
                                font.bold: row.active
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                opacity: root.collapsed ? 0 : 1
                                Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            // Inline badge for messages
                            Rectangle {
                                visible: row.badgeValue > 0 && !root.collapsed
                                Layout.preferredHeight: 18
                                Layout.preferredWidth: Math.max(18, badgeText.implicitWidth + 10)
                                radius: 9
                                color: Theme.danger

                                Text {
                                    textFormat: Text.PlainText
                                    id: badgeText
                                    anchors.centerIn: parent
                                    text: row.badgeValue > 9 ? "9+" : row.badgeValue
                                    color: "white"
                                    font.family: Qt.application.font.family
                                    font.pixelSize: Theme.fontXS
                                    font.bold: true
                                }
                            }
                        }

                        // Collapsed-mode badge dot (top-right of the glyph area)
                        Rectangle {
                            visible: row.badgeValue > 0 && root.collapsed
                            width: 10
                            height: 10
                            radius: 5
                            color: Theme.danger
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 6
                            anchors.rightMargin: 10
                            border.width: 2
                            border.color: Theme.surface
                        }

                        HoverHandler {
                            id: hover
                            cursorShape: Qt.PointingHandCursor
                        }

                        TapHandler {
                            onTapped: root.navigate(row.modelData.key)
                        }
                    }
                }
            }
        }

        Item { Layout.fillHeight: true }

        // Collapse toggle at the bottom-left
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 52

            Rectangle {
                id: chevron
                width: 32
                height: 32
                radius: Theme.radiusMD
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacingMD
                anchors.verticalCenter: parent.verticalCenter
                color: chevHover.hovered ? Theme.surfaceAlt : "transparent"

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: root.collapsed ? "❯" : "❮"
                    color: Theme.textMuted
                    font.family: Qt.application.font.family
                    font.pixelSize: Theme.fontMD
                }

                HoverHandler {
                    id: chevHover
                    cursorShape: Qt.PointingHandCursor
                }
                TapHandler {
                    onTapped: root.collapsed = !root.collapsed
                }
            }
        }
    }
}
