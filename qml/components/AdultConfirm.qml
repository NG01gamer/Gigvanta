import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// What an online employer without a year of birth sees (an account from
// before sign-up asked employers for one): employers on Gigvanta must be 18
// or over, so until they confirm a year of 18 or over (once,
// App.online.confirmBirthYear) the server publishes none of their jobs and
// starts no chat with anyone under 18. An employer whose year says under 18
// gets a note instead of the form. Hidden for everyone else.
Rectangle {
    id: root
    objectName: "adultConfirm"

    property var check: App.profiles.adultCheck()
    function reload() { check = App.profiles.adultCheck(); }
    // The year was just confirmed here: the card stays to say thank you.
    property bool thanked: false

    visible: check.needed === true || check.under18 === true || thanked
    Layout.fillWidth: true
    implicitHeight: body.implicitHeight + Theme.spacingLG * 2
    radius: Theme.radiusSM
    color: Theme.surface
    border.width: 1
    border.color: Theme.border

    // Prague's year, as the server counts ages (not this computer's).
    readonly property int thisYear: App.safety.currentYear()

    Connections { target: App.session; function onChanged() { root.thanked = false; root.reload(); } }
    Connections { target: App; function onDataRefreshed() { root.reload(); } }
    Connections {
        target: App.online
        function onBirthYearConfirmed() {
            root._busy = false;
            // Only the card that was asking says thank you.
            if (root.check.needed === true) root.thanked = true;
            root.reload();
            if (root.thanked && typeof toast !== "undefined" && toast !== null) toast.announce(done.text);
        }
        function onBirthYearFailed(reason) {
            root._busy = false;
            yearInput.errorText = reason;
            yearInput.field.forceActiveFocus(Qt.OtherFocusReason);
        }
    }
    property bool _busy: false

    function yearError() {
        const year = parseInt(yearInput.text, 10);
        if (isNaN(year) || year < root.thisYear - 100 || year > root.thisYear)
            return "Enter the year you were born, e.g. 1990";
        if (root.thisYear - year - 1 < 18) return "Employers on Gigvanta must be 18 or over";
        return "";
    }
    function submit() {
        if (root._busy) return;
        yearInput.errorText = yearError();
        if (yearInput.errorText !== "") {
            yearInput.field.forceActiveFocus(Qt.TabFocusReason);
            return;
        }
        root._busy = true;
        App.online.confirmBirthYear(parseInt(yearInput.text, 10));
    }

    // The strip on the left says it needs doing.
    Rectangle {
        width: 4
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        radius: Theme.radiusSM
        color: Theme.warning
        visible: !root.thanked
    }

    ColumnLayout {
        id: body
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Theme.spacingLG
        anchors.leftMargin: Theme.spacingLG + 4
        spacing: Theme.spacingSM

        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: "Confirm your year of birth"
            color: Theme.text
            font.family: Theme.headingFamily
            font.pixelSize: Theme.fontLG
            font.weight: Font.Bold
            wrapMode: Text.Wrap
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        Text {
            objectName: "adultConfirmBody"
            textFormat: Text.PlainText
            Layout.fillWidth: true
            visible: !root.thanked
            text: root.check.under18 === true
                  ? "Your year of birth says you're under 18. Employers on Gigvanta must be 18 or over, so you can't publish jobs or start a chat with anyone under 18."
                  : "Employers on Gigvanta must be 18 or over (Czech law). Until you confirm your year of birth, you can't publish jobs or start a chat with anyone under 18. Your jobs and chats stay as they are. You can enter it only once, so check it first. Nobody else sees it."
            color: Theme.text
            font.pixelSize: Theme.fontMD
            font.family: Theme.fontFamily
            lineHeight: Theme.lineHeightBody
            wrapMode: Text.Wrap
        }
        RowLayout {
            visible: root.check.needed === true && !root.thanked
            spacing: Theme.spacingMD
            Layout.fillWidth: true
            MwTextField {
                id: yearInput
                objectName: "adultConfirmYear"
                Layout.preferredWidth: 220
                labelText: "Year of birth"
                placeholder: String(root.thisYear - 30)
                hint: "Four digits, for example " + (root.thisYear - 30)
                validator: RegularExpressionValidator { regularExpression: /[0-9]{0,4}/ }
                onTextChanged: if (errorText.length > 0) errorText = root.yearError()
                onAccepted: root.submit()
            }
            PrimaryButton {
                objectName: "adultConfirmButton"
                Layout.alignment: Qt.AlignBottom
                text: root._busy ? "Confirming…" : "Confirm"
                loading: root._busy
                onClicked: root.submit()
            }
            Item { Layout.fillWidth: true }
        }
        Text {
            id: done
            objectName: "adultConfirmDone"
            visible: root.thanked
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: "Thank you. You can publish jobs and write to people again."
            color: Theme.success
            font.pixelSize: Theme.fontMD
            font.weight: Font.Medium
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
            activeFocusOnTab: false
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }
    }
}
