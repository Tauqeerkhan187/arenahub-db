# D6. AI log: ArenaHub

AI assistant used: **Claude (claude.ai)** for design discussion, drafting and checking; the student made the design decisions and ran every script.

| # | Date | Prompt (summary) | What the AI produced | What was wrong / what I changed | How I checked it |
|---|---|---|---|---|---|
| 1 | 12 Dec | Gave Claude the final project brief and asked to start Case 3 (ArenaHub). | Asked three design questions before drafting: bracket format, whose country counts for prize money, folder vs Git. | I chose **single elimination**, **player's country with the prize split between players**, and a **GitHub repository**. These choices shaped D1 and the schema (`next_match_id`/`next_slot`, `prize_payout_shares`). | Checked the choices against the brief's 8 questions and the critical write. |
| 2 | 12 Dec | Asked for D1 requirements with numbers. | Draft of users, data, the 8 questions, volumes (~9,300 matches/year, 5,000 leaderboard reads/s) and the "must never happen" rules. | (to fill in: what you changed or questioned) | Checked that the match count follows from bracket size: a single-elimination bracket of *n* teams has *n − 1* matches (300 × 31 ≈ 9,300). |
| 3 | 12 Dec | Asked for a schema with all constraints that runs on empty Postgres. | `schema.sql` with 14 tables, composite FKs, EXCLUDE constraints, a deferred trigger for prize shares. | Constraint names were auto-generated (`matches_check1`), which is unreadable in errors and the demo. Named them (`different_teams`, `winner_in_match`, …). | Ran `schema.sql` on a new empty database (no errors), then `tests/constraint_tests.sql`. |
| 4 | 12 Dec | Asked for tests that try to break each rule. | `tests/constraint_tests.sql` with 11 cases. | **AI mistake:** test 9 assumed the next match would get `match_id = 3`, but the failed inserts in earlier tests had already used identity values, so the test failed for the wrong reason (a foreign key error instead of the `UNIQUE (next_match_id, next_slot)` error it was meant to show). Fixed by capturing the real id with `RETURNING … \gset`. | Re-ran: test 9 now fails with `one_feeder_per_slot`, as intended. All 11 tests give the expected result (`tests/constraint_tests_output.txt`). |
| 5 | | (next: seed data generator) | | | |
| 6 | | (next: the 8 queries) | | | |
| 7 | | (next: D4 critical write) | | | |
| 8 | | (next: ADR) | | | |
