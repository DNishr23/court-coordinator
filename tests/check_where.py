#!/usr/bin/env python3
"""Flag UPDATE and DELETE statements without a WHERE clause in the migrations.

Supabase rejects them ("DELETE requires a WHERE clause"), even inside functions the app
calls, but plain Postgres (used by the other tests) allows them. This check closes that gap.

Exit code 1 lists each offending statement with its file and line.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent / "supabase" / "migrations"

# Statements in migrations that were already pushed and later replaced. Pushed migrations
# are never edited, so they are listed here with the migration that superseded them.
ALLOWED = {
    ("20261203000300_functions.sql", "delete from pg_temp.session_share"): "replaced by 20261205000400_end_session_fix.sql",
}

STATEMENT = re.compile(
    r"(?<![\w.])(?:"
    r"delete\s+from\s+[\w.]+"                                   # delete from x
    r"|(?<!do\s)(?<!for\s)update\s+[\w.]+(?:\s+(?:as\s+)?\w+)?\s+set\b"  # update x [alias] set (not "do update", "for update")
    r")",
    re.IGNORECASE,
)


def strip_comments(sql):
    return re.sub(r"--[^\n]*", lambda m: " " * len(m.group()), sql)


def problems():
    found = []
    for path in sorted(ROOT.glob("*.sql")):
        text = strip_comments(path.read_text())
        for m in STATEMENT.finditer(text):
            end = text.find(";", m.end())
            body = text[m.start(): end if end != -1 else len(text)]
            if re.search(r"\bwhere\b", body, re.IGNORECASE):
                continue
            head = " ".join(body.split())[:60]
            key = (path.name, " ".join(m.group().lower().split()))
            if key in ALLOWED:
                continue
            line = text.count("\n", 0, m.start()) + 1
            found.append(f"{path.name}:{line}: {head}")
    return found


if __name__ == "__main__":
    bad = problems()
    if bad:
        print("UPDATE/DELETE without WHERE (Supabase rejects these):")
        print("\n".join("  " + b for b in bad))
        sys.exit(1)
    print("WHERE-clause check passed")
