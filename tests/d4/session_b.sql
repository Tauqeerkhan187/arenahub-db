-- D4 test, SESSION B: captain of Iron Dynasty (player 1649) submits at the same moment.
-- Start this while session A is still sleeping: its submit_result() call WAITS on the
-- match row lock, then continues as soon as A commits, sees A's claim and confirms.
SET search_path TO arenahub;
BEGIN;
SET LOCAL ROLE arenahub_app;
SELECT set_config('app.player_id', '1649', true);
SELECT clock_timestamp()::time(3) AS b_submits_at;
SELECT submit_result(6809, 1::smallint, 3::smallint) AS b_result,
       clock_timestamp()::time(3) AS b_returns_at;
COMMIT;
