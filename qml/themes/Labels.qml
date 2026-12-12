pragma Singleton
import QtQuick
import MicroWork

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

    // Where a job happens, as MetaLine parts. The place always shows when
    // there is one, as stored except "Jinde v ČR" ("Elsewhere in Czechia");
    // "remote" only adds that the work can also be done from home ("Remote
    // possible", or `longForm` "Can be done remotely" on the job page). An
    // online job is just "Online" (it is always remote). Without a place:
    // "Remote", or "In person" for a job that isn't remote.
    function placeParts(location, remote, longForm) {
        if (!location || !location.length)
            return [{ icon: "map-pin", text: remote ? "Remote" : "In person" }];
        const place = { icon: "map-pin", text: App.jobs.locationLabel(location) };
        return remote && location !== "Online"
            ? [place, { text: longForm ? "Can be done remotely" : "Remote possible" }]
            : [place];
    }

    function statusLabel(s) {
        return ({ "pending": "Pending", "accepted": "Accepted", "in_progress": "In progress",
                  "completed": "Completed", "rejected": "Rejected", "withdrawn": "Withdrawn",
                  "cancelled": "Cancelled" })[s] || s;
    }

    // Cancelled work: "Cancelled by the employer. Reason: ..." as the viewer
    // ("worker" or "employer") reads it; "" when nothing is known.
    function cancelNote(cancelledBy, reason, viewer) {
        var by = cancelledBy === viewer ? "You cancelled this work."
               : cancelledBy === "worker" ? "Cancelled by the worker."
               : cancelledBy === "employer" ? "Cancelled by the employer." : "";
        var why = String(reason || "").trim();
        return by + (by && why ? " " : "") + (why ? "Reason: " + why : "");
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
