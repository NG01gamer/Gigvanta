import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Star rating + comment for the other party of a completed job.
// Declare it in a page (it shows on the window overlay) and call
// openFor(targetUserId, jobId, name).
MwDialog {
    id: root
    objectName: "reviewDialog"

    property int targetUserId: 0
    property int jobId: 0
    property string targetName: ""
    property int rating: 5
    readonly property var _ratingWords: ["", "poor", "fair", "good", "very good", "excellent"]
    property bool _waiting: false

    title: targetName.length > 0 ? "Review " + targetName : "Leave a review"
    body: "Your rating and comment appear on their public profile."
    confirmText: "Submit review"
    cancelText: "Cancel"
    confirmEnabled: rating >= 1 && rating <= 5 && commentArea.text.length <= 1000
    // A refused review keeps the dialog open with what they typed.
    closeOnAccept: false

    function openFor(targetUserId, jobId, name) {
        root.targetUserId = targetUserId;
        root.jobId = jobId;
        root.targetName = name || "";
        root.rating = 5;
        commentArea.text = "";
        open();
    }

    onAccepted: {
        root._waiting = true;
        root.errorText = "";
        App.reviews.addReview(root.targetUserId, root.jobId, root.rating, commentArea.text);
        root._waiting = false;
    }

    Connections {
        target: App.reviews
        function onReviewFailed(reason) {
            // Keep what they typed and show why it was refused.
            if (root._waiting) root.errorText = reason;
        }
        function onChanged() {
            if (!root._waiting) return;
            root.finish();
            if (typeof toast !== "undefined" && toast !== null)
                toast.show("Review posted. Thank you.", "success");
        }
    }

    Text {
        textFormat: Text.PlainText
        text: "How did it go?"
        color: Theme.text
        font.pixelSize: Theme.fontSM
        font.weight: Font.Medium
        font.family: Theme.fontFamily
    }

    // Five star icons: filled up to the rating, outlined after it. Click a
    // star, or focus the row and use the arrow keys. The caption sits
    // outside the focusable box, so the focus ring hugs the stars only.
    RowLayout {
        spacing: Theme.spacingMD

        Item {
            id: starsBox
            implicitWidth: stars.implicitWidth
            implicitHeight: stars.implicitHeight
            objectName: "ratingStars"
            activeFocusOnTab: true
            // A slider from 1 to 5 to screen readers: Qt reads these three
            // properties as its value, and a change of `value` is announced.
            readonly property int value: root.rating
            readonly property int minimumValue: 1
            readonly property int maximumValue: 5
            readonly property int stepSize: 1
            function setRating(n) { root.rating = Math.max(minimumValue, Math.min(maximumValue, n)); }
            Accessible.role: Accessible.Slider
            Accessible.name: "Rating"
            Accessible.description: root.rating + " of 5, " + root._ratingWords[root.rating]
            Accessible.onIncreaseAction: setRating(root.rating + 1)
            Accessible.onDecreaseAction: setRating(root.rating - 1)
            Keys.onLeftPressed: setRating(root.rating - 1)
            Keys.onRightPressed: setRating(root.rating + 1)
            Keys.onDownPressed: setRating(root.rating - 1)
            Keys.onUpPressed: setRating(root.rating + 1)
            Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Home) { setRating(minimumValue); event.accepted = true; }
                else if (event.key === Qt.Key_End) { setRating(maximumValue); event.accepted = true; }
            }

            FocusRing { target: starsBox; targetRadius: Theme.radiusSM }

            RowLayout {
                id: stars
                spacing: 0

                Repeater {
                    model: 5
                    delegate: Item {
                        id: star
                        required property int index
                        readonly property bool on: index < root.rating
                        implicitWidth: 32
                        implicitHeight: 32

                        Rectangle {
                            anchors.fill: parent
                            radius: Theme.radiusSM
                            color: starMouse.containsMouse ? Theme.hover : "transparent"
                            Behavior on color { ColorAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                        }
                        // On: the brand indicator (lime on dark, olive on light).
                        Icon {
                            anchors.centerIn: parent
                            name: "star"
                            size: 22
                            filled: star.on
                            color: star.on ? Theme.indicator : Theme.borderStrong
                            scale: starMouse.pressed ? 0.9 : 1
                            Behavior on scale { NumberAnimation { duration: Theme.animFast; easing.type: Theme.easing } }
                        }
                        MouseArea {
                            id: starMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.rating = star.index + 1
                        }
                    }
                }
            }
        }

        Text {
            textFormat: Text.PlainText
            Layout.alignment: Qt.AlignVCenter
            text: root.rating + " of 5, " + root._ratingWords[root.rating]
            color: Theme.textMuted
            font.pixelSize: Theme.fontSM
            font.family: Theme.fontFamily
        }
    }

    MwTextArea {
        id: commentArea
        Layout.fillWidth: true
        labelText: "Comment (optional)"
        placeholder: "What went well? Anything others should know?"
        errorText: commentArea.text.length > 1000
                   ? "Keep your review under 1000 characters." : ""
    }
}
