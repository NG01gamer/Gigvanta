import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Job filters as a plain column on the page background: no outer card.
// A Space Grotesk "Filters" heading, then sections (search, category,
// where, job, pay) separated by hairlines and opened by small semibold
// labels. Categories are pills with radio semantics: the current one takes
// the accentSoft fill, an indicator outline and accentText (lime fills stay
// for the page's primary action).
Item {
    id: root
    objectName: "filterPanel"

    property var jobsModel: null

    // Location and "Remote only" are independent filters: a place or an
    // area ("All of Prague", "Anywhere outside Prague") limits where the job
    // is, the switch limits it to jobs that can be done remotely (online
    // jobs included). { text, value, group }, grouped Prague, Outside
    // Prague, Online (JobsService::locationFilterChoices).
    readonly property var _locations: Array.prototype.slice.call(App.jobs.locationFilterChoices())
    function _locationIndex(value) {
        for (var i = 0; i < _locations.length; ++i)
            if (_locations[i].value === value) return i;
        return 0;
    }
    readonly property var _durationKeys:   [""].concat(Labels.durationKinds)
    readonly property var _durationNames:  ["Any duration"].concat(Labels.durationNames)
    readonly property var _experienceKeys: [""].concat(Labels.experienceLevels)
    readonly property var _experienceNames: ["Any experience"].concat(Labels.experienceNames)
    readonly property var _payKeys:  ["", "hourly", "fixed"]
    readonly property var _payNames: ["Any pay", "Hourly rate", "Fixed price"]

    readonly property string _payType: jobsModel ? jobsModel.paymentType : ""
    readonly property string _category: jobsModel ? jobsModel.category : ""
    // Hourly rates and fixed prices aren't comparable, so each has its own range.
    readonly property int _payMax:  _payType === "fixed" ? 6000 : 600
    readonly property int _payStep: _payType === "fixed" ? 250 : 50

    // Spaces alone in the search box filter nothing (the model trims the term).
    readonly property bool _anyFilter: !!jobsModel && (jobsModel.searchTerm.trim() !== "" || jobsModel.category !== ""
        || jobsModel.location !== "" || jobsModel.remoteOnly || jobsModel.durationKind !== ""
        || jobsModel.experienceLevel !== "" || jobsModel.paymentType !== "" || jobsModel.when.length > 0)

    // When the work is: each chip narrows the list (JobsListModel::when).
    readonly property var _whenKeys: ["weekend", "afterschool", "summer"]
    readonly property var _whenNames: ["Weekend", "After school", "Summer holidays"]
    readonly property var _when: jobsModel ? jobsModel.when : []
    function _toggleWhen(key) {
        if (!root.jobsModel) return;
        var list = Array.prototype.slice.call(root.jobsModel.when);
        var i = list.indexOf(key);
        if (i >= 0) list.splice(i, 1); else list.push(key);
        root.jobsModel.when = list;
    }
    // Saved searches and their daily emails are on the website.
    readonly property string _savedSearches: App.online.websitePage("saved?tab=searches")

    function clearAll() {
        if (!jobsModel) return;
        jobsModel.resetFilters();
    }

    function _setCategory(name) {
        if (root.jobsModel) root.jobsModel.category = name;
    }

    implicitWidth: 248
    implicitHeight: col.implicitHeight

    // Small semibold label that opens a filter section.
    component SectionLabel: Text {
        textFormat: Text.PlainText
        color: Theme.textMuted
        font.pixelSize: Theme.fontSM
        font.weight: Font.DemiBold
        font.family: Theme.fontFamily
    }

    // One category as a pill. Radio semantics: Return / Space choose it;
    // the arrow keys move to the neighbouring pill.
    component CategoryPill: Item {
        id: pill
        property string label: ""
        property string value: ""
        readonly property bool current: root._category === value
        readonly property bool _hovered: pillHover.hovered

        implicitWidth: Math.min(pillText.implicitWidth, root.width - 28) + 28
        implicitHeight: Theme.controlHeightCompact
        activeFocusOnTab: true
        Accessible.role: Accessible.RadioButton
        Accessible.name: label
        Accessible.checkable: true
        Accessible.checked: current
        Accessible.onPressAction: root._setCategory(value)
        Keys.onReturnPressed: root._setCategory(value)
        Keys.onEnterPressed: root._setCategory(value)
        Keys.onSpacePressed: root._setCategory(value)
        Keys.onRightPressed: nextItemInFocusChain(true).forceActiveFocus()
        Keys.onDownPressed: nextItemInFocusChain(true).forceActiveFocus()
        Keys.onLeftPressed: nextItemInFocusChain(false).forceActiveFocus()
        Keys.onUpPressed: nextItemInFocusChain(false).forceActiveFocus()

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: pill.current ? Theme.accentSoft : pill._hovered ? Theme.hover : "transparent"
            border.width: 1
            border.color: pill.current ? Theme.indicator
                        : pill._hovered ? Theme.borderStrong : Theme.border
            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        Text {
            id: pillText
            textFormat: Text.PlainText
            anchors.centerIn: parent
            width: Math.min(implicitWidth, pill.width - 28)
            text: pill.label
            color: pill.current ? Theme.accentText : pill._hovered ? Theme.text : Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.weight: pill.current ? Font.DemiBold : Font.Medium
            font.family: Theme.fontFamily
            elide: Text.ElideRight
            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        FocusRing { target: pill; targetRadius: pill.height / 2 }
        HoverHandler { id: pillHover; cursorShape: Qt.PointingHandCursor }
        TapHandler { onTapped: root._setCategory(pill.value) }
    }

    // One When chip: on or off (checkbox semantics). Return / Space toggle it.
    component WhenPill: Item {
        id: whenPill
        property string label: ""
        property string value: ""
        readonly property bool current: root._when.indexOf(value) >= 0
        readonly property bool _hovered: whenHover.hovered

        objectName: "whenPill_" + value
        implicitWidth: Math.min(whenText.implicitWidth, root.width - 28) + 28
        implicitHeight: Theme.controlHeightCompact
        activeFocusOnTab: true
        Accessible.role: Accessible.CheckBox
        Accessible.name: label
        Accessible.checkable: true
        Accessible.checked: current
        Accessible.onPressAction: root._toggleWhen(value)
        Accessible.onToggleAction: root._toggleWhen(value)
        Keys.onReturnPressed: root._toggleWhen(value)
        Keys.onEnterPressed: root._toggleWhen(value)
        Keys.onSpacePressed: root._toggleWhen(value)

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: whenPill.current ? Theme.accentSoft : whenPill._hovered ? Theme.hover : "transparent"
            border.width: 1
            border.color: whenPill.current ? Theme.indicator
                        : whenPill._hovered ? Theme.borderStrong : Theme.border
            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
            Behavior on border.color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        Text {
            id: whenText
            textFormat: Text.PlainText
            anchors.centerIn: parent
            width: Math.min(implicitWidth, whenPill.width - 28)
            text: whenPill.label
            color: whenPill.current ? Theme.accentText : whenPill._hovered ? Theme.text : Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.weight: whenPill.current ? Font.DemiBold : Font.Medium
            font.family: Theme.fontFamily
            elide: Text.ElideRight
            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
        }
        FocusRing { target: whenPill; targetRadius: whenPill.height / 2 }
        HoverHandler { id: whenHover; cursorShape: Qt.PointingHandCursor }
        TapHandler { onTapped: root._toggleWhen(whenPill.value) }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.controlHeightCompact
            spacing: Theme.spacingSM

            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: "Filters"
                color: Theme.text
                font.family: Theme.headingFamily
                font.pixelSize: Theme.fontXL
                font.weight: Font.Bold
                font.letterSpacing: Theme.tracking(Theme.fontXL)
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }
            TextButton {
                text: "Reset filters"
                fontSize: Theme.fontSM
                visible: root._anyFilter
                onClicked: root.clearAll()
            }
        }

        SearchField {
            id: search
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingMD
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

        Divider { Layout.topMargin: Theme.spacingXL }

        SectionLabel {
            text: "Category"
            Layout.topMargin: Theme.spacingXL
            Layout.bottomMargin: Theme.spacingMD
        }

        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingSM
            Accessible.role: Accessible.Grouping
            Accessible.name: "Category"

            CategoryPill { label: "All categories"; value: "" }
            Repeater {
                model: App ? App.categories : null
                delegate: CategoryPill {
                    required property var model
                    label: model.name !== undefined ? model.name : ""
                    value: label
                    // Categories hidden in Settings have no jobs to filter by.
                    visible: App.settings.prohibitedCategories.indexOf(label) < 0
                }
            }
        }

        Divider { Layout.topMargin: Theme.spacingXL }

        SectionLabel {
            text: "When"
            Layout.topMargin: Theme.spacingXL
            Layout.bottomMargin: Theme.spacingMD
        }

        Flow {
            Layout.fillWidth: true
            spacing: Theme.spacingSM
            Accessible.role: Accessible.Grouping
            Accessible.name: "When"

            Repeater {
                model: root._whenKeys.length
                delegate: WhenPill {
                    required property int index
                    label: root._whenNames[index]
                    value: root._whenKeys[index]
                }
            }
        }

        Text {
            objectName: "whenHint"
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingSM
            visible: root._when.length > 0
            text: "Many jobs don't list times yet."
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
            wrapMode: Text.Wrap
        }

        Divider { Layout.topMargin: Theme.spacingXL }

        MwComboBox {
            id: locationBox
            objectName: "locationFilterBox"
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXL
            labelText: "Location"
            fill: Theme.background
            model: root._locations
            textRole: "text"
            valueRole: "value"
            sectionRole: "group"
            currentIndex: root._locationIndex(root.jobsModel ? root.jobsModel.location : "")
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.location = idx <= 0 ? "" : root._locations[idx].value;
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingMD
            spacing: Theme.spacingSM

            Text {
                textFormat: Text.PlainText
                text: "Remote only"
                color: Theme.text
                font.pixelSize: Theme.fontMD
                font.family: Theme.fontFamily
                Layout.fillWidth: true
            }

            MwSwitch {
                id: remoteSwitch
                checked: root.jobsModel ? root.jobsModel.remoteOnly : false
                Accessible.name: "Remote only"
                onToggled: {
                    if (root.jobsModel) root.jobsModel.remoteOnly = checked;
                }
            }
        }

        Divider { Layout.topMargin: Theme.spacingXL }

        MwComboBox {
            id: durationBox
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXL
            labelText: "Duration"
            fill: Theme.background
            model: root._durationNames
            currentIndex: Math.max(0, root._durationKeys.indexOf(root.jobsModel ? root.jobsModel.durationKind : ""))
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.durationKind = root._durationKeys[idx];
            }
        }

        MwComboBox {
            id: experienceBox
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingMD
            labelText: "Experience"
            fill: Theme.background
            model: root._experienceNames
            currentIndex: Math.max(0, root._experienceKeys.indexOf(root.jobsModel ? root.jobsModel.experienceLevel : ""))
            onActivated: function(idx) {
                if (root.jobsModel) root.jobsModel.experienceLevel = root._experienceKeys[idx];
            }
        }

        Divider { Layout.topMargin: Theme.spacingXL }

        MwComboBox {
            id: payTypeBox
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacingXL
            labelText: "Pay"
            fill: Theme.background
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
            Layout.topMargin: Theme.spacingMD
            spacing: Theme.spacingXS
            visible: root._payType !== ""

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingSM
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root._payType === "fixed" ? "Minimum price" : "Minimum hourly rate"
                    color: Theme.text
                    font.pixelSize: Theme.fontSM
                    font.weight: Font.Medium
                    font.family: Theme.fontFamily
                }
                Text {
                    objectName: "minPayValue"
                    textFormat: Text.PlainText
                    text: App.applications.formatMoney(Math.round(payment.value)) + (root._payType === "fixed" ? "" : "/h")
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                }
            }

            Slider {
                id: payment
                Layout.fillWidth: true
                from: 0
                to: root._payMax
                stepSize: root._payStep
                value: root.jobsModel ? root.jobsModel.minPayment : 0
                Accessible.name: root._payType === "fixed" ? "Minimum price" : "Minimum hourly rate"
                onMoved: {
                    if (root.jobsModel && root.jobsModel.minPayment !== value)
                        root.jobsModel.minPayment = value;
                }

                // Rail in borderStrong (>= 3:1 on both backgrounds), the filled
                // part in the indicator colour. The handle is lime on dark and
                // olive on light (lime on #F5F5EF is only 1.15:1); a gap ring in
                // the background colour separates it from the rail, and focus
                // adds an outer ring.
                background: Rectangle {
                    x: payment.leftPadding
                    y: payment.topPadding + payment.availableHeight / 2 - height / 2
                    width: payment.availableWidth
                    height: 4
                    radius: 2
                    color: Theme.borderStrong
                    Rectangle {
                        width: payment.visualPosition * parent.width
                        height: parent.height
                        radius: 2
                        color: Theme.indicator
                    }
                }
                handle: Rectangle {
                    x: payment.leftPadding + payment.visualPosition * (payment.availableWidth - width)
                    y: payment.topPadding + payment.availableHeight / 2 - height / 2
                    implicitWidth: 18
                    implicitHeight: 18
                    radius: 9
                    color: Theme.dark ? Theme.accent : Theme.indicator
                    border.width: 2
                    border.color: Theme.background
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: -3
                        radius: width / 2
                        color: "transparent"
                        border.width: Theme.focusRing
                        border.color: Theme.focus
                        visible: payment.visualFocus || payment.activeFocus
                    }
                }
            }
        }

        Divider { Layout.topMargin: Theme.spacingXL; visible: savedSearches.visible }

        TextButton {
            id: savedSearches
            objectName: "savedSearchesLink"
            Layout.topMargin: Theme.spacingLG
            visible: root._savedSearches.length > 0
            text: "Saved searches on the website"
            accessibleName: "Saved searches and daily emails on the Gigvanta website"
            fontSize: Theme.fontSM
            link: true
            onClicked: Qt.openUrlExternally(root._savedSearches)
        }

        Item { Layout.preferredHeight: Theme.spacingXL }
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
            // (e.g. after "Reset filters" or a category chosen on Home).
            locationBox.currentIndex = root._locationIndex(root.jobsModel.location);
            durationBox.currentIndex = Math.max(0, root._durationKeys.indexOf(root.jobsModel.durationKind));
            experienceBox.currentIndex = Math.max(0, root._experienceKeys.indexOf(root.jobsModel.experienceLevel));
            payTypeBox.currentIndex = Math.max(0, root._payKeys.indexOf(root.jobsModel.paymentType));
        }
    }
}
