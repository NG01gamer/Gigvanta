#pragma once

#include <QString>

namespace mw::fmt {

// 1500 → "1 500 Kč"; with suffix "/h" → "1 500 Kč/h". Uses a NARROW NO-BREAK
// SPACE for thousands separators, which Czech typography expects.
QString money(double amountCzk, const QString& suffix = {});

// "hourly" / "fixed" + amount → user-visible "350 Kč/h" or "1 500 Kč".
QString payment(const QString& type, double amount);

// e.g. "2 h ago", "yesterday", "3 d ago", "5 Nov 2026".
QString relativeTime(qint64 unixSecs);

// e.g. "25 Nov 2026, 09:14".
QString absoluteTime(qint64 unixSecs);

// "Eva Novak" → "EN"; "Prague Language School" → "PS"; "x" → "X".
QString initials(const QString& fullName);

// A stable color derived from the string, used for generated avatars. Returns
// an #RRGGBB string.
QString stableColor(const QString& seed);

} // namespace mw::fmt
