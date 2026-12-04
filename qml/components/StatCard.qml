import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// One figure in an inline stats row: the number in the heading face at
// fontXXL with a small muted label beneath and an optional faint sub-label.
// No box. Set `leadingRule: true` on every stat after the first to draw the
// 1px vertical hairline that separates them (32px gap either side).
Item {
    id: root

    property string title: ""        // label under the number
    property string value: ""
    property string sub: ""
    property string trend: "neutral" // "up" | "down" | "neutral"
    property bool leadingRule: false

    readonly property int _inset: leadingRule ? Theme.spacingXXL : 0

    implicitWidth: Math.max(valueText.implicitWidth, titleText.implicitWidth,
                            subText.visible ? subText.implicitWidth : 0) + _inset
    implicitHeight: col.implicitHeight

    Accessible.role: Accessible.StaticText
    Accessible.name: value + " " + title

    Rectangle {
        visible: root.leadingRule
        width: 1
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.topMargin: Theme.spacingXS
        anchors.bottomMargin: Theme.spacingXS
        color: Theme.border
    }

    ColumnLayout {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: root._inset
        spacing: 2

        Text {
            id: valueText
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.value
            color: Theme.text
            font.pixelSize: Theme.fontXXL
            font.weight: Font.Medium
            font.family: Theme.headingFamily
            font.letterSpacing: Theme.tracking(Theme.fontXXL)
            elide: Text.ElideRight
        }

        Text {
            id: titleText
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.title
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            elide: Text.ElideRight
        }

        Text {
            id: subText
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.sub
            visible: root.sub.length > 0
            font.pixelSize: Theme.fontXS
            font.family: Theme.fontFamily
            color: root.trend === "up" ? Theme.success
                 : root.trend === "down" ? Theme.danger
                 : Theme.textFaint
            elide: Text.ElideRight
        }
    }
}
