-- =====================================================================
-- ArenaHub D4: the critical write. "A match result is reported exactly once"
--
-- Both team captains submit the result, often at the same moment. The result must
-- update both teams' records and advance the winner exactly once.
--
-- submit_result(match, own_score, opponent_score) is the ONLY way the app writes results.
-- Steps (one transaction):
--   1. Lock the match row (SELECT ... FOR UPDATE). A second captain submitting at the same
--      moment WAITS here until the first transaction commits, then sees its submission.
--   2. Check the match is open (scheduled/live) and the caller is the current captain of
--      one of its two teams (identity from app.player_id, see security.sql).
--   3. Store the captain's claim (UNIQUE (match_id, team_id): one claim per team).
--   4. If the opponent has not submitted yet: stop, "waiting".
--      If the two claims disagree: mark the match 'disputed' for an admin.
--      If they agree: confirm ONCE, in this same transaction:
--        - write the scores and the winner, status 'completed'
--        - winner +1 win, loser +1 loss in team_records
--        - put the winner into its side of the next match (PK (match_id, side) makes a
--          second advance impossible); lock the next match first so two semifinals
--          finishing together cannot both miss that the final now has two teams.
--   Because step 1 serialises the two captains, exactly one of them sees both claims
--   while the match is still open, and only that transaction applies the result.
--   Any later call finds the match no longer open and is rejected.
--
-- Lock order is always "this match, then the next match" (a lower round before a higher
-- round), so two transactions can never wait for each other in a cycle (no deadlock).
-- =====================================================================
SET search_path TO arenahub;

CREATE OR REPLACE FUNCTION submit_result(
    p_match_id       integer,
    p_own_score      smallint,
    p_opponent_score smallint
) RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER                              -- runs with the owner's rights: the app itself has no write grants
SET search_path = arenahub, pg_temp           -- pinned, so a caller can't swap in look-alike tables
AS $$
DECLARE
    v_player     integer := current_player_id();
    v_match      matches%ROWTYPE;
    v_team       integer;                      -- the caller's team in this match
    v_opp_team   integer;
    v_mine       result_submissions%ROWTYPE;
    v_theirs     result_submissions%ROWTYPE;
    v_winner     integer;
    v_loser      integer;
    v_next_teams integer;
BEGIN
    IF v_player IS NULL THEN
        RAISE EXCEPTION 'not signed in' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF p_own_score IS NULL OR p_opponent_score IS NULL OR p_own_score = p_opponent_score THEN
        RAISE EXCEPTION 'scores must be two different non-negative numbers' USING ERRCODE = 'check_violation';
    END IF;

    -- 1. Lock the match. A concurrent submission for the same match waits here.
    SELECT * INTO v_match FROM matches WHERE match_id = p_match_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'match % does not exist', p_match_id USING ERRCODE = 'no_data_found';
    END IF;

    -- 2. Is the match open, and is the caller a current captain of one of its teams?
    IF v_match.status NOT IN ('scheduled', 'live') THEN
        RAISE EXCEPTION 'match % is %, not open for results', p_match_id, v_match.status
              USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;

    SELECT mt.team_id INTO v_team
    FROM match_teams mt
    WHERE mt.match_id = p_match_id AND is_current_captain(mt.team_id);
    IF v_team IS NULL THEN
        RAISE EXCEPTION 'player % is not the captain of a team in match %', v_player, p_match_id
              USING ERRCODE = 'insufficient_privilege';
    END IF;

    SELECT team_id INTO v_opp_team FROM match_teams
    WHERE match_id = p_match_id AND team_id <> v_team;

    -- 3. Store this captain's claim (one per team per match).
    BEGIN
        INSERT INTO result_submissions (match_id, team_id, submitted_by, own_score, opponent_score)
        VALUES (p_match_id, v_team, v_player, p_own_score, p_opponent_score)
        RETURNING * INTO v_mine;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'your team already submitted a result for match %', p_match_id
              USING ERRCODE = 'unique_violation';
    END;

    -- 4. Has the opponent submitted?
    SELECT * INTO v_theirs FROM result_submissions
    WHERE match_id = p_match_id AND team_id = v_opp_team;
    IF NOT FOUND THEN
        RETURN 'waiting for the other captain';
    END IF;

    -- Do the two claims agree? (my score = their opponent score, and the other way round)
    IF v_mine.own_score <> v_theirs.opponent_score OR v_mine.opponent_score <> v_theirs.own_score THEN
        UPDATE matches SET status = 'disputed' WHERE match_id = p_match_id;
        RETURN 'disputed: the claims differ, sent to an admin';
    END IF;

    -- They agree: confirm the result exactly once.
    IF v_mine.own_score > v_mine.opponent_score THEN
        v_winner := v_team;     v_loser := v_opp_team;
    ELSE
        v_winner := v_opp_team; v_loser := v_team;
    END IF;

    UPDATE match_teams SET score = v_mine.own_score      WHERE match_id = p_match_id AND team_id = v_team;
    UPDATE match_teams SET score = v_mine.opponent_score WHERE match_id = p_match_id AND team_id = v_opp_team;

    UPDATE matches
    SET status              = 'completed',
        winner_team_id      = v_winner,
        started_at          = COALESCE(started_at, LEAST(scheduled_at, now() - interval '1 minute')),
        ended_at            = now(),
        result_confirmed_at = now()
    WHERE match_id = p_match_id;

    INSERT INTO team_records (team_id, wins, losses, updated_at) VALUES (v_winner, 1, 0, now())
    ON CONFLICT (team_id) DO UPDATE SET wins = team_records.wins + 1, updated_at = now();
    INSERT INTO team_records (team_id, wins, losses, updated_at) VALUES (v_loser, 0, 1, now())
    ON CONFLICT (team_id) DO UPDATE SET losses = team_records.losses + 1, updated_at = now();

    -- Advance the winner.
    IF v_match.next_match_id IS NOT NULL THEN
        PERFORM 1 FROM matches WHERE match_id = v_match.next_match_id FOR UPDATE;   -- lock next match
        INSERT INTO match_teams (match_id, side, tournament_id, team_id)
        VALUES (v_match.next_match_id, v_match.next_side, v_match.tournament_id, v_winner);
        SELECT count(*) INTO v_next_teams FROM match_teams WHERE match_id = v_match.next_match_id;
        IF v_next_teams = 2 THEN
            UPDATE matches SET status = 'scheduled'
            WHERE match_id = v_match.next_match_id AND status = 'pending';
        END IF;
    ELSE
        -- That was the final: the tournament is over.
        UPDATE tournaments
        SET status = 'completed', actual_end = now(), actual_start = COALESCE(actual_start, scheduled_start)
        WHERE tournament_id = v_match.tournament_id;
    END IF;

    RETURN format('confirmed: team %s beat team %s %s-%s',
                  v_winner, v_loser,
                  greatest(v_mine.own_score, v_mine.opponent_score),
                  least(v_mine.own_score, v_mine.opponent_score));
END $$;

REVOKE ALL ON FUNCTION submit_result(integer, smallint, smallint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION submit_result(integer, smallint, smallint) TO arenahub_app;


-- ---------------------------------------------------------------------
-- For comparison only (tests/d4_*): the NAIVE version an inexperienced developer writes.
-- It reads the status WITHOUT a lock, then applies the result. When both captains submit
-- at the same moment, both read 'live', both apply, and the records are counted twice.
-- Not granted to the app.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION naive_submit_result(p_match_id integer, p_winner integer, p_loser integer)
RETURNS text
LANGUAGE plpgsql
SET search_path = arenahub, pg_temp
AS $$
DECLARE
    v_status text;
BEGIN
    SELECT status INTO v_status FROM matches WHERE match_id = p_match_id;   -- no FOR UPDATE
    IF v_status NOT IN ('scheduled', 'live') THEN
        RETURN 'already applied';
    END IF;
    PERFORM pg_sleep(1);   -- the gap between "check" and "write" where the other captain slips in
    UPDATE team_records SET wins   = wins + 1   WHERE team_id = p_winner;
    UPDATE team_records SET losses = losses + 1 WHERE team_id = p_loser;
    UPDATE matches SET status = 'completed', winner_team_id = p_winner,
                       started_at = COALESCE(started_at, now() - interval '1 minute'),
                       ended_at = now(), result_confirmed_at = now()
    WHERE match_id = p_match_id;
    RETURN 'applied';
END $$;
REVOKE ALL ON FUNCTION naive_submit_result(integer, integer, integer) FROM PUBLIC;
