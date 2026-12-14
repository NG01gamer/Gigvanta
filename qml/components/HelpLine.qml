import QtQuick
import QtQuick.Layouts
import MicroWork

// Where to get help at once, under the report form and in the block
// confirmation (as on the website, website/js/ui/helpLine.js): 112 in
// danger, Linka bezpečí for children and young people, and the labour
// inspectorate (SÚIP) for danger at work. A report goes to Gigvanta's
// moderators, who can't send help; these can.
Rectangle {
    id: root
    objectName: "helpLine"

    // Everything it says, in order, and where its links go (the smoke test reads both).
    readonly property string text: title.text + " " + emergency.text + " " + linka.text + " " + work.text
    readonly property string links: call112.url + " " + call116.url + " " + suip.url

    Layout.fillWidth: true
    implicitHeight: column.implicitHeight + Theme.spacingMD * 2
    radius: Theme.radiusSM
    color: Theme.surfaceAlt
    border.width: 1
    border.color: Theme.border

    component Line: Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        color: Theme.text
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontSM
    }

    ColumnLayout {
        id: column
        anchors.fill: parent
        anchors.margins: Theme.spacingMD
        spacing: Theme.spacingXS

        Line {
            id: title
            text: "Need help now?"
            font.weight: Font.DemiBold
        }
        Line {
            id: emergency
            objectName: "helpLineEmergency"
            text: "In danger, call 112."
        }
        Line {
            id: linka
            objectName: "helpLineLinka"
            text: "Under 18 and need to talk to someone? Linka bezpečí: 116 111, free, day and night."
        }
        Line {
            id: work
            text: "Danger or unfair treatment at work: tell the labour inspectorate (SÚIP)."
        }
        // The numbers can be called from here (a phone app or softphone
        // opens tel: links, as on the website); the text above says them too.
        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingMD

            TextButton {
                id: call112
                objectName: "helpLineCall112"
                property string url: "tel:112"
                text: "Call 112"
                accessibleName: "Call 112, the emergency number"
                link: true
                fontSize: Theme.fontSM
                onClicked: Qt.openUrlExternally(url)
            }
            TextButton {
                id: call116
                objectName: "helpLineCall116111"
                property string url: "tel:116111"
                text: "Call 116 111"
                accessibleName: "Call Linka bezpečí, 116 111"
                link: true
                fontSize: Theme.fontSM
                onClicked: Qt.openUrlExternally(url)
            }
            TextButton {
                id: suip
                objectName: "helpLineSuip"
                property string url: "https://www.suip.cz/"
                text: "suip.cz"
                accessibleName: "suip.cz, the labour inspectorate's website"
                link: true
                trailingIcon: "link"
                fontSize: Theme.fontSM
                onClicked: Qt.openUrlExternally(url)
            }
        }
    }
}
