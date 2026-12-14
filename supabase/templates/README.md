# Account emails

The emails Supabase Auth sends for Gigvanta accounts: one HTML file per email
the desktop app or the website can cause. Each is Czech first, then English,
works without images, and has no scripts, outside styles, fonts or trackers.

| Dashboard template | File | Subject |
|---|---|---|
| Confirm sign up | `confirmation.html` | Potvrďte svůj účet Gigvanta / Confirm your account |
| Reset password | `recovery.html` | Kód pro nové heslo na Gigvantě / Your password code |
| Change email address | `email_change.html` | Potvrďte změnu e-mailu na Gigvantě / Confirm email change |

The same subjects and files are set in `supabase/config.toml`
(`[auth.email.template.*]`) for the Supabase CLI; a test checks that the two
lists agree.

## Putting them in the hosted project

For each row above:

1. Supabase dashboard → *Authentication → Emails → Templates* → the template.
2. *Subject*: paste the subject from the table.
3. *Message body* (the source view): replace everything with the whole file,
   from `<!doctype html>` to `</html>`.
4. *Save changes*. *Send test email* (where offered) shows it in your inbox.

Keep the `{{ .Name }}` parts exactly as they are: Supabase fills them in.

These settings must stay as the emails describe them:

* *Authentication → Sign In / Providers → Email → Email OTP Expiration*:
  **900** seconds (15 minutes). This one setting is how long the reset code
  and the sign-up and change-email links work, and all three emails say
  "15 minutes"; change the text in both languages if you change this.
* *Authentication → Sign In / Providers → Email → Email OTP Length*:
  **8**. Eight digits can't be guessed in the 15 minutes a code works. The
  code box in the reset email fits eight digits on a narrow phone (the
  digits never wrap); a much longer code would push it wider than the screen.

**The templates and these two values change together, on the same day.**
`supabase/config.toml` (`otp_length = 8`, `otp_expiry = 900`) and the local
stack (`supabase/dev/stack.sh`, `GOTRUE_MAILER_OTP_LENGTH` and
`GOTRUE_MAILER_OTP_EXP`) already use them. Until the hosted project's
dashboard is changed it still sends 6-digit codes that work for an hour while
these files say 15 minutes, so paste the three templates and set both values
in one sitting. The website takes a code of 6 to 10 digits and the desktop
app sends whatever code is typed (the server checks it), so neither breaks
while the two differ. Afterwards, send yourself a reset code from the website
and check it has 8 digits and says 15 minutes.

* *Authentication → URL Configuration → Site URL*: `https://gigvanta.eu/`
  (and `https://gigvanta.eu/**` under *Redirect URLs*). The desktop app signs
  up without a return address, so its confirmation link lands on the Site URL;
  the website asks to come back to itself.
* *Secure email change* on (supabase/README.md, step 5): the change-email
  message is written for a change that both addresses confirm.

When *Confirm email* is on, the sign-up email tells someone whose link ran
out to sign up again with the same address and password: neither app has a
"send again" button, and Auth answers a second sign-up for an address that is
not confirmed yet with a new link (keeping the password and details from the
first sign-up; within a minute of the last email it refuses instead).

## What each email carries, and why

* **Confirm sign up**: a button with `{{ .ConfirmationURL }}`, and the same
  address written out under it. The website signs up with PKCE, so the link
  comes back to the site with `?code=` and signs the person in when it is
  opened in the browser they signed up in; anywhere else (and after a sign-up
  in the desktop app) the site says the email is confirmed and asks them to
  sign in. Neither app has a place to type a sign-up code, so there is none.
* **Reset password**: the code, `{{ .Token }}`, large. "Forgot your password?"
  in the desktop app and on the website asks for this code
  (`POST /auth/v1/verify {type: "recovery"}`), then the new password. There is
  no link: the site never signs anyone in from tokens in a link, so a link
  would only lead to a dead end.
* **Change email address**: with *Secure email change* on, Supabase sends this
  one to the current and to the new address, each with its own link; the
  change happens once both are opened. It shows both addresses
  (`{{ .Email }}`, `{{ .NewEmail }}`) so the owner of either one can tell
  whether they asked for it.

Not here, because nothing in the apps causes them (Supabase's own text stays
in the dashboard):

* **Magic link**: the apps never sign in by email link or code (`/otp`,
  `/magiclink`).
* **Invite user**: the apps never invite. Inviting someone from the dashboard
  would send Supabase's default English email.
* **Reauthentication**: before a password change the apps sign in again with
  the current password; they never ask for a reauthentication code.

## Look

A white card on a pale page between two ink `#111310` bands: on top the logo,
the wordmark with its lime period and a short label for the email in both
languages (*Nový účet · New account*), then a 5 px lime rule; at the bottom
the footer text, its links and the slogan *Začněte v malém. Dojděte dál. /
Start small. Go further.* Each language starts with a small ink chip (CS, EN).
The Czech button is lime with a darker lime bottom edge; the English one is
outlined in ink. The reset code and the two addresses of the change-email
message sit in light boxes with a lime bar on the left. Mail apps that follow
the system's dark mode get dark colours (the bands stay ink); on a phone the
card fills the width, the label is hidden and the buttons span the card.

Everything is inline on tables at most 560 px wide; the one `<style>` block
holds the dark-mode and narrow-screen rules, which a mail app may ignore, one
rule that stops Apple Mail colouring addresses and domains in its own blue,
and one `mso-` font rule that only Outlook on Windows reads (Arial instead of
Times New Roman). There are no HTML comments: Supabase fills the templates in
with Go's `html/template`, which drops them, so Outlook's `<!--[if mso]>`
tricks would never arrive. Instead the card sits in a 560 px cell between two
empty ones (Outlook ignores `max-width`), and the button cells carry
`mso-padding-alt` (Outlook ignores padding on links). Addresses may break
anywhere (`word-break:break-word`), so a long one wraps on a phone. The footer
points to the site's privacy page, whose contact section says how to reach
Gigvanta.
The logo is `https://gigvanta.eu/img/apple-touch-icon.png` (the site's own
file), with the wordmark next to it as text, so nothing is lost when images
are blocked. Fonts: Space Grotesk and Inter when the reader has them,
otherwise the system's own.

The notification and alert emails are written in the database in the same
look: `node supabase/tools/email_wrapper.mjs` cuts the head (with the header
band, its label left open), the card and the footer band out of
`confirmation.html` into `private.email_wrapper()`, which goes into the newest
email migration. After a change to `confirmation.html`, run it and put its
output into a new migration; `tests/web/unit/email-texts.test.mjs` fails while
the two differ.

`tests/web/unit/email-templates.test.mjs` checks every file (variables, no
script or outside styles, images, the formal Czech "vy", size, HTML that
parses, these subjects, the one-hour text, wrapping addresses, the Outlook
pieces, brand colours, the two bands with their label, chips and slogan).
