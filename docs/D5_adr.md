# ADR-1: Serve the live leaderboard from a 1-second Redis cache in front of Postgres

**Status:** Accepted · **Date:** 15 Dec 2026 · **Case:** ArenaHub (twist: live leaderboard read 5,000 times per second during finals)

## Context

During finals, viewers refresh the live leaderboard (each game's top teams by wins and win rate, from `team_records`) **5,000 times per second** (D1). The numbers behind it change rarely:

| Fact (from D1 and D3) | Number |
|---|---|
| Leaderboard reads at peak | **5,000 / s** |
| Results confirmed at peak (the only thing that changes the leaderboard) | ~150 matches on a final day → **at most ~1 per second** |
| Teams per game (whole leaderboard) | 64 teams; a top-10 page is < 5 KB |
| Freshness required | ≤ **2 s** after a result is confirmed |
| Must never happen (rule 7) | the leaderboard shows a result the database later rejects |
| One leaderboard query on Postgres (seed data, `team_records` ⋈ `teams`, one game; measured with EXPLAIN ANALYZE) | **0.2–0.5 ms** to execute, plus a network round trip and a connection per request |
| Database connections on our Supabase plan | a few dozen, shared with result submissions and brackets |

So reads outnumber writes about **5,000 to 1**, and 5,000 viewers in the same second all ask for **the same answer**. Postgres stays the system of record for results (D4 makes every confirmed result exact). The question is only how to *serve* those reads.

## Options considered

1. **Postgres only: every viewer request runs the query (with an index on `team_records`).**
   - Pros: one system; always exactly current; nothing new to run.
   - Cons: the query itself is cheap (0.2–0.5 ms), but 5,000 of them per second is still 1–2.5 CPU-seconds every second, spent recomputing the same 10 rows. The real limit is **connections**: every request needs one, our plan has a few dozen shared with the critical write, and a final could make **result submission** wait for a free connection, the one thing that must stay reliable. Scaling means a bigger server or read replicas, which costs money and adds replication lag anyway.

2. **Redis sorted set kept in sync with every result (`ZINCRBY leaderboard:<game> 1 <team>` when a match is confirmed).**
   - Pros: sub-millisecond reads, ~100,000 ops/s on one Redis node (S7); always up to date.
   - Cons: **dual write**. The D4 transaction commits in Postgres and then the app must update Redis. If the app crashes between the two, or the Postgres transaction rolls back after Redis was updated, the leaderboard is **wrong** (breaks rule 7) until someone rebuilds it. Doing it safely needs an outbox table and a worker: more moving parts. Win rates and tie rules also have to be duplicated in application code.

3. **Cache-aside with a short TTL: the app caches the leaderboard result in Redis for 1 second.** On a cache miss, one request runs the Postgres query and stores the JSON with `SET leaderboard:<game> <json> EX 1`; all other requests in that second read the cached copy.
   - Pros: Postgres answers **at most 1 query per second per game** (5 games → ~5 queries/s instead of 5,000), so result submissions keep their connections. The cache only ever holds data **read from committed Postgres rows**, so it can be up to ~1 s behind but **never wrong** (rule 7). No dual writes, no outbox; the ranking logic stays in one SQL query. Easy to explain and to turn off (fall back to option 1).
   - Cons: viewers may see a result up to ~1 s late (within the 2 s requirement). When a key expires, several requests can miss at once ("cache stampede"), which we limit with a short lock (`SET … NX`) so only one refills it. Adds Redis to operate.

## Decision

We choose **option 3: a 1-second cache-aside in Redis, with Postgres as the single source of truth.** The main reason: 5,000 viewers per second ask the same question whose answer changes about once a second, so computing it once per second gives the same answer to everyone, cuts database load by ~1,000×, and cannot show a wrong result because it only caches committed data. Options 1 and 2 each meet the speed need, but option 1 risks the critical write during finals, and option 2 risks rule 7 through dual writes.

## Consequences

- **Easier:** finals traffic no longer reaches Postgres (~5 queries/s), so `submit_result()` keeps fast, reliable connections. The leaderboard query and its tie-breaking live in one place (SQL). The cache can be emptied at any time with no data loss.
- **Harder:** one more service (Redis) to run, secure (no public access, password, TLS) and monitor. The app needs a "refill lock" to avoid a stampede on expiry. Developers must remember the leaderboard is up to 1 s behind (fine for viewers, not for the bracket logic, which always reads Postgres).
- **Backups and failure:** Redis holds only a 1-second copy, so it needs **no backup**; if it is lost, the next request rebuilds it from Postgres. If Redis is **down**, the app reads Postgres directly for the leaderboard, rate-limited (for example 50 queries/s), and shows the last good copy to everyone else; result submission never touches Redis, so the critical write keeps working. Postgres (Supabase) is backed up by the provider: daily backups on the current plan (up to 24 h of data could be lost), point-in-time recovery (a few minutes) before a real launch. **Who fixes it:** the platform's backend developer on call during finals; the runbook is "empty the cache key, check Postgres connections, fall back to direct reads".
- **Operate and monitor:** cache hit rate (expect > 99.9% at peak), refill query time (alert > 50 ms), Redis memory and latency, Postgres connection count during finals, and the age of the cached leaderboard (alert if > 2 s, which would break the freshness need).
- **What would make us revisit this:**
  - leaderboards become **personalised** per viewer (cache hit rate collapses) → precompute per segment, or option 2 with an outbox;
  - confirmed results grow well beyond **~1 per second** per game, or freshness must be **< 1 s** → push updates to viewers (option 2 with an outbox, plus WebSocket / pub-sub);
  - reads grow past what one Redis node serves (~100,000/s) → put a CDN in front of the JSON endpoint with the same 1 s TTL.
