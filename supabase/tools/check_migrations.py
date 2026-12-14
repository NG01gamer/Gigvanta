#!/usr/bin/env python3
"""The migration rules, checked before anything reaches the production database.

    python3 supabase/tools/check_migrations.py [--base REF] [--head REF]

Compares supabase/migrations at HEAD (or the commit --head names; without
--head, the working tree, untracked files included) with the merge base of
--base and HEAD. CI passes the pull request's base commit, or the push's
`before` commit; when that is missing, all zeros (a new branch) or unknown
here (a force push), origin/main is used, then main; when that leaves the
checked commit compared with itself, its parent is the base instead.

Refused (exit 1, one line per problem):
  * a migration that is already in the base edited, deleted or renamed:
    production has run it, so a change would never reach production and
    would make the local stack differ from it;
  * a new file whose name isn't <14-digit version>_<lower_case_name>.sql,
    and any file there that is a symbolic link (its target could change
    without the migration's own blob changing);
  * a new version not above the newest in the base (the Supabase CLI and the
    GitHub integration apply versions in order, and production refuses one
    below its newest), or two files with one version;
  * a destructive statement in a new migration: DROP TABLE, DROP SCHEMA,
    DROP [COLUMN] and ALTER [COLUMN] ... TYPE in ALTER TABLE, DROP TYPE,
    DOMAIN, EXTENSION or OWNED, any other DROP ... CASCADE but a constraint's
    (a view's CASCADE would take policies that use it along, a function's
    the triggers and policies that call it: a safety rule gone), a
    DROP whose kind comes from a placeholder or a concatenation (`drop %s`),
    MERGE ... THEN DELETE / UPDATE,
    ON DELETE CASCADE added to an existing table (ALTER TABLE ... ADD
    CONSTRAINT / ADD COLUMN ... REFERENCES ... ON DELETE CASCADE: every
    later delete of the row it points to deletes these rows too, as a job's
    deletion once took its chats and reported messages; a new table's own
    foreign keys may cascade, also when the same file adds them with ALTER
    TABLE after its CREATE TABLE),
    RENAME (of anything but a function, procedure, policy, trigger, index,
    constraint or view), ALTER TABLE / TYPE / DOMAIN / VIEW / MATERIALIZED
    VIEW / SEQUENCE / FOREIGN TABLE ... SET SCHEMA (a rename in all but name:
    every API read and write of it breaks the same way), TRUNCATE, DELETE or UPDATE of any table (`table *`
    too) without a WHERE of its own (one inside a subquery doesn't count),
    and EXECUTE of a
    string that isn't written out in the statement (a variable, a format()
    whose text isn't a literal, a literal joined to something else),
    INSERT ... SELECT ... ON CONFLICT ... DO UPDATE whose SELECT has no
    WHERE of its own (it may rewrite every row of a table; INSERT ... VALUES
    ... DO UPDATE is allowed), and any INSERT, UPDATE, DELETE or TRUNCATE of
    cron.job / cron.job_run_details (jobs change only through
    cron.schedule[_in_database] and cron.unschedule; clearing old run logs,
    DELETE FROM cron.job_run_details ... WHERE, is allowed). Data is
    never thrown away or reshaped by a migration; DROP/ADD of constraints,
    policies, triggers, functions and views (without CASCADE) stays allowed
    for redefinitions, and so does dropping or emptying a temporary table
    the same file created. Comments and top-level quoted strings are not
    read, except a string that is a DO or function body (DO '...', CREATE
    FUNCTION ... AS '...'); function and DO bodies are, every string inside them that starts
    like a statement (ALTER, DROP, TRUNCATE, DELETE, UPDATE, WITH, DO) is read as
    SQL too (a statement put together in a variable), and so is the text of
    a string the statement runs (EXECUTE, EXECUTE format(...),
    cron.schedule, cron.alter_job), literals joined with || read as one, but
    never a RAISE's message. Strings are read as PostgreSQL reads them:
    literals separated by a line break are one string, E'...' escapes
    (\\164, \\x74, \\u0074) and U&'...' / U&"..." escapes (UESCAPE too) are
    decoded. A line that ends
    with the comment `-- check_migrations: allow` (a real comment, not those
    words inside a string) is not checked (for a statement the owner reviewed, such as reloading a
    lookup table; say why on that line).
  * whatever would make PostgreSQL read the file differently from this
    check, which no marker allows: a carriage return not followed by a line
    feed (PostgreSQL ends a line and a -- comment there; CRLF is read as LF),
    and any mention of standard_conforming_strings outside comments (SET,
    set_config, ALTER ... SET: with it off, a backslash escapes a quote).
    A quoted identifier is read as the name it stands for ("cron"."job" is
    cron.job) when that is a plain lower-case name and not a keyword;
    anything else in quotes (a ";", a parenthesis, "where") is never read.

Prints nothing but file names and the rule broken.
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys

MIGRATIONS = "supabase/migrations"
NAME = re.compile(r"^(\d{14})_[a-z0-9_]+\.sql$")
# A line that ends with this comment is not checked for destructive
# statements: for a statement the owner has reviewed (say why on the line).
ALLOW = re.compile(r"--\s*check_migrations:\s*allow\b", re.I)
# An identifier, also a format() placeholder (%I, %s) in a string EXECUTE runs.
IDENT = r'(?:"(?:[^"]|"")+"|[a-z_][\w$]*|%[a-z])'
QNAME = r"%s(?:\s*\.\s*%s)*" % (IDENT, IDENT)
# Patterns over a whole statement (from the match to the next ";").
DESTRUCTIVE = [
    (re.compile(r"\bdrop\s+table\b"), "DROP TABLE"),
    (re.compile(r"\bdrop\s+schema\b"), "DROP SCHEMA"),
    (re.compile(r"\bdrop\s+(?:type|domain|extension|owned)\b"), "DROP TYPE/DOMAIN/EXTENSION/OWNED"),
    # CASCADE drops whatever depends on the object, columns and tables too,
    # and a function's CASCADE takes its triggers and the policies that call
    # it (a safety rule gone without a word): change a body with CREATE OR
    # REPLACE; a signature change without CASCADE names what to re-create.
    (re.compile(r"\bdrop\s+(?!constraint\b)[^;]*?\bcascade\b"), "DROP ... CASCADE"),
    (re.compile(r"\btruncate\b"), "TRUNCATE"),
    # MERGE ... WHEN MATCHED THEN DELETE / UPDATE changes rows like DELETE or UPDATE.
    (re.compile(r"\bmerge\s+into\b[^;]*?\bthen\s+(?:delete|update)\b"), "MERGE ... DELETE/UPDATE"),
    # Moving a table, type or view to another schema breaks every API read and
    # write of it, as a rename does (a function may move: no data hangs on it).
    (re.compile(r"\balter\s+(?:table|type|domain|view|materialized\s+view|sequence|foreign\s+table)\b"
                r"[^;]*?\bset\s+schema\b"), "SET SCHEMA"),
]
# Inside ALTER TABLE: DROP [COLUMN] and ALTER [COLUMN] ... [SET DATA] TYPE,
# the COLUMN keyword being optional in PostgreSQL.
ALTER_TABLE = re.compile(r"\balter\s+(?:foreign\s+)?table\b[^;]*")
ALTER_TABLE_DROP = re.compile(
    r"\bdrop\s+(?!constraint\b|default\b|not\s+null\b|identity\b|expression\b)(?:column\s+)?(?:if\s+exists\s+)?%s"
    % IDENT)
ALTER_TABLE_TYPE = re.compile(r"\balter\s+(?!table\b)(?:column\s+)?%s\s+(?:set\s+data\s+)?type\b" % IDENT)
# Inside ALTER TABLE: a foreign key that deletes this table's rows with the
# row it points to (a constraint or a new column's REFERENCES).
ALTER_TABLE_CASCADE = re.compile(r"\breferences\b[^;]*?\bon\s+delete\s+cascade\b")
# The table an ALTER TABLE changes.
ALTER_TABLE_NAME = re.compile(r"\balter\s+(?:foreign\s+)?table\s+(?:if\s+exists\s+)?(?:only\s+)?(%s)" % QNAME)
# RENAME reshapes a table, column, schema or type; functions, procedures,
# policies, triggers, indexes and constraints may be renamed.
RENAME = re.compile(r"\brename\b")
RENAME_OK = re.compile(r"\balter\s+(?:function|procedure|routine|aggregate|policy|trigger|index|view|materialized\s+view)\b"
                       r"[^;]*$")
RENAME_CONSTRAINT = re.compile(r"\brename\s+constraint\b")
# DELETE or UPDATE of a whole table (any table, schema or not, quoted or
# not), without a WHERE of its own: one at the statement's own level, not in
# a subquery.
# `table *` (the table and its children) is the same table to PostgreSQL.
DELETE_ALL = re.compile(r"\bdelete\s+from\s+(?:only\s+)?(%s)(?:\s*\*)?" % QNAME)
UPDATE_ALL = re.compile(r"\bupdate\s+(?:only\s+)?(%s)(?:\s*\*)?(?:\s+(?:as\s+)?%s)?\s+set\b" % (QNAME, IDENT))
WHERE = re.compile(r"\bwhere\b")
# A DROP of a kind nobody can read here: a placeholder or a concatenation.
DROP_UNKNOWN = re.compile(r"\bdrop\s*(?:%(?:\d+\$)?[a-z]|\|\|)")
# EXECUTE in PL/pgSQL (not GRANT EXECUTE, nor a trigger's EXECUTE FUNCTION).
EXECUTE = re.compile(r"(?<![\w$])execute\s+(?!function\b|procedure\b|on\b)")
# What EXECUTE may run, in the text with every string blanked to '':
# literals (joined only to literals), or format() of a literal.
EXECUTE_OK = re.compile(r"(?:format\s*\(\s*e?''|e?''(?:\s*\|\|\s*e?'')*\s*(?:;|into\b|using\b|$))")
TEMP_TABLE = re.compile(r"\bcreate\s+(?:(?:global|local)\s+)?(?:temp|temporary)\s+table\s+(?:if\s+not\s+exists\s+)?(%s)"
                        % QNAME)
# Any table the file creates (its own foreign keys may cascade).
CREATE_TABLE = re.compile(r"\bcreate\s+(?:(?:global|local)\s+)?(?:(?:temp|temporary|unlogged)\s+)?table\s+"
                          r"(?:if\s+not\s+exists\s+)?(%s)" % QNAME)
DROP_TABLE = re.compile(r"\bdrop\s+table\s+(?:if\s+exists\s+)?((?:%s)(?:\s*,\s*%s)*)" % (QNAME, QNAME))
# A string is read as SQL when the statement runs it: EXECUTE (also through
# format()) and pg_cron's schedule.
RUNS_STRINGS = re.compile(r"\b(?:execute|cron\s*\.\s*(?:schedule(?:_in_database)?|alter_job))\b", re.I)
# pg_cron's own tables: a migration changes jobs only through cron.schedule,
# cron.schedule_in_database and cron.unschedule (whose strings are read).
CRON_TABLE = re.compile(r"\b(?:insert\s+into|update|delete\s+from|truncate(?:\s+table)?|merge\s+into|copy)\s+"
                        r"(?:only\s+)?\"?cron\"?\s*\.\s*\"?job(?:_run_details)?\"?(?![\w$])")
# A RAISE's strings are messages, never run.
RAISE = re.compile(r"\braise\b[^;]*$", re.I)
# ALTER PUBLICATION ... DROP TABLE takes a table out of a publication only.
PUBLICATION = re.compile(r"\balter\s+publication\b[^;]*$")
ON_CONFLICT_UPDATE = re.compile(r"\bon\s+conflict\b[^;]*?\bdo\s+update\b")
# INSERT ... ON CONFLICT DO UPDATE: the source after the target and its columns.
INSERT_SOURCE = re.compile(r"\binsert\s+into\s+%s(?:\s+(?:as\s+)?%s)?\s*(?:\([^()]*\))?\s*"
                           r"(?:overriding\s+(?:system|user)\s+value\s+)?([a-z_]+|\()" % (QNAME, IDENT))
# A string inside a body that starts like a statement that changes things is
# read as SQL (it may be put together in a variable and run later). Other
# strings there (messages, privilege lists) are data.
STATEMENT_START = re.compile(r"\s*(?:alter|drop|truncate|delete|update|with|do)\s+\S", re.I)
# A top-level string that is a body: DO [LANGUAGE x] '...' and CREATE
# FUNCTION/PROCEDURE ... AS '...' (the text so far in the statement, its
# strings already blanked).
TOP_BODY = re.compile(r"(?:^\s*do\s+(?:language\s+\S+\s+)?|\bcreate\s+(?:or\s+replace\s+)?(?:function|procedure)\b"
                      r"[\s\S]*\bas\s*)e?$", re.I)
# Two literals separated only by whitespace with a line break (and --
# comments) are one string to PostgreSQL: 'begin '<newline>'truncate x'.
UESCAPE = re.compile(r"\s*uescape\s*'([^'])'", re.I)
# The next literal joined with ||.
JOINED = re.compile(r"\s*\|\|\s*[eE]?'")
# How every later string in the file is read: with it off, a backslash
# escapes a quote in '...', so the scan here and PostgreSQL would disagree on
# where a string ends. A migration never changes it (SET, set_config, ALTER
# ... SET, RESET).
SCS = re.compile(r"standard_conforming_strings")
# A quoted identifier that is a plain lower-case name stands for that name
# unquoted ("cron"."job" is cron.job), unless the name is a word the rules
# here read ("where", "cascade"); any other is replaced by an opaque name of
# its own, so nothing inside it (a ";", a parenthesis, a keyword) is read.
PLAIN_NAME = re.compile(r"^[a-z_][a-z0-9_$]*$")
KEYWORDS = frozenset("""
    aggregate all alter analyse analyze and any array as asc asymmetric begin both cascade case cast check collate
    column conflict constraint copy create cross current_catalog current_date current_role current_schema
    current_time current_timestamp current_user data default deferrable delete desc distinct do domain drop e else
    end except execute exists expression extension false fetch for foreign format from full function global grant
    group having identity if ilike in index initially inner insert intersect into is join language lateral leading
    left like limit local localtime localtimestamp materialized merge natural not null offset on only or order outer
    overriding owned perform placing policy primary procedure publication raise references rename replace returning
    right routine schedule_in_database schema select session_user set similar some symmetric system table temp
    temporary then to trailing trigger true truncate type u uescape union unique update user using value values
    variadic view when where window with
""".split())
DOLLAR = re.compile(r"\$([A-Za-z_\x80-\uffff][\w\x80-\uffff]*)?\$")
ZEROS = re.compile(r"^0+$")


def git(*args, check=True):
    out = subprocess.run(["git", *args], capture_output=True, text=True)
    if check and out.returncode != 0:
        raise SystemExit("git %s failed: %s" % (" ".join(args), out.stderr.strip()))
    return out


def commit_of(ref):
    """The commit a ref names, or None."""
    if not ref or ZEROS.match(ref):
        return None
    out = git("rev-parse", "--verify", "--quiet", ref + "^{commit}", check=False)
    return out.stdout.strip() or None


def files_at(commit):
    """{name: bytes} of supabase/migrations/*.sql at a commit (None: the working tree)."""
    if commit is None:
        root = git("rev-parse", "--show-toplevel").stdout.strip()
        d = os.path.join(root, MIGRATIONS)
        if not os.path.isdir(d):
            return {}
        result = {}
        for name in sorted(os.listdir(d)):
            path = os.path.join(d, name)
            if name.endswith(".sql") and os.path.islink(path):
                result[name] = os.readlink(path).encode()
            elif name.endswith(".sql") and os.path.isfile(path):
                with open(path, "rb") as f:
                    result[name] = f.read()
        return result
    # -z: names as they are (without it, git quotes a name with a non-ASCII
    # letter, a quote or a backslash, and "...sql\"" would be skipped).
    out = git("ls-tree", "-z", "--name-only", commit, MIGRATIONS + "/", check=False)
    names = [os.path.basename(p) for p in out.stdout.split("\0") if p.endswith(".sql")]
    result = {}
    for name in names:
        blob = subprocess.run(["git", "cat-file", "blob", "%s:%s/%s" % (commit, MIGRATIONS, name)],
                              capture_output=True, check=True)
        result[name] = blob.stdout
    return result


def _prefix(text, i):
    """What kind of string or identifier opens at text[i]: 'e' (E'...'),
    'u' (U&'...', U&"..."), or '' (a standard one)."""
    def free(k):
        return k < 0 or not (text[k].isalnum() or text[k] in "_$")
    if i >= 2 and text[i - 2:i].lower() == "u&" and free(i - 3):
        return "u"
    if i >= 1 and text[i - 1] in "eE" and free(i - 2):
        return "e"
    return ""


ESCAPES = {"b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}


def _literal(text, i, kind=None):
    """The string that starts at text[i] == "'": standard ('it''s'), escape
    (E'it\\'s', its backslash escapes decoded: \\164runcate is truncate) or
    Unicode (U&'...', decoded by _unicode once its UESCAPE is known): (its
    content, the index after it), or None when it never closes."""
    n = len(text)
    kind = _prefix(text, i) if kind is None else kind
    j, body = i + 1, []
    while j < n:
        if kind == "e" and text[j] == "\\" and j + 1 < n:
            c = text[j + 1]
            m = (re.match(r"[0-7]{1,3}", text[j + 1:j + 4]) or None)
            if m:
                body.append(chr(int(m.group(0), 8) & 0xFF))
                j += 1 + len(m.group(0))
                continue
            m = re.match(r"x([0-9a-fA-F]{1,2})|u([0-9a-fA-F]{4})|U([0-9a-fA-F]{8})", text[j + 1:j + 10])
            if m:
                code = int(next(g for g in m.groups() if g), 16)
                body.append(chr(code) if code < 0x110000 else "?")
                j += 1 + len(m.group(0))
                continue
            body.append(ESCAPES.get(c, c))
            j += 2
        elif text.startswith("''", j):
            body.append("'")
            j += 2
        elif text[j] == "'":
            return "".join(body), j + 1
        else:
            body.append(text[j])
            j += 1
    return None


def _unicode(content, esc="\\"):
    """A U&'...' string's or U&"..." identifier's text, its escapes (\\XXXX,
    \\+XXXXXX, or with the UESCAPE character) decoded."""
    out, k, n = [], 0, len(content)
    while k < n:
        if content[k] == esc:
            if content.startswith(esc, k + 1):
                out.append(esc)
                k += 2
                continue
            m = re.compile(r"\+([0-9a-fA-F]{6})|([0-9a-fA-F]{4})").match(content, k + 1)
            if m:
                code = int(m.group(1) or m.group(2), 16)
                out.append(chr(code) if code < 0x110000 else "?")
                k = m.end()
                continue
        out.append(content[k])
        k += 1
    return "".join(out)


def _comment_end(text, i):
    """Where the -- comment at text[i] ends: at a line feed or a carriage
    return, as PostgreSQL ends it (or the end of the text)."""
    ends = [k for k in (text.find("\n", i), text.find("\r", i)) if k >= 0]
    return min(ends) if ends else len(text)


def _ident(name, newlines=0):
    """A quoted identifier's text (quotes and "" already removed) as the scan
    reads it: a plain lower-case name that isn't a keyword unquoted (with a
    space either side), any other one an opaque quoted name of its own (the
    same text, the same name). Line breaks kept."""
    if PLAIN_NAME.match(name) and name not in KEYWORDS:
        return " " + name + " " + "\n" * newlines
    return '"q_%s"' % hashlib.sha1(name.encode("utf-8", "surrogatepass")).hexdigest()[:16] + "\n" * newlines


def _continued(text, j):
    """Where a literal that continues the one ending at j starts (a quote
    after whitespace with a line break, -- comments allowed), or None."""
    n, newline = len(text), False
    while j < n:
        c = text[j]
        if c in "\n\r":
            newline = True
            j += 1
        elif c in " \t\f\v":
            j += 1
        elif text.startswith("--", j):
            j = _comment_end(text, j)
        elif c == "'" and newline:
            return j
        else:
            return None
    return None


def _string(text, i):
    """The whole string that starts at text[i] == "'" as PostgreSQL reads it:
    continued over line breaks ('a'<newline>'b' is 'ab'), Unicode escapes and
    UESCAPE applied. (content, index after it, kind) or None."""
    kind = _prefix(text, i)
    lit = _literal(text, i, kind)
    if lit is None:
        return None
    content, j = lit
    while True:
        k = _continued(text, j)
        nxt = _literal(text, k, kind) if k is not None else None
        if nxt is None:
            break
        content += nxt[0]
        j = nxt[1]
    if kind == "u":
        m = UESCAPE.match(text, j)
        if m:
            j = m.end()
        content = _unicode(content, m.group(1) if m else "\\")
    return content, j, kind


def links_at(commit):
    """The names in supabase/migrations that are symbolic links at a commit
    (None: the working tree). git stores a link as its target's path, so
    its content here would not be what the database runs."""
    if commit is None:
        root = git("rev-parse", "--show-toplevel").stdout.strip()
        d = os.path.join(root, MIGRATIONS)
        if not os.path.isdir(d):
            return set()
        return {name for name in os.listdir(d) if os.path.islink(os.path.join(d, name))}
    out = git("ls-tree", "-z", commit, MIGRATIONS + "/", check=False)
    links = set()
    for line in filter(None, out.stdout.split("\0")):
        meta, _, path = line.partition("\t")
        if meta.split()[0] == "120000":
            links.add(os.path.basename(path))
    return links


def strip_sql(text, in_body=False, blank=False, keep_comments=False, strings=None):
    """The SQL as PostgreSQL reads it, for the destructive-statement scan:
    comments and quoted strings blanked (line breaks kept, so line numbers
    hold), dollar-quoted bodies ($$ ... $$, $tag$ ... $tag$: function and DO
    bodies) scanned as SQL themselves, and the text of a string that the
    statement runs (EXECUTE '...', EXECUTE format('...'), cron.schedule)
    scanned as SQL too, as is a string inside a body that starts like a
    statement (in_body: one may be put together in a variable before
    EXECUTE runs it).
    With blank, every string is blanked (''), also inside bodies, to see
    what EXECUTE is given. Standard strings ('it''s') and escape strings
    (E'it\\'s') each end where PostgreSQL ends them; a quote that never
    closes is read as code, so it can't hide what follows.
    A top-level string that is a body (DO '...', DO LANGUAGE x '...',
    CREATE FUNCTION/PROCEDURE ... AS '...') is scanned as SQL like a
    dollar-quoted one. Literals joined with || in a statement that runs
    strings are joined before they are scanned ('trun' || 'cate x').
    With keep_comments (and blank), -- comments stay in the text, so only a
    real comment can carry the `check_migrations: allow` marker.
    A quoted identifier is read as _ident gives it. strings: a list that
    gets the decoded text of every string literal seen."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("--", i):
            j = _comment_end(text, i)
            if keep_comments:
                out.append(text[i:j])
            i = j
        elif text.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(" " + "\n" * text.count("\n", i, j))
            i = j
        elif c == '"':
            j, closed = i + 1, False
            while j < n:
                if text.startswith('""', j):
                    j += 2
                elif text[j] == '"':
                    j, closed = j + 1, True
                    break
                else:
                    j += 1
            if not closed:
                # Never closed: read as code, so it can't hide what follows.
                out.append(c)
                i += 1
                continue
            if _prefix(text, i) == "u" and out[-2:] in (["u", "&"], ["U", "&"]):
                # U&"messag\0065s" is "messages": written out, so the rules
                # below read the name.
                del out[-2:]
                raw = text[i + 1:j - 1].replace('""', '"')
                m = UESCAPE.match(text, j)
                if m:
                    j = m.end()
                name = _unicode(raw, m.group(1) if m else "\\")
            else:
                name = text[i + 1:j - 1].replace('""', '"')
            out.append(_ident(name, text.count("\n", i, j)))
            i = j
        elif c == "$" and (i == 0 or not (text[i - 1].isalnum() or text[i - 1] in "_$")) and DOLLAR.match(text, i):
            tag = DOLLAR.match(text, i).group(0)
            j = text.find(tag, i + len(tag))
            if j < 0:
                out.append(c)
                i += 1
                continue
            out.append(" " + strip_sql(text[i + len(tag):j], in_body=True, blank=blank,
                                       keep_comments=keep_comments, strings=strings) + " ")
            i = j + len(tag)
        elif c == "'":
            lit = _string(text, i)
            if lit is None:
                out.append(c)
                i += 1
                continue
            content, j, kind = lit
            if strings is not None:
                strings.append(content)
            if kind == "u" and out[-2:] in (["u", "&"], ["U", "&"]):
                del out[-2:]  # read as the text it stands for
            done = "".join(out)
            current = done[done.rfind(";") + 1:]
            runs = RUNS_STRINGS.search(current)
            if not blank and runs:
                # 'trun' || 'cate x': the statement runs the joined text.
                while True:
                    m = JOINED.match(text, j)
                    nxt = _string(text, m.end() - 1) if m else None
                    if nxt is None:
                        break
                    content += nxt[0]
                    j = nxt[1]
                    if strings is not None:
                        strings.append(content)
                out.append(_scanned(strip_sql(content, in_body=True, strings=strings), text.count("\n", i, j)))
            elif not blank and (TOP_BODY.search(current)
                                or (in_body and STATEMENT_START.match(content) and not RAISE.search(current))):
                out.append(_scanned(strip_sql(content, in_body=True, strings=strings), text.count("\n", i, j)))
            else:
                out.append("''" + "\n" * text.count("\n", i, j))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _scanned(sql, lines):
    """A string's text read as SQL, taking as many lines as the string did in
    the file (a string continued over lines, joined or with escaped line
    breaks is read on its first line)."""
    if sql.count("\n") == lines:
        return " " + sql + " "
    return " " + sql.replace("\n", " ").replace("\r", " ") + " " + "\n" * lines


def _statement(text, start):
    """From start to the end of its statement (the next ";")."""
    end = text.find(";", start)
    return text[start:] if end < 0 else text[start:end]


def _own_level(text, start):
    """From start to the end of its statement, leaving out what is inside
    parentheses opened after start, and stopping at a parenthesis that
    closes one opened before it (the end of a CTE or a subquery)."""
    out, depth = [], 0
    for c in text[start:]:
        if c == ";":
            break
        if c == "(":
            depth += 1
        elif c == ")":
            if depth == 0:
                break
            depth -= 1
        elif depth == 0:
            out.append(c)
    return "".join(out)


def _names(text):
    return [re.sub(r"\s+", "", x).replace('"', "") for x in re.split(r"\s*,\s*", text.strip())]


def _bare(name):
    """A table's name without the default schema: public.x and x are one table."""
    return name[len("public."):] if name.startswith("public.") else name


def destructive(sql):
    """The destructive statements in a migration's text, by name, in order found."""
    found = []
    # PostgreSQL ends a line, and a -- comment, at a carriage return as well:
    # a file with CR-only line endings would be one line here (one comment,
    # when it starts with one). CRLF reads as LF; any other CR is refused,
    # and no marker allows it.
    sql = sql.replace("\r\n", "\n")
    for k in range(len(sql)):
        if sql[k] == "\r":
            found.append((sql.count("\n", 0, k) + 1, "a carriage return without a line feed (save the file with "
                                                      "LF line endings)"))
            break
    # Only a real -- comment (not a string that holds the words) allows a line.
    allowed = {k + 1 for k, line in enumerate(strip_sql(sql, blank=True, keep_comments=True).split("\n"))
               if ALLOW.search(line)}
    strings = []
    text = strip_sql(sql, strings=strings).lower()
    # standard_conforming_strings, also inside a string (set_config('...')):
    # no marker allows it either.
    m = SCS.search(text)
    if m or any(SCS.search(s.lower()) for s in strings):
        raw = SCS.search(sql.lower())
        line = text.count("\n", 0, m.start()) + 1 if m else (sql.count("\n", 0, raw.start()) + 1 if raw else 1)
        found.append((line, "a change to standard_conforming_strings (it changes how every later string is read)"))

    def add(pos, label, within=None):
        line = (text if within is None else within).count("\n", 0, pos) + 1
        if line not in allowed:
            found.append((line, label))

    # Temporary tables this file creates may be dropped again.
    temp = {_names(m.group(1))[0] for m in TEMP_TABLE.finditer(text)}
    # Tables this file creates: a foreign key added to one later in the file
    # is still that new table's own.
    created = {_bare(_names(m.group(1))[0]) for m in CREATE_TABLE.finditer(text)}
    for pattern, label in DESTRUCTIVE:
        for m in pattern.finditer(text):
            if label == "DROP TABLE":
                if PUBLICATION.search(text, text.rfind(";", 0, m.start()) + 1, m.start()):
                    continue  # ALTER PUBLICATION ... DROP TABLE: out of the publication only
                d = DROP_TABLE.match(text, m.start())
                if d and all(x in temp or x.startswith("pg_temp.") for x in _names(d.group(1))) \
                        and not re.search(r"\bcascade\b", _statement(text, m.start())):
                    continue
            if label == "DROP ... CASCADE" and re.match(r"drop\s+(?:table|schema|type|domain|extension|owned)\b",
                                                         text[m.start():]):
                continue  # named once, by its own rule
            add(m.start(), label)
    for m in ALTER_TABLE.finditer(text):
        for d in ALTER_TABLE_DROP.finditer(m.group(0)):
            add(m.start() + d.start(), "DROP COLUMN")
        for t in ALTER_TABLE_TYPE.finditer(m.group(0)):
            add(m.start() + t.start(), "ALTER COLUMN ... TYPE")
        n = ALTER_TABLE_NAME.match(m.group(0))
        if n and _bare(_names(n.group(1))[0]) in created:
            continue
        for c in ALTER_TABLE_CASCADE.finditer(m.group(0)):
            add(m.start() + c.start(), "ON DELETE CASCADE on an existing table")
    for m in RENAME.finditer(text):
        before = text[text.rfind(";", 0, m.start()) + 1:m.start()]
        if RENAME_OK.search(before) or RENAME_CONSTRAINT.match(text, m.start()):
            continue
        add(m.start(), "RENAME")
    for pattern, label in ((DELETE_ALL, "DELETE without WHERE"), (UPDATE_ALL, "UPDATE without WHERE")):
        for m in pattern.finditer(text):
            if label.startswith("UPDATE") and re.search(r"\bdo\s+$", text[max(0, m.start() - 10):m.start()]):
                continue  # INSERT ... ON CONFLICT ... DO UPDATE: read below
            name = _names(m.group(1))[0]
            if name in temp or name.startswith("pg_temp."):
                continue
            if not WHERE.search(_own_level(text, m.end())):
                add(m.start(), label)
    # INSERT ... VALUES ... ON CONFLICT ... DO UPDATE changes the rows written
    # out only. INSERT ... SELECT may conflict with every row of a table
    # (itself, say) and rewrite them all, like an UPDATE without WHERE.
    # INSERT ... SELECT ... WHERE (a WHERE of the SELECT's own, before ON
    # CONFLICT) is limited like an UPDATE with a WHERE.
    for m in ON_CONFLICT_UPDATE.finditer(text):
        start = text.rfind(";", 0, m.start()) + 1
        sources = list(INSERT_SOURCE.finditer(text, start, m.start()))
        if sources and sources[-1].group(1) in ("values", "default"):
            continue
        if sources and WHERE.search(_own_level(text[:m.start()], sources[-1].end())):
            continue
        add(sources[-1].start() if sources else m.start(), "UPDATE without WHERE")
    # Clearing old run logs (DELETE FROM cron.job_run_details ... WHERE) is
    # housekeeping; every other write to pg_cron's tables is refused.
    for m in CRON_TABLE.finditer(text):
        if re.match(r"delete\s+from\s+(?:only\s+)?\"?cron\"?\s*\.\s*\"?job_run_details\b", m.group(0)) \
                and WHERE.search(_own_level(text, m.end())):
            continue
        add(m.start(), "a change to cron.job (use cron.schedule or cron.unschedule)")
    for m in DROP_UNKNOWN.finditer(text):
        add(m.start(), "DROP of an unknown kind")
    blanked = strip_sql(sql, blank=True).lower()
    for m in EXECUTE.finditer(blanked):
        if not EXECUTE_OK.match(blanked, m.end()):
            add(m.start(), "EXECUTE of a string built elsewhere", blanked)
    return sorted(set(found))


def check(base_files, head_files, head_links=()):
    """Problems, as lines. head_links: names that are symbolic links."""
    problems = []
    for name in sorted(head_links):
        problems.append("%s: a migration must be a regular file, not a symbolic link" % name)
    for name, content in sorted(base_files.items()):
        if name not in head_files:
            problems.append("%s: an applied migration was deleted or renamed; add a new migration instead" % name)
        elif head_files[name] != content:
            problems.append("%s: an applied migration was edited; never edit one, add a new migration instead" % name)
    newest = max((NAME.match(n).group(1) for n in base_files if NAME.match(n)), default="0")
    seen = {}
    for name in sorted(head_files):
        m = NAME.match(name)
        if m:
            seen.setdefault(m.group(1), []).append(name)
    for version, names in sorted(seen.items()):
        if len(names) > 1:
            problems.append("%s: one version for %d files" % (", ".join(names), len(names)))
    for name in sorted(set(head_files) - set(base_files)):
        m = NAME.match(name)
        if not m:
            problems.append("%s: name it <14-digit version>_<lower_case_name>.sql" % name)
            continue
        if m.group(1) <= newest:
            problems.append("%s: version %s is not above the newest applied one (%s); use a later version"
                            % (name, m.group(1), newest))
        text = head_files[name].decode("utf-8", errors="replace")
        for line, label in destructive(text):
            problems.append("%s:%d: %s could throw away or reshape data; migrations only add (a statement the "
                            "owner reviewed: end its line with `-- check_migrations: allow (why)`)" % (name, line, label))
    return problems


def resolve_base(base_ref, head):
    base = commit_of(base_ref)
    if base is None:
        for fallback in ("origin/main", "main"):
            base = commit_of(fallback)
            if base:
                break
    if base is None:
        raise SystemExit("no base commit to compare with (give --base)")
    tip = head or commit_of("HEAD")
    mb = git("merge-base", base, tip, check=False).stdout.strip() or base
    if head and mb == head:
        # A commit compared with itself would pass anything: on a push whose
        # `before` is gone (a force push), origin/main is the pushed commit.
        # Its parent is the nearest base that production may have run.
        parent = commit_of(head + "^")
        if parent is None:
            raise SystemExit("no base commit before %s to compare with (give --base)" % head[:12])
        return parent
    return mb


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--base", default="", help="the commit to compare with (default origin/main)")
    ap.add_argument("--head", default="", help="the commit to check (default: the working tree)")
    args = ap.parse_args(argv)
    head = None
    if args.head:
        head = commit_of(args.head)
        if head is None:
            raise SystemExit("unknown --head %s" % args.head)
    base = resolve_base(args.base, head)
    problems = check(files_at(base), files_at(head), links_at(head))
    print("check_migrations: %s against %s" % (head[:12] if head else "working tree", base[:12]))
    for p in problems:
        print("::error::" + p if os.environ.get("GITHUB_ACTIONS") else "  " + p)
    if problems:
        print("check_migrations: %d problem(s); see supabase/README.md, \"The migration rules\"" % len(problems))
        return 1
    print("check_migrations: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
