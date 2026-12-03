pragma Singleton
import QtQuick

// Display text and colours for the keys stored on jobs and applications,
// shared by every page so they always read (and look) the same.
QtObject {
    readonly property var durationKinds: ["hours", "day", "days", "ongoing"]
    readonly property var durationNames: ["A few hours", "One day", "Several days", "Ongoing"]
    readonly property var experienceLevels: ["none", "some", "experienced"]
    readonly property var experienceNames: ["No experience needed", "Some experience", "Experienced"]

    function durationLabel(kind) {
        const i = durationKinds.indexOf(kind);
        return i >= 0 ? durationNames[i] : "";
    }
    function experienceLabel(level) {
        const i = experienceLevels.indexOf(level);
        return i >= 0 ? experienceNames[i] : "";
    }

    function statusLabel(s) {
        return ({ "pending": "Pending", "accepted": "Accepted", "in_progress": "In progress",
                  "completed": "Completed", "rejected": "Rejected", "withdrawn": "Withdrawn" })[s] || s;
    }
    function statusColor(s) {
        return s === "pending" ? Theme.warning
             : s === "accepted" || s === "in_progress" ? Theme.accent
             : s === "completed" ? Theme.success
             : s === "rejected" ? Theme.danger
             : Theme.textMuted;
    }
}
