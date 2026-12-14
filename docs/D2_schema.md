# D2. Schema: ArenaHub

- **Source:** `sql/schema.sql` (runs on an empty PostgreSQL 15+ database; creates schema `arenahub`).
- **Diagram:** `docs/arenahub.dbml` (pasted into dbdiagram.io; screenshot `docs/arenahub_diagram.png`).
- **Constraint tests:** `tests/constraint_tests.sql`, output in `tests/constraint_tests_output.txt`. 14 invalid inserts are rejected by the intended constraint; 1 valid insert succeeds.

## Revision after Checkpoint 1

**Feedback:** "don't name columns with numbers": `matches.team1_id` / `team2_id` (and `team1_score` / `team2_score`) are a repeating group.

**Change:** the two sides of a match are now rows in a new table **`match_teams (match_id, side, team_id, score)`**, where `side` is `'top'` or `'bottom'` (its position in the bracket). `matches.next_slot (1/2)` became `next_side ('top'/'bottom')`, and `result_submissions` stores each captain's claim as `own_score` / `opponent_score`.

**What it improved:**
- Rules that used CHECKs on two columns are now keys: `PRIMARY KEY (match_id, side)` allows at most two teams; `UNIQUE (match_id, team_id)` (`different_teams`) stops a team playing itself.
- Composite foreign keys into `match_teams` now enforce three rules that were "known limits" before: the **winner**, the **forfeiting team** and every **player in `match_players`** must belong to one of the match's own teams. Only a team in the match can submit a result for it.
- `no_draws` CHECK on submissions: single elimination has no draws.

**Also added:** row-level security, roles and privileges (`sql/security.sql`, see below).

## Tables (15)

| Group | Tables |
|---|---|
| Reference | `countries`, `games` |
| People and teams | `organisers`, `players`, `teams`, `team_memberships` |
| Tournaments | `tournaments`, `registrations` |
| Bracket and results | `matches`, `match_teams`, `match_players`, `result_submissions`, `team_records` |
| Prize money | `prize_payouts`, `prize_payout_shares` |

## How the business rules from D1 are enforced

| D1 rule | Enforced by |
|---|---|
| 1. A result is applied only once | `submit_result()` (D4): lock on the match row, status check, `one_submission_per_team UNIQUE (match_id, team_id)` |
| 2. A winner advances once, into the right side | `matches.next_match_id` + `next_side`; `one_feeder_per_side UNIQUE (next_match_id, next_side)`; `match_teams PRIMARY KEY (match_id, side)` |
| 3. Two different teams; the winner is one of them | `match_teams` PK (≤ 2 sides), `different_teams` UNIQUE, FKs `winner_in_match` and `forfeit_team_in_match` → `match_teams`, `forfeit_not_winner` CHECK |
| 3b. Only registered teams play | FK `match_teams (tournament_id, team_id) → registrations`; FK `match_teams (match_id, tournament_id) → matches` keeps the tournament consistent |
| 3c. Players in a lineup played for a team in that match | FK `match_players (match_id, team_id) → match_teams` |
| 4. A player is in one team at a time | `EXCLUDE USING gist (player_id WITH =, tstzrange(joined_at, left_at) WITH &&)` |
| 4b. One captain per team at a time | Partial `EXCLUDE … WHERE (is_captain)` |
| 5. One registration per team; unique seeds | `registrations PRIMARY KEY (tournament_id, team_id)`, `UNIQUE (tournament_id, seed)` |
| 5b. A team only enters tournaments of its own game | Both registration FKs share `game_id`: `(tournament_id, game_id) → tournaments` and `(team_id, game_id) → teams` |
| 6. Prize shares add up to the payout | Deferred constraint trigger `payout_shares_add_up`, checked at COMMIT |
| 7. Leaderboard never shows a rejected result | `team_records` is only changed inside the `submit_result()` transaction; the cache in D5 only reads committed data |
| A finished match has a winner and times | `finished_has_result`, `forfeit_status`, `valid_times` CHECKs; `no_draws` on submissions |

The FKs between `matches` and `match_teams` point both ways, so they are **DEFERRABLE INITIALLY DEFERRED**: a match, its teams and its result can be written in one transaction in any order, and are checked at COMMIT.

## Security (`sql/security.sql`)

| Role | Can do |
|---|---|
| `arenahub_app` (web backend) | `SELECT` public data; `players` only `(player_id, handle, country_code, created_at)`, so `real_name` is hidden; **no** INSERT/UPDATE/DELETE anywhere; `EXECUTE submit_result()` only |
| `arenahub_analyst` (staff reports) | `SELECT` on everything, nothing else |
| owner (`postgres`) | migrations only; owners bypass RLS, so the app must never connect as the owner |

Row-level security:
- `result_submissions`: a captain sees **only their own team's claim** until the match is confirmed (so they can't copy or contradict the opponent's claim); confirmed claims are public.
- `prize_payout_shares`: a player sees **only their own** prize shares; analysts see all.

Identity comes from `app.player_id`, set by the backend per transaction; on Supabase this would be `auth.uid()` from the verified login token (see D5). Tested in `tests/security_tests.sql`: 11 tests, output in `tests/security_tests_output.txt`.

## Normal form

The schema is in **3NF** (and BCNF) except for documented, deliberate deviations:
- Every non-key column depends on the key, the whole key and nothing but the key: a team's `game_id` is stored once in `teams`; a player's `country_code` once in `players`; a match's side scores once in `match_teams`.
- Many-to-many relationships have their own tables: players ↔ teams over time (`team_memberships`), teams ↔ tournaments (`registrations`), teams ↔ matches (`match_teams`), players ↔ matches (`match_players`), players ↔ payouts (`prize_payout_shares`).
- The former repeating group `team1_id` / `team2_id` is gone (see the revision above).

**Repeated keys used only for constraints** (not anomalies): `registrations.game_id` and `match_teams.tournament_id` can be derived from other tables, but each is part of composite foreign keys that force it to equal its source, so it can never disagree. They exist so the database enforces "same game" and "registered in this tournament" without triggers.

## Deliberate denormalisation

1. **`team_records (wins, losses)`**: can be computed from `matches`; stored because the live leaderboard is read up to **5,000 times per second** (D1, D5). It is only updated inside `submit_result()`, in the same transaction as the result, so it cannot drift. The check query under Q3 (D3) recomputes it from the matches: **0 teams disagree** on the seed data.
2. **`matches.status`** partly overlaps with `winner_team_id` / `ended_at`; CHECK `finished_has_result` keeps them consistent, and `status` keeps queries and indexes simple.
3. **`match_players.team_id`** could be derived from memberships at match time, but corrected membership dates or stand-in players would rewrite history; storing it keeps Q2 correct and simple.

## Remaining limit

`seed <= bracket_size` (a cross-table rule) is enforced when registrations are written and is easy to check with a query; it is not a database constraint.
