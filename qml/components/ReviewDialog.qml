import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import MicroWork

// Star rating + comment for the other party of a completed job.
// Place it directly in a page root (it fills its parent) and call
// openFor(targetUserId, jobId, name).
MwDialog {
    id: root
    objectName: "reviewDialog"

    property int targetUserId: 0
    property int jobId: 0
    property string targetName: ""
    property int rating: 5
    property string errorText: ""
    property bool _waiting: false

    title: targetName.length > 0 ? "Review " + targetName : "Leave a review"
    body: "Your rating and comment appear on their public profile."
    confirmText: "Submit review"
    cancelText: "Cancel"
    confirmEnabled: rating >= 1 && rating <= 5 && commentArea.text.length <= 1000

    function openFor(targetUserId, jobId, name) {
        root.targetUserId = targetUserId;
        root.jobId = jobId;
        root.targetName = name || "";
        root.rating = 5;
        root.errorText = "";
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
            if (!root._waiting) return;
            // Keep what they typed and show why it was refused.
            // (MwDialog closes itself right after accepted, so reopen later.)
            root.errorText = reason;
            Qt.callLater(root.open);
        }
        function onChanged() {
            if (!root._waiting) return;
            if (typeof toast !== "undefined" && toast !== null)
                toast.show("Thanks! Your review has been posted.", "success");
        }
    }

    Text {
        textFormat: Text.PlainText
        text: "How did it go?"
        color: Theme.text
        font.pixelSize: Theme.fontMD
        font.family: Theme.fontFamily
    }

    RowLayout {
        spacing: Theme.spacingXS

        Repeater {
            model: 5
            delegate: Text {
                required property int index
                textFormat: Text.PlainText
                text: index < root.rating ? "★" : "☆"
                color: Theme.warning
                font.pixelSize: Theme.fontXXL
                font.family: Theme.fontFamily

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.rating = parent.index + 1
                }
            }
        }

        Text {
            textFormat: Text.PlainText
            Layout.leftMargin: Theme.spacingSM
            text: ["", "Poor", "Fair", "Good", "Very good", "Excellent"][root.rating]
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

    Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        visible: root.errorText.length > 0
        text: root.errorText
        color: Theme.danger
        font.pixelSize: Theme.fontSM
        font.family: Theme.fontFamily
        wrapMode: Text.WordWrap
    }
}
