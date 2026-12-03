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

    // Seeded demonstration text starts with "(Demo) ". Lists show the DEMO
    // stamp for it instead, so the prefix is dropped from the visible text.
    function isDemoText(s) {
        return !!s && String(s).indexOf("(Demo)") === 0;
    }
    function withoutDemoPrefix(s) {
        return String(s || "").replace(/^\(Demo\)\s*/, "");
    }

    function statusLabel(s) {
        return ({ "pending": "Pending", "accepted": "Accepted", "in_progress": "In progress",
                  "completed": "Completed", "rejected": "Rejected", "withdrawn": "Withdrawn" })[s] || s;
    }

    // Colour of the dot in a status label (Badge). The word next to it
    // carries the meaning, so the colour is never the only cue.
    function statusColor(s) {
        return s === "accepted" ? Theme.accentText
             : s === "in_progress" ? Theme.warning
             : s === "completed" ? Theme.success
             : s === "rejected" || s === "cancelled" || s === "closed" ? Theme.danger
             : Theme.textMuted;   // pending, open, withdrawn, draft
    }
}
