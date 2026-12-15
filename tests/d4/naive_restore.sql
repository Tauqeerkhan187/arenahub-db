-- Undo the naive test: put match 6811 and both records back to their state before it.
SET search_path TO arenahub;
BEGIN;
UPDATE team_records SET wins = 41 WHERE team_id = 263;
UPDATE team_records SET losses = 30 WHERE team_id = 289;
UPDATE matches SET status = 'scheduled', winner_team_id = NULL, started_at = NULL,
                   ended_at = NULL, result_confirmed_at = NULL
WHERE match_id = 6811;
COMMIT;
SELECT t.name, r.wins, r.losses FROM team_records r JOIN teams t USING (team_id)
WHERE team_id IN (263, 289) ORDER BY t.name DESC;
