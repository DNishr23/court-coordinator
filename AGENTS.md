# AGENTS.md

Instructions for AI coding agents working in this repository. People: see README.md.

## Project

Court Coordinator runs casual rotation sports groups (badminton doubles first): who plays next,
fair teams, live courts on every phone. Owner: Nishanth. It replaces a single-page artifact
(v01.7) with Supabase (Postgres, auth, realtime), a React + TypeScript web app (phase 2),
and a dbt analytics pipeline (phase 3).

```
supabase/migrations/   schema, access rules, functions (applied in filename order)
tests/                 access-rule tests; run.sh builds a scratch DB and runs them
scripts/               one-off import from the old artifact
docs/schema.md         tables, diagram, how each business rule is enforced
docs/SETUP.md          step-by-step setup for the owner
```

## Commands

```
PGHOST=localhost PGUSER=postgres tests/run.sh     # must end with ALL ACCESS-RULE TESTS PASSED
npx supabase db push                              # apply new migrations to the linked project
python3 scripts/import_artifact.py --help         # import from the old app
```

Run the tests after every database change. CI runs them on every push.

## Business rules (non-negotiable)

The group stays friendly because nobody sees skill labels. Every change must keep these:

1. **Skill information is never visible to players.** Skill information = tiers (A/B/C), the
   Flex group, team strength, ratings, tier suggestions, match style (Balanced/Competitive),
   win/loss and win rates, partnership win rates, and anything that lets someone work these out
   (an ordering, colour, label or export column). This covers Copy to chat, CSV exports and the
   3D view too: in 3D, shirt colour marks the side of the net only.
2. **Admin access alone shows no skill information.** Skill data needs the separate tier code
   (`unlock_skill`), which expires. Never make the admin role imply skill access.
3. **Players never log in and never read tables.** They get `get_board(join_code)` and
   `get_stats(join_code)` only (operational data, no win/loss).
   Never add skill data, Players today controls, swaps or guests management to the board.
4. **Co-organizers run courts, not the roster.** No roster, settings, tier or code changes.
5. **Fairness:** fewest games first, then longest wait; no repeat foursomes; rest, break and
   leaving rules; no queue priority for leaving early or returning from Break/Out; guests are
   excluded from week-to-week balance. See BR-09 in the business-rules document.
6. **Entry points stay discreet** in the UI: a gear icon for admin, a faint unlabeled icon for
   tier access. No "Admin" or "Tiers" labels.
7. **Live data is never lost.** Never write a migration or script that deletes or rewrites
   sessions, games, players or the event log.

The full rules (BR-01 to BR-13, visibility matrix, release checklist) are in the project's
`court-coordinator-business-rules.md`. When a change touches anything a person sees, check it
against the visibility matrix.

## Database conventions

- **Never edit a migration that has been pushed.** Add a new file:
  `supabase/migrations/<yyyymmddhhmmss>_<what>.sql`.
- **Skill data and secrets live in the `private` schema** (`player_skill`, `group_style`,
  `session_style`, `skill_unlocks`, `event_log`). `private` is never exposed through the API.
- **Every new `public` table** needs, in the same migration: `revoke all ... from anon, authenticated`,
  `grant select` to `authenticated` only if staff should read it, `enable row level security`,
  a `staff_read` policy scoped to the group, and a test in `tests/access_rules_test.sql`.
  Supabase grants new public tables to the API roles by default, so skipping this leaks data.
- **No direct table writes from clients.** Every change goes through a `public` function that:
  is `security definer` with `set search_path = ''`, fully qualifies every name, checks the
  caller's role with the `private.is_*` / `has_skill_access` helpers, and calls
  `private.log_event(...)` in the same transaction.
- **New functions:** after creating them, re-run the `revoke`/`grant` block at the end of
  `20261203000300_functions.sql` in the new migration (functions are executable by everyone
  by default). Only `get_board` is granted to `anon`.
- **Every UPDATE and DELETE needs a WHERE clause**, even on scratch tables. Supabase rejects
  them otherwise ("DELETE requires a WHERE clause"), including inside functions the app calls.
  `tests/check_where.py` checks for this on every test run and in GitHub Actions.
- **The event log is append-only.** Never update or delete rows; add a new event type to its
  check constraint instead.
- **Sports are data, not code.** Sport-specific values (players per side, sets, scores, game
  length, venue word) belong in `public.formats`. Don't hard-code "4 players" or "court".
- Use the group's timezone for anything shown by date; store `timestamptz`.

## Data and privacy

- Never commit real data: `import-data/`, `skill.json`, `import.sql` and `.env` are git-ignored.
  Tests and seeds use made-up names only.
- Never commit the database password, the `service_role` key or access tokens.
- Player names are personal data. Don't send them to third-party services.

## Code style

- SQL: lowercase keywords, snake_case, one comment per table or function saying why it exists.
- Python: standard library only for scripts; run with `python3 -I`.
- User-facing text: plain, short and neutral. Never wording that hints at skill
  ("evened out the teams", "strong pair").

## Before you finish a change

- [ ] `tests/run.sh` passes, with new tests for any new table, function or rule.
- [ ] No skill information reachable by a player or by admin without the tier code.
- [ ] `docs/schema.md` updated if tables or functions changed.
- [ ] No real names, tiers or secrets in the diff.
