-- D4 test, RESET: put match 6809 back to "live" (as in seed.sql) so the two-session test can be repeated.
-- Undoes exactly what one confirmed run of session_a + session_b did.
SET search_path TO arenahub;
BEGIN;
DELETE FROM match_teams WHERE match_id = 6812 AND side = 'top' AND team_id = 261;   -- un-advance the winner
DELETE FROM result_submissions WHERE match_id = 6809;                               -- both claims
UPDATE match_teams SET score = NULL WHERE match_id = 6809;
UPDATE matches SET status = 'live', winner_team_id = NULL, ended_at = NULL, result_confirmed_at = NULL
WHERE match_id = 6809;
UPDATE team_records SET wins = 40   WHERE team_id = 261;                            -- Team Zenith back to 40-29
UPDATE team_records SET losses = 22 WHERE team_id = 285;                            -- Iron Dynasty back to 16-22
COMMIT;
SELECT match_id, status FROM matches WHERE match_id = 6809;
SELECT t.name, r.wins, r.losses FROM team_records r JOIN teams t USING (team_id) WHERE team_id IN (261, 285);
