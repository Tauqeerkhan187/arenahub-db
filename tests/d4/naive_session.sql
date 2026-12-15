-- D4 contrast: the NAIVE version (no lock). Run this file in TWO sessions at the same time.
-- Both captains report that Saigon Dynasty (263) beat Lion City Vortex (289) in match 6811.
-- Run on a throwaway copy only: it corrupts the records on purpose. naive_restore.sql undoes it.
SET search_path TO arenahub;
SELECT clock_timestamp()::time(3) AS started, naive_submit_result(6811, 263, 289) AS result,
       clock_timestamp()::time(3) AS finished;
