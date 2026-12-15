-- =====================================================================
-- ArenaHub: e-sports tournament platform (single-elimination brackets)
-- D2 schema. Runs on an empty PostgreSQL 15+ database.
-- All timestamps are timestamptz (stored in UTC); money is USD numeric(12,2).
-- =====================================================================

-- EXCLUDE constraints that mix "=" on integers with "&&" on ranges need btree_gist.
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE SCHEMA IF NOT EXISTS arenahub;
SET search_path TO arenahub;

-- ---------------------------------------------------------------------
-- Reference data
-- ---------------------------------------------------------------------
CREATE TABLE countries (
    country_code  char(2)  PRIMARY KEY CHECK (country_code ~ '^[A-Z]{2}$'),
    name          text     NOT NULL UNIQUE
);

CREATE TABLE games (
    game_id           smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name              text     NOT NULL UNIQUE,
    players_per_team  smallint NOT NULL CHECK (players_per_team BETWEEN 1 AND 10)
);

-- ---------------------------------------------------------------------
-- People and teams
-- ---------------------------------------------------------------------
CREATE TABLE organisers (
    organiser_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          text    NOT NULL UNIQUE,
    email         text    NOT NULL UNIQUE CHECK (email LIKE '%_@_%'),
    country_code  char(2) NOT NULL REFERENCES countries
);

CREATE TABLE players (
    player_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    handle        text        NOT NULL UNIQUE,          -- in-game name, shown everywhere
    real_name     text        NOT NULL,
    country_code  char(2)     NOT NULL REFERENCES countries,
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE teams (
    team_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    game_id     smallint    NOT NULL REFERENCES games,
    name        text        NOT NULL,
    tag         text        NOT NULL CHECK (length(tag) BETWEEN 2 AND 5),
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (game_id, name),
    UNIQUE (team_id, game_id)          -- target for composite FKs that check "same game"
);

-- A player's membership history. left_at IS NULL means "still in the team".
CREATE TABLE team_memberships (
    membership_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    team_id        integer     NOT NULL REFERENCES teams,
    player_id      integer     NOT NULL REFERENCES players,
    joined_at      timestamptz NOT NULL,
    left_at        timestamptz,
    is_captain     boolean     NOT NULL DEFAULT false,
    CHECK (left_at IS NULL OR left_at > joined_at),
    -- Rule 4: a player is in at most one team at any moment.
    CONSTRAINT one_team_at_a_time EXCLUDE USING gist (
        player_id WITH =,
        tstzrange(joined_at, left_at, '[)') WITH &&
    ),
    -- A team has at most one captain at any moment.
    CONSTRAINT one_captain_at_a_time EXCLUDE USING gist (
        team_id WITH =,
        tstzrange(joined_at, left_at, '[)') WITH &&
    ) WHERE (is_captain)
);

-- ---------------------------------------------------------------------
-- Tournaments and registrations
-- ---------------------------------------------------------------------
CREATE TABLE tournaments (
    tournament_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organiser_id     integer       NOT NULL REFERENCES organisers,
    game_id          smallint      NOT NULL REFERENCES games,
    name             text          NOT NULL UNIQUE,
    host_country     char(2)       NOT NULL REFERENCES countries,
    bracket_size     smallint      NOT NULL CHECK (bracket_size IN (8, 16, 32, 64)),
    prize_pool_usd   numeric(12,2) NOT NULL CHECK (prize_pool_usd >= 0),
    status           text          NOT NULL DEFAULT 'registration'
                     CHECK (status IN ('registration', 'in_progress', 'completed', 'cancelled')),
    scheduled_start  timestamptz   NOT NULL,
    scheduled_end    timestamptz   NOT NULL,
    actual_start     timestamptz,
    actual_end       timestamptz,
    CHECK (scheduled_end > scheduled_start),
    CHECK (actual_end IS NULL OR (actual_start IS NOT NULL AND actual_end > actual_start)),
    CHECK (status <> 'completed' OR actual_end IS NOT NULL),
    UNIQUE (tournament_id, game_id)    -- target for the "same game" composite FK
);

CREATE TABLE registrations (
    tournament_id  integer     NOT NULL,
    team_id        integer     NOT NULL,
    game_id        smallint    NOT NULL,
    seed           smallint    NOT NULL CHECK (seed BETWEEN 1 AND 64),
    registered_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tournament_id, team_id),            -- rule 5: a team registers once
    UNIQUE (tournament_id, seed),                    -- rule 5: seeds are unique
    -- Both FKs share game_id, so a team can only enter a tournament of its own game.
    FOREIGN KEY (tournament_id, game_id) REFERENCES tournaments (tournament_id, game_id),
    FOREIGN KEY (team_id, game_id)       REFERENCES teams (team_id, game_id)
);

-- ---------------------------------------------------------------------
-- Matches: the bracket
-- ---------------------------------------------------------------------
-- One row per match. Round 1 has bracket_size/2 matches; the final is the last round.
-- The two teams of a match are rows in match_teams (one per side), not numbered columns.
-- next_match_id + next_side say where the winner goes in the next round.
CREATE TABLE matches (
    match_id             integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tournament_id        integer     NOT NULL REFERENCES tournaments,
    round_no             smallint    NOT NULL CHECK (round_no BETWEEN 1 AND 6),
    position             smallint    NOT NULL CHECK (position >= 1),
    next_match_id        integer,
    next_side            text        CHECK (next_side IN ('top', 'bottom')),
    status               text        NOT NULL DEFAULT 'pending'
                         CHECK (status IN ('pending', 'scheduled', 'live', 'disputed',
                                           'completed', 'forfeit')),
    scheduled_at         timestamptz,
    started_at           timestamptz,
    ended_at             timestamptz,
    winner_team_id       integer,
    forfeit_team_id      integer,
    result_confirmed_at  timestamptz,

    UNIQUE (tournament_id, round_no, position),        -- one match per bracket cell
    UNIQUE (match_id, tournament_id),                   -- target for match_teams' composite FK
    CONSTRAINT one_feeder_per_side UNIQUE (next_match_id, next_side),   -- rule 2
    CHECK ((next_match_id IS NULL) = (next_side IS NULL)),
    -- The next match must be in the same tournament (deferred: the generator inserts in any order).
    FOREIGN KEY (next_match_id, tournament_id) REFERENCES matches (match_id, tournament_id)
        DEFERRABLE INITIALLY DEFERRED,

    -- A finished match has a winner, an end time and a confirmation time; an open match has none.
    CONSTRAINT finished_has_result CHECK ((status IN ('completed', 'forfeit'))
           = (winner_team_id IS NOT NULL AND ended_at IS NOT NULL AND result_confirmed_at IS NOT NULL)),
    CONSTRAINT forfeit_status     CHECK ((status = 'forfeit') = (forfeit_team_id IS NOT NULL)),
    CONSTRAINT forfeit_not_winner CHECK (forfeit_team_id <> winner_team_id),
    CONSTRAINT valid_times        CHECK (ended_at IS NULL OR (started_at IS NOT NULL AND ended_at > started_at))
);

-- The two sides of a match. A side is filled when that team is known
-- (round 1 at the draw, later rounds when the earlier match is decided).
CREATE TABLE match_teams (
    match_id       integer  NOT NULL,
    side           text     NOT NULL CHECK (side IN ('top', 'bottom')),
    tournament_id  integer  NOT NULL,
    team_id        integer  NOT NULL,
    score          smallint CHECK (score >= 0),                 -- NULL until the result is in
    PRIMARY KEY (match_id, side),                               -- at most one team per side → at most 2 teams
    CONSTRAINT different_teams UNIQUE (match_id, team_id),      -- rule 3: a team can't play itself
    -- The match row and the tournament must agree.
    FOREIGN KEY (match_id, tournament_id) REFERENCES matches (match_id, tournament_id)
        ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED,
    -- Rule 3b: only teams registered in THIS tournament can play in it.
    FOREIGN KEY (tournament_id, team_id) REFERENCES registrations (tournament_id, team_id)
);

-- Rule 3: the winner and the forfeiting team must be one of the match's own teams.
-- (Added after match_teams exists; deferred so a match, its teams and its result can be
--  inserted in one transaction in any order.)
ALTER TABLE matches
    ADD CONSTRAINT winner_in_match FOREIGN KEY (match_id, winner_team_id)
        REFERENCES match_teams (match_id, team_id) DEFERRABLE INITIALLY DEFERRED,
    ADD CONSTRAINT forfeit_team_in_match FOREIGN KEY (match_id, forfeit_team_id)
        REFERENCES match_teams (match_id, team_id) DEFERRABLE INITIALLY DEFERRED;

-- Who actually played each match, for which team (keeps history correct after transfers).
CREATE TABLE match_players (
    match_id   integer NOT NULL,
    player_id  integer NOT NULL REFERENCES players,
    team_id    integer NOT NULL,
    PRIMARY KEY (match_id, player_id),                 -- a player plays once per match
    -- The player's team must be one of the two teams in this match.
    FOREIGN KEY (match_id, team_id) REFERENCES match_teams (match_id, team_id)
        ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED
);

-- Every captain's submitted result, kept for disputes (both captains submit).
-- Scores are from the submitting team's point of view.
CREATE TABLE result_submissions (
    submission_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    match_id         integer     NOT NULL,
    team_id          integer     NOT NULL,                       -- the submitting captain's team
    submitted_by     integer     NOT NULL REFERENCES players,
    own_score        smallint    NOT NULL CHECK (own_score >= 0),
    opponent_score   smallint    NOT NULL CHECK (opponent_score >= 0),
    submitted_at     timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT no_draws CHECK (own_score <> opponent_score),     -- elimination has no draws
    CONSTRAINT one_submission_per_team UNIQUE (match_id, team_id),
    -- Only a team that is in the match can submit for it.
    FOREIGN KEY (match_id, team_id) REFERENCES match_teams (match_id, team_id)
);

-- ---------------------------------------------------------------------
-- Leaderboard counters (deliberate denormalisation, see D2 note)
-- ---------------------------------------------------------------------
CREATE TABLE team_records (
    team_id     integer     PRIMARY KEY REFERENCES teams,
    wins        integer     NOT NULL DEFAULT 0 CHECK (wins >= 0),
    losses      integer     NOT NULL DEFAULT 0 CHECK (losses >= 0),
    updated_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Prize money
-- ---------------------------------------------------------------------
CREATE TABLE prize_payouts (
    payout_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tournament_id  integer       NOT NULL,
    team_id        integer       NOT NULL,
    placement      smallint      NOT NULL CHECK (placement >= 1),
    amount_usd     numeric(12,2) NOT NULL CHECK (amount_usd > 0),
    paid_at        timestamptz   NOT NULL,
    UNIQUE (tournament_id, team_id),                  -- one payout per team per tournament
    FOREIGN KEY (tournament_id, team_id) REFERENCES registrations (tournament_id, team_id)
);

CREATE TABLE prize_payout_shares (
    payout_id   integer       NOT NULL REFERENCES prize_payouts ON DELETE CASCADE,
    player_id   integer       NOT NULL REFERENCES players,
    amount_usd  numeric(12,2) NOT NULL CHECK (amount_usd > 0),
    PRIMARY KEY (payout_id, player_id)
);

-- Rule 6: the shares of a payout must add up to the payout, checked at COMMIT
-- (deferred), so a payout and its shares can be inserted in one transaction.
CREATE FUNCTION check_payout_shares() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_payout_id integer := COALESCE(NEW.payout_id, OLD.payout_id);
    v_total     numeric(12,2);
    v_shares    numeric(12,2);
BEGIN
    SELECT amount_usd INTO v_total FROM prize_payouts WHERE payout_id = v_payout_id;
    IF v_total IS NULL THEN            -- payout was deleted (shares cascade away)
        RETURN NULL;
    END IF;
    SELECT COALESCE(sum(amount_usd), 0) INTO v_shares
    FROM prize_payout_shares WHERE payout_id = v_payout_id;
    IF v_shares <> v_total THEN
        RAISE EXCEPTION 'payout %: shares add up to % but the payout is %',
                        v_payout_id, v_shares, v_total
              USING ERRCODE = 'check_violation';
    END IF;
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER payout_shares_add_up
    AFTER INSERT OR UPDATE OR DELETE ON prize_payout_shares
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_payout_shares();

CREATE CONSTRAINT TRIGGER payout_total_matches_shares
    AFTER INSERT OR UPDATE OF amount_usd ON prize_payouts
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_payout_shares();

-- ---------------------------------------------------------------------
-- Indexes for foreign keys that are looked up from the "other side".
-- Indexes added because of the 8 queries are in sql/indexes.sql (D3, with EXPLAIN before/after).
-- ---------------------------------------------------------------------
CREATE INDEX ON team_memberships (team_id);
CREATE INDEX ON registrations (team_id);
CREATE INDEX ON prize_payouts (team_id);
