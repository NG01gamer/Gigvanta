import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Card {
    id: root

    property var jobsModel: null

    readonly property var _locations: [
        "All of Prague",
        "Praha 1", "Praha 2", "Praha 3", "Praha 4", "Praha 5",
        "Praha 6", "Praha 7", "Praha 8", "Praha 9", "Praha 10",
        "Remote"
    ]

    implicitWidth: 320
    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: Theme.spacingMD

        SearchField {
            id: search
            Layout.fillWidth: true
            text: root.jobsModel ? root.jobsModel.searchTerm : ""
            onTextChanged: {
                if (root.jobsModel && root.jobsModel.searchTerm !== text)
                    root.jobsModel.searchTerm = text;
            }
            onSubmitted: function(term) {
                if (root.jobsModel) root.jobsModel.searchTerm = term;
            }
        }

        Text {
            textFormat: Text.PlainText
            text: "Category"
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Qt.application.font.family
        }

        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingXS

            Repeater {
                model: App ? App.categories : null
                delegate: Tag {
                    required property var model
                    required property int index
                    text: model.name !== undefined ? model.name : (model.key !== undefined ? model.key : "")
                    interactive: true
                    property string _key: model.name !== undefined ? model.name : text
                    selected: !!root.jobsModel && _key !== "" && root.jobsModel.category === _key

                    onClicked: {
                        if (!root.jobsModel) return;
                        root.jobsModel.category = (root.jobsModel.category === _key) ? "" : _key;
                    }
                }
            }
        }

        MwComboBox {
            id: locationBox
            Layout.fillWidth: true
            labelText: "Location"
            model: root._locations

            function _syncFromModel() {
                if (!root.jobsModel) return;
                if (root.jobsModel.remoteOnly) {
                    currentIndex = root._locations.indexOf("Remote");
                } else if (!root.jobsModel.location) {
                    currentIndex = 0;
                } else {
                    var idx = root._locations.indexOf(root.jobsModel.location);
                    currentIndex = idx >= 0 ? idx : 0;
                }
            }

            Component.onCompleted: _syncFromModel()

            onCurrentTextChanged: {
                if (!root.jobsModel) return;
                if (currentText === "All of Prague") {
                    root.jobsModel.location = "";
                } else if (currentText === "Remote") {
                    root.jobsModel.location = "";
                    root.jobsModel.remoteOnly = true;
                } else {
                    root.jobsModel.location = currentText;
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingXS

            Text {
                textFormat: Text.PlainText
                text: "Min payment: " + Math.round(payment.value) + " Kč"
                color: Theme.text
                font.pixelSize: Theme.fontSM
                font.family: Qt.application.font.family
            }

            Slider {
                id: payment
                Layout.fillWidth: true
                from: 0
                to: 1000
                stepSize: 50
                value: root.jobsModel ? root.jobsModel.minPayment : 0
                onValueChanged: {
                    if (root.jobsModel && root.jobsModel.minPayment !== value)
                        root.jobsModel.minPayment = value;
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingSM

            Text {
                textFormat: Text.PlainText
                text: "Remote only"
                color: Theme.text
                font.pixelSize: Theme.fontSM
                font.family: Qt.application.font.family
                Layout.fillWidth: true
            }

            MwSwitch {
                id: remoteSwitch
                checked: root.jobsModel ? root.jobsModel.remoteOnly : false
                onToggled: {
                    if (root.jobsModel) root.jobsModel.remoteOnly = checked;
                }
            }
        }
    }

    Connections {
        target: root.jobsModel
        function onFilterChanged() {
            if (remoteSwitch.checked !== root.jobsModel.remoteOnly)
                remoteSwitch.checked = root.jobsModel.remoteOnly;
            if (Math.abs(payment.value - root.jobsModel.minPayment) > 0.5)
                payment.value = root.jobsModel.minPayment;
            if (search.text !== root.jobsModel.searchTerm)
                search.text = root.jobsModel.searchTerm;
            locationBox._syncFromModel();
        }
    }
}
