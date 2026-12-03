#pragma once

#include <QString>

namespace mw {

// PBKDF2-SHA256 password hasher. Stored format:
//   pbkdf2$sha256$100000$<base64 salt>$<base64 hash>
// The '=' padding is stripped on both base64 fields.
class PasswordHasher
{
public:
    // Hash the given cleartext password. Returns the stored string form.
    static QString hash(const QString& password);

    // Verify a cleartext password against a stored string. Uses a constant-time
    // compare on the decoded hash bytes. Returns false if the stored string is
    // malformed or the password does not match.
    static bool verify(const QString& password, const QString& stored);

    // Validate that a stored string has the expected 5-part pbkdf2 shape and
    // decodes to plausible salt / hash byte counts.
    static bool isValid(const QString& stored);
};

} // namespace mw
