#!/usr/bin/env python3
"""Turn a Court Coordinator artifact export into SQL for the new database.

Input:  the artifact's live/state document as JSON (fields may be JSON-encoded strings,
        as the artifact stores them), and optionally a skill file kept off GitHub:
        {"tiers": {"1": "A", ...}, "flex": {"9": 1, ...}}
Output: one SQL script, run once as the database owner (Supabase SQL editor or psql)
        after the owner has signed in to the new app.

    python3 scripts/import_artifact.py live_state.json --owner-email you@example.com \
        --group-name "Sunday Doubles" --group-slug sunday-doubles [--skill skill.json] > import.sql

What is imported:
  * players (roster, active flag, old ids kept as legacy_id)
  * week-to-week balance (sessions, games, carry credit)
  * every session in the stats history, plus the session in the live state if it has games
  * every finished game in those sessions, with scores where recorded
  * older scored results that belong to no remaining session, grouped by day
  * settings, match style and (if given) tiers and Flex
Games still on court in the export are skipped: they never finished.
The script refuses to run against a group slug that already has players.

--roster-only imports players, tiers, Flex and settings and nothing from past play:
no sessions, games or scores, and every week-to-week balance starts at zero.

Cleaning (on by default; --no-clean turns it off). A report goes to stderr.
  * games shorter than 3 minutes are wrong starts: dropped
  * games longer than 45 minutes were left running: dropped
  * a score counts only if the winner reached 11 (games go to 15 or 21)
  * sessions must last 60 to 150 minutes from first game to last: others are dropped
  * the old week-to-week balance is rebuilt from the sessions kept, with the same
    formula the app uses, so test sessions stop affecting who goes on first
"""
import argparse
import datetime as dt
import json
import sys


def decode(value):
    """Artifact fields are stored as JSON strings; accept both forms."""
    if isinstance(value, str):
        try:
            return json.loads(value)
        except json.JSONDecodeError:
            return value
    return value


def q(text):
    return "'" + str(text).replace("'", "''") + "'"


def ts(ms):
    return f"to_timestamp({int(ms)} / 1000.0)"


def min_to_ms(minutes):
    return int(minutes) * 60_000


def session_from_live(live, at_ms):
    """The live state's own session: log rows are [start_min, dur_min, court, a1, a2, b1, b2, sa, sb]."""
    if not live or not live.get("log"):
        return None
    started = int(live["started"])
    last_end = max(started + min_to_ms(r[0] + r[1]) for r in live["log"])
    present = {}
    for pid in set(live.get("games", {})) | set(live.get("since", {})):
        ms = int((live.get("pres") or {}).get(pid, 0))
        since = (live.get("since") or {}).get(pid)
        if since is not None:
            ms += max(0, last_end - int(since))
        present[pid] = ms
    return {
        "started": started,
        "ended": max(last_end, min(int(at_ms or last_end), last_end)),
        "planned_end": live.get("endAt"),
        "courts": len(live.get("courts") or []) or 1,
        "mode": live.get("mode", "bal"),
        "games": live.get("games", {}),
        "waited": live.get("waited", {}),
        "present": present,
        "bonus": live.get("bonus", {}),
        "log": live["log"],
        "source": "live",
    }


def session_from_history(h):
    """A stats-history entry: d start, e end, n courts, g games, w waited min, pm present min, x log, m mode."""
    return {
        "started": int(h["d"]),
        "ended": int(h["e"]),
        "planned_end": None,
        "courts": int(h.get("n") or 1),
        "mode": h.get("m", "bal"),
        "games": h.get("g", {}),
        "waited": {k: v * 60_000 for k, v in (h.get("w") or {}).items()},
        "present": {k: v * 60_000 for k, v in (h.get("pm") or {}).items()},
        "bonus": {},
        "log": h.get("x") or [],
        "source": "history",
    }


def sessions_from_orphan_results(results, covered):
    """Scored games from sessions no longer in history: one session per calendar day."""
    by_day = {}
    for r in results:
        t = int(r["t"])
        if any(s <= t <= e for s, e in covered):
            continue
        day = dt.datetime.fromtimestamp(t / 1000, dt.timezone.utc).date()
        by_day.setdefault(day, []).append(r)
    sessions = []
    for day, rows in sorted(by_day.items()):
        rows.sort(key=lambda r: r["t"])
        first = int(rows[0]["t"])
        log = []
        for r in rows:
            start_min = (int(r["t"]) - first) // 60_000
            log.append([start_min, 0, int(r.get("c") or 0), r["a"][0], r["a"][1], r["b"][0], r["b"][1],
                        r.get("sa"), r.get("sb")])
        sessions.append({
            "started": first, "ended": int(rows[-1]["t"]), "planned_end": None, "courts": 2, "mode": "bal",
            "games": {}, "waited": {}, "present": {}, "bonus": {}, "log": log, "source": "results",
        })
    return sessions


# Limits for badminton doubles, matching its row in public.formats.
MIN_GAME, MAX_GAME = 3, 45            # minutes
MIN_SESSION, MAX_SESSION = 60, 150     # minutes
MIN_WINNING_SCORE = 11


def fmt(ms):
    return dt.datetime.fromtimestamp(ms / 1000, dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def clean(sessions, report):
    """Drop wrong-start games, unreasonable scores and sessions outside 1 to 2.5 hours."""
    kept = []
    for s in sessions:
        log = []
        for row in s["log"]:
            row = list(row) + [None] * (9 - len(row))
            start_min, dur_min = row[0], row[1]
            if s["source"] != "results" and not (MIN_GAME <= dur_min <= MAX_GAME):
                report.append(f"game dropped: {fmt(s['started'] + min_to_ms(start_min))}, "
                              f"{dur_min} min on court {row[2] + 1}")
                continue
            sa, sb = row[7], row[8]
            if sa is not None and sb is not None and max(sa, sb) < MIN_WINNING_SCORE:
                report.append(f"score dropped: {sa}-{sb} at {fmt(s['started'] + min_to_ms(start_min))}")
                row[7] = row[8] = None
            log.append(row)
        first = min((r[0] for r in log), default=0)
        last = max((r[0] + max(r[1], 0) for r in log), default=0)
        length = last - first
        if not log or not (MIN_SESSION <= length <= MAX_SESSION):
            report.append(f"session dropped: {fmt(s['started'])} ({s['source']}), {len(log)} games over "
                          f"{length} min; sessions run {MIN_SESSION}-{MAX_SESSION} min")
            continue
        # Games played follow the games kept.
        games = {}
        for r in log:
            for p in r[3:7]:
                games[str(p)] = games.get(str(p), 0) + 1
        s = dict(s, log=log, games=games)
        kept.append(s)
    return kept


def rebuild_balance(sessions, guests):
    """Week-to-week balance from scratch, as the app computes it at the end of each session."""
    ledger = {}
    for s in sessions:
        ids = [p for p in s["games"] if s["games"][p] > 0 and p not in guests]
        total = sum(s["games"][p] for p in ids)
        if not total:
            continue
        present = {p: s["present"].get(p, 0) for p in ids}
        total_present = sum(present.values())
        for p in ids:
            fair = total * present[p] / total_present if total_present else total / len(ids)
            g = ledger.setdefault(p, {"sessions": 0, "games": 0, "credit": 0.0})
            g["credit"] = round(max(-3, min(3, g["credit"] + fair - s["games"][p])), 1)
            g["sessions"] += 1
            g["games"] += s["games"][p]
    return ledger


def build_sql(state, owner_email, group_name, group_slug, skill, do_clean=True, report=None, roster_only=False):
    players = decode(state.get("players")) or []
    ledger = decode(state.get("ledger")) or {}
    results = decode(state.get("results")) or []
    history = decode(state.get("history")) or []
    live = decode(state.get("live"))
    courts = int(decode(state.get("courts")) or 2)
    hold_max = int(decode(state.get("holdMax")) or 999)
    scoring = bool(decode(state.get("scoring")))
    last_end = decode(state.get("lastEnd")) or None
    mode = (live or {}).get("mode", "bal")

    sessions = [session_from_history(h) for h in history]
    live_session = session_from_live(live, state.get("at"))
    if live_session and not any(s["started"] == live_session["started"] for s in sessions):
        sessions.append(live_session)
    covered = [(s["started"], s["ended"]) for s in sessions]
    sessions += sessions_from_orphan_results(results, covered)
    sessions.sort(key=lambda s: s["started"])
    report = report if report is not None else []
    if roster_only:
        # Fresh start: roster, tiers, Flex and settings only. No sessions, games or scores,
        # and every balance starts at zero, because the balance comes from past play.
        report.append(f"roster only: skipped {len(sessions)} session(s) and "
                      f"{sum(len(x['log']) for x in sessions)} game(s); balance starts at zero")
        sessions = []
        ledger = {}
    elif do_clean:
        sessions = clean(sessions, report)
        guests = {str(p["id"]) for p in players if p.get("guest")}
        old = ledger
        ledger = rebuild_balance(sessions, guests)
        report.append(f"balance rebuilt from {len(sessions)} session(s); old balance covered "
                      f"{max((v.get('sessions', 0) for v in old.values()), default=0)} sessions")

    # Scores recorded in `results` fill in log rows that have none.
    score_at = {}
    for r in results:
        score_at[(tuple(r["a"]), tuple(r["b"]))] = score_at.get((tuple(r["a"]), tuple(r["b"])), []) + [r]

    out = []
    w = out.append
    w("-- Court Coordinator: import from the artifact")
    w(f"-- Generated {dt.datetime.now(dt.timezone.utc):%Y-%m-%d %H:%M} UTC. Run once, as the database owner.")
    w("begin;")
    w("do $import$")
    w("declare")
    w("  v_owner uuid; v_group uuid; v_session bigint; v_game bigint;")
    w("begin")
    w(f"  select id into v_owner from auth.users where lower(email) = lower({q(owner_email)});")
    w("  if v_owner is null then raise exception 'Sign in to the new app once before importing.'; end if;")
    w(f"  if exists (select 1 from public.groups g join public.players p on p.group_id = g.id where g.slug = {q(group_slug)}) then")
    w("    raise exception 'This group already has players; import is for an empty group.';")
    w("  end if;")
    w(f"  insert into public.groups (name, slug, owner_id, format_code) values "
      f"({q(group_name)}, {q(group_slug)}, v_owner, 'badminton-doubles')")
    w("    on conflict (slug) do update set name = excluded.name returning id into v_group;")
    end_time = f"{q(last_end)}::time" if last_end else "null"
    w(f"  insert into public.group_settings (group_id, courts, hold_max_minutes, scoring_enabled, default_end_time)")
    w(f"    values (v_group, {courts}, {min(hold_max, 999)}, {str(scoring).lower()}, {end_time})")
    w("    on conflict (group_id) do update set courts = excluded.courts, hold_max_minutes = excluded.hold_max_minutes,")
    w("      scoring_enabled = excluded.scoring_enabled, default_end_time = excluded.default_end_time;")
    w(f"  insert into private.group_style (group_id, default_mode) values (v_group, {q(mode)})")
    w("    on conflict (group_id) do update set default_mode = excluded.default_mode;")
    w("  insert into public.group_members (group_id, user_id, role, can_unlock_skill)")
    w("    values (v_group, v_owner, 'admin', true) on conflict do nothing;")
    w("")
    w("  -- Players and balance")
    for p in players:
        if p.get("guest"):
            continue
        w(f"  insert into public.players (group_id, name, active, legacy_id) values "
          f"(v_group, {q(p['name'])}, {str(bool(p.get('active', True))).lower()}, {int(p['id'])});")
    for pid, g in ledger.items():
        w(f"  insert into public.player_balance (player_id, sessions, games, credit) "
          f"select id, {int(g.get('sessions', 0))}, {int(g.get('games', 0))}, {float(g.get('credit', 0))} "
          f"from public.players where group_id = v_group and legacy_id = {int(pid)};")
    w("  insert into public.player_balance (player_id) select id from public.players")
    w("    where group_id = v_group on conflict do nothing;")

    if skill:
        tiers, flex = skill.get("tiers", {}), skill.get("flex", {})
        w("")
        w("  -- Tiers and Flex (private)")
        for pid, tier in tiers.items():
            w(f"  insert into private.player_skill (player_id, tier, flex) select id, {q(tier)}, "
              f"{str(bool(flex.get(pid))).lower()} from public.players where group_id = v_group and legacy_id = {int(pid)};")

    def pid_sql(legacy):
        return f"(select id from public.players where group_id = v_group and legacy_id = {int(legacy)})"

    for s in sessions:
        started = s["started"]
        w("")
        w(f"  -- Session {dt.datetime.fromtimestamp(started / 1000, dt.timezone.utc):%Y-%m-%d %H:%M} UTC "
          f"({s['source']}, {len(s['log'])} games)")
        planned = ts(s["planned_end"]) if s.get("planned_end") else "null"
        w(f"  insert into public.sessions (group_id, format_code, status, court_count, started_at, planned_end_at, ended_at) "
          f"values (v_group, 'badminton-doubles', 'ended', {max(1, min(12, s['courts']))}, {ts(started)}, {planned}, "
          f"{ts(s['ended'])}) "
          f"returning id into v_session;")
        w(f"  insert into private.session_style (session_id, mode) values (v_session, {q(s['mode'])});")
        ids = set(s["games"]) | set(s["present"])
        for row in s["log"]:
            ids |= {str(x) for x in row[3:7]}
        for legacy in sorted(ids, key=int):
            w(f"  insert into public.session_players (session_id, player_id, status, joined_at, present_ms, waited_ms, "
              f"games_played, carry_bonus) select v_session, id, 'play', {ts(started)}, "
              f"{int(s['present'].get(legacy, 0))}, {int(s['waited'].get(legacy, 0))}, "
              f"{int(s['games'].get(legacy, 0))}, {int(s['bonus'].get(legacy, 0))} "
              f"from public.players where group_id = v_group and legacy_id = {int(legacy)};")
        if s["source"] == "results":
            w("  update public.session_players sp set games_played = x.n from (")
            w("    select gp_player, count(*) n from (values " + ", ".join(
                f"({int(p)})" for row in s["log"] for p in row[3:7]) + ") v(gp_legacy)")
            w(f"    cross join lateral (select id gp_player from public.players where group_id = v_group "
              f"and legacy_id = v.gp_legacy) m group by gp_player) x")
            w("    where sp.session_id = v_session and sp.player_id = x.gp_player;")
        for seq, row in enumerate(sorted(s["log"], key=lambda r: (r[0], r[2])), start=1):
            start_min, dur_min, court, a1, a2, b1, b2 = row[:7]
            sa, sb = (row[7], row[8]) if len(row) > 8 else (None, None)
            if sa is None:
                for r in score_at.get(((a1, a2), (b1, b2)), []):
                    if started <= r["t"] <= s["ended"] + 60_000:
                        sa, sb = r["sa"], r["sb"]
            g_start = started + min_to_ms(start_min)
            g_end = g_start + min_to_ms(max(dur_min, 0))
            w(f"  insert into public.games (session_id, seq, court_no, status, started_at, ended_at) "
              f"values (v_session, {seq}, {int(court) + 1}, 'finished', {ts(g_start)}, {ts(g_end)}) "
              f"returning id into v_game;")
            w(f"  insert into public.game_players (game_id, player_id, side, slot, joined_at) values "
              f"(v_game, {pid_sql(a1)}, 1, 1, {ts(g_start)}), (v_game, {pid_sql(a2)}, 1, 2, {ts(g_start)}), "
              f"(v_game, {pid_sql(b1)}, 2, 1, {ts(g_start)}), (v_game, {pid_sql(b2)}, 2, 2, {ts(g_start)});")
            if sa is not None and sb is not None:
                w(f"  insert into public.game_scores (game_id, set_no, side, points) values "
                  f"(v_game, 1, 1, {int(sa)}), (v_game, 1, 2, {int(sb)});")
        w(f"  insert into private.event_log (group_id, session_id, event_type, occurred_at, actor_id, payload) values "
          f"(v_group, v_session, 'legacy_import', {ts(started)}, v_owner, "
          f"jsonb_build_object('source', {q(s['source'])}, 'games', {len(s['log'])}));")

    w("end")
    w("$import$;")
    w("commit;")
    return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("state", help="live/state document as JSON")
    ap.add_argument("--owner-email", required=True)
    ap.add_argument("--group-name", required=True)
    ap.add_argument("--group-slug", required=True)
    ap.add_argument("--skill", help="tiers and Flex JSON (keep this file off GitHub)")
    ap.add_argument("--no-clean", action="store_true", help="import everything as it is")
    ap.add_argument("--roster-only", action="store_true",
                    help="players, tiers, Flex and settings only: no past sessions, games or balance")
    args = ap.parse_args()
    with open(args.state) as f:
        state = json.load(f)
    skill = None
    if args.skill:
        with open(args.skill) as f:
            skill = json.load(f)
    report = []
    sys.stdout.write(build_sql(state, args.owner_email, args.group_name, args.group_slug, skill,
                               do_clean=not args.no_clean, report=report,
                               roster_only=args.roster_only))
    for line in report:
        print("clean: " + line, file=sys.stderr)


if __name__ == "__main__":
    main()
