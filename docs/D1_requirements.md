# D1. Requirements: ArenaHub

ArenaHub is an e-sports tournament platform. Organisers run **single-elimination** tournaments for different games, teams of players register, matches form a bracket, and match results feed a live leaderboard watched by thousands of viewers during finals.

## 1. Users and what they do

| User | What they do |
|---|---|
| **Organiser** | Creates a tournament (game, bracket size, schedule, prize pool), accepts team registrations and seeds, starts the bracket, pays out prizes. |
| **Player** | Has one account (unique handle, country). Joins and leaves teams over time; plays matches as part of a team's lineup. |
| **Team captain** | A player who registers the team for tournaments and **submits the match result** after each match. Both captains of a match submit. |
| **Viewer** | Watches the bracket and the live leaderboard. No account needed. This is by far the largest group (thousands at once during finals). |
| **Platform admin / analyst** | Resolves disputed results, runs reports (win rates, prize money per country, tournaments over schedule). |

## 2. Data we must store

- **Games** (Valorant, CS2, League of Legends, Dota 2, Rocket League): name and players per team.
- **Countries** (ISO codes), used for players, organisers and tournament hosts.
- **Players**: handle, real name, country, account creation date.
- **Teams**: name, tag, the game they compete in, creation date.
- **Team memberships**: which player was in which team, **from when to when** (a player is in at most one team at a time).
- **Tournaments**: organiser, game, bracket size (8, 16, 32 or 64), prize pool in USD, scheduled start and end, actual start and end, status.
- **Registrations**: which teams entered a tournament, and their seed.
- **Matches**: tournament, round and position in the bracket, the two teams, the match that the winner advances to, schedule and actual start/end times, scores, winner, whether it ended by forfeit.
- **Match lineups**: which players played a match for which team (a player's history must stay correct after they switch teams).
- **Result submissions**: every captain's submitted result (who, when, claimed winner and score), kept for disputes.
- **Team records**: wins and losses per team, updated by each result, which is what the leaderboard reads.
- **Prize payouts**: each team's prize for its placing, and **each player's share** of it.

## 3. The 8 questions the database must answer

| # | Question | Main tables |
|---|---|---|
| Q1 | **Current bracket of a tournament**: every match by round and position, with teams, score, winner and status | matches, match_teams, teams |
| Q2 | **A player's match history across teams**: every match they played, for which team, opponent and result | match_players, matches, match_teams, teams |
| Q3 | **Top 10 teams by win rate per game** (minimum number of matches, so a 1–0 team does not top the list) | matches, match_teams, teams, games |
| Q4 | **Players who switched teams more than twice** (more than 3 memberships, so 3+ moves) | team_memberships, players |
| Q5 | **Prize money paid per country** (in USD, by the players' countries, from each player's share) | prize_payout_shares, players, countries |
| Q6 | **Matches that ended in a forfeit**, with tournament, teams and which team forfeited | matches |
| Q7 | **Average match duration per game** (completed, non-forfeit matches) | matches, tournaments, games |
| Q8 | **Tournaments that ran over schedule**, and by how much (actual end after scheduled end) | tournaments |

## 4. Non-functional needs

**Volumes (planned for year 1):**

| Item | Number | Assumption |
|---|---|---|
| Games | 5 | Launch titles |
| Organisers | ~50 | Community and semi-pro organisers |
| Teams / players | ~1,500 teams / ~8,000 players | 5 players per team plus substitutes and inactive accounts |
| Tournaments | ~300 per year | ~6 per week; average 32 teams |
| Matches | **~9,300 per year** | A single-elimination bracket of *n* teams has *n − 1* matches → 300 × 31 |
| Matches per day | ~25 on average, **~150 on a final weekend day** | Tournaments end on weekends |
| Lineup rows | ~93,000 per year | ~10 players per match |
| Total data | well under 1 GB per year | Small: one Postgres server is plenty for storage |

**Read and write rates:**

| Workload | Rate | Freshness |
|---|---|---|
| Result submissions (the critical write) | a few per minute; **up to ~1 per second** at peak; **2 submissions per match, often at the same moment** | Must be correct, not fast |
| Bracket page (Q1) | ~200 reads/s during finals | ≤ 5 s old |
| **Live leaderboard** | **5,000 reads/s during finals** | **≤ 2 s** after a result is confirmed |
| Analytics (Q3–Q8) | a few per hour, run by staff | Can be up to a day old |

**What must never happen:**
1. A match result is applied **twice** (both captains submit at once), so a team's wins or losses are counted twice.
2. A winner advances **twice**, or into the **wrong** slot of the next match.
3. A match has the same team on both sides, or a winner who isn't one of its two teams.
4. A player is in **two teams at the same time**.
5. A team is registered twice for the same tournament, or two teams get the same seed.
6. Prize shares that don't add up to the team's payout.
7. The leaderboard shows a result that the database later rejects (it may be up to 2 s **behind**, but never **wrong**).

**Other needs:** all timestamps are stored in UTC (`timestamptz`); money is stored as `numeric(12,2)` in USD; captains' original submissions are kept for disputes.

These numbers drive the later decisions: the data is small and the writes are rare, so **Postgres is the system of record**. The only workload that needs special design is the **5,000 reads/s leaderboard** (D5), and the only write that needs special care is **reporting a result** (D4).
