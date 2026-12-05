# Court Coordinator

Runs a casual badminton doubles group: who plays next, fair teams, live courts on every phone.
Rebuild of the Court Coordinator artifact as a standalone web app.

Works for any rotation sport: each group picks a format (badminton doubles, pickleball, tennis,
table tennis, padel, volleyball, futsal) and courts, line-ups, scores and the board follow it.

**Stack:** Supabase (Postgres, auth, realtime) · React + TypeScript (phase 2) · dbt + GitHub Actions (phase 3) · Power BI

## Phase 1: database (this folder)

```
supabase/migrations/   schema, access rules, functions (applied in order)
tests/                 access-rule tests for the business rules, run in CI on every push
scripts/               one-off import from the old artifact
docs/schema.md         design: tables, diagram, how each business rule is enforced
AGENTS.md              rules and conventions for AI coding agents (CLAUDE.md points to it)
```

### Run the tests locally

Needs Postgres 15+ and `psql`.

```
PGHOST=localhost PGUSER=postgres tests/run.sh
```

The tests build a scratch database, apply the migrations on a small Supabase stand-in, and check
each role: player, co-organizer, admin, admin with the tier code, and someone outside the group.

### Set up on Supabase

Step by step: [docs/SETUP.md](docs/SETUP.md). In short: `npx supabase link --project-ref <id>`,
then `npx supabase db push`.

### Import from the old app

1. Export the artifact's live state to `import-data/live_state.json` (and tiers to
   `import-data/skill.json` if wanted). `import-data/` is git-ignored: it holds names and tiers.
2. Generate and review the SQL:
   ```
   python3 scripts/import_artifact.py import-data/live_state.json \
     --owner-email you@example.com --group-name "Sunday Doubles" --group-slug sunday-doubles \
     --skill import-data/skill.json > import-data/import.sql
   ```
3. Read the `clean:` lines it prints: games under 3 or over 45 minutes, scores where the winner
   did not reach 11, and sessions outside 60-150 minutes are dropped, and the week-to-week
   balance is rebuilt from what is kept. `--no-clean` imports everything as it is.
4. Run `import-data/import.sql` once in the Supabase SQL editor. It refuses to run twice.

To start fresh without past play, add `--roster-only`: players, tiers, Flex and settings come
across; sessions, games, scores and the week-to-week balance don't.

### Notes

- Supabase grants new `public` tables to the API roles by default. Every new table needs
  `revoke` + row-level security like the ones in `20261203000200_security.sql`, and a test.
- Never add skill data (tiers, Flex, match style, win rates) to `public` or to `get_board`.
