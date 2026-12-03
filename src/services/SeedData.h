#pragma once

#include "services/AuthService.h"

#include <QList>
#include <QString>

namespace mw::SeedData {

// Populate the local database with 4 demo accounts, 30 Prague jobs, a handful
// of applications/conversations/reviews/notifications — but only when the
// `users` table is empty. Safe to call on every launch. The AuthService pointer
// is accepted for API symmetry with the brief; the implementation writes
// directly to the database (via Database::db() + PasswordHasher) for speed and
// determinism.
void populateIfEmpty(AuthService* auth);

// The spec filter fields of each seeded demo job, by title. Databases created
// before those fields existed take them from here (Migrations v6), so upgraded
// and fresh installs filter the demo jobs the same way.
struct DemoJobFields {
    QString title;
    QString durationKind;
    QString experienceLevel;
};
QList<DemoJobFields> demoJobFields();

} // namespace mw::SeedData
