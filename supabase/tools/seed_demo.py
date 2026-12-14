#!/usr/bin/env python3
"""Seed a Gigvanta Supabase project with clearly-marked demo content.

Creates two demo employer accounts, ~12 Prague jobs (descriptions start with
"(Demo) ") and a few community posts, all through the public API (exactly
like the app), so RLS and triggers apply. Standard library only.

Environment:
    SUPABASE_URL              e.g. https://<ref>.supabase.co or http://127.0.0.1:54321
    SUPABASE_ANON_KEY         the project's anon (public) key
    MICROWORK_DEMO_PASSWORD   password for the demo accounts (required for
                              non-local URLs; never reuse a real password)
    MICROWORK_DEMO_EMAIL_DOMAIN  optional, default "microwork-demo.example"

Idempotent: if the first demo employer can already sign in, nothing is done.
Email confirmations must be OFF while seeding (or confirm the demo
addresses in the dashboard first and re-run).
"""
import datetime
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
import zoneinfo

URL = os.environ.get("SUPABASE_URL", "").rstrip("/")
ANON = os.environ.get("SUPABASE_ANON_KEY", "")
# Optional: with the service key, the demo jobs are approved at once (a new
# employer's first listings wait for a moderator otherwise:
# 20261229000100_listing_review.sql).
SERVICE = os.environ.get("SUPABASE_SERVICE_KEY", "")
DOMAIN = os.environ.get("MICROWORK_DEMO_EMAIL_DOMAIN", "microwork-demo.example")
LOCAL = urllib.parse.urlsplit(URL).hostname in ("127.0.0.1", "localhost")
PASSWORD = os.environ.get("MICROWORK_DEMO_PASSWORD") or ("demo-password-local" if LOCAL else "")

EMPLOYERS = [
    {"key": "cafe", "email": f"demo-employer-1@{DOMAIN}", "full_name": "Demo Kavárna Letná",
     "bio": "(Demo) Malá kavárna na Letné. Tento účet je ukázkový.", "location": "Praha 7"},
    {"key": "garden", "email": f"demo-employer-2@{DOMAIN}", "full_name": "Demo Zahradnictví Troja",
     "bio": "(Demo) Zahradnictví a sezónní brigády. Tento účet je ukázkový.", "location": "Praha 8"},
]

# Each job meets the listing rules (20261229000000_listing_quality.sql): a
# description of at least 120 characters and 20 words, a complete schedule
# (dates are days from today) and at least the minimum hourly wage.
JOBS = [
    ("cafe", "Pomoc za barem o víkendu", "Retail assistance", "Praha 7", "hourly", 170, "So–Ne, 6 h", False, "komunikace, pečlivost", 15,
     "Hledáme pomocnou ruku za bar v kavárně na Letné: příprava nápojů, úklid stolů a doplňování zásob. "
     "Všechno ukážeme na místě, zkušenosti nejsou potřeba. Vezměte si pohodlné boty, zástěru půjčíme.",
     {"schedule_kind": "weekly", "weekdays": [6, 7], "start": 5, "start_time": "10:00", "end_time": "16:00"}),
    ("cafe", "Roznos letáků na Letné", "Freelancing", "Praha 7", "fixed", 600, "1 odpoledne", False, "spolehlivost", 15,
     "Roznos 300 letáků do schránek v okolí Letenského náměstí. Letáky a mapu ulic si vyzvednete u nás "
     "v kavárně. Hodí se, pokud vás baví chůze; vezměte si pohodlné boty a batoh.",
     {"schedule_kind": "once", "start": 4, "start_time": "13:00", "end_time": "17:00"}),
    ("cafe", "Fotky jídel na Instagram", "Social media management", "Praha 7", "fixed", 1200, "2 dny", False, "fotografie, Instagram", 16,
     "Nafoťte naše nové menu a připravte 10 příspěvků na sociální sítě. Fotí se v kavárně na Letné při "
     "denním světle, jídlo připravíme my. Hodí se pro někoho s vlastním fotoaparátem nebo dobrým telefonem.",
     {"schedule_kind": "dates", "start": 6, "end": 7, "start_time": "10:00", "end_time": "14:00"}),
    ("cafe", "Úprava jídelního lístku v Canvě", "Graphic design", "Praha 7", "fixed", 800, "1 týden", True, "Canva, grafika", 15,
     "Přepracování jídelního lístku do moderní podoby ve dvou variantách. Pracovat můžete z domova, texty a "
     "logo pošleme e-mailem. Hodí se pro někoho, kdo umí s Canvou a má cit pro písmo a barvy.",
     {"schedule_kind": "flexible"}),
    ("cafe", "Večerní úklid kavárny", "Household assistance", "Praha 7", "hourly", 160, "Po–Pá, 2 h", False, "pečlivost", 15,
     "Úklid kavárny po zavírací době, asi dvě hodiny denně: podlahy, stoly a nádobí. Čisticí prostředky a "
     "rukavice zajistíme. Hodí se, pokud vám jde pečlivá práce a můžete chodit pravidelně ve všední dny.",
     {"schedule_kind": "weekly", "weekdays": [1, 2, 3, 4, 5], "start": 7, "start_time": "18:00", "end_time": "20:00"}),
    ("cafe", "Barista na letní terasu", "Retail assistance", "Praha 7", "hourly", 200, "Červenec–srpen", False, "káva, komunikace", 18,
     "Brigáda na terase u Stromovky: příprava kávy, obsluha hostů a úklid terasy. Přípravu kávy vás "
     "zaškolíme během prvních směn. Hodí se, pokud je vám aspoň 18 let a baví vás práce s lidmi i rušnější odpoledne.",
     {"schedule_kind": "weekly", "weekdays": [3, 4, 5, 6], "start": 10, "start_time": "12:00", "end_time": "20:00"}),
    ("garden", "Sázení cibulovin", "Gardening", "Praha 8", "hourly", 165, "3 dny", False, "manuální práce", 15,
     "Sázení tulipánů a narcisů do záhonů v našem zahradnictví v Bohnicích. Nářadí a rukavice půjčíme, "
     "vezměte si oblečení, které se může ušpinit, a pevné boty. Hodí se, pokud vás baví práce venku.",
     {"schedule_kind": "dates", "start": 8, "end": 10, "start_time": "08:00", "end_time": "14:00"}),
    ("garden", "Hrabání listí", "Gardening", "Praha 6", "fixed", 900, "1 den", False, "", 15,
     "Úklid listí na zahradě rodinného domu ve Střešovicích, práce na jedno dopoledne. Hrábě, pytle i "
     "rukavice zapůjčíme. Vezměte si pevné boty a oblečení do počasí; hodí se, pokud vás baví práce venku.",
     {"schedule_kind": "once", "start": 3, "start_time": "09:00", "end_time": "13:00"}),
    ("garden", "Pomoc na vánočních trzích", "Retail assistance", "Praha 1", "hourly", 190, "Prosinec, víkendy", False, "prodej, angličtina", 16,
     "Prodej vánočních věnců a dekorací na našem stánku na trzích ve Starém Městě. Pomůže základní "
     "angličtina, ceny i nabídku vysvětlíme. Vezměte si teplé oblečení, horký čaj na stánku zajistíme.",
     {"schedule_kind": "weekly", "weekdays": [6, 7], "start": 5, "end": 26, "start_time": "10:00", "end_time": "16:00"}),
    ("garden", "Zalévání skleníků o prázdninách", "Gardening", "Praha 8", "hourly", 155, "Srpen, ráno 2 h", False, "spolehlivost", 15,
     "Ranní zalévání skleníků a kontrola rostlin v našem zahradnictví, asi dvě hodiny denně. Ukážeme, "
     "kolik které rostliny potřebují. Hodí se, pokud bydlíte v Praze 8 a nevadí vám ranní vstávání.",
     {"schedule_kind": "weekly", "weekdays": [1, 3, 5], "start": 14, "start_time": "07:00", "end_time": "09:00"}),
    ("garden", "Správa e-shopu – popisky produktů", "Freelancing", "Praha 8", "fixed", 1500, "2 týdny", True, "psaní, čeština", 16,
     "Napište krátké popisky ke 40 rostlinám do našeho e-shopu. Fotky a základní údaje o rostlinách "
     "dodáme, pracovat můžete z domova. Hodí se, pokud píšete bez chyb a baví vás poznávat rostliny.",
     {"schedule_kind": "flexible"}),
    ("garden", "Řidič dodávky – rozvoz květin", "Freelancing", "Praha 9", "hourly", 250, "Dle domluvy", False, "řidičský průkaz B", 18,
     "Rozvoz objednávek květin po Praze naší služební dodávkou, nakládku pomůžeme připravit. Potřebujete "
     "řidičský průkaz skupiny B a jistotu v pražském provozu. Hodí se, pokud je vám aspoň 18 let a baví vás řízení.",
     {"schedule_kind": "weekly", "weekdays": [2, 4], "start": 6, "start_time": "08:00", "end_time": "14:00"}),
]


def schedule_columns(when):
    """The job's schedule columns, with its days counted from today in Prague."""
    today = datetime.datetime.now(zoneinfo.ZoneInfo("Europe/Prague")).date()
    day = lambda n: (today + datetime.timedelta(days=n)).isoformat() if n is not None else None
    return {"schedule_kind": when["schedule_kind"], "start_date": day(when.get("start")),
            "end_date": day(when.get("end")), "weekdays": when.get("weekdays"),
            "start_time": when.get("start_time"), "end_time": when.get("end_time")}


POSTS = [
    ("cafe", "(Demo) Ahoj! Tohle je ukázkový příspěvek. Hledáme lidi na víkendy na Letné ☕"),
    ("garden", "(Demo) Tip: na podzim je v zahradnictvích hodně krátkých brigád – sledujte nabídky!"),
    ("garden", "(Demo) Vítejte v komunitě Gigvanta. Ptejte se, sdílejte zkušenosti z brigád."),
]


def call(method, path, body=None, token=None, prefer=None, query=None):
    url = f"{URL}{path}"
    if query:
        url += "?" + urllib.parse.urlencode(query)
    headers = {"apikey": ANON, "Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if prefer:
        headers["Prefer"] = prefer
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as err:
        raw = err.read()
        try:
            return err.code, json.loads(raw)
        except ValueError:
            return err.code, raw.decode(errors="replace")


def sign_in(email):
    code, body = call("POST", "/auth/v1/token", {"email": email, "password": PASSWORD},
                      query={"grant_type": "password"})
    return body if code == 200 else None


def sign_up(emp):
    code, body = call("POST", "/auth/v1/signup", {
        "email": emp["email"], "password": PASSWORD,
        # Employers give a birth year of 18 or over (20261224100000_minor_privacy.sql).
        "data": {"full_name": emp["full_name"], "role": "employer", "birth_year": 1985}})
    if code != 200:
        sys.exit(f"sign-up of {emp['email']} failed ({code}): {body}")
    if not body.get("access_token"):
        sys.exit(f"{emp['email']} was created but needs email confirmation. Turn email "
                 "confirmations off while seeding (or confirm the user in the dashboard) and re-run.")
    return body


def call_service(method, path, body=None, query=None):
    """A request with the service key (the owner's own key; never committed)."""
    url = f"{URL}{path}"
    if query:
        url += "?" + urllib.parse.urlencode(query)
    headers = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json",
               "Prefer": "return=minimal"}
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, None
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")


def main():
    if not URL or not ANON:
        sys.exit("set SUPABASE_URL and SUPABASE_ANON_KEY")
    if not PASSWORD:
        sys.exit("set MICROWORK_DEMO_PASSWORD (required for non-local projects)")

    if sign_in(EMPLOYERS[0]["email"]):
        print(f"demo employer {EMPLOYERS[0]['email']} already exists – nothing to do")
        return 0

    sessions = {}
    for emp in EMPLOYERS:
        sess = sign_in(emp["email"]) or sign_up(emp)
        sessions[emp["key"]] = sess
        uid = sess["user"]["id"]
        code, body = call("PATCH", "/rest/v1/profiles", {"bio": emp["bio"], "location": emp["location"]},
                          token=sess["access_token"], prefer="return=minimal", query={"id": f"eq.{uid}"})
        if code >= 300:
            sys.exit(f"profile update failed ({code}): {body}")
        print(f"employer ready: {emp['full_name']} <{emp['email']}>")

    held = []
    for (key, title, cat, loc, ptype, pay, dur, remote, skills, min_age, desc, when) in JOBS:
        code, body = call("POST", "/rest/v1/jobs", {
            "title": title, "description": f"(Demo) {desc}", "category": cat, "location": loc,
            "payment_type": ptype, "payment": pay, "duration": dur, "remote": remote,
            "skills": skills, "min_age": min_age, "status": "open", **schedule_columns(when),
        # listing=strict: a job that breaks the listing rules fails here instead of being kept as a draft.
        }, token=sessions[key]["access_token"], prefer="return=representation, listing=strict")
        if code >= 300:
            sys.exit(f"job '{title}' failed ({code}): {body}")
        row = body[0] if isinstance(body, list) and body else {}
        if row.get("review_state") == "pending":
            held.append(row["id"])
    print(f"created {len(JOBS)} demo jobs")
    if held and SERVICE:
        code, body = call_service("PATCH", "/rest/v1/jobs", {"review_state": "approved"},
                              query={"id": f"in.({','.join(held)})"})
        if code >= 300:
            sys.exit(f"approving the demo jobs failed ({code}): {body}")
        print(f"approved {len(held)} demo jobs with the service key")
    elif held:
        print(f"{len(held)} demo jobs wait for review: approve them in Moderation, New listings "
              "(or re-run on a fresh project with SUPABASE_SERVICE_KEY set)")

    for key, text in POSTS:
        code, body = call("POST", "/rest/v1/posts", {"body": text},
                          token=sessions[key]["access_token"], prefer="return=minimal")
        if code >= 300:
            sys.exit(f"post failed ({code}): {body}")
    print(f"created {len(POSTS)} demo posts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
