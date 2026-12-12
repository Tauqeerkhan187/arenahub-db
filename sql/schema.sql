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
-- Round 1 has bracket_size/2 matches; the final is the last round.
-- next_match_id + next_slot say where the winner goes (slot 1 = team1, slot 2 = team2).
-- team1_id/team2_id stay NULL until the earlier match is decided.
CREATE TABLE matches (
    match_id             integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tournament_id        integer     NOT NULL REFERENCES tournaments,
    round_no             smallint    NOT NULL CHECK (round_no BETWEEN 1 AND 6),
    position             smallint    NOT NULL CHECK (position >= 1),
    team1_id             integer,
    team2_id             integer,
    next_match_id        integer     REFERENCES matches,
    next_slot            smallint    CHECK (next_slot IN (1, 2)),
    status               text        NOT NULL DEFAULT 'pending'
                         CHECK (status IN ('pending', 'scheduled', 'live', 'completed', 'forfeit')),
    scheduled_at         timestamptz,
    started_at           timestamptz,
    ended_at             timestamptz,
    team1_score          smallint    CHECK (team1_score >= 0),
    team2_score          smallint    CHECK (team2_score >= 0),
    winner_team_id       integer,
    forfeit_team_id      integer,
    result_confirmed_at  timestamptz,

    UNIQUE (tournament_id, round_no, position),      -- one match per bracket cell
    CONSTRAINT one_feeder_per_slot UNIQUE (next_match_id, next_slot),   -- rule 2: each slot is fed by exactly one match
    CHECK ((next_match_id IS NULL) = (next_slot IS NULL)),

    -- Teams must be registered in THIS tournament.
    FOREIGN KEY (tournament_id, team1_id)       REFERENCES registrations (tournament_id, team_id),
    FOREIGN KEY (tournament_id, team2_id)       REFERENCES registrations (tournament_id, team_id),
    FOREIGN KEY (tournament_id, winner_team_id) REFERENCES registrations (tournament_id, team_id),

    -- Rule 3: different teams; the winner and the forfeiting team are one of them.
    CONSTRAINT different_teams    CHECK (team1_id <> team2_id),
    CONSTRAINT winner_in_match    CHECK (winner_team_id IS NULL OR winner_team_id IN (team1_id, team2_id)),
    CONSTRAINT forfeit_team_valid CHECK (forfeit_team_id IS NULL OR (forfeit_team_id IN (team1_id, team2_id)
                                                          AND forfeit_team_id <> winner_team_id)),

    -- A finished match has a winner, an end time and a confirmation time; an open match has none.
    CONSTRAINT finished_has_result CHECK ((status IN ('completed', 'forfeit'))
           = (winner_team_id IS NOT NULL AND ended_at IS NOT NULL AND result_confirmed_at IS NOT NULL)),
    CONSTRAINT forfeit_status     CHECK ((status = 'forfeit') = (forfeit_team_id IS NOT NULL)),
    CONSTRAINT teams_known        CHECK (status = 'pending' OR (team1_id IS NOT NULL AND team2_id IS NOT NULL)),
    CONSTRAINT completed_has_score CHECK (status <> 'completed' OR (team1_score IS NOT NULL AND team2_score IS NOT NULL
                                     AND team1_score <> team2_score)),
    CONSTRAINT valid_times        CHECK (ended_at IS NULL OR (started_at IS NOT NULL AND ended_at > started_at))
);

-- Who actually played each match, for which team (keeps history correct after transfers).
CREATE TABLE match_players (
    match_id   integer NOT NULL REFERENCES matches ON DELETE CASCADE,
    player_id  integer NOT NULL REFERENCES players,
    team_id    integer NOT NULL REFERENCES teams,
    PRIMARY KEY (match_id, player_id)                 -- a player plays once per match
);

-- Every captain's submitted result, kept for disputes (both captains submit).
CREATE TABLE result_submissions (
    submission_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    match_id         integer     NOT NULL REFERENCES matches,
    team_id          integer     NOT NULL REFERENCES teams,     -- the submitting captain's team
    submitted_by     integer     NOT NULL REFERENCES players,
    winner_team_id   integer     NOT NULL REFERENCES teams,
    team1_score      smallint    NOT NULL CHECK (team1_score >= 0),
    team2_score      smallint    NOT NULL CHECK (team2_score >= 0),
    is_forfeit       boolean     NOT NULL DEFAULT false,
    submitted_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (match_id, team_id)                        -- one submission per team per match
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
-- Indexes that every foreign key lookup needs (query-specific indexes are added in D3)
-- ---------------------------------------------------------------------
CREATE INDEX ON team_memberships (team_id);
CREATE INDEX ON registrations (team_id);
CREATE INDEX ON match_players (player_id);
CREATE INDEX ON result_submissions (match_id);
CREATE INDEX ON prize_payouts (team_id);
CREATE INDEX ON prize_payout_shares (player_id);
