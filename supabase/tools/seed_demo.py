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
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

URL = os.environ.get("SUPABASE_URL", "").rstrip("/")
ANON = os.environ.get("SUPABASE_ANON_KEY", "")
DOMAIN = os.environ.get("MICROWORK_DEMO_EMAIL_DOMAIN", "microwork-demo.example")
LOCAL = urllib.parse.urlsplit(URL).hostname in ("127.0.0.1", "localhost")
PASSWORD = os.environ.get("MICROWORK_DEMO_PASSWORD") or ("demo-password-local" if LOCAL else "")

EMPLOYERS = [
    {"key": "cafe", "email": f"demo-employer-1@{DOMAIN}", "full_name": "Demo Kavárna Letná",
     "bio": "(Demo) Malá kavárna na Letné. Tento účet je ukázkový.", "location": "Praha 7"},
    {"key": "garden", "email": f"demo-employer-2@{DOMAIN}", "full_name": "Demo Zahradnictví Troja",
     "bio": "(Demo) Zahradnictví a sezónní brigády. Tento účet je ukázkový.", "location": "Praha 8"},
]

JOBS = [
    ("cafe", "Pomoc za barem o víkendu", "Retail assistance", "Praha 7", "hourly", 170, "So–Ne, 6 h", False, "komunikace, pečlivost", 15,
     "Hledáme pomocnou ruku za bar: příprava nápojů, úklid stolů, doplňování zásob."),
    ("cafe", "Roznos letáků na Letné", "Freelancing", "Praha 7", "fixed", 600, "1 odpoledne", False, "spolehlivost", 15,
     "Roznos 300 letáků do schránek v okolí Letenského náměstí."),
    ("cafe", "Fotky jídel na Instagram", "Social media management", "Praha 7", "fixed", 1200, "2 dny", False, "fotografie, Instagram", 16,
     "Nafoťte naše nové menu a připravte 10 příspěvků na sociální sítě."),
    ("cafe", "Úprava jídelního lístku v Canvě", "Graphic design", "Praha 7", "fixed", 800, "1 týden", True, "Canva, grafika", 15,
     "Přepracování jídelního lístku do moderní podoby, dvě varianty."),
    ("cafe", "Večerní úklid kavárny", "Household assistance", "Praha 7", "hourly", 160, "Po–Pá, 2 h", False, "pečlivost", 15,
     "Úklid po zavírací době, cca 2 hodiny denně."),
    ("cafe", "Barista na letní terasu", "Retail assistance", "Praha 7", "hourly", 200, "Červenec–srpen", False, "káva, komunikace", 18,
     "Letní brigáda na terase u Stromovky, zaškolíme."),
    ("garden", "Sázení cibulovin", "Gardening", "Praha 8", "hourly", 165, "3 dny", False, "manuální práce", 15,
     "Sázení tulipánů a narcisů do záhonů v zahradnictví."),
    ("garden", "Hrabání listí", "Gardening", "Praha 6", "fixed", 900, "1 den", False, "", 15,
     "Úklid listí na zahradě rodinného domu, nářadí zapůjčíme."),
    ("garden", "Pomoc na vánočních trzích", "Retail assistance", "Praha 1", "hourly", 190, "Prosinec, víkendy", False, "prodej, angličtina", 16,
     "Prodej vánočních věnců a dekorací na stánku."),
    ("garden", "Zalévání skleníků o prázdninách", "Gardening", "Praha 8", "hourly", 155, "Srpen, ráno 2 h", False, "spolehlivost", 15,
     "Ranní zalévání skleníků, vhodné pro studenty z Prahy 8."),
    ("garden", "Správa e-shopu – popisky produktů", "Freelancing", "Praha 8", "fixed", 1500, "2 týdny", True, "psaní, čeština", 16,
     "Napište krátké popisky ke 40 rostlinám do našeho e-shopu."),
    ("garden", "Řidič dodávky – rozvoz květin", "Freelancing", "Praha 9", "hourly", 250, "Dle domluvy", False, "řidičský průkaz B", 18,
     "Rozvoz objednávek po Praze služební dodávkou."),
]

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

    for (key, title, cat, loc, ptype, pay, dur, remote, skills, min_age, desc) in JOBS:
        code, body = call("POST", "/rest/v1/jobs", {
            "title": title, "description": f"(Demo) {desc}", "category": cat, "location": loc,
            "payment_type": ptype, "payment": pay, "duration": dur, "remote": remote,
            "skills": skills, "min_age": min_age, "status": "open",
        }, token=sessions[key]["access_token"], prefer="return=minimal")
        if code >= 300:
            sys.exit(f"job '{title}' failed ({code}): {body}")
    print(f"created {len(JOBS)} demo jobs")

    for key, text in POSTS:
        code, body = call("POST", "/rest/v1/posts", {"body": text},
                          token=sessions[key]["access_token"], prefer="return=minimal")
        if code >= 300:
            sys.exit(f"post failed ({code}): {body}")
    print(f"created {len(POSTS)} demo posts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
