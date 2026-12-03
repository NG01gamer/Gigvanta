import QtQuick
import QtQuick.Layouts
import MicroWork

// 1px hairline rule in Theme.border. Horizontal by default; set
// `vertical: true` for a column separator (e.g. between inline stats).
Rectangle {
    property bool vertical: false
    Layout.fillWidth: !vertical
    Layout.fillHeight: vertical
    implicitWidth: vertical ? 1 : 0
    implicitHeight: vertical ? 0 : 1
    color: Theme.border
}
