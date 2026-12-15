-- Security tests: roles, column privileges and row-level security.
-- Run after schema.sql, seed.sql, security.sql and critical_write.sql:
--   psql -d arenahub -f tests/security_tests.sql
-- Uses the disputed match 6810 in tournament 299: both captains have submitted
-- conflicting claims, and the match is not confirmed yet.
SET search_path TO arenahub;
\set VERBOSITY terse

\echo '--- 0. As the owner (no RLS for owners): both claims for match 6810 exist'
SELECT team_id, submitted_by, own_score, opponent_score FROM result_submissions WHERE match_id = 6810;
-- the two captains, read into psql variables :cap_top and :cap_bottom
SELECT (SELECT player_id FROM team_memberships tm WHERE tm.team_id = mt.team_id AND is_captain AND left_at IS NULL) AS cap_top
FROM match_teams mt WHERE match_id = 6810 AND side = 'top' \gset
SELECT (SELECT player_id FROM team_memberships tm WHERE tm.team_id = mt.team_id AND is_captain AND left_at IS NULL) AS cap_bottom
FROM match_teams mt WHERE match_id = 6810 AND side = 'bottom' \gset

\echo '--- 1. RLS: the top captain sees ONLY their own claim for the unconfirmed match (expect 1 row)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', :'cap_top', true);
SELECT team_id, submitted_by, own_score, opponent_score FROM result_submissions WHERE match_id = 6810;
ROLLBACK;

\echo '--- 2. RLS: the bottom captain sees ONLY their own claim (expect 1 row, the other one)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', :'cap_bottom', true);
SELECT team_id, submitted_by, own_score, opponent_score FROM result_submissions WHERE match_id = 6810;
ROLLBACK;

\echo '--- 3. RLS: a random viewer (not a captain) sees no claims for it (expect 0 rows)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', '1', true);
SELECT count(*) AS visible_claims FROM result_submissions WHERE match_id = 6810;
\echo '    ... but claims of CONFIRMED matches are public (expect 2 for match 1)'
SELECT count(*) AS visible_claims FROM result_submissions WHERE match_id = 1;
ROLLBACK;

\echo '--- 4. RLS: a player sees only their OWN prize shares (expect distinct_players = 1)'
SELECT player_id AS earner, count(*) AS earner_shares FROM prize_payout_shares
GROUP BY player_id ORDER BY count(*) DESC LIMIT 1 \gset
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', :'earner', true);
SELECT count(*) AS my_shares, count(DISTINCT player_id) AS distinct_players, sum(amount_usd) AS my_prize_usd
FROM prize_payout_shares;
ROLLBACK;

\echo '--- 5. The analyst sees all shares (reports, Q5)'
BEGIN;
SET LOCAL ROLE arenahub_analyst;
SELECT count(*) AS all_shares, count(DISTINCT player_id) AS distinct_players FROM prize_payout_shares;
ROLLBACK;

\echo '--- 6. Column privilege: the app cannot read players.real_name (expect permission denied)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT real_name FROM players LIMIT 1;
ROLLBACK;
\echo '    ... but it can read the public columns'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT player_id, handle, country_code FROM players ORDER BY player_id LIMIT 2;
ROLLBACK;

\echo '--- 7. The app cannot write results directly (expect permission denied)'
BEGIN;
SET LOCAL ROLE arenahub_app;
UPDATE team_records SET wins = wins + 100 WHERE team_id = 1;
ROLLBACK;
BEGIN;
SET LOCAL ROLE arenahub_app;
INSERT INTO result_submissions (match_id, team_id, submitted_by, own_score, opponent_score)
VALUES (6810, 1, 1, 3, 0);
ROLLBACK;

\echo '--- 8. The analyst is read-only (expect permission denied)'
BEGIN;
SET LOCAL ROLE arenahub_analyst;
DELETE FROM matches WHERE match_id = 1;
ROLLBACK;

\echo '--- 9. A non-captain cannot submit a result through the function (expect: not the captain)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', '1', true);
SELECT submit_result(6811, 3::smallint, 1::smallint);
ROLLBACK;

\echo '--- 10. Without a signed-in player the function refuses (expect: not signed in)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT submit_result(6811, 3::smallint, 1::smallint);
ROLLBACK;

\echo '--- 11. Injection attempt in the player id is just a failed cast, never SQL (expect: invalid input)'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', '1; DROP TABLE matches; --', true);
SELECT submit_result(6811, 3::smallint, 1::smallint);
ROLLBACK;
SELECT count(*) AS matches_still_there FROM matches;
