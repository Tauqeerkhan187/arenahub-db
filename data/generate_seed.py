#!/usr/bin/env python3
"""
ArenaHub seed-data generator (D3).

Writes sql/seed.sql: realistic, reproducible data for the arenahub schema.
  python3 data/generate_seed.py            # writes sql/seed.sql
Then load it AFTER schema.sql:
  psql -d arenahub -v ON_ERROR_STOP=1 -f sql/seed.sql

What it simulates (fixed random seed, so every run gives identical data):
  * 20 countries, 5 games, 40 organisers
  * 64 teams per game (320 teams), each with a captain + starters + 1 substitute
  * ~2,100 players, incl. free agents who join teams later
  * player transfers over 2025-2026 (swaps between teams, free agents replacing players),
    so some players switch teams 3+ times (Q4)
  * 300 single-elimination tournaments (8/16/32/64 teams) from Jan 2025 to Dec 2026;
    the current date is 2026-12-14: one tournament is in progress, one is open for registration
  * matches decided by team strength; ~3% forfeits; durations per game (Q7);
    ~20% of tournaments run over schedule (Q8)
  * lineups (match_players), both captains' result submissions (a few disagree),
    team_records (wins/losses), prize payouts for the top 4, split between players in cents
"""
import math
import random
from datetime import datetime, timedelta, timezone
from pathlib import Path

random.seed(187)
UTC = timezone.utc
NOW = datetime(2026, 12, 14, 12, 0, tzinfo=UTC)          # "today" for the platform
OUT = Path(__file__).resolve().parent.parent / "sql" / "seed.sql"

# ---------------------------------------------------------------- reference data
COUNTRIES = [
    ("TH", "Thailand", 14), ("SG", "Singapore", 5), ("MY", "Malaysia", 6), ("ID", "Indonesia", 9),
    ("VN", "Vietnam", 7), ("PH", "Philippines", 8), ("JP", "Japan", 6), ("KR", "South Korea", 9),
    ("CN", "China", 8), ("IN", "India", 6), ("AE", "United Arab Emirates", 3), ("SA", "Saudi Arabia", 4),
    ("US", "United States", 9), ("BR", "Brazil", 7), ("DE", "Germany", 5), ("ES", "Spain", 4),
    ("FR", "France", 5), ("GB", "United Kingdom", 5), ("SE", "Sweden", 4), ("DK", "Denmark", 3),
]
COUNTRY_CODES = [c[0] for c in COUNTRIES]
COUNTRY_WEIGHTS = [c[2] for c in COUNTRIES]

# name, players per team, maps to win a normal match (best of 3 -> 2), minutes per series (mean, sd)
GAMES = [
    ("Valorant",          5, 2, 105, 20),
    ("Counter-Strike 2",  5, 2, 125, 25),
    ("League of Legends", 5, 2,  85, 15),
    ("Dota 2",            5, 2, 115, 25),
    ("Rocket League",     3, 3,  40,  8),   # best of 5
]

SYL = ["ka", "zen", "ro", "mi", "tor", "vex", "lu", "nox", "ra", "shi", "pha", "dex", "ky", "jin",
       "mor", "sa", "vi", "qua", "tek", "zo", "bel", "fyr", "ion", "gar", "hex", "ul", "sky", "wa"]
FIRST = ["Arun", "Somchai", "Wei", "Jun", "Hiro", "Min", "Ravi", "Omar", "Lucas", "Mateo", "Erik",
         "Lars", "Noah", "Liam", "Ana", "Mai", "Linh", "Siti", "Putri", "Daniel", "Kenji", "Yuna",
         "Priya", "Ahmed", "Felix", "Hugo", "Leo", "Nina", "Sara", "Tan", "Budi", "Rizal", "Mark"]
LAST = ["Srisuk", "Tan", "Lim", "Nguyen", "Santos", "Kim", "Park", "Sato", "Chen", "Wang", "Sharma",
        "Khan", "Silva", "Costa", "Muller", "Garcia", "Martin", "Smith", "Larsen", "Berg", "Wong",
        "Reyes", "Putra", "Haddad", "Ito", "Lee", "Rossi", "Novak", "Dubois", "Jensen", "Chua"]
TEAM_WORDS = ["Phoenix", "Titans", "Vipers", "Ronin", "Spectre", "Nova", "Raptors", "Kraken",
              "Falcons", "Wolves", "Dragons", "Sentinels", "Eclipse", "Valkyrie", "Hydra", "Comets",
              "Monarchs", "Outlaws", "Rangers", "Shoguns", "Tempest", "Vortex", "Zenith", "Apex",
              "Blitz", "Cyclone", "Dynasty", "Ember", "Frostbite", "Gladiators", "Havoc", "Inferno"]
TEAM_PREFIX = ["Team", "Bangkok", "Seoul", "Saigon", "Manila", "Jakarta", "Tokyo", "Nordic",
               "Iberia", "Rio", "Dubai", "Lion City", "Royal", "Neon", "Black", "Crimson",
               "Golden", "Silent", "Iron", "Storm"]


def ts(d: datetime) -> str:
    return d.strftime("%Y-%m-%d %H:%M:%S+00")


def q(v):
    """SQL literal."""
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(v)
    if isinstance(v, datetime):
        return "'" + ts(v) + "'"
    return "'" + str(v).replace("'", "''") + "'"


rows = {}   # table -> (columns, list of tuples)


def add(table, cols, values):
    rows.setdefault(table, (cols, []))[1].append(values)


# ---------------------------------------------------------------- games, countries, organisers
for code, name, _ in COUNTRIES:
    add("countries", ("country_code", "name"), (code, name))
for gid, (gname, ppt, *_rest) in enumerate(GAMES, start=1):
    add("games", ("game_id", "name", "players_per_team"), (gid, gname, ppt))

ORG_NAMES = ["Arena", "Clash", "Rift", "Pulse", "Summit", "Siege", "Grid", "Nexus", "Forge", "Orbit"]
organisers = []
for oid in range(1, 41):
    name = f"{random.choice(ORG_NAMES)} {random.choice(['Esports', 'Gaming', 'League', 'Events', 'Series'])} {oid}"
    cc = random.choices(COUNTRY_CODES, COUNTRY_WEIGHTS)[0]
    organisers.append((oid, cc))
    add("organisers", ("organiser_id", "name", "email", "country_code"),
        (oid, name, f"contact{oid}@organiser{oid}.example", cc))

# ---------------------------------------------------------------- players
players = {}          # player_id -> dict(country, created)
used_handles = set()


def new_player(created: datetime) -> int:
    pid = len(players) + 1
    while True:
        h = "".join(random.choice(SYL) for _ in range(random.randint(2, 3))).capitalize()
        if random.random() < 0.4:
            h += str(random.randint(1, 99))
        if h.lower() not in used_handles:
            used_handles.add(h.lower())
            break
    cc = random.choices(COUNTRY_CODES, COUNTRY_WEIGHTS)[0]
    players[pid] = {"handle": h, "country": cc, "created": created}
    add("players", ("player_id", "handle", "real_name", "country_code", "created_at"),
        (pid, h, f"{random.choice(FIRST)} {random.choice(LAST)}", cc, created))
    return pid


# ---------------------------------------------------------------- teams and memberships
ROSTER_START = datetime(2024, 12, 1, tzinfo=UTC)
teams = {}            # team_id -> dict(game, strength)
members = {}          # team_id -> list of [player_id, joined, left, is_captain]
team_names = set()

for gid, (gname, ppt, *_r) in enumerate(GAMES, start=1):
    for _ in range(64):
        tid = len(teams) + 1
        while True:
            name = f"{random.choice(TEAM_PREFIX)} {random.choice(TEAM_WORDS)}"
            if (gid, name) not in team_names:
                team_names.add((gid, name))
                break
        tag = (name.split()[0][:2] + name.split()[-1][:2]).upper()
        created = ROSTER_START - timedelta(days=random.randint(10, 400))
        teams[tid] = {"game": gid, "strength": random.lognormvariate(0, 0.45)}
        add("teams", ("team_id", "game_id", "name", "tag", "created_at"), (tid, gid, name, tag, created))
        roster = []
        for i in range(ppt + 1):                       # starters + 1 substitute
            pid = new_player(created - timedelta(days=random.randint(0, 300)))
            roster.append([pid, ROSTER_START, None, i == 0])   # first player is the captain
        members[tid] = roster

free_agents = [new_player(datetime(2024, 6, 1, tzinfo=UTC) + timedelta(days=random.randint(0, 500)))
               for _ in range(300)]


def active(tid, when):
    return [m for m in members[tid] if m[1] <= when and (m[2] is None or m[2] > when)]


# Transfers between 2025-01 and 2026-11: swaps between two teams of the same game, and
# free agents replacing a player. Captains never move, so each team always has one captain.
teams_by_game = {g: [t for t in teams if teams[t]["game"] == g] for g in range(1, 6)}
transfer_day = datetime(2025, 1, 15, tzinfo=UTC)
while transfer_day < datetime(2026, 11, 20, tzinfo=UTC):
    # process the day's transfers in time order, so a later move never rewrites an earlier one
    for when in sorted(transfer_day + timedelta(hours=random.randint(0, 23))
                       for _ in range(random.randint(4, 9))):
        g = random.randint(1, 5)
        if random.random() < 0.7:                              # swap two non-captains
            a, b = random.sample(teams_by_game[g], 2)
            ma = [m for m in active(a, when) if not m[3]]
            mb = [m for m in active(b, when) if not m[3]]
            if not ma or not mb:
                continue
            x, y = random.choice(ma), random.choice(mb)
            if x[1] >= when or y[1] >= when:
                continue
            x[2], y[2] = when, when
            members[b].append([x[0], when, None, False])
            members[a].append([y[0], when, None, False])
        else:                                                  # free agent replaces a player
            a = random.choice(teams_by_game[g])
            ma = [m for m in active(a, when) if not m[3]]
            fa = [p for p in free_agents if players[p]["created"] < when]
            if not ma or not fa:
                continue
            x = random.choice(ma)
            if x[1] >= when:
                continue
            newp = random.choice(fa)
            free_agents.remove(newp)
            x[2] = when
            members[a].append([newp, when, None, False])
            free_agents.append(x[0])                           # the replaced player becomes a free agent
    transfer_day += timedelta(days=random.randint(5, 9))

mid = 0
for tid, lst in members.items():
    for pid, joined, left, cap in lst:
        mid += 1
        add("team_memberships", ("membership_id", "team_id", "player_id", "joined_at", "left_at", "is_captain"),
            (mid, tid, pid, joined, left, cap))


def captain(tid):
    return next(m[0] for m in members[tid] if m[3])


# ---------------------------------------------------------------- tournaments, brackets, results
records = {t: [0, 0] for t in teams}      # team -> [wins, losses]
tournament_id = 0
match_id = 0
submission_id = 0
payout_id = 0
SIZES = [8, 16, 32, 64]
SIZE_W = [20, 40, 30, 10]
POOL = {8: (500, 2000), 16: (2000, 10000), 32: (10000, 50000), 64: (50000, 200000)}
DAYS = {8: 1, 16: 1, 32: 2, 64: 3}


def series_score(win_target):
    return win_target, random.randint(0, win_target - 1)


def play(t_a, t_b):
    """Return (winner, loser) based on strength."""
    sa, sb = teams[t_a]["strength"], teams[t_b]["strength"]
    return (t_a, t_b) if random.random() < sa / (sa + sb) else (t_b, t_a)


def lineup(tid, when, ppt):
    act = active(tid, when)
    starters = random.sample(act, ppt) if len(act) >= ppt else act
    return [m[0] for m in starters]


start_day = datetime(2025, 1, 4, 9, 0, tzinfo=UTC)
plan = []
for i in range(300):
    # ~3 per week on average; the last two are December 2026 (in progress / registration)
    plan.append(start_day + timedelta(days=int(i * 2.31) + random.randint(0, 1),
                                      hours=random.choice([0, 1, 2, 3, 5])))
plan[-2] = datetime(2026, 12, 13, 9, 0, tzinfo=UTC)     # in progress today (2026-12-14)
plan[-1] = datetime(2026, 12, 26, 9, 0, tzinfo=UTC)     # open for registration

for i, sched_start in enumerate(plan):
    tournament_id += 1
    tid_ = tournament_id
    g = random.randint(1, 5)
    gname, ppt, win_target, dur_mean, dur_sd = GAMES[g - 1]
    size = random.choices(SIZES, SIZE_W)[0]
    if i == len(plan) - 2:
        size = 16
    pool = round(random.uniform(*POOL[size]) / 100) * 100
    org, _cc = random.choice(organisers)
    host = random.choices(COUNTRY_CODES, COUNTRY_WEIGHTS)[0]
    sched_end = sched_start + timedelta(days=DAYS[size], hours=-1)
    is_future = sched_start > NOW
    is_live = sched_start <= NOW < sched_end + timedelta(days=1) and i == len(plan) - 2
    status = "registration" if is_future else ("in_progress" if is_live else "completed")
    name = f"{gname} {random.choice(['Open', 'Cup', 'Masters', 'Clash', 'Invitational', 'Series', 'Showdown'])} #{tid_}"

    # registrations: the teams of this game, seeded by strength
    entrants = random.sample(teams_by_game[g], size)
    entrants.sort(key=lambda t: -teams[t]["strength"])
    for seed, t in enumerate(entrants, start=1):
        add("registrations", ("tournament_id", "team_id", "game_id", "seed", "registered_at"),
            (tid_, t, g, seed, sched_start - timedelta(days=random.randint(5, 30), hours=random.randint(0, 20))))

    tour_row = dict(tournament_id=tid_, organiser_id=org, game_id=g, name=name, host_country=host,
                    bracket_size=size, prize_pool_usd=pool, status=status,
                    scheduled_start=sched_start, scheduled_end=sched_end, actual_start=None, actual_end=None)

    if is_future:
        add("tournaments", tuple(tour_row), tuple(tour_row.values()))
        continue

    # build the bracket: ids for every cell first (round 1 .. final)
    rounds = int(math.log2(size))
    cell = {}
    for r in range(1, rounds + 1):
        for p in range(1, size // 2 ** r + 1):
            match_id += 1
            cell[(r, p)] = match_id
    # round-1 pairing: seed 1 v n, 2 v n-1, ...
    slots = {(1, p): [entrants[p - 1], entrants[size - p]] for p in range(1, size // 2 + 1)}

    delay = timedelta(minutes=random.choice([0, 0, 10, 20, 30, 45]))
    actual_start = sched_start + delay
    tour_row["actual_start"] = actual_start
    slow_factor = random.choice([1.0] * 4 + [1.35])      # ~20% of tournaments run long
    round_gap = (sched_end - sched_start) / rounds
    last_end = actual_start
    placement = {}

    for r in range(1, rounds + 1):
        for p in range(1, size // 2 ** r + 1):
            m = cell[(r, p)]
            nxt = cell.get((r + 1, (p + 1) // 2))
            side = "top" if p % 2 == 1 else "bottom"
            sched_at = sched_start + round_gap * (r - 1) * slow_factor + timedelta(minutes=random.randint(0, 90))
            top, bottom = slots.get((r, p), [None, None])
            mrow = dict(match_id=m, tournament_id=tid_, round_no=r, position=p,
                        next_match_id=nxt, next_side=side if nxt else None, status="pending",
                        scheduled_at=sched_at, started_at=None, ended_at=None,
                        winner_team_id=None, forfeit_team_id=None, result_confirmed_at=None)
            team_scores = {}
            if top and bottom:
                mrow["status"] = "scheduled"
                started = sched_at + timedelta(minutes=random.choice([0, 5, 10, 15, 30]))
                # in-progress tournament: rounds 1-2 done, one match live, one disputed, rest scheduled
                open_match = is_live and (r >= 3 or (r == 2 and p >= 3))
                if open_match:
                    if r == 2 and p == 3:
                        mrow.update(status="live", started_at=NOW - timedelta(minutes=40))
                    elif r == 2 and p == 4:
                        mrow.update(status="disputed", started_at=NOW - timedelta(hours=3),
                                    ended_at=NOW - timedelta(hours=1))
                        for t, own, opp in ((top, 2, 1), (bottom, 2, 0)):   # both claim the win
                            submission_id += 1
                            add("result_submissions",
                                ("submission_id", "match_id", "team_id", "submitted_by", "own_score",
                                 "opponent_score", "submitted_at"),
                                (submission_id, m, t, captain(t), own, opp,
                                 NOW - timedelta(minutes=random.randint(30, 55))))
                else:
                    winner, loser = play(top, bottom)
                    forfeit = random.random() < 0.03
                    if forfeit:
                        ended = started + timedelta(minutes=10)
                        mrow.update(status="forfeit", forfeit_team_id=loser)
                    else:
                        dur = max(dur_mean * 0.4, random.gauss(dur_mean, dur_sd)) * (1.4 if r == rounds else 1)
                        ended = started + timedelta(minutes=dur)
                        mrow["status"] = "completed"
                        wt = win_target + (1 if r == rounds and win_target == 2 else 0)   # final is best of 5
                        ws, ls = series_score(wt)
                        team_scores = {winner: ws, loser: ls}
                    mrow.update(started_at=started, ended_at=ended, winner_team_id=winner,
                                result_confirmed_at=ended + timedelta(minutes=random.randint(2, 15)))
                    records[winner][0] += 1
                    records[loser][1] += 1
                    last_end = max(last_end, ended)
                    if nxt:
                        slots.setdefault((r + 1, (p + 1) // 2), [None, None])[0 if side == "top" else 1] = winner
                    # placements: final -> 1st/2nd, semifinal losers -> 3rd/4th
                    if r == rounds:
                        placement[winner], placement[loser] = 1, 2
                    elif r == rounds - 1:
                        placement[loser] = 3
                    if not forfeit:
                        # both captains submit; ~3% disagree (the loser claims a different score)
                        for t in (winner, loser):
                            submission_id += 1
                            own, opp = (team_scores[t], team_scores[loser if t == winner else winner])
                            if t == loser and random.random() < 0.03:
                                own, opp = opp, own                    # disputed claim, later resolved
                            add("result_submissions",
                                ("submission_id", "match_id", "team_id", "submitted_by", "own_score",
                                 "opponent_score", "submitted_at"),
                                (submission_id, m, t, captain(t), own, opp,
                                 ended + timedelta(minutes=random.randint(1, 12))))
                # lineups for matches that were played
                if mrow["started_at"] and mrow["status"] != "forfeit":
                    for t in (top, bottom):
                        for pid in lineup(t, mrow["started_at"], ppt):
                            add("match_players", ("match_id", "player_id", "team_id"), (m, pid, t))
            add("matches", tuple(mrow), tuple(mrow.values()))
            for side_name, t in (("top", top), ("bottom", bottom)):
                if t:
                    add("match_teams", ("match_id", "side", "tournament_id", "team_id", "score"),
                        (m, side_name, tid_, t, team_scores.get(t)))

    if status == "completed":
        tour_row["actual_end"] = last_end + timedelta(minutes=random.randint(10, 40))
    add("tournaments", tuple(tour_row), tuple(tour_row.values()))

    # prize payouts for completed tournaments: 50% / 25% / 12.5% / 12.5%, split per player in cents
    if status == "completed":
        shares_pct = {1: 0.50, 2: 0.25, 3: 0.125}
        paid = tour_row["actual_end"] + timedelta(days=7)
        for t, place in sorted(placement.items(), key=lambda kv: kv[1]):
            amount_cents = round(pool * 100 * shares_pct[place])
            payout_id += 1
            add("prize_payouts", ("payout_id", "tournament_id", "team_id", "placement", "amount_usd", "paid_at"),
                (payout_id, tid_, t, place, amount_cents / 100, paid))
            roster = sorted(m[0] for m in active(t, tour_row["actual_end"]))
            base, rem = divmod(amount_cents, len(roster))
            for k, pid in enumerate(roster):                    # the first `rem` players get 1 extra cent
                cents = base + (1 if k < rem else 0)
                add("prize_payout_shares", ("payout_id", "player_id", "amount_usd"), (payout_id, pid, cents / 100))

for t, (w, l) in records.items():
    add("team_records", ("team_id", "wins", "losses", "updated_at"), (t, w, l, NOW))

# ---------------------------------------------------------------- write SQL
ORDER = ["countries", "games", "organisers", "players", "teams", "team_memberships", "tournaments",
         "registrations", "matches", "match_teams", "match_players", "result_submissions",
         "team_records", "prize_payouts", "prize_payout_shares"]
IDENTITY = {"games": "game_id", "organisers": "organiser_id", "players": "player_id", "teams": "team_id",
            "team_memberships": "membership_id", "tournaments": "tournament_id", "matches": "match_id",
            "result_submissions": "submission_id", "prize_payouts": "payout_id"}

with OUT.open("w") as f:
    f.write("-- ArenaHub seed data, generated by data/generate_seed.py (random seed 187).\n")
    f.write("-- Load after schema.sql. Runs in one transaction; deferred constraints are checked at COMMIT.\n")
    f.write("SET search_path TO arenahub;\nBEGIN;\n\n")
    for table in ORDER:
        cols, vals = rows.get(table, ((), []))
        if not vals:
            continue
        override = " OVERRIDING SYSTEM VALUE" if table in IDENTITY else ""
        for start in range(0, len(vals), 1000):
            chunk = vals[start:start + 1000]
            f.write(f"INSERT INTO {table} ({', '.join(cols)}){override} VALUES\n")
            f.write(",\n".join("(" + ", ".join(q(v) for v in r) + ")" for r in chunk))
            f.write(";\n\n")
    f.write("COMMIT;\n\n-- Continue identity numbering after the generated ids.\n")
    for table, col in IDENTITY.items():
        f.write(f"SELECT setval(pg_get_serial_sequence('arenahub.{table}', '{col}'), "
                f"(SELECT max({col}) FROM arenahub.{table}));\n")
    f.write("\nANALYZE;\n")

print(f"wrote {OUT}")
for table in ORDER:
    print(f"  {table:22s} {len(rows.get(table, ((), []))[1]):>7,}")
