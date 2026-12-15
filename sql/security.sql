-- =====================================================================
-- ArenaHub: roles, privileges and row-level security.
-- Run after schema.sql (and seed.sql). Safe to re-run.
--
-- Who connects how:
--   arenahub_app      the web backend. Reads public data; writes results ONLY through
--                     submit_result() (critical_write.sql). Never the table owner.
--   arenahub_analyst  staff reports (Q3-Q8): read-only, sees all rows.
--   (owner)           the role that ran schema.sql (postgres). Used for migrations only;
--                     owners bypass RLS, which is why the app must never connect as the owner.
--
-- Identity: the backend authenticates the player, then sets it for the transaction:
--   SELECT set_config('app.player_id', '<id>', true);
-- On Supabase the same helper would read auth.uid() from the verified login token instead,
-- so a compromised app could not pretend to be another player (see docs/D5_adr.md).
-- =====================================================================
SET search_path TO arenahub;

-- ---------------------------------------------------------------- roles
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'arenahub_app') THEN
        CREATE ROLE arenahub_app NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'arenahub_analyst') THEN
        CREATE ROLE arenahub_analyst NOLOGIN;
    END IF;
END $$;

-- Let the admin account switch into these roles for testing (SET ROLE). In production a
-- separate LOGIN user is created per service and granted one of these roles.
GRANT arenahub_app, arenahub_analyst TO CURRENT_USER;

-- ---------------------------------------------------------------- who am I?
CREATE OR REPLACE FUNCTION current_player_id() RETURNS integer
LANGUAGE sql STABLE
AS $$ SELECT NULLIF(current_setting('app.player_id', true), '')::integer $$;

-- Is the current player the captain of this team right now?
CREATE OR REPLACE FUNCTION is_current_captain(p_team_id integer) RETURNS boolean
LANGUAGE sql STABLE
AS $$
    SELECT EXISTS (
        SELECT 1 FROM arenahub.team_memberships tm
        WHERE tm.team_id = p_team_id
          AND tm.player_id = arenahub.current_player_id()
          AND tm.is_captain
          AND tm.joined_at <= now()
          AND (tm.left_at IS NULL OR tm.left_at > now()))
$$;

-- ---------------------------------------------------------------- privileges
-- Start from nothing: nobody but the owner can see the schema.
REVOKE ALL ON SCHEMA arenahub FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA arenahub FROM PUBLIC, arenahub_app, arenahub_analyst;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA arenahub FROM PUBLIC;

GRANT USAGE ON SCHEMA arenahub TO arenahub_app, arenahub_analyst;
GRANT EXECUTE ON FUNCTION current_player_id(), is_current_captain(integer)
    TO arenahub_app, arenahub_analyst;

-- The app reads public tournament data ...
GRANT SELECT ON countries, games, organisers, teams, team_memberships, tournaments,
                registrations, matches, match_teams, match_players, team_records,
                prize_payouts, result_submissions, prize_payout_shares
    TO arenahub_app;
-- ... but not players' real names (personal data): column-level grant.
GRANT SELECT (player_id, handle, country_code, created_at) ON players TO arenahub_app;
-- No INSERT/UPDATE/DELETE on any table: results go through submit_result() only.

-- Analysts read everything (reports), but cannot change anything.
GRANT SELECT ON ALL TABLES IN SCHEMA arenahub TO arenahub_analyst;

-- ---------------------------------------------------------------- row-level security
-- 1. Result submissions: before a match is confirmed, a captain may only see their OWN
--    team's claim (otherwise they could copy or deliberately contradict the opponent).
--    After confirmation both claims are public.
ALTER TABLE result_submissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS submissions_app_read ON result_submissions;
CREATE POLICY submissions_app_read ON result_submissions
    FOR SELECT TO arenahub_app
    USING (
        is_current_captain(team_id)
        OR EXISTS (SELECT 1 FROM matches m
                   WHERE m.match_id = result_submissions.match_id
                     AND m.status IN ('completed', 'forfeit'))
    );

DROP POLICY IF EXISTS submissions_analyst_read ON result_submissions;
CREATE POLICY submissions_analyst_read ON result_submissions
    FOR SELECT TO arenahub_analyst USING (true);

-- 2. Prize shares: how much each player earned is private to that player.
--    (Team payouts per placing stay public in prize_payouts.)
ALTER TABLE prize_payout_shares ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS shares_own_only ON prize_payout_shares;
CREATE POLICY shares_own_only ON prize_payout_shares
    FOR SELECT TO arenahub_app
    USING (player_id = current_player_id());

DROP POLICY IF EXISTS shares_analyst_read ON prize_payout_shares;
CREATE POLICY shares_analyst_read ON prize_payout_shares
    FOR SELECT TO arenahub_analyst USING (true);

-- No INSERT/UPDATE/DELETE policies exist, so with RLS enabled those are denied for
-- every non-owner role even if a GRANT were added by mistake later.
