-- =====================================================================
-- ArenaHub: indexes added because of the D3 queries.
-- The EXPLAIN ANALYZE before/after for each is in tests/explain_before_after.txt
-- (produced by tests/explain_before_after.sql).
-- =====================================================================
SET search_path TO arenahub;

-- Q2. A player's match history.
-- Without it, Postgres scans all ~60,000 match_players rows to find one player's ~50.
-- The primary key (match_id, player_id) can't help: player_id is its SECOND column.
CREATE INDEX IF NOT EXISTS match_players_player_idx ON match_players (player_id);

-- Q3 candidate, REJECTED: match_teams (team_id).
-- Tested in tests/explain_before_after.sql: for one game's leaderboard the planner still
-- chooses a sequential scan, because one game is ~20% of all match rows and reading 20% of
-- a table through an index is slower than scanning it. The index would only add write cost
-- to every match result, so it is not created.

-- Q6. Matches that ended in a forfeit (~3% of matches).
-- A partial index only stores the forfeit rows, so it stays tiny and only grows with forfeits;
-- it is ordered by ended_at, so the "newest first" ORDER BY needs no sort.
CREATE INDEX IF NOT EXISTS matches_forfeit_idx ON matches (ended_at DESC) WHERE status = 'forfeit';

ANALYZE match_players, matches;
