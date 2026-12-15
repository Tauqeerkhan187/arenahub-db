-- EXPLAIN ANALYZE before and after sql/indexes.sql, for Q2, Q3 (one game) and Q6.
-- Run on a database with schema.sql + seed.sql loaded:
--   psql -d arenahub -f tests/explain_before_after.sql > tests/explain_before_after.txt
SET search_path TO arenahub;
SET TIME ZONE 'UTC';
DROP INDEX IF EXISTS match_players_player_idx, match_teams_team_idx, matches_forfeit_idx;
ANALYZE;

\echo '=================== BEFORE (no query indexes) ==================='
\echo '--- Q2: match history of player Kymorbel'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT m.started_at::date, own.name AS played_for, opp.name AS opponent,
       CASE WHEN m.winner_team_id = mp.team_id THEN 'won' ELSE 'lost' END AS result
FROM players p
JOIN match_players mp   ON mp.player_id = p.player_id
JOIN matches m          ON m.match_id = mp.match_id
JOIN match_teams opp_mt ON opp_mt.match_id = m.match_id AND opp_mt.team_id <> mp.team_id
JOIN teams own          ON own.team_id = mp.team_id
JOIN teams opp          ON opp.team_id = opp_mt.team_id
WHERE p.handle = 'Kymorbel' AND m.status = 'completed'
ORDER BY m.started_at;

\echo '--- Q3: top 10 teams by win rate for one game (Valorant)'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT t.name, count(*) AS played,
       count(*) FILTER (WHERE m.winner_team_id = mt.team_id) AS wins
FROM teams t
JOIN match_teams mt ON mt.team_id = t.team_id
JOIN matches m      ON m.match_id = mt.match_id AND m.status IN ('completed', 'forfeit')
WHERE t.game_id = 1
GROUP BY t.team_id, t.name
HAVING count(*) >= 20
ORDER BY count(*) FILTER (WHERE m.winner_team_id = mt.team_id)::numeric / count(*) DESC
LIMIT 10;

\echo '--- Q6: forfeits, newest first'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT m.match_id, m.forfeit_team_id, m.winner_team_id, m.ended_at
FROM matches m
WHERE m.status = 'forfeit'
ORDER BY m.ended_at DESC;

\i sql/indexes.sql
-- Q3 candidate index, created only for this comparison (rejected, see sql/indexes.sql)
CREATE INDEX match_teams_team_idx ON match_teams (team_id);
ANALYZE match_teams;

\echo '=================== AFTER sql/indexes.sql ==================='
\echo '--- Q2: match history of player Kymorbel'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT m.started_at::date, own.name AS played_for, opp.name AS opponent,
       CASE WHEN m.winner_team_id = mp.team_id THEN 'won' ELSE 'lost' END AS result
FROM players p
JOIN match_players mp   ON mp.player_id = p.player_id
JOIN matches m          ON m.match_id = mp.match_id
JOIN match_teams opp_mt ON opp_mt.match_id = m.match_id AND opp_mt.team_id <> mp.team_id
JOIN teams own          ON own.team_id = mp.team_id
JOIN teams opp          ON opp.team_id = opp_mt.team_id
WHERE p.handle = 'Kymorbel' AND m.status = 'completed'
ORDER BY m.started_at;

\echo '--- Q3: top 10 teams by win rate for one game (Valorant)'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT t.name, count(*) AS played,
       count(*) FILTER (WHERE m.winner_team_id = mt.team_id) AS wins
FROM teams t
JOIN match_teams mt ON mt.team_id = t.team_id
JOIN matches m      ON m.match_id = mt.match_id AND m.status IN ('completed', 'forfeit')
WHERE t.game_id = 1
GROUP BY t.team_id, t.name
HAVING count(*) >= 20
ORDER BY count(*) FILTER (WHERE m.winner_team_id = mt.team_id)::numeric / count(*) DESC
LIMIT 10;

\echo '--- Q6: forfeits, newest first'
EXPLAIN (ANALYZE, COSTS OFF)
SELECT m.match_id, m.forfeit_team_id, m.winner_team_id, m.ended_at
FROM matches m
WHERE m.status = 'forfeit'
ORDER BY m.ended_at DESC;

\echo '--- index sizes'
SELECT indexrelname AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes
WHERE indexrelname IN ('match_players_player_idx', 'match_teams_team_idx', 'matches_forfeit_idx');

-- remove the rejected candidate again
DROP INDEX match_teams_team_idx;
