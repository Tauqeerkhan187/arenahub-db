-- After both naive sessions: Saigon was 41-21, Vortex 30-30. One match should give 42-21 and 30-31.
SET search_path TO arenahub;
SELECT t.name, r.wins, r.losses FROM team_records r JOIN teams t USING (team_id)
WHERE team_id IN (263, 289) ORDER BY t.name DESC;
