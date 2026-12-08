#pragma once

#include <QLocale>
#include <QString>
#include <QVariant>
#include <QTimeZone>
#include <QStringList>

namespace mw::fmt {

// 1500 → "1 500 Kč"; with suffix "/h" → "1 500 Kč/h". Uses a NARROW NO-BREAK
// SPACE for thousands separators, which Czech typography expects.
QString money(double amountCzk, const QString& suffix = {});
// A short form for tight spaces such as chart bars, whole crowns up to
// 9 999 Kč, then "12,5 tis. Kč", "3 mil. Kč", "1,2 mld. Kč".
QString moneyShort(double amountCzk);

// "hourly" / "fixed" + amount → user-visible "350 Kč/h" or "1 500 Kč".
QString payment(const QString& type, double amount);

// A whole number as typed in a field: digit groups as `locale` writes them
// ("1,500" in English, "1 500" or "1\u00a0500" in Czech), so it agrees with
// an IntValidator, which follows the same locale. `ok` is false for anything
// else ("1,5", "", "abc"), and the result is then 0.
int wholeNumber(const QString& typed, const QLocale& locale, bool* ok);

// e.g. "2 h ago", "yesterday", "3 d ago", "5 Nov 2026". Under a day old it
// counts minutes or hours; after that it counts calendar days in local time,
// so "yesterday" is only ever the day before today (a 25-hour day, when
// the clocks go back, stays in hours to its end).
QString relativeTime(qint64 unixSecs);
// The same, as of `nowSecs`, by the calendar in `zone`.
QString relativeTime(qint64 unixSecs, qint64 nowSecs, const QTimeZone& zone);

// e.g. "25 Nov 2026, 09:14".
QString absoluteTime(qint64 unixSecs);

// "Eva Novak" → "EN"; "Prague Language School" → "PL"; "x" → "X". The
// first letter or digit of each word, up to `max`; words without one (an
// emoji) are skipped. A name with no letters at all gives its first whole
// character, never half of an emoji.
QString initials(const QString& fullName, int max = 2);

// The first user-perceived character (grapheme) of `text`: "😀x" → "😀",
// "👍🏽" stays whole. Empty for empty text.
QString firstCharacter(const QString& text);

// `text` cut to at most `maxLength` UTF-16 units, ending in "…" when it was
// shortened. Cuts only between whole characters, so an emoji or an accented
// letter is never split (a split emoji was stored as a different one).
QString elide(const QString& text, int maxLength);

// `text` folded for searching: case folded and accents removed, so "Café",
// "CAFE" and "cafe" (or "Letná" and "letna") compare equal. Compare folded
// text with folded text.
QString foldForSearch(const QString& text);

// The Gigvanta avatar palette: muted earth and olive tones that sit beside
// ink and lime. Every colour the app hands out for a new avatar comes from it.
const QStringList& avatarPalette();

// The colour for an avatar when nothing better is known (olive).
QString defaultAvatarColor();

// A stable color from avatarPalette() derived from the string, used for
// generated avatars. Returns an #RRGGBB string.
QString stableColor(const QString& seed);

// An employer's verification as stored (users.verification): "company" or
// "person" when verified, "none" when the server says not verified, and ""
// when it isn't known (a server without verification, demo data): then no
// badge is shown at all.
QString verificationKind(const QVariant& stored);

} // namespace mw::fmt
