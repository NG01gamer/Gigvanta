# Spec Audit Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the 44 confirmed gaps between Gigvanta (then MicroWork) and its original spec (complete job workflow in the UI, notification centre, working search/theme switch, job management, spec filters and dashboard sections, layout at minimum size, safety gaps, project structure).

**Architecture:** One backend task adds the data and service rules (schema v6 + matching Supabase migration + sync), then four UI tasks run in parallel on disjoint QML files, then a structure task renames directories last. Every rule is enforced in the C++ service (offline) and in RLS (online).

**Tech Stack:** C++20, Qt 6.4–6.8 (Quick, Sql), SQLite, Supabase (Postgres RLS), QtTest, pytest.

**Spec:** original brief at `/tmp/claude-0/-home-user/19efe20a-7a05-5258-a429-c88da78e2ee6/scratchpad/SPEC.md` (copy into `docs/SPEC.md` in Task 6); audit findings with evidence: `/tmp/claude-0/-home-user/19efe20a-7a05-5258-a429-c88da78e2ee6/tasks/wuqvioy3c.output` → `result.confirmed[i]` (finding numbers below refer to that index).

## Global Constraints

- Spec §4: top navigation has "search bar, notification centre, profile menu and theme switcher" — all must work.
- Spec §5 job cards show: title, category, location, payment, estimated duration, employer name, rating, remote/in-person status, save, apply.
- Spec §5 filters: "category, location, payment, duration and experience level".
- Spec §9 workflow: apply → accept/reject → message → in progress → employer confirms completion → both review.
- Spec §11/§12: no real payments, no "verified" claims; every demo item labelled demonstration data.
- "Every visible button must have a working function. No placeholder pages."
- Minimum window width 1024 px must not clip content (Main.qml minimumWidth).
- All new user-visible text: plain, friendly, no "opportunities" marketing copy. All QML `Text` keeps `textFormat: Text.PlainText` (security; see `tst_local_network`).
- Any rule enforced in C++ for online data must also be enforced server-side (new migration, never edit shipped ones).
- Values: `durationKind` ∈ {`hours`,`day`,`days`,`ongoing`} labelled "A few hours", "One day", "Several days", "Ongoing"; `experienceLevel` ∈ {`none`,`some`,`experienced`} labelled "No experience needed", "Some experience", "Experienced". Category rename: "Social media" → "Social media management".

## Review Focus

1. Employer double-clicks "Confirm completion" → exactly one transaction and one notification (idempotent transition). Test in Task 1.
2. Worker opens `jobDetail:<id>` of an 18+ / blocked / auto-hidden job via link or notification → "not available", no Apply/Save. Test in Task 1.
3. Review submitted twice for the same job, or for someone never worked with → refused with message. Test in Task 1.
4. Long input (5,000-char cover message / bio / job description) → refused with length message, not stored. Test in Task 1.
5. Window at 1024×700 on Find Work, Messages, Home → no clipped buttons. Screenshot check in Tasks 4 and 5.

---

### Task 1: Backend rules and data (findings 3,7,9,10,12,23,38,39,40,41,42,43)

**Files:**
- Modify: `src/db/Migrations.cpp/.h` (v6: `jobs.duration_kind TEXT NOT NULL DEFAULT 'hours'`, `jobs.experience_level TEXT NOT NULL DEFAULT 'none'`, `profiles.experience TEXT DEFAULT ''`, unique index `reviews(reviewer_id,target_id,job_id)`; rename category value in existing rows)
- Create: `supabase/migrations/20261203010000_spec_fields.sql` (same columns with CHECKs, canonical category rename incl. constraint, grants/view `public_jobs` + anon/auth column grants, review RLS: only parties of a completed application, one per (reviewer,target,job), rating 1–5; application status transitions trigger: pending→accepted|rejected|withdrawn, accepted→in_progress|rejected|withdrawn, in_progress→completed, by the right party; the server also accepts the employer's forward jumps along that path, e.g. pending→completed, because the sync pushes only a row's latest state, while the app itself moves one step at a time)
- Modify: `src/online/SyncEngine.cpp` (sync the three new columns)
- Modify: `src/services/JobsService.*`, `ApplicationsService.*`, `ReviewsService.*`, `SeedData.cpp`, `src/models/JobsListModel.*`, `src/models/Job.h`, `src/models/ReviewsListModel.cpp`, `src/models/CategoriesListModel.cpp`, `src/core/Settings.cpp`, `src/services/AuthService.cpp`, `src/services/ProfilesService.cpp`
- Test: `tests/tst_workflow.cpp`, `tests/tst_online.cpp`, `supabase/tests/test_backend.py`

**Interfaces (Produces):**
- Job roles/keys add `durationKind`, `experienceLevel`; `createJob`/`updateJob` accept the same keys (validated against the value sets; default `hours`/`none`).
- `JobsListModel` properties: `QString durationKind` (""=any), `QString experienceLevel` (""=any), `QString paymentType` (""|`hourly`|`fixed`); `minPayment` applies to the chosen `paymentType` only; `location` and `remoteOnly` are independent (location "" + remoteOnly=false = all).
- `Q_INVOKABLE bool JobsService::setJobStatus(int jobId, const QString& status)` — owner only; `open|closed|draft`; returns false + `jobFailed(reason)` otherwise.
- `Q_INVOKABLE QVariantMap JobsService::jobById(int id) const` returns `{ unavailable: true }` when the job fails `SafetyService::jobVisibilityClause` for the current user (owner always sees own job).
- `ApplicationsService`: transitions as in the migration; invalid → `applicationFailed(reason)`, no change; repeated `markCompleted` is a no-op returning without a second transaction.
- `Q_INVOKABLE QVariantList ApplicationsService::upcomingJobs() const` — current user's accepted/in_progress applications (as worker or employer): `{id, jobId, jobTitle, otherName, status, paymentDisplay}`.
- `Q_INVOKABLE QVariantMap ApplicationsService::earningsSummary() const` — worker: `{total, thisMonth, completedCount}` from transactions; employer: `{spent, thisMonth, completedCount}`; amounts in CZK.
- `Q_INVOKABLE bool ReviewsService::canReview(int targetUserId, int jobId) const`; `addReview` enforces it, rating 1–5, comment ≤ 1000 chars.
- Reviewer names in `ReviewsListModel` use `SafetyService::maskedName` rules; reviews by users blocked either way are hidden.
- Notification texts use the masked name of a private-profile sender.
- Length limits (service-side, with friendly `…Failed(reason)`): cover message 2000, bio 1000, experience 2000, job title 120, description 5000, message body 4000, review comment 1000.
- Seeded reviews' comments start with "(Demo) ".
- `Settings::resetToDefaults()` resets preferences only (theme→dark, min age, categories, privacy) and never signs out; `darkChanged` emitted.
- Profile keys `experience` in `AuthService::profile()/updateProfile()` and `ProfilesService::publicProfile()`.

- [ ] **Step 1: Write failing tests** in `tst_workflow.cpp`: `employerCompletesWorkflowOnce` (accept → markInProgress → markCompleted twice → one transaction, status completed), `invalidTransitionsRefused` (markCompleted on pending → applicationFailed), `reviewRules` (canReview false before completion, true after, second addReview refused, rating 6 refused), `jobByIdRespectsSafety` (worker1 born 2009 → 18+ job id → `unavailable`), `lengthLimits` (5000-char cover message → applicationFailed), `newJobFieldsAndFilters` (createJob with durationKind `days`, experienceLevel `some`; model filter durationKind=`days` returns it; paymentType=`fixed` excludes hourly; location `Praha 2` + remoteOnly false lists only Praha 2), `resetKeepsSession`, `privateNamesMasked` (private worker's review shows "First L."). Backend pytest: transition trigger, review RLS, new columns visible to anon via `public_jobs`.
- [ ] **Step 2: Run** `cmake --build build && ctest --test-dir build -R tst_workflow --output-on-failure` and `python3 -m pytest -q supabase/tests` — expect the new cases to FAIL.
- [ ] **Step 3: Implement** the interfaces above; apply the migration to the local stack (`supabase/dev/stack.sh up`).
- [ ] **Step 4: Run** full `ctest`, pytest, and `tst_online` (env from `supabase/dev/stack.sh env`) — all PASS. Extend `tst_online` with one case: employer completes and both review across two accounts.
- [ ] **Step 5: Commit** "Backend: complete workflow rules, spec job fields, review and safety fixes".

### Task 2: Employer workflow and job management UI (findings 0,6,16,17,22,25,27,34,37 part, 9 UI)

**Files:**
- Create: `qml/components/ReviewDialog.qml` (stars 1–5 + comment; `function openFor(targetUserId, jobId, name)`; calls `App.reviews.addReview`; shows `reviewFailed` reason)
- Create: `qml/pages/MyJobs.qml` (employer: posted jobs grouped Open / Drafts / Closed; per job: Edit → `editJob:<id>`, Close/Reopen, Publish (draft), Delete with confirm; expandable applicants list using `ApplicationsListModel { jobFilter: id }` with actions by status: pending → Accept/Reject, accepted → "Start job", in_progress → "Confirm completion", completed → "Review worker" when `App.reviews.canReview(workerId, jobId)`; Message button)
- Modify: `qml/pages/PostJob.qml` (`property int editJobId: 0` → prefill and `updateJob`; new fields Duration kind and Experience level combos with the Global labels)
- Modify: `qml/pages/Home.qml` (employer "Latest applications" card gets the same status actions; "My jobs" button → `myJobs`)
- Modify: `qml/pages/MyApplications.qml` (use `ReviewDialog`; show "Leave review" only when `canReview`)
- Modify: `qml/pages/Profile.qml` (tab strip selected state; Experience field in edit form and display; "Posted jobs" tab links to `myJobs`)
- Modify: `qml/pages/UserProfile.qml` (show Experience in About)

**Interfaces:** Consumes Task 1. Produces routes for Task 3 to register: `myJobs` → `pages/MyJobs.qml`; `editJob:<id>` → `pages/PostJob.qml` with `editJobId`.

- [ ] **Step 1:** Implement; keep components' `textFormat: Text.PlainText`.
- [ ] **Step 2:** `cmake --build build && ctest --test-dir build -R smoke` PASS (Task 3 adds the routes; until then test MyJobs via `MW_START_PAGE` once routed, or temporarily load it in a scratch harness — do not edit Main.qml).
- [ ] **Step 3:** Screenshots (employer1, dark+light, 1440 and 1024 wide) of MyJobs, PostJob edit, Home; check visually.
- [ ] **Step 4: Commit** "Employer job management and full workflow actions".

### Task 3: Navigation shell — notifications, search, theme (findings 1,2,13,14,15,26,37,23 UI)

**Files:**
- Create: `qml/pages/Notifications.qml` (list from `App.notificationsModel`: title, body, time, unread dot; click → `markRead(id)` then navigate by kind: application/job/review → `jobDetail:linkId` (employer application notifications → `myJobs`), message → `messages:linkId`, post/comment → `feed`; "Mark all as read"; empty state)
- Modify: `qml/Main.qml` (routes `notifications`, `myJobs`, `editJob:<id>` → PostJob `editJobId`; titles; `onOpenNotifications` → `notifications`; top-bar search → `find` with the term)
- Modify: `qml/pages/FindWork.qml` only to accept `property string initialSearch` and apply it to the model on load (coordinate: Task 4 owns the rest of FindWork.qml — this one property is Task 3's)
- Modify: `qml/components/TopBar.qml`, `qml/components/ThemeSwitch.qml` (toggling writes `App.settings.dark`; knob follows the setting), `qml/components/Sidebar.qml` (employer: "My jobs" entry, hide "Saved Jobs" for employers), `qml/pages/Settings.qml` (reset confirm text matches Task 1 behaviour)

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** `ctest -R smoke` PASS; add `notifications` and `myJobs` to the smoke-test page lists in `main.cpp` (`runSmokeTest`).
- [ ] **Step 3:** Screenshot: bell → Notifications, search "doučování" → Find Work filtered, theme switch flips theme in both places.
- [ ] **Step 4: Commit** "Notification centre, working search and theme switch".

### Task 4: Marketplace and dashboard (findings 3 UI,4,5,18,19,20,21,28,29,30,33,36)

**Files:** `qml/components/FilterPanel.qml`, `qml/components/JobCard.qml`, `qml/pages/FindWork.qml` (except `initialSearch`), `qml/pages/Home.qml` sections listed here only (Task 2 owns the employer applications card and the "My jobs" button — edit different blocks), `qml/pages/SavedJobs.qml`, `qml/pages/JobDetail.qml` (unavailable state from `jobById().unavailable`; show duration kind, experience level)

- JobCard: location (or "Remote"), duration kind label, "In person"/"Remote" tag, Apply button disabled with "Applied" when `App.applications.hasApplied(id)`, hidden when job not open.
- FilterPanel: Duration and Experience combos, Pay type (Any / Hourly / Fixed) with min pay label matching type, Location combo independent of "Remote only" switch.
- Home: "Recently published" (newest 5 visible jobs), "Upcoming jobs" (`upcomingJobs()`), earnings overview (`earningsSummary()`, labelled "Demo earnings" in demo mode); recommended cards: save star reflects state immediately, Apply applies via the same apply dialog JobDetail uses (or opens JobDetail with the apply dialog open); categories row scrolls horizontally with visible edge fade/arrows.
- Layout at 1024 px: cards wrap/shrink, no clipped buttons.

- [ ] **Step 1:** Implement. **Step 2:** `ctest -R smoke` PASS. **Step 3:** Screenshots worker1 dark/light at 1440 and 1024: Home, Find Work (with each filter), Job detail (normal + 18+ by id). **Step 4: Commit** "Spec filters, complete job cards and dashboard sections".

### Task 5: Messages (findings 8,24,31,32)

**Files:** `qml/pages/Messages.qml`, `src/models/ConversationsListModel.*` (add `QString searchTerm` property filtering by other user's name, job title or last message, case-insensitive)

- [ ] **Step 1: Test** in `tst_workflow.cpp` `conversationSearch` (two conversations; term matches one) — FAIL, implement, PASS.
- [ ] **Step 2:** Search field above the list; remove orphan divider; chat pane at 1024 px: bubbles max 70% width, header buttons and Send visible.
- [ ] **Step 3:** Screenshots at 1440 and 1024. **Step 4: Commit** "Conversation search and Messages layout".

### Task 6: Project structure (finding 11) — runs after Tasks 1–5

- `git mv src/db src/database`; `git mv qml/theme qml/themes` (update CMake globs/singleton path, includes, docs).
- Create `src/controllers/LinkController.{h,cpp}`: move the app-link (then microwork://) hand-off out of `main.cpp` (`linkServerName`, `handOverToRunningCopy`, `bringToFront`, `LinkEventFilter`, the QLocalServer setup) behind `class LinkController : QObject { bool handOff(const QStringList& args); void listen(QQmlApplicationEngine&, OnlineService*); }`.
- Create `assets/fonts/` with the website's OFL fonts (Instrument Sans for UI, Bricolage Grotesque for headings, from the google/fonts GitHub repo, plus their OFL.txt), loaded via `QFontDatabase::addApplicationFont` from `qrc:/fonts/`, `Theme.fontFamily`/`Theme.headingFamily` use them.
- Copy SPEC.md to `docs/SPEC.md`; README "Project layout" updated.
- [ ] Build, full ctest (incl. `smoke_ui_relocated`), tst_online, Windows cross-build import check (`installer/build-from-linux.sh`). **Commit** "Project structure per spec; bundled fonts".

## Not in this plan
- Icon set and broader visual redesign (finding 35): waiting on the user's direction (separate brainstorm).
