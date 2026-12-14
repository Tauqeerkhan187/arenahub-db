# D4. Critical write: "A match result is reported exactly once"

**Requirement (brief):** both team captains submit the result, often at the same moment. The result must update both teams' records and advance the winner exactly once.

**Code:** `sql/critical_write.sql`, function `submit_result(match_id, own_score, opponent_score)`.
**Test:** `tests/d4/` (two sessions), output in `tests/d4/output.txt`.

## How it works (one transaction)

```
captain calls submit_result(6809, 3, 1)
 1. SELECT … FROM matches WHERE match_id = 6809 FOR UPDATE     ← the second captain WAITS here
 2. match open (scheduled/live)? caller = current captain of one of its teams?
 3. INSERT the claim into result_submissions                  ← UNIQUE (match_id, team_id)
 4. opponent's claim there?
      no                → return 'waiting for the other captain'
      yes, disagrees    → status 'disputed' (admin decides)
      yes, agrees       → apply ONCE:
                            scores + winner, status 'completed'
                            team_records: winner +1 win, loser +1 loss
                            lock next match, INSERT winner into its side    ← PK (match_id, side)
                            (final → tournament 'completed')
COMMIT
```

**Why exactly once:**
- **The row lock (`FOR UPDATE`) serialises the two captains of a match.** Under READ COMMITTED, the second transaction waits for the first to commit, then reads the latest committed data, so it sees the first claim. Exactly one of the two transactions finds **both** claims while the match is still open, and only that one applies the result.
- **After applying, the status is `completed`**, so any later call (a retry, a double click, a third submission) is rejected at step 2.
- **Constraints are a second safety net** even if the code had a bug: one claim per team (`one_submission_per_team`), a winner can only be inserted once into a next-match side (`match_teams` PK), and only one match feeds each side (`one_feeder_per_side`).
- **No deadlocks:** locks are always taken in the order "this match, then the next match" (lower round before higher round), so two transactions never wait for each other in a cycle. Locking the next match also means two semifinals finishing together can't both miss that the final now has two teams.
- **Isolation level:** READ COMMITTED (the Postgres default) is enough, because the lock makes the read-then-write safe. SERIALIZABLE would also work, but would make one captain's call fail with a serialization error that the app must retry.
- **Security:** the function is `SECURITY DEFINER` with a pinned `search_path`; the app role has **no** write privileges on any table, so this function is the only way results are written. The caller's identity comes from `app.player_id` (`current_player_id()`), never from a parameter.

## Two-session test (`tests/d4/`)

Match 6809: Team Zenith (captain 1553, record 40–29) vs Iron Dynasty (captain 1649, record 16–22).

| Time | Session A (Zenith captain) | Session B (Dynasty captain) |
|---|---|---|
| 18:39:29.270 | `submit_result(6809, 3, 1)` → **waiting for the other captain**; keeps the transaction open 5 s | |
| 18:39:30.764 | | `submit_result(6809, 1, 3)` → **blocked** on the match row lock |
| 18:39:34.278 | COMMIT | |
| 18:39:34.283 | | released 5 ms later → **confirmed: team 261 beat team 285 3-1** |

**Verified afterwards (`verify.sql`):** match completed once (Zenith 3–1); both claims stored; Zenith **41**–29 and Dynasty 16–**23** (each changed by exactly 1); Zenith inserted **once** into the top side of match 6812; a third submission is rejected ("match 6809 is completed, not open for results").

## The naive version breaks (`naive_session.sql` run twice at once)

`naive_submit_result()` reads the status **without a lock**, then writes (a 1-second gap simulates the app's work in between).

| | Session 1 | Session 2 |
|---|---|---|
| 18:39:51.631 | reads status `scheduled` | reads status `scheduled` |
| 18:39:52.6 | **applied** | **applied** |

Result: Saigon Dynasty **41 → 43** wins and Lion City Vortex **30 → 32** losses for **one** match: the result was counted twice. That is the lost-update / double-count anomaly from S5, and the `FOR UPDATE` lock is what prevents it. (`naive_restore.sql` puts the records back.)

## How to run the test yourself (DBeaver, two editors)

1. Open two SQL editors on the same connection and switch both to **manual commit** (the toolbar "Auto" → "Manual").
2. Editor 1: run `tests/d4/session_a.sql` as a script (Alt+X). It submits and sleeps 5 s before COMMIT.
3. Within those 5 s, editor 2: run `tests/d4/session_b.sql`. The `submit_result` line spins until editor 1 commits, then returns `confirmed`.
4. Run `tests/d4/verify.sql`.

(The test files use match 6809 from `seed.sql`; reload the seed to repeat the test.)
