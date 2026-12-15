# ArenaHub: e-sports tournament platform (database design)

Final project for *Basics of Databases* (Harbour.Space, December 2026), Case 3. **Status: complete.**

Organisers run single-elimination tournaments for different games; teams of players register; matches form a bracket; both captains report each result; a live leaderboard is watched by thousands during finals.

**Built on:** PostgreSQL 17 (Supabase) and PostgreSQL 16 (local), Python 3 for the data generator.

## Highlights

| | Result |
|---|---|
| Schema | 15 tables, 3NF with documented deviations; business rules enforced by keys, CHECK, EXCLUDE and deferred constraints (15 constraint tests) |
| Data | 300 tournaments, 6,813 matches, 60,062 lineup rows, reproducible from a fixed random seed |
| Queries | the 8 required questions, each with a check query; all checks pass |
| Indexes | Q2 6.7 → 0.53 ms, Q6 0.62 → 0.13 ms; one candidate index rejected because EXPLAIN showed it unused |
| Critical write | a match result is applied exactly once: tested with two concurrent sessions on Supabase (the second captain waited 3.57 s for the first one's lock); the naive version without a lock counted one match twice |
| Security | app and analyst roles, column-level grants, row-level security on captains' claims and prize shares (11 security tests on Supabase) |
| Architecture | ADR: the 5,000 reads/s leaderboard is served from a 1-second Redis cache in front of Postgres (~5 queries/s instead of 5,000) |

## Deliverables

| | Deliverable | Files |
|---|---|---|
| D1 | Requirements | `docs/D1_requirements.md` |
| D2 | Schema (revised after Checkpoint 1: `match_teams` replaces numbered columns) | `sql/schema.sql`, `docs/arenahub.dbml`, `docs/arenahub_diagram.png`, `docs/D2_schema.md` |
| D3 | Data, queries and indexes | `data/generate_seed.py` → `sql/seed.sql`, `sql/queries.sql`, `sql/indexes.sql`, `docs/D3_data_queries.md` |
| D4 | Critical write | `sql/critical_write.sql`, `tests/d4/`, `docs/D4_critical_write.md` |
| D5 | Architecture decision record | `docs/D5_adr.md` |
| D6 | AI log | `docs/D6_ai_log.md` |
| D7 | Slides (10 min) | https://claude.ai/artifact/TmFaCK7BndcuBJrVoxCg6N |
| + | Security: roles, privileges, RLS | `sql/security.sql`, `tests/security_tests.sql` |

## Repository layout

```
arenahub-db/
├── README.md
├── data/
│   └── generate_seed.py          # writes sql/seed.sql (fixed seed 187: same data every run)
├── docs/
│   ├── D1_requirements.md
│   ├── D2_schema.md
│   ├── D3_data_queries.md
│   ├── D4_critical_write.md
│   ├── D5_adr.md
│   ├── D6_ai_log.md
│   ├── arenahub.dbml             # paste into dbdiagram.io
│   └── arenahub_diagram.png
├── sql/
│   ├── schema.sql                # 1. tables and constraints
│   ├── seed.sql                  # 2. data
│   ├── indexes.sql               # 3. indexes from D3
│   ├── security.sql              # 4. roles, grants, RLS
│   ├── critical_write.sql        # 5. submit_result()
│   └── queries.sql               # the 8 queries with checks
└── tests/
    ├── constraint_tests.sql      # run on an EMPTY database (see below)
    ├── security_tests.sql
    ├── explain_before_after.sql
    ├── *_output*.txt             # recorded outputs (local and Supabase)
    └── d4/                       # two-session test: session_a, session_b, verify, reset, naive_*
```

## Install

Requires PostgreSQL 15+ with the `btree_gist` extension (available on Supabase). Run the files **in this order**:

```bash
psql "<connection>" -v ON_ERROR_STOP=1 \
  -f sql/schema.sql -f sql/seed.sql -f sql/indexes.sql -f sql/security.sql -f sql/critical_write.sql
psql "<connection>" -f sql/queries.sql
```

Everything is created in its own schema, `arenahub`, so it does not touch other schemas in the same database. To reinstall from scratch: `DROP SCHEMA arenahub CASCADE;` first.

On Supabase, `seed.sql` ends with `ANALYZE`, which prints harmless "permission denied to analyze pg_…" warnings for Supabase's system tables; the `arenahub` tables are analysed normally.

To regenerate the data: `python3 data/generate_seed.py`.

## Tests

The test files use psql commands (`\echo`, `\gset`, `\i`), so run them with **psql**, not DBeaver.

```bash
psql "<connection>" -f tests/security_tests.sql        # 11 tests: RLS, column grants, no direct writes
psql "<connection>" -f tests/explain_before_after.sql  # index EXPLAIN ANALYZE before/after

# Constraint tests insert their own rows: run them on a separate EMPTY database
createdb arenahub_test
psql -d arenahub_test -f sql/schema.sql -f tests/constraint_tests.sql
```

**D4 two-session test** (two terminals, from the repository folder):

1. Terminal 2: `psql "<connection>"`, then type `\i tests/d4/session_b.sql` **without pressing Enter**.
2. Terminal 1: `psql "<connection>" -f tests/d4/session_a.sql`. When it prints `waiting for the other captain`, press Enter in terminal 2: it blocks until terminal 1 commits, then prints `confirmed`.
3. Terminal 2: `\i tests/d4/verify.sql`, then `\i tests/d4/reset.sql` to put match 6809 back to live and repeat.

(In psql, `\cd` needs a full path such as `/home/<user>/arenahub-db`; `~` is not expanded.)

## AI use

AI assistants (Claude, ChatGPT) were used for discussion, drafts and an "attack the AI's code" exercise. Every decision, test run and number was checked against the database; 12 entries, including 6 AI mistakes found and fixed, are in `docs/D6_ai_log.md`.
