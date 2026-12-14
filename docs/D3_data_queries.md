# D3. Data and queries: ArenaHub

## Data

- **Generator:** `data/generate_seed.py` (Python 3, standard library only). Fixed random seed (187), so every run produces exactly the same data.
- **Output:** `sql/seed.sql`, loaded after `schema.sql` in one transaction (deferred constraints checked at COMMIT).

```bash
python3 data/generate_seed.py                          # writes sql/seed.sql
psql -d arenahub -v ON_ERROR_STOP=1 -f sql/seed.sql
```

| Table | Rows | How it is realistic |
|---|---|---|
| tournaments | 300 | Jan 2025 – Dec 2026, ~3 per week; 8/16/32/64 teams (20/40/30/10%); one **in progress** on 14 Dec 2026, one open for registration |
| matches | **6,813** | a bracket of *n* teams has *n − 1* matches; ~3% forfeits; one live, one disputed, one scheduled match today |
| match_teams | 13,622 | two sides per decided match; later rounds of the live tournament are still empty |
| match_players | 60,062 | lineup = 5 starters (3 in Rocket League) from the team's roster at match time |
| players / teams | 2,092 / 320 | 64 teams per game, captain + starters + substitute, 300 free agents; countries weighted towards Asia |
| team_memberships | 2,850 | transfers over 2025–2026 (swaps and free-agent signings); 42 players switched 3+ times |
| result_submissions | 13,212 | both captains submit; ~3% of losing captains claim a different score |
| prize payouts / shares | 1,192 / 6,632 | top 4 paid 50/25/12.5/12.5%; split per player in cents (remainder cents go to the first players) |

Team strength is random per team and decides who wins (so some teams really are better: Q3). Match length depends on the game (Q7). ~15% of tournaments run long (Q8).

**Generator bug caught by the database:** the first version processed a day's transfers in random time order, which once moved a player into a new team before closing an earlier move. The `one_team_at_a_time` EXCLUDE constraint rejected the whole load. Fixed by sorting each day's transfers by time (see D6).

## The 8 queries

All in `sql/queries.sql`, each followed by a check. Full output: `tests/queries_output.txt`.

| # | Question | Result on the seed data | Check |
|---|---|---|---|
| Q1 | Current bracket of tournament 299 (in progress) | 15 matches: rounds 1–2 decided, 1 live, 1 disputed, semifinal 1 scheduled, rest pending | 16-team bracket → 15 matches |
| Q2 | Match history of player Kymorbel across 5 teams | 47 completed matches, team and opponent per match | equals the count of completed matches they're listed in |
| Q3 | Top 10 teams by win rate per game (min. 20 decided matches) | e.g. CS2 #1 Iberia Frostbite 81.8% (54/66) | `team_records` agrees with the matches for all teams (0 differ) |
| Q4 | Players who switched teams more than twice | 42 players (5 with 4 switches) | memberships-per-player distribution |
| Q5 | Prize money paid per country | Thailand first with 749,826.28 USD | sum of shares = sum of payouts = 6,958,800.00 |
| Q6 | Matches that ended in a forfeit | 203 | every forfeit team is in the match and isn't the winner |
| Q7 | Average match duration per game | CS2 127.6 min … Rocket League 40.7 min | no completed match with a missing or negative duration |
| Q8 | Tournaments that ran over schedule | 46 of 298 completed (15.4%) | share of completed tournaments |

## Indexes (`sql/indexes.sql`)

EXPLAIN ANALYZE before and after: `tests/explain_before_after.sql` → `tests/explain_before_after.txt`.

| Query | Index | Before | After | Decision |
|---|---|---|---|---|
| Q2 player history | `match_players (player_id)` | Seq Scan over all 60,062 lineup rows, **6.7 ms** | Bitmap Index Scan, 47 rows, **0.53 ms** (~13×) | **keep** (456 kB). The PK `(match_id, player_id)` can't help: player_id is its second column. |
| Q6 forfeits | partial `matches (ended_at DESC) WHERE status = 'forfeit'` | Seq Scan over 6,808 matches + sort, **0.62 ms** | Index Scan over 203 rows, no sort, **0.13 ms** | **keep** (16 kB, only grows with forfeits) |
| Q3 one game | `match_teams (team_id)` | Seq Scans, **4.1 ms** | still Seq Scans, **4.9 ms**: index **not used** | **rejected**: one game is ~20% of the rows; reading 20% of a table through an index is slower than scanning it, and the index would slow every result write |

Q1 needs no new index: the `UNIQUE (tournament_id, round_no, position)` constraint already gives it an index scan (0.02 ms). Q4, Q5, Q7 and Q8 read every row of small tables or aggregate whole tables, so an index would not be used.
