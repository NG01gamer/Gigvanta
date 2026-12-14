#pragma once

#include <QString>
#include <QStringList>

namespace mw {

// Schema versioning. v1 is the canonical initial schema (see seed/schema.sql
// and the embedded raw string in Migrations.cpp).
class Migrations
{
public:
    // Current target version the C++ knows how to migrate up to.
    static constexpr int kCurrentVersion = 18;

    // Reads meta.schema_version and applies any missing upgrades until the
    // database is at kCurrentVersion. Returns true on success. On failure
    // the offending migration step is rolled back and false is returned.
    static bool migrate();

private:
    // Ensures the meta table exists so we have somewhere to read/write the
    // current schema_version. Not transactional — pure CREATE IF NOT EXISTS.
    static bool ensureMetaTable();

    // Returns the stored schema_version (or 0 if the row is absent / blank).
    static int  readSchemaVersion();

    // Upserts meta.schema_version to the given value.
    static bool writeSchemaVersion(int version);

    // Applies the v0 -> v1 upgrade (full initial schema) inside a transaction.
    static bool applyV1();

    // Generic runner: executes the statements and bumps schema_version to
    // `version`, all inside one transaction.
    static bool applyStatements(int version, const char* sql);
    static bool applyStatements(int version, const QStringList& statements);
    // v4: sync bookkeeping, generated per table. Trigger bodies contain ';',
    // so these are complete statements rather than one script to split.
    static QStringList schemaV4();
    // v6: spec job/profile fields, unique reviews, renamed category.
    static QStringList schemaV6();
    // v17: cancelled work and moderated reviews. Rebuilds applications for
    // its wider status check, so it runs with foreign keys off.
    static bool applyV17();
    // v18: a deleted job's chats are kept (conversations.former_job_id). The
    // trigger body contains ';', so these are complete statements.
    static QStringList schemaV18();
};

} // namespace mw
