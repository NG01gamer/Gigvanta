import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Card {
    id: root

    property var jobsModel: null

    // Location and "Remote only" are independent filters: a district limits
    // where the job is, the switch limits it to jobs that can be done remotely.
    readonly property var _locations: [
        "Any location",
        "Praha 1", "Praha 2", "Praha 3", "Praha 4", "Praha 5",
        "Praha 6", "Praha 7", "Praha 8", "Praha 9", "Praha 10"
    ]
    readonly property var _durationKeys:   ["", "hours", "day", "days", "ongoing"]
    readonly property var _durationNames:  ["Any duration", "A few hours", "One day", "Several days", "Ongoing"]
    readonly property var _experienceKeys: ["", "none", "some", "experienced"]
    readonly property var _experienceNames: ["Any experience", "No experience needed", "Some experience", "Experienced"]
    readonly property var _payKeys:  ["", "hourly", "fixed"]
    readonly property var _payNames: ["Any pay", "Hourly rate", "Fixed price"]

    readonly property string _payType: jobsModel ? jobsModel.paymentType : ""
    // Hourly rates and fixed prices aren't comparable, so each has its own range.
    readonly property int _payMax:  _payType === "fixed" ? 6000 : 600
    readonly property int _payStep: _payType === "fixed" ? 250 : 50

    readonly property bool _anyFilter: !!jobsModel && (jobsModel.searchTerm !== "" || jobsModel.category !== ""
        || jobsModel.location !== "" || jobsModel.remoteOnly || jobsModel.durationKind !== ""
        || jobsModel.experienceLevel !== "" || jobsModel.paymentType !== "")

    function clearAll() {
        if (!jobsModel) return;
        jobsModel.searchTerm = "";
        jobsModel.category = "";
        jobsModel.location = "";
        jobsModel.remoteOnly = false;
        jobsModel.durationKind = "";
        jobsModel.experienceLevel = "";
        jobsModel.paymentType = "";
        jobsModel.minPayment = 0;
    }

    implicitWidth: 320
    implicitHeight: col.implicitHeight + Theme.spacingLG * 2

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: Theme.spacingMD

        SearchField {
            id: search
            Layout.fillWidth: true
            placeholder: "Search jobs…"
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
            currentIndex: {
                if (!root.jobsModel || !root.jobsModel.location) return 0;
                var idx = root._locations.indexOf(root.jobsModel.location);
                return idx >= 0 ? idx : 0;
            }
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.location = idx <= 0 ? "" : root._locations[idx];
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

        MwComboBox {
            id: durationBox
            Layout.fillWidth: true
            labelText: "Duration"
            model: root._durationNames
            currentIndex: Math.max(0, root._durationKeys.indexOf(root.jobsModel ? root.jobsModel.durationKind : ""))
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.durationKind = root._durationKeys[idx];
            }
        }

        MwComboBox {
            id: experienceBox
            Layout.fillWidth: true
            labelText: "Experience level"
            model: root._experienceNames
            currentIndex: Math.max(0, root._experienceKeys.indexOf(root.jobsModel ? root.jobsModel.experienceLevel : ""))
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.experienceLevel = root._experienceKeys[idx];
            }
        }

        MwComboBox {
            id: payTypeBox
            Layout.fillWidth: true
            labelText: "Pay"
            model: root._payNames
            currentIndex: Math.max(0, root._payKeys.indexOf(root._payType))
            onActivated: function(idx) {
                if (!root.jobsModel) return;
                // A minimum only makes sense within one pay type; start fresh on change.
                root.jobsModel.minPayment = 0;
                root.jobsModel.paymentType = root._payKeys[idx];
            }
        }

        // Minimum pay, only once a pay type is chosen (that's when the model applies it).
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingXS
            visible: root._payType !== ""

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: (root._payType === "fixed" ? "Minimum price: " : "Minimum hourly rate: ")
                      + Math.round(payment.value) + (root._payType === "fixed" ? " Kč" : " Kč/h")
                color: Theme.text
                font.pixelSize: Theme.fontSM
                font.family: Qt.application.font.family
            }

            Slider {
                id: payment
                Layout.fillWidth: true
                from: 0
                to: root._payMax
                stepSize: root._payStep
                value: root.jobsModel ? root.jobsModel.minPayment : 0
                onMoved: {
                    if (root.jobsModel && root.jobsModel.minPayment !== value)
                        root.jobsModel.minPayment = value;
                }
            }
        }

        SecondaryButton {
            Layout.fillWidth: true
            text: "Clear filters"
            visible: root._anyFilter
            onClicked: root.clearAll()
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
            // Picking an item replaces the combos' bindings, so resync by hand
            // (e.g. after "Clear filters" or a category chosen on Home).
            var loc = root._locations.indexOf(root.jobsModel.location);
            locationBox.currentIndex = loc >= 0 ? loc : 0;
            durationBox.currentIndex = Math.max(0, root._durationKeys.indexOf(root.jobsModel.durationKind));
            experienceBox.currentIndex = Math.max(0, root._experienceKeys.indexOf(root.jobsModel.experienceLevel));
            payTypeBox.currentIndex = Math.max(0, root._payKeys.indexOf(root.jobsModel.paymentType));
        }
    }
}
