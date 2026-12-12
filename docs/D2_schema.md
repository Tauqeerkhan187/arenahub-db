# D2. Schema: ArenaHub

- **Source:** `sql/schema.sql` (runs on an empty PostgreSQL database; creates schema `arenahub`).
- **Diagram:** `docs/arenahub.dbml` (pasted into dbdiagram.io; screenshot `docs/arenahub_diagram.png`).
- **Constraint tests:** `tests/constraint_tests.sql` with output in `tests/constraint_tests_output.txt`. 10 invalid inserts are rejected and 1 valid insert succeeds.

## Tables (14)

| Group | Tables |
|---|---|
| Reference | `countries`, `games` |
| People and teams | `organisers`, `players`, `teams`, `team_memberships` |
| Tournaments | `tournaments`, `registrations` |
| Bracket and results | `matches`, `match_players`, `result_submissions`, `team_records` |
| Prize money | `prize_payouts`, `prize_payout_shares` |

## How the business rules from D1 are enforced

| D1 rule | Enforced by |
|---|---|
| 1. A result is applied only once | `result_submissions UNIQUE (match_id, team_id)` + the D4 transaction (row lock on the match, `status` check) |
| 2. A winner advances once, into the right slot | `matches.next_match_id` + `next_slot`; `one_feeder_per_slot UNIQUE (next_match_id, next_slot)` |
| 3. Two different teams; the winner is one of them | `different_teams`, `winner_in_match`, `forfeit_team_valid` CHECKs |
| 3b. Only registered teams play | Composite FKs `(tournament_id, team1_id/team2_id/winner_team_id) → registrations` |
| 4. A player is in one team at a time | `EXCLUDE USING gist (player_id WITH =, tstzrange(joined_at, left_at) WITH &&)` |
| 4b. One captain per team at a time | Partial `EXCLUDE … WHERE (is_captain)` |
| 5. One registration per team; unique seeds | `registrations PRIMARY KEY (tournament_id, team_id)`, `UNIQUE (tournament_id, seed)` |
| 5b. A team only enters tournaments of its own game | Both registration FKs share `game_id`: `(tournament_id, game_id) → tournaments` and `(team_id, game_id) → teams` |
| 6. Prize shares add up to the payout | Deferred constraint trigger `payout_shares_add_up`, checked at COMMIT |
| A finished match has a winner, scores and times | `finished_has_result`, `completed_has_score`, `forfeit_status`, `valid_times` CHECKs |
| Valid values | CHECKs on bracket size (8/16/32/64), statuses, non-negative scores and money, ISO country codes |

## Normal form

The schema is in **3NF** (and BCNF) except for one deliberate deviation:
- Every non-key column depends on the whole key and only on the key. For example, a team's `game_id` is stored once in `teams`; a player's `country_code` once in `players`; tournament schedule data once in `tournaments`.
- Many-to-many relationships have their own tables: players ↔ teams over time (`team_memberships`), teams ↔ tournaments (`registrations`), players ↔ matches (`match_players`), players ↔ payouts (`prize_payout_shares`).
- Composite keys are used where the relationship is the identity: `registrations (tournament_id, team_id)`, `match_players (match_id, player_id)`, `prize_payout_shares (payout_id, player_id)`.

**The repeated `game_id` in `registrations`** is not a violation. It is part of two composite foreign keys and must equal both the team's and the tournament's game, so it cannot disagree with them. It exists only so the database can enforce "same game" without a trigger.

## Deliberate denormalisation

1. **`team_records (wins, losses)`**: these numbers can be computed from `matches` (count of matches won and lost), so storing them is redundant. We store them because the live leaderboard is read up to **5,000 times per second** during finals (D1). Recomputing win counts from `matches` on every read would be wasteful. The counters are updated **in the same transaction** as the match result (D4), so they cannot drift from `matches`. A check query in D3 recomputes them from `matches` and compares.
2. **`matches.status`** partly overlaps with the presence of `winner_team_id` and `ended_at`. The CHECK `finished_has_result` keeps them consistent, and `status` makes bracket queries and indexes simpler.
3. **`match_players.team_id`** could be derived from team memberships at match time, but transfers make that derivation fragile. Storing the team a player represented in each match keeps a player's history (Q2) correct.

## Known limits (enforced by the application or checked by queries)

- `match_players.team_id` must be one of the match's two teams, and `seed <= bracket_size`. These are cross-table rules that a CHECK cannot express; they are enforced when the data is written and verified by a check query in D3.
- `result_submissions` stores what captains claim, which may disagree; the D4 transaction decides what is applied to `matches`.
