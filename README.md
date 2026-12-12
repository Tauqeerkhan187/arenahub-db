# ArenaHub: e-sports tournament platform (database design)

Final project for *Basics of Databases* (Harbour.Space), Case 3.

Organisers run single-elimination tournaments for different games; teams of players register; matches form a bracket; results update a live leaderboard watched by thousands.

## Contents

| Deliverable | File |
|---|---|
| D1 Requirements | `docs/D1_requirements.md` |
| D2 Schema | `sql/schema.sql`, `docs/arenahub.dbml`, `docs/D2_schema.md` |
| D3 Data and queries | `data/` (generator), `sql/queries.sql` *(in progress)* |
| D4 Critical write | *(in progress)* |
| D5 Architecture decision | *(in progress)* |
| D6 AI log | `docs/D6_ai_log.md` |
| D7 Slides | *(in progress)* |

## Run it

```bash
createdb arenahub
psql -d arenahub -v ON_ERROR_STOP=1 -f sql/schema.sql       # creates schema "arenahub"

# Optional, on a separate throwaway database (the tests insert sample rows):
createdb arenahub_test
psql -d arenahub_test -v ON_ERROR_STOP=1 -f sql/schema.sql
psql -d arenahub_test -f tests/constraint_tests.sql          # each rule rejects bad data
```

Requires PostgreSQL 15+ (uses the `btree_gist` extension for EXCLUDE constraints; available on Supabase).
