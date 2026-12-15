-- D4 test, VERIFY: run after both sessions. Everything must have happened exactly once.
SET search_path TO arenahub;
\echo '--- the match: completed once, Team Zenith won 3-1'
SELECT m.match_id, m.status, w.name AS winner, m.result_confirmed_at::time(0)
FROM matches m JOIN teams w ON w.team_id = m.winner_team_id WHERE m.match_id = 6809;
SELECT t.name, mt.score FROM match_teams mt JOIN teams t USING (team_id) WHERE mt.match_id = 6809 ORDER BY mt.side DESC;
\echo '--- both claims stored, one per team'
SELECT team_id, submitted_by, own_score, opponent_score FROM result_submissions WHERE match_id = 6809 ORDER BY submission_id;
\echo '--- records: Zenith was 40-29, Dynasty 16-22 -> expect 41-29 and 16-23 (counted once)'
SELECT t.name, r.wins, r.losses FROM team_records r JOIN teams t USING (team_id) WHERE team_id IN (261, 285) ORDER BY t.name DESC;
\echo '--- winner advanced exactly once, into the top side of match 6812'
SELECT match_id, side, team_id FROM match_teams WHERE match_id = 6812;
\echo '--- a third submission (retry / double click) is rejected'
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', '1553', true);
SELECT submit_result(6809, 3::smallint, 1::smallint);
ROLLBACK;
