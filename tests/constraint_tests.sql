-- Constraint tests for schema.sql. Each bad statement is expected to FAIL.
-- Run on a throwaway database right after schema.sql:
--   psql -d arenahub_test -f tests/constraint_tests.sql
SET search_path TO arenahub;
\set VERBOSITY terse

BEGIN;
-- Minimal valid data
INSERT INTO countries VALUES ('TH','Thailand'), ('SG','Singapore');
INSERT INTO games (name, players_per_team) VALUES ('Valorant', 5), ('CS2', 5);
INSERT INTO organisers (name, email, country_code) VALUES ('Org A', 'a@org.test', 'TH');
INSERT INTO players (handle, real_name, country_code)
VALUES ('p1','P One','TH'), ('p2','P Two','SG'), ('p3','P Three','TH');
INSERT INTO teams (game_id, name, tag) VALUES (1,'Alpha','ALP'), (1,'Bravo','BRV'), (2,'Charlie','CHA'), (1,'Delta','DEL');
INSERT INTO tournaments (organiser_id, game_id, name, host_country, bracket_size, prize_pool_usd,
                         scheduled_start, scheduled_end)
VALUES (1, 1, 'Test Cup', 'TH', 8, 1000, '2026-01-10', '2026-01-11');
INSERT INTO registrations (tournament_id, team_id, game_id, seed) VALUES (1, 1, 1, 1), (1, 2, 1, 2);
INSERT INTO team_memberships (team_id, player_id, joined_at, is_captain)
VALUES (1, 1, '2025-01-01', true);
INSERT INTO matches (tournament_id, round_no, position, status) VALUES (1, 1, 1, 'scheduled');
INSERT INTO match_teams (match_id, side, tournament_id, team_id) VALUES (1, 'top', 1, 1), (1, 'bottom', 1, 2);
COMMIT;

\echo '--- 1. Player in two teams at the same time (expect: one_team_at_a_time)'
INSERT INTO team_memberships (team_id, player_id, joined_at) VALUES (2, 1, '2025-06-01');

\echo '--- 2. Second captain for the same team at the same time (expect: one_captain_at_a_time)'
INSERT INTO team_memberships (team_id, player_id, joined_at, is_captain) VALUES (1, 2, '2025-06-01', true);

\echo '--- 3. Team registered for a tournament of another game (expect: FK violation)'
INSERT INTO registrations (tournament_id, team_id, game_id, seed) VALUES (1, 3, 2, 3);

\echo '--- 4. Same seed twice (expect: unique violation)'
INSERT INTO registrations (tournament_id, team_id, game_id, seed) VALUES (1, 4, 1, 1);

\echo '--- 5. The same team on both sides of a match (expect: different_teams)'
INSERT INTO matches (tournament_id, round_no, position) VALUES (1, 1, 2) RETURNING match_id AS m2 \gset
INSERT INTO match_teams (match_id, side, tournament_id, team_id) VALUES (:m2, 'top', 1, 1), (:m2, 'bottom', 1, 1);

\echo '--- 6. A third team in a match (expect: primary key violation, only top and bottom exist)'
INSERT INTO match_teams (match_id, side, tournament_id, team_id) VALUES (1, 'top', 1, 4);

\echo '--- 7. A team that is not registered in this tournament (expect: FK violation)'
INSERT INTO match_teams (match_id, side, tournament_id, team_id) VALUES (:m2, 'top', 1, 4);

\echo '--- 8. Winner who is not in the match (expect: winner_in_match, checked at COMMIT)'
BEGIN;
UPDATE matches SET status = 'completed', winner_team_id = 4,
       started_at = '2026-01-10 10:00', ended_at = '2026-01-10 11:00', result_confirmed_at = now()
WHERE match_id = 1;
COMMIT;

\echo '--- 9. Completed match without a winner (expect: finished_has_result)'
UPDATE matches SET status = 'completed',
       started_at = '2026-01-10 10:00', ended_at = '2026-01-10 11:00', result_confirmed_at = now()
WHERE match_id = 1;

\echo '--- 10. Two matches feeding the same side of a next match (expect: one_feeder_per_side)'
BEGIN;
INSERT INTO matches (tournament_id, round_no, position) VALUES (1, 2, 1) RETURNING match_id AS next_id \gset
INSERT INTO matches (tournament_id, round_no, position, next_match_id, next_side) VALUES (1, 1, 4, :next_id, 'top');
INSERT INTO matches (tournament_id, round_no, position, next_match_id, next_side) VALUES (1, 1, 5, :next_id, 'top');
COMMIT;

\echo '--- 11. Player listed for a team that is not in the match (expect: FK violation at COMMIT)'
BEGIN;
INSERT INTO match_players (match_id, player_id, team_id) VALUES (1, 3, 4);
COMMIT;

\echo '--- 12. Captain submits a draw (expect: no_draws)'
INSERT INTO result_submissions (match_id, team_id, submitted_by, own_score, opponent_score) VALUES (1, 1, 1, 10, 10);

\echo '--- 13. Same team submits twice (expect: one_submission_per_team)'
INSERT INTO result_submissions (match_id, team_id, submitted_by, own_score, opponent_score) VALUES (1, 1, 1, 13, 7);
INSERT INTO result_submissions (match_id, team_id, submitted_by, own_score, opponent_score) VALUES (1, 1, 1, 13, 9);

\echo '--- 14. Prize shares that do not add up to the payout (expect: error at COMMIT)'
BEGIN;
INSERT INTO prize_payouts (tournament_id, team_id, placement, amount_usd, paid_at)
VALUES (1, 1, 1, 500, now()) RETURNING payout_id \gset
INSERT INTO prize_payout_shares (payout_id, player_id, amount_usd) VALUES (:payout_id, 1, 300);
COMMIT;

\echo '--- 15. Prize shares that DO add up (expect: success)'
BEGIN;
INSERT INTO prize_payouts (tournament_id, team_id, placement, amount_usd, paid_at)
VALUES (1, 1, 1, 500, now()) RETURNING payout_id \gset
INSERT INTO prize_payout_shares (payout_id, player_id, amount_usd)
VALUES (:payout_id, 1, 250), (:payout_id, 2, 250);
COMMIT;
SELECT payout_id, amount_usd,
       (SELECT sum(amount_usd) FROM prize_payout_shares s WHERE s.payout_id = p.payout_id) AS shares
FROM prize_payouts p;
