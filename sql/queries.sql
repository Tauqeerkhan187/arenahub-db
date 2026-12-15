-- =====================================================================
-- ArenaHub: the 8 questions from D1 (D3).
-- Run after schema.sql and seed.sql. Each query has a short check below it.
-- =====================================================================
SET search_path TO arenahub;
SET TIME ZONE 'UTC';

-- ---------------------------------------------------------------------
-- Q1. Current bracket of a tournament (here: the one in progress, id 299)
-- Every match by round and position, both sides, scores, winner and status.
-- LEFT JOINs keep matches whose teams are not known yet (later rounds).
-- ---------------------------------------------------------------------
SELECT m.round_no,
       m.position,
       top_t.name      AS top_team,
       top_mt.score    AS top_score,
       bot_t.name      AS bottom_team,
       bot_mt.score    AS bottom_score,
       win_t.name      AS winner,
       m.status,
       m.scheduled_at
FROM matches m
LEFT JOIN match_teams top_mt ON top_mt.match_id = m.match_id AND top_mt.side = 'top'
LEFT JOIN teams top_t        ON top_t.team_id   = top_mt.team_id
LEFT JOIN match_teams bot_mt ON bot_mt.match_id = m.match_id AND bot_mt.side = 'bottom'
LEFT JOIN teams bot_t        ON bot_t.team_id   = bot_mt.team_id
LEFT JOIN teams win_t        ON win_t.team_id   = m.winner_team_id
WHERE m.tournament_id = 299
ORDER BY m.round_no, m.position;
-- Check: a 16-team bracket has 15 matches (8 + 4 + 2 + 1).
SELECT bracket_size, (SELECT count(*) FROM matches WHERE tournament_id = 299) AS matches
FROM tournaments WHERE tournament_id = 299;

-- ---------------------------------------------------------------------
-- Q2. A player's match history across teams (here: Kymorbel, who played for 5 teams)
-- The team comes from match_players (who they actually played for), so it stays
-- correct after transfers. The opponent is the other side of the same match.
-- ---------------------------------------------------------------------
SELECT m.started_at::date    AS played_on,
       tour.name             AS tournament,
       m.round_no,
       own.name              AS played_for,
       opp.name              AS opponent,
       own_mt.score || '-' || opp_mt.score AS score,
       CASE WHEN m.winner_team_id = mp.team_id THEN 'won' ELSE 'lost' END AS result
FROM players p
JOIN match_players mp     ON mp.player_id = p.player_id
JOIN matches m            ON m.match_id = mp.match_id
JOIN tournaments tour     ON tour.tournament_id = m.tournament_id
JOIN match_teams own_mt   ON own_mt.match_id = m.match_id AND own_mt.team_id = mp.team_id
JOIN match_teams opp_mt   ON opp_mt.match_id = m.match_id AND opp_mt.team_id <> mp.team_id
JOIN teams own            ON own.team_id = mp.team_id
JOIN teams opp            ON opp.team_id = opp_mt.team_id
WHERE p.handle = 'Kymorbel'
  AND m.status = 'completed'
ORDER BY m.started_at;
-- Check: number of history rows = number of completed matches the player is listed in.
SELECT count(*) AS completed_matches_played
FROM match_players mp JOIN matches m USING (match_id) JOIN players p USING (player_id)
WHERE p.handle = 'Kymorbel' AND m.status = 'completed';

-- ---------------------------------------------------------------------
-- Q3. Top 10 teams by win rate per game (minimum 20 decided matches)
-- Computed from the matches themselves (the source of truth), then ranked per game.
-- ---------------------------------------------------------------------
WITH results AS (
    SELECT mt.team_id,
           count(*)                                          AS played,
           count(*) FILTER (WHERE m.winner_team_id = mt.team_id) AS wins
    FROM match_teams mt
    JOIN matches m ON m.match_id = mt.match_id
    WHERE m.status IN ('completed', 'forfeit')
    GROUP BY mt.team_id
),
ranked AS (
    SELECT g.name AS game, t.name AS team, r.played, r.wins,
           round(100.0 * r.wins / r.played, 1) AS win_rate_pct,
           rank() OVER (PARTITION BY g.game_id ORDER BY r.wins::numeric / r.played DESC) AS rnk
    FROM results r
    JOIN teams t ON t.team_id = r.team_id
    JOIN games g ON g.game_id = t.game_id
    WHERE r.played >= 20
)
SELECT game, rnk, team, played, wins, win_rate_pct
FROM ranked
WHERE rnk <= 10
ORDER BY game, rnk;
-- Check: the leaderboard counters (team_records) agree with the matches for every team.
WITH results AS (
    SELECT mt.team_id,
           count(*) FILTER (WHERE m.winner_team_id = mt.team_id)  AS wins,
           count(*) FILTER (WHERE m.winner_team_id <> mt.team_id) AS losses
    FROM match_teams mt JOIN matches m ON m.match_id = mt.match_id
    WHERE m.status IN ('completed', 'forfeit')
    GROUP BY mt.team_id
)
SELECT count(*) AS teams_where_records_disagree
FROM team_records tr LEFT JOIN results r USING (team_id)
WHERE tr.wins <> coalesce(r.wins, 0) OR tr.losses <> coalesce(r.losses, 0);

-- ---------------------------------------------------------------------
-- Q4. Players who switched teams more than twice
-- n memberships = n - 1 switches, so "more than twice" = at least 4 memberships.
-- ---------------------------------------------------------------------
SELECT p.handle,
       p.country_code,
       count(*) - 1                                         AS switches,
       string_agg(t.name, ' -> ' ORDER BY tm.joined_at)     AS team_path
FROM team_memberships tm
JOIN players p ON p.player_id = tm.player_id
JOIN teams t   ON t.team_id   = tm.team_id
GROUP BY p.player_id, p.handle, p.country_code
HAVING count(*) - 1 > 2
ORDER BY switches DESC, p.handle;
-- Check: distribution of memberships per player (the rows above = players with 4 or more).
SELECT memberships, count(*) AS players
FROM (SELECT player_id, count(*) AS memberships FROM team_memberships GROUP BY player_id) x
GROUP BY memberships ORDER BY memberships;

-- ---------------------------------------------------------------------
-- Q5. Prize money paid per country (USD), by the players' countries
-- Each player's share counts for their own country.
-- ---------------------------------------------------------------------
SELECT c.name                     AS country,
       count(DISTINCT s.player_id) AS paid_players,
       sum(s.amount_usd)           AS prize_usd
FROM prize_payout_shares s
JOIN players p   ON p.player_id = s.player_id
JOIN countries c ON c.country_code = p.country_code
GROUP BY c.name
ORDER BY prize_usd DESC;
-- Check: the per-country total equals the total of all payouts (shares add up exactly).
SELECT (SELECT sum(amount_usd) FROM prize_payout_shares) AS shares_total,
       (SELECT sum(amount_usd) FROM prize_payouts)       AS payouts_total;

-- ---------------------------------------------------------------------
-- Q6. Matches that ended in a forfeit
-- ---------------------------------------------------------------------
SELECT m.match_id,
       tour.name           AS tournament,
       m.round_no,
       ft.name             AS forfeited_by,
       wt.name             AS awarded_to,
       m.ended_at
FROM matches m
JOIN tournaments tour ON tour.tournament_id = m.tournament_id
JOIN teams ft         ON ft.team_id = m.forfeit_team_id
JOIN teams wt         ON wt.team_id = m.winner_team_id
WHERE m.status = 'forfeit'
ORDER BY m.ended_at DESC;
-- Check: every forfeit has a forfeiting team that is not the winner.
SELECT count(*) AS forfeits,
       count(*) FILTER (WHERE forfeit_team_id IS NOT NULL AND forfeit_team_id <> winner_team_id) AS valid
FROM matches WHERE status = 'forfeit';

-- ---------------------------------------------------------------------
-- Q7. Average match duration per game (completed matches; forfeits excluded)
-- ---------------------------------------------------------------------
SELECT g.name                                                               AS game,
       count(*)                                                             AS matches,
       round(avg(extract(epoch FROM m.ended_at - m.started_at) / 60), 1)    AS avg_minutes,
       round(percentile_cont(0.5) WITHIN GROUP
             (ORDER BY extract(epoch FROM m.ended_at - m.started_at) / 60)::numeric, 1) AS median_minutes
FROM matches m
JOIN tournaments tour ON tour.tournament_id = m.tournament_id
JOIN games g          ON g.game_id = tour.game_id
WHERE m.status = 'completed'
GROUP BY g.name
ORDER BY avg_minutes DESC;
-- Check: no completed match has a missing or negative duration.
SELECT count(*) AS bad_durations FROM matches
WHERE status = 'completed' AND (started_at IS NULL OR ended_at IS NULL OR ended_at <= started_at);

-- ---------------------------------------------------------------------
-- Q8. Tournaments that ran over schedule, and by how much
-- ---------------------------------------------------------------------
SELECT tour.name,
       g.name                                        AS game,
       tour.bracket_size,
       tour.scheduled_end,
       tour.actual_end,
       tour.actual_end - tour.scheduled_end          AS overrun
FROM tournaments tour
JOIN games g ON g.game_id = tour.game_id
WHERE tour.actual_end > tour.scheduled_end
ORDER BY overrun DESC;
-- Check: share of completed tournaments that ran over.
SELECT count(*) FILTER (WHERE actual_end > scheduled_end) AS over_schedule,
       count(*)                                           AS completed,
       round(100.0 * count(*) FILTER (WHERE actual_end > scheduled_end) / count(*), 1) AS pct
FROM tournaments WHERE status = 'completed';
