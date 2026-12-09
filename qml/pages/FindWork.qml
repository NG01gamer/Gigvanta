import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

Item {
    id: root
    objectName: "findWorkPage"

    signal navigate(string page)

    // Set by the top-bar search; applied to the job list when the page opens.
    property string initialSearch: ""
    Component.onCompleted: if (initialSearch !== "") App.allJobs.searchTerm = initialSearch

    // Dummy tick to force Repeater re-evaluation when filters change.
    property int modelTick: 0
    Connections {
        target: App.allJobs
        function onFilterChanged() { root.modelTick++ }
    }

    ApplyDialog { id: applyDialog }

    // One more page of jobs. From the keyboard, focus moves on to the first
    // job just added (the button itself moves down below the new ones).
    function showMore() {
        const first = shownJobs.count;
        App.allJobs.showMore();
        if (App.input.keyboard && jobCards.count > first)
            jobCards.itemAt(first).forceActiveFocus(Qt.TabFocusReason);
    }

    readonly property int _gutter: Theme.gutter(root.width)

    // Active filters as one plain line beside the result count.
    function _filterSummary() {
        root.modelTick
        const m = App.allJobs
        var parts = []
        // Spaces alone don't filter anything (the model trims the term).
        const term = m.searchTerm.trim()
        if (term !== "") parts.push("\u201C" + term + "\u201D")
        if (m.category !== "") parts.push(m.category)
        if (m.location !== "") parts.push(App.jobs.locationFilterLabel(m.location))
        if (m.remoteOnly) parts.push("Remote only")
        const whenNames = { "weekend": "Weekend", "afterschool": "After school", "summer": "Summer holidays" }
        for (var w = 0; w < m.when.length; ++w) parts.push(whenNames[m.when[w]] || m.when[w])
        if (m.durationKind !== "") parts.push(Labels.durationLabel(m.durationKind))
        if (m.experienceLevel !== "") parts.push(Labels.experienceLabel(m.experienceLevel))
        if (m.paymentType !== "") {
            var pay = m.paymentType === "fixed" ? "Fixed price" : "Hourly rate"
            if (m.minPayment > 0)
                pay += " from " + App.applications.formatMoney(Math.round(m.minPayment)) + (m.paymentType === "fixed" ? "" : "/h")
            parts.push(pay)
        }
        // Pay sorts keep hourly rates and fixed prices apart (see
        // JobsListModel::sortClause); say so while both kinds are listed.
        if (root._sortKeys.indexOf(m.sortOrder) > 0 && m.paymentType === "")
            parts.push(root._payGroupHint)
        return parts.length ? parts.join(" · ") : "No filters"
    }

    // Sort options, in menu order. Unknown values show as the first one,
    // which is also how the model treats them.
    readonly property var _sortKeys:   ["newest", "payHigh", "payLow"]
    readonly property var _sortLabels: ["Newest first", "Highest pay", "Lowest pay"]
    readonly property string _payGroupHint: "Hourly rates first, then fixed prices"
    readonly property int _sortIndex: {
        root.modelTick
        return Math.max(0, _sortKeys.indexOf(App.allJobs.sortOrder))
    }

    // One row of the sort menu: the option, a check on the current one and,
    // for the pay sorts while no pay type is chosen, how the two kinds of
    // pay are ordered. Up / Down move between rows, Return / Space choose.
    component SortRow: Rectangle {
        id: sortRow
        objectName: "sortRow"
        required property int index
        required property string modelData
        property bool current: false
        property string hint: ""
        signal chosen()

        width: 260
        height: hint.length ? 48 : 34
        radius: Theme.radiusSM
        color: sortRowHover.containsMouse || activeFocus ? Theme.hover : "transparent"
        Behavior on color { ColorAnimation { duration: Theme.animFast } }

        activeFocusOnTab: true
        Accessible.role: Accessible.RadioButton
        Accessible.name: modelData
        Accessible.description: hint
        Accessible.checkable: true
        Accessible.checked: current
        Accessible.onPressAction: sortRow.chosen()
        Keys.onReturnPressed: sortRow.chosen()
        Keys.onEnterPressed: sortRow.chosen()
        Keys.onSpacePressed: sortRow.chosen()
        Keys.onDownPressed: nextItemInFocusChain(true).forceActiveFocus()
        Keys.onUpPressed: nextItemInFocusChain(false).forceActiveFocus()

        FocusRing { target: sortRow; targetRadius: Theme.radiusSM }

        Column {
            anchors.verticalCenter: parent.verticalCenter
            x: Theme.spacingSM
            width: parent.width - x - Theme.spacingSM - 16 - Theme.spacingSM
            spacing: 2
            Text {
                textFormat: Text.PlainText
                width: parent.width
                text: sortRow.modelData
                color: sortRow.current ? Theme.accentText : Theme.text
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontMD
                font.weight: sortRow.current ? Font.Medium : Font.Normal
                elide: Text.ElideRight
            }
            Text {
                textFormat: Text.PlainText
                width: parent.width
                visible: sortRow.hint.length > 0
                text: sortRow.hint
                color: Theme.textMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontXS
                elide: Text.ElideRight
            }
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: Theme.spacingSM
            visible: sortRow.current
            name: "check"
            color: Theme.accentText
            size: 16
        }
        // A MouseArea, not a TapHandler: on Qt 6.4 a tap that no item inside a
        // popup accepts also reaches the TapHandlers under it, so choosing a
        // row opened the job card beneath the menu (or rebuilt it mid-tap and
        // logged "QObject::disconnect: Unexpected nullptr parameter").
        MouseArea {
            id: sortRowHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: sortRow.chosen()
        }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: root._gutter
        anchors.rightMargin: Math.max(root._gutter - Theme.spacingMD, Theme.spacingSM)
        anchors.topMargin: Theme.spacingXL + Theme.spacingSM
        spacing: 0

        // Scrolls on its own when the window is too short for every filter.
        ScrollView {
            id: filterScroll
            Layout.preferredWidth: 248 + Theme.spacingMD
            Layout.minimumWidth: 248 + Theme.spacingMD
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            FilterPanel {
                id: filterPanel
                width: 248
                jobsModel: App.allJobs
            }
        }

        Divider {
            vertical: true
            Layout.leftMargin: Theme.spacingMD
            Layout.rightMargin: root.width >= 1100 ? Theme.spacingXXL : Theme.spacingXL
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumWidth: 0
            Layout.preferredWidth: 0
            Layout.maximumWidth: Theme.contentMaxWidth - 248
            spacing: 0

            // Results header: the count as a figure, the sort link at the
            // right and the active filters on one muted line under it. The
            // page title itself lives in the TopBar.
            ColumnLayout {
                id: summary
                Layout.fillWidth: true
                Layout.rightMargin: Theme.spacingMD
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSM

                    readonly property int _count: {
                        root.modelTick
                        return App.allJobs.count
                    }

                    Text {
                        id: countFigure
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignBaseline
                        text: String(parent._count)
                        color: Theme.text
                        font.family: Theme.headingFamily
                        font.pixelSize: Theme.fontXXL
                        font.weight: Font.Bold
                        font.letterSpacing: Theme.tracking(Theme.fontXXL)
                        Accessible.role: Accessible.Heading
                        Accessible.name: parent._count === 0 ? "No jobs"
                                         : parent._count === 1 ? "1 job" : parent._count + " jobs"
                    }
                    Text {
                        textFormat: Text.PlainText
                        Layout.alignment: Qt.AlignBaseline
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: parent._count === 1 ? "open job" : "open jobs"
                        color: Theme.textMuted
                        font.family: Theme.headingFamily
                        font.pixelSize: Theme.fontXL
                        font.weight: Font.Medium
                        font.letterSpacing: Theme.tracking(Theme.fontXL)
                        elide: Text.ElideRight
                        Accessible.ignored: true
                    }

                    // Sort: a quiet "Sort  Newest first ⌄" link that opens a
                    // short menu of options.
                    RowLayout {
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Theme.spacingSM
                        Text {
                            textFormat: Text.PlainText
                            text: "Sort"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                        }
                        TextButton {
                            id: sortButton
                            objectName: "sortButton"
                            text: root._sortLabels[root._sortIndex]
                            trailingIcon: "chevron-down"
                            fontSize: Theme.fontSM
                            Accessible.role: Accessible.ComboBox
                            Accessible.name: "Sort jobs: " + text
                            // Return / Space reach onClicked with the button
                            // focused; a mouse click never focuses it.
                            property bool _viaKeyboard: false
                            Keys.onDownPressed: if (!sortMenu.opened) clicked()
                            onClicked: {
                                if (sortMenu.opened) { sortMenu.close(); return }
                                _viaKeyboard = activeFocus
                                sortMenu.open()
                            }

                            Popup {
                                id: sortMenu
                                objectName: "sortMenu"
                                y: sortButton.height + 4
                                x: sortButton.width - width
                                padding: Theme.spacingXS
                                focus: true
                                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                                onOpened: if (sortButton._viaKeyboard) sortRows.itemAt(root._sortIndex).forceActiveFocus()
                                // Heard as the sort menu opening, not an
                                // unnamed dialog. A Popup takes no Accessible
                                // properties; its item does.
                                Component.onCompleted: {
                                    contentItem.parent.Accessible.role = Accessible.PopupMenu
                                    contentItem.parent.Accessible.name = "Sort jobs"
                                }
                                onClosed: if (sortButton._viaKeyboard) {
                                    sortButton._viaKeyboard = false
                                    sortButton.forceActiveFocus()
                                }
                                enter: Transition {
                                    ParallelAnimation {
                                        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.animMedium; easing.type: Theme.easing }
                                        NumberAnimation { property: "y"; from: sortButton.height + 4 - Theme.motionOffset / 2; to: sortButton.height + 4; duration: Theme.animMedium; easing.type: Theme.easing }
                                    }
                                }
                                exit: Transition {
                                    NumberAnimation { property: "opacity"; from: 1; to: 0; duration: Theme.animFast; easing.type: Theme.easing }
                                }
                                background: Rectangle {
                                    color: Theme.surface
                                    radius: Theme.radiusMD
                                    border.color: Theme.border
                                    Shadow { radius: Theme.radiusMD }
                                }
                                contentItem: Column {
                                    spacing: 0
                                    Repeater {
                                        id: sortRows
                                        model: root._sortLabels
                                        delegate: SortRow {
                                            current: index === root._sortIndex
                                            hint: {
                                                root.modelTick
                                                return index > 0 && App.allJobs.paymentType === "" ? root._payGroupHint : ""
                                            }
                                            onChosen: {
                                                App.allJobs.sortOrder = root._sortKeys[index]
                                                sortMenu.close()
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacingXS
                    text: root._filterSummary()
                    color: Theme.textMuted
                    font.pixelSize: Theme.fontSM
                    font.family: Theme.fontFamily
                    elide: Text.ElideRight
                }
                Divider { Layout.topMargin: Theme.spacingLG }
            }

            ScrollView {
                id: jobsScroll
                Layout.leftMargin: -Theme.spacingSM
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                visible: {
                    root.modelTick
                    return App.allJobs.count > 0
                }

                ColumnLayout {
                    // Room on the left for the row hover tint, on the right for the scrollbar.
                    x: Theme.spacingSM
                    width: jobsScroll.availableWidth - Theme.spacingSM - Theme.spacingMD
                    spacing: 0

                    // One page of cards, with "Show more jobs" under them: a
                    // card for every open job froze the window for seconds on
                    // every search keystroke with a few hundred jobs, and for
                    // minutes with a few thousand.
                    Repeater {
                        id: jobCards
                        model: FirstRowsModel {
                            id: shownJobs
                            source: App.allJobs
                            limit: App.allJobs.shownLimit
                        }
                        delegate: JobCard {
                            Layout.fillWidth: true
                            showDescription: width >= 640 && root.width >= 900
                            jobData: {
                                root.modelTick
                                return App.allJobs.get(index)
                            }
                            onClicked: root.navigate("jobDetail:" + jobData.id)
                            onEmployerClicked: root.navigate("user:" + jobData.employerId)
                            onSaveToggled: App.saved.toggle(jobData.id)
                            onApplyRequested: {
                                applyDialog.openFor(jobData.id, jobData.title)
                            }
                        }
                    }

                    // How many are listed, and one more page of them.
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacingXL
                        spacing: Theme.spacingMD
                        visible: shownJobs.count < App.allJobs.count

                        Text {
                            textFormat: Text.PlainText
                            text: "Showing " + shownJobs.count + " of " + App.allJobs.count + " jobs"
                            color: Theme.textMuted
                            font.pixelSize: Theme.fontSM
                            font.family: Theme.fontFamily
                        }
                        SecondaryButton {
                            objectName: "showMoreJobs"
                            text: "Show more jobs"
                            onClicked: root.showMore()
                        }
                    }
                    Item { Layout.preferredHeight: Theme.spacingXXL }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spacingXL
                Layout.alignment: Qt.AlignTop
                visible: {
                    root.modelTick
                    return App.allJobs.count === 0
                }
                objectName: "findEmptyState"
                // A category hidden in Settings (chosen before it was hidden)
                // is why the list is empty, not the filters.
                readonly property bool hiddenCategory: App.allJobs.category !== ""
                    && App.settings.prohibitedCategories.indexOf(App.allJobs.category) >= 0
                icon: hiddenCategory ? "settings" : "search"
                title: hiddenCategory ? "You've hidden " + App.allJobs.category : "No jobs match these filters"
                // Many jobs don't say when they are yet, so a When chip may
                // be what leaves the list empty.
                readonly property bool byWhen: App.allJobs.when.length > 0
                body: hiddenCategory ? "Jobs in this category are hidden in Settings > Hidden categories."
                      : byWhen ? "Many jobs don't list times yet."
                               : "Remove a filter or search for a shorter word."
                actionText: hiddenCategory ? "Open Settings" : byWhen ? "Show all jobs" : "Reset filters"
                actionStyle: "text"
                onActionClicked: hiddenCategory ? root.navigate("settings") : filterPanel.clearAll()
            }
            Item {
                Layout.fillHeight: true
                visible: !jobsScroll.visible
            }
        }
    }
}
