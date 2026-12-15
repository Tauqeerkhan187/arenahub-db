-- D4 test, SESSION A: captain of Team Zenith (player 1553) submits Zenith 3-1.
-- Start this first. It holds its transaction open for 5 seconds before COMMIT,
-- so session B (started during those 5 seconds) has to wait for it.
SET search_path TO arenahub;
BEGIN;
SET LOCAL ROLE arenahub_app;                          -- connect as the app, not the owner
SELECT set_config('app.player_id', '1553', true);      -- the logged-in captain
SELECT clock_timestamp()::time(3) AS a_submits_at, submit_result(6809, 3::smallint, 1::smallint) AS a_result;
SELECT pg_sleep(5);                                    -- keep the transaction (and the row lock) open
SELECT clock_timestamp()::time(3) AS a_commits_at;
COMMIT;
