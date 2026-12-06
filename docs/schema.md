# Database design

Postgres on Supabase. Three layers:

| Schema | Holds | Who reads it |
|---|---|---|
| `public` | Operational data: groups, staff, roster, sessions, games, queue state, balance | Staff of that group (row-level security). Players get none of it directly. |
| `private` | Tiers, Flex, match style, tier-code hash, unlocks, raw event log | Nobody through the API. Only the functions below and the pipeline's service role. |
| `analytics` (phase 3) | dbt models built from the event log and the tables | The Power BI report |

## Tables

```mermaid
erDiagram
  formats ||--o{ groups : "sport + format"
  formats ||--o{ sessions : "format used that day"
  groups ||--o{ group_members : "staff"
  groups ||--|| group_settings : ""
  groups ||--o{ players : "roster + guests"
  groups ||--o{ sessions : ""
  players ||--o| player_balance : "week-to-week carry"
  sessions ||--o{ session_players : "who came, queue state"
  players ||--o{ session_players : ""
  sessions ||--o{ games : ""
  games ||--|{ game_players : "players per side, from the format"
  games ||--o{ game_scores : "points per set and side"
  players ||--o{ game_players : ""
  players ||--o| player_skill : "PRIVATE tier + Flex"
  groups ||--|| group_style : "PRIVATE match style, tier-code hash"
  sessions ||--|| session_style : "PRIVATE match style"
  groups ||--o{ event_log : "PRIVATE append-only"
```

| Table | Grain | Notes |
|---|---|---|
| `formats` | one per sport format | players per side, venue word (court, table, field), sets, winning score, game-length limits. A new sport is a new row. |
| `groups` | one per group | `join_code` is the player link; no player accounts; `format_code` is the group's sport |
| `group_members` | staff member per group | `admin` or `co_organizer`; `can_unlock_skill` is separate from admin (BR-02) |
| `group_settings` | one per group | courts, hold time, scoring, default end time |
| `players` | one per person, guests too | guests have `guest_date`; `legacy_id` links to the old app |
| `player_balance` | one per roster player | sessions, games, carry credit (-3 to 3) |
| `sessions` | one per session | one live session per group at a time; keeps the format it was played in; live or planned rounds, automatic refill and the wait for the other court (`wait_minutes`) |
| `session_players` | player per session | Players today status, Leaves at, time present, time waited, games, carry bonus |
| `games` | one per game | court, start/end; one game per court at a time |
| `session_courts` | court per session | each court's own opening and closing time, optional label ("Court 5"), and a close-after-this-game flag |
| `planned_games` | game per round per court | planned rounds: who plays where in each round, its planned start, and whether it has started or is done |
| `game_scores` | set and side per game | points; one set for badminton, best of 3 or 5 for table tennis, sets for tennis |
| `game_players` | player per game | side 1/2 and slot; a swap closes a row with `left_at` and adds one |
| `private.player_skill` | one per player | tier A/B/C and Flex |
| `private.event_log` | one per change | append-only; the source for the pipeline |

## How the business rules are enforced

The old app enforced the rules in the page. Here the database enforces them, so a bug in the app cannot leak skill data.

| Rule | Enforcement |
|---|---|
| BR-01 Tiers never visible to players | Players have no table access. `get_board(join_code)` returns names, courts, queue, scores and the fairness table only. A test checks the board for skill keys. |
| BR-02 Admin alone shows no skill info | Skill functions check a live tier-code unlock, not the admin role. An admin without `can_unlock_skill` is refused even with the right code. |
| BR-03 Skill info only after the tier code | `unlock_skill` checks a bcrypt hash and opens skill access for up to 2 hours; `lock_skill` closes it. The code is never stored. |
| BR-04 Match style is internal | Stored only in `private`; read and set through tier-code functions. |
| BR-06 / BR-07 Roles | Admin-only functions for roster and settings; staff functions for sessions and courts. No direct table writes for anyone. |
| BR-07 limitation (co-organizer devices hold tiers) | **Removed.** The match engine (`fill_court`, `private.engine_pick`) runs in the database, so tiers never reach a co-organizer's phone. |
| BR-09 Fairness | Time present, waits, rest countdown, guests out of the balance, and the end-of-session carry formula are in the functions. |
| BR-11 Data | Event log is append-only (a trigger blocks edits and deletes). |

## Functions (the app's API)

| Function | Who | Does |
|---|---|---|
| `create_group`, `set_member` | signed-in user, owner | set up a group and staff |
| `update_settings`, `set_group_format`, `add_player`, `update_player` | admin | roster, settings, sport |
| `set_tier_code`, `unlock_skill`, `lock_skill` | admin with skill permission | the tier code |
| `get_skill`, `set_player_skill`, `get_match_style`, `set_match_style` | while unlocked | tiers, Flex, match style |
| `start_session`, `join_session`, `add_guest`, `set_player_status`, `end_session` | staff | running a session |
| `fill_open_courts`, `add_court`, `set_court`, `close_court`, `set_auto_fill` | staff | courts with their own times: fill every open court, add, move or rename a court, close it after the game or now, automatic refill on/off |
| `undo_finish`, `swap_player` | staff | undo the latest Game finished (15 min); swap a player mid-game (next in line comes on, no credit for the partial game) |
| `list_members`, `set_member`, `set_group_archived` | staff / owner | who runs the group; the owner adds or removes people by email and archives groups |
| `set_plan_mode`, `start_round`, `replan`, `plan_more` | staff | planned rounds: switch between live and rounds, start the next round on every open court, re-plan, add rounds; automatic top-up keeps two rounds ahead |
| `get_plan_strength` | tier code | team strength per planned game |
| `fill_court` | staff | the match engine: picks the players and sides for a court and starts the game; returns only the game id |
| `start_game`, `finish_game`, `void_game` | staff | games on court |
| `set_wait`, `court_waits` | staff | wait for the other court (0, 5, 10 or 15 min) so courts refill together; which courts are waiting and until when |
| `get_stats` | anyone with the link | stats from ended sessions: sessions, games, attendance, waits, partners (no win/loss) |
| `get_skill_stats` | tier code | win/loss, win %, partnerships, match style per session |
| `export_games`, `export_attendance` | admin | rows for the CSV downloads (no skill columns) |
| `get_board` | anyone with the link | the player view (includes which courts are waiting) |

## Other sports

Formats included: badminton doubles and singles, pickleball doubles and singles, tennis doubles and
singles, table tennis singles and doubles, padel, volleyball 6s, futsal 5-a-side. Court counts, line-up
size, score checks and the player board follow the format. The match engine (phase 2) is tuned for
badminton doubles first; other formats need their own engine settings and a simulation before use.

## Match engine

`private.engine_pick` applies the v01.7 rules in the database. Who goes on: the first six in the
queue (fewest games after carry-over and leveling, then longest wait); every four of them is scored
for queue position, skipping someone with fewer games, players from the same last game, and level
spread. How they split: all three splits are scored for even teams, repeat partners, C partners
shared between the A and B groups (Flex first, up to half their games) and repeat opponents.
Late joiners, guests and players back from Break/Out start level with the fewest games among those
waiting (`games_offset`). `tests/match_engine_test.sql` simulates a 26-game session and checks the targets.

Still to add: swap a player mid-game, and undo.
