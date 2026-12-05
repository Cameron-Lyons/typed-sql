# Typed SQL for Bend

Turn a directory of SQL queries into typed Bend functions for SQLite and PostgreSQL. The checker verifies schemas (single DDL snapshots or ordered `ALTER TABLE` migration directories) offline, generates typed parameter bindings and row decoders, and ships a production runtime with connection pooling, PostgreSQL prepared-statement caching, savepoints, `DATABASE_URL` + Unix domain socket support, and transactional up/down migrations.

The checker, generator, CLI, runtime adapters, URL parser, and migration runner are written in Bend 2 with **zero `@unsafe`** across the repository. SQLite uses `bend-kit-sqlite` (requires system `libsqlite3` >= 3.35.0 for `RETURNING` and `NULLS FIRST`/`NULLS LAST`). PostgreSQL uses `bend-kit-postgres` over TCP, TLS (`verify-full`), or POSIX Unix domain sockets (`effs/unix_connect.{c,js}`). Tested with Bend 2.0.40. [bend-kit](https://github.com/paymog/bend-kit)

## Try it with SQLite

Run these commands from this folder. The example uses its migrations directory (or first migration file) as the schema and seeds a book.

```sh
bend main.bend -o typed-sql
./typed-sql check examples/migrations examples/queries
./typed-sql generate examples/migrations examples/queries examples/queries.bend
./typed-sql migrate sqlite catalog.db examples/migrations
bend examples/catalog.bend catalog.db "Invisible Cities"
```

The example prints the book's title, author, and print status. Running the migration command again reports `Applied 0 migrations.` Check the installed CLI version with `./typed-sql --version` (or `-V`, reporting `typed-sql 1.0.0`), and print usage with `./typed-sql --help` (or `-h` / `help`). You can also invoke any CLI command directly with `bend main.bend`; pass `--` before CLI flags so Bend forwards them (for example `bend main.bend -- generate --check examples/migrations examples/queries examples/queries.bend .` or `bend main.bend -- --version`).

## Write a query

Give each query its own `.sql` file. The filename supplies the function name. For example, `find_book.sql` contains:

```sql
SELECT title, author, in_print FROM books WHERE title = :title;
```

Its generated interface is shown below. Both drivers bind parameters separately from SQL and validate result column types (strict SQLite storage-class guards and PostgreSQL column OID validation).

```bend
type Row_find_book is Data:
  Row_find_book{col_title: String, col_author: Maybe<&2, String>, col_in_print: Bool}

def q_find_book(db: R.Db, p_title: String) -> IO(R.Outcome<List<&2, Row_find_book>>):
  # Generated implementation in examples/queries.bend
```

A successful call returns `R.Good{db, value}`. Pass the returned session to the next call or close it with `R.close`. A database or decoding error returns `R.Bad{db, message}`. A lost PostgreSQL connection returns `R.Disconnected{message}`. See the complete [SQLite Bend caller](examples/catalog.bend).

### SQL type mapping

| SQL column | Generated Bend value | Notes |
| --- | --- | --- |
| `BIGINT`, `INTEGER`, `INT` | `D.I64` | Signed 64-bit integer (`bend-kit-int`); PG enforces 32-bit range on `INT`/`INTEGER` |
| `TEXT` | `String` | UTF-8; SQL NULL preserved separately from `""` |
| `BOOL`, `BOOLEAN` | `Bool` | Strict boolean decoding (`0`/`1`, `t`/`f`, `true`/`false`) |
| `REAL`, `DOUBLE`, `DOUBLE PRECISION` | `D.F64` | IEEE 754 float64 (`bend-kit-f64`); SQLite rejects `NaN` parameters cleanly |
| `BLOB`, `BYTEA` | `D.Blob` | Native SQLite `bind_blob`; PostgreSQL canonical `\x...` hex wire format |
| `DATE` | `D.Date` | ISO-8601 `YYYY-MM-DD` with calendar/leap-year validation |
| `TIMESTAMP` | `D.Timestamp` | Local ISO timestamp without offset |
| `TIMESTAMPTZ` | `D.Timestamptz` | ISO timestamp with required timezone offset (`Z` or `±HH:MM`) |
| `NUMERIC`, `DECIMAL` | `D.Decimal` | Exact decimal string representation (arbitrary precision) |
| `JSON`, `JSONB` | `D.Json` | Validated RFC 8259 JSON text |
| Nullable column | `Maybe<&2, T>` | Automatic `Maybe` promotion on `LEFT JOIN` right-side columns and `UNION` |

### Checked SQL

- **Schemas & `ALTER TABLE` migration replay:** Supply either a single `.sql` schema file or a migrations directory to `check` and `generate`. Directories replay numbered `VERSION_description.sql` files in version order (ignoring paired `*.down.sql` scripts and non-DDL statements), handling `CREATE TABLE`, `CREATE [UNIQUE] INDEX`, column/table `PRIMARY KEY`, `UNIQUE`, named constraints, `NULL`/`NOT NULL`, typed `DEFAULT` literals, foreign keys with referential actions, and `ALTER TABLE` (`ADD COLUMN`, `DROP COLUMN`, `RENAME COLUMN`, `RENAME TO`) with full PK/UNIQUE/FK tracking.
- **Queries & mutations:** `SELECT` (including `DISTINCT`), `INSERT INTO ... (columns) VALUES (...), ...`, `INSERT INTO ... DEFAULT VALUES`, `INSERT ... ON CONFLICT [(cols)] DO NOTHING` / `DO UPDATE SET` (with `excluded.*` and `COALESCE`), `UPDATE ... SET`, and `DELETE FROM`, all with optional `RETURNING`.
- **Joins, aggregates, set operations, CTEs, and subqueries:**
  - Chained `INNER JOIN` and `LEFT [OUTER] JOIN` with table aliases, qualified columns, ambiguity rejection, and automatic `Maybe` promotion for `LEFT JOIN` right-hand columns.
  - `COUNT(*)`, `COUNT(col)`, `COUNT(DISTINCT col)`, `SUM`, `AVG`, `MIN`, `MAX` with `GROUP BY` and `HAVING`.
  - `UNION` and `UNION ALL` with column count/type checking, nullability unification, and outer `ORDER BY` / `LIMIT` / `OFFSET`.
  - Non-recursive `WITH` CTEs (including column alias lists) usable in `SELECT`, joins, and writes.
  - `IN` / `NOT IN` subqueries, correlated `[NOT] EXISTS`, and scalar subqueries in projections and `WHERE`.
- **Predicates, sorting, and pagination:** Typed comparisons, `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE` with optional single-character `ESCAPE`, `AND`/`OR`/`NOT`/parentheses with SQL precedence, `ORDER BY` with `ASC`/`DESC` and `NULLS FIRST`/`NULLS LAST`, and `LIMIT`/`OFFSET` (literals or named `D.I64` parameters guarded nonnegative before SQL runs).
- **Portability:** ASCII unquoted identifiers up to 63 characters, folded to lowercase; single-quoted strings with doubled apostrophes (`''`) and no backslash escapes in literals (pass backslashes via bound parameters).

### Code generation & BendHub package

```sh
typed-sql generate schema.sql queries generated.bend /path/to/typed-sql
# Replay a migrations directory directly as the schema:
typed-sql generate migrations queries generated.bend /path/to/typed-sql
# Fail if the checked-in generated module is stale; never rewrite it:
typed-sql generate --check migrations queries generated.bend /path/to/typed-sql
# Emit portable BendHub package imports (4-part version or 0x<hex>):
typed-sql generate --package cameron-lyons-typed-sql@1.0.0.0 migrations queries generated.bend
typed-sql generate --check --package cameron-lyons-typed-sql@1.0.0.0 migrations queries generated.bend
```

`package.bend` at the repository root is the BendHub entry point for `cameron-lyons-typed-sql@1.0.0.0`, shipping all library modules (`model.bend`, `lexer.bend`, `schema.bend`, `binding.bend`, `checker.bend`, `generate.bend`, `scripts.bend`, `rows.bend`, `url.bend`, `runtime.bend` with `effs/unix_connect.{c,js}`, `decode.bend`, `migrations.bend`, and `files.bend`). Local `LIB_DIR` mode checks for `runtime.bend`, `decode.bend`, `rows.bend`, `url.bend`, and `effs/unix_connect.{c,js}` beside the library directory.

## Runtime: connections, `DATABASE_URL`, pooling, prepared statements, and savepoints

### Opening connections (`SQLite`, `PgConfig`, `DATABASE_URL`, and Unix sockets)

- **SQLite:** `R.open_sqlite(path)` enables `PRAGMA foreign_keys = ON`. Use `R.open_sqlite_with_timeout(path, 5000)` or `R.sqlite_busy_timeout(db, 5000)` to configure SQLite's busy timeout (0..2147483647 ms).
- **PostgreSQL config:** `R.open_postgres_config(R.pg_config(host, port, user, pass, db))` (TLS `verify-full` + 10 s deadline), `R.open_postgres_config(R.PgConfig{...})`, or `R.open_postgres_params(...)`.
- **`DATABASE_URL` & Unix domain sockets:** `url.bend` is a pure parser (`Url.parse`) supporting `postgres://` and `postgresql://`, strict UTF-8 percent-decoding, IPv6 literals (`[::1]`), and query parameters (`sslmode=verify-full|disable`, `connect_timeout=<secs>`, `host`, `port`, `user`, `password`, `dbname`, `application_name`). Paths starting with `/` (such as `?host=/var/run/postgresql` or `PGHOST=/var/run/postgresql`) connect directly over POSIX `AF_UNIX` stream sockets (`<dir>/.s.PGSQL.<port>` or explicit `.s.PGSQL.*`/`.sock` path, non-TLS by default; explicit `sslmode=verify-full` on a Unix socket is rejected rather than silently downgraded).

```bend
import Base
import ./runtime.bend as R
import ./examples/queries.bend as Q

def run_pg() -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, String, R.Db> <- R.open_postgres_url(
      "postgres://app:secret@db.example.com:5432/catalog?sslmode=verify-full&connect_timeout=10")
    match r:
      case Fail{why}: IO.die(Unit, 1, why)
      case Done{db}:
        do IO<Unit>:
          res : R.Outcome<List<&2, Q.Row_find_book>> <- Q.q_find_book(db, "Invisible Cities")
          match res:
            case R.Good{db2, _}: R.close(db2)
            case R.Bad{db2, msg}:
              do IO<Unit>:
                R.close(db2)
                IO.die(Unit, 1, msg)
            case R.Disconnected{msg}: IO.die(Unit, 1, msg)
```

### Connection pool (`R.Pool`)

`R.Pool` is a shareable (`Data`), `Chan`-backed bounded connection pool safe to share across concurrent `IO.fork` tasks:

- `R.open_pool_sqlite(path, max_conns)` (default 5 s `busy_timeout`) / `R.open_pool_sqlite_with_timeout(path, busy_timeout_ms, max_conns)`
- `R.open_pool_postgres(cfg, max_conns)` / `R.open_pool_postgres_url(url, max_conns)`
- `R.pool_with(A, pool, action)` — borrows a connection, runs `R.Action(A)`, releases on `Good`/`Bad`, and automatically replaces broken connections on `R.Disconnected` (so pool capacity is never lost).
- `R.pool_borrow(pool)` / `R.pool_release(pool, db)` / `R.pool_discard(pool)` / `R.pool_close(pool)` — manual borrow/release lifecycle. On PostgreSQL, `pool_borrow` probes idle sockets via `Wire.idle` and transparently replaces dead idle connections; `pool_release` closes and replaces any connection left inside a transaction or with unread bytes; `pool_close` wakes waiting borrowers and closes all idle connections (in-flight connections close on release).

Note: for SQLite, use a file-backed path when sharing tables across multiple pooled connections (or `max_conns = 1` with `:memory:`, since each SQLite `:memory:` handle opens a private in-memory database).

### PostgreSQL prepared-statement caching

Each PostgreSQL `R.Db` session caches up to 256 named prepared statements (`tsql_0`, `tsql_1`, ...) keyed by SQL text alongside their validated result column OIDs:

- First execution sends `Parse` + `Bind` + `Describe(P)` + `Execute` + `Sync` in a single write.
- Repeated calls send only `Bind` + `Execute` + `Sync` (no `Parse`/`Describe` round-trip) while still validating column OIDs and parameter counts.
- DDL / session commands (`CREATE`, `ALTER`, `DROP`, `SET`, `DISCARD`, `DEALLOCATE`, `RESET`) run unnamed and automatically invalidate the session cache; stale-plan errors (`26000`/`0A000`) outside an aborted transaction auto-evict and transparently re-prepare once; reconnected pool sessions start with a fresh cache. Inspect or reset manually with `R.pg_prepared_count(db)` and `R.clear_pg_cache(db)`.

### Transactions and savepoints

Generated queries compose inside `R.Action`, which threads the affine `R.Db` handle through each step:

```bend
act = do R.Action<Unit>:
  db => Q.q_add_book(db, id, title, author, in_print)
  # Roll back only the inner savepoint on failure while preserving the outer transaction:
  inner : Result<&2, &2, String, Unit> <- R.try_savepoint(Unit, "sp_optional", do R.Action<Unit>:
    R.command("INSERT INTO audit_log (msg) VALUES ('book added')")
    return Unit{})
  return Unit{}
result : R.Outcome<Unit> <- R.transaction(Unit, act, db)
```

- `R.transaction(A, action, db)` commits on `Good` and rolls back on `Bad` or commit failure (refusing nested `BEGIN` calls without disturbing an outer transaction).
- `R.savepoint(A, name, action)` and `R.try_savepoint(A, name, action)` wrap inner work in `SAVEPOINT` / `RELEASE SAVEPOINT` / `ROLLBACK TO SAVEPOINT` (validating identifier safety on `name`, clearing PostgreSQL's aborted `'E'` state on rollback, and popping the savepoint cleanly on both SQLite and PostgreSQL).
- `R.nested(A, action)` and `R.try_nested(A, action)` allocate automatic sequential savepoint names (`sp_1`, `sp_2`, ...) for arbitrary nesting depth.

## Apply and roll back migrations

Name each up migration `VERSION_description.sql` (positive `U32` version sorted numerically), and optionally pair it with `VERSION_description.down.sql` for rollbacks. Paired `*.down.sql` files are automatically ignored by `check`, `generate`, `migrate` up, `migrate status`, and `migrate --dry-run`.

```sh
# SQLite
./typed-sql migrate status sqlite catalog.db examples/migrations
./typed-sql migrate --dry-run sqlite catalog.db examples/migrations
./typed-sql migrate sqlite catalog.db examples/migrations
./typed-sql migrate down --dry-run sqlite catalog.db examples/migrations --steps 1
./typed-sql migrate down sqlite catalog.db examples/migrations --steps 1

# PostgreSQL via DATABASE_URL (TCP, TLS verify-full, or Unix domain socket)
DATABASE_URL="postgres://app:secret@localhost:5432/catalog?sslmode=verify-full&connect_timeout=10" \
  ./typed-sql migrate status postgres examples/migrations
DATABASE_URL="postgres://app@/catalog?host=/var/run/postgresql" \
  ./typed-sql migrate postgres examples/migrations
DATABASE_URL="postgres://app@/catalog?host=/var/run/postgresql" \
  ./typed-sql migrate down postgres examples/migrations --steps 1

# Or via PGHOST / PGPORT / PGUSER / PGDATABASE / PGPASSWORD / PGSSLMODE / PGCONNECT_TIMEOUT / TYPED_SQL_PG_TIMEOUT_MS
PGHOST=localhost PGPORT=5432 PGUSER=app PGDATABASE=catalog \
  ./typed-sql migrate postgres examples/migrations
```

- When `DATABASE_URL` is set and non-empty, `migrate postgres` parses it with `url.bend` (rejecting invalid URLs immediately rather than falling back). Otherwise it reads `PGHOST` (default `localhost`; paths starting with `/` use Unix sockets with `PGSSLMODE` defaulting to `disable`), `PGPORT` (default `5432`), `PGUSER` (default `postgres`), `PGDATABASE` (default `PGUSER`), `PGPASSWORD`, `PGSSLMODE` (default `verify-full` for TCP; supported: `verify-full`, `disable`), and `TYPED_SQL_PG_TIMEOUT_MS` / `PGCONNECT_TIMEOUT` (default 10 s). Supported authentication methods are `trust`, cleartext password, and `SCRAM-SHA-256`.
- `migrate status` and `migrate --dry-run` are strictly read-only and never create `_bend_migrations` or an uncreated SQLite file.
- `migrate` takes a SQLite write lock (`BEGIN IMMEDIATE`) or PostgreSQL transaction advisory lock (`pg_advisory_xact_lock`), validates full-source history (no checksum collisions), upgrades legacy `v0.1.0` journals in place (`applied_at`), and commits all pending migrations atomically.
- `migrate down` (default `--steps 1`, supports `--dry-run`) validates full-source history, resolves paired `*.down.sql` scripts for the most recently applied migration(s) in reverse order (failing clearly before mutating anything if any required `.down.sql` is missing), runs them and deletes their `_bend_migrations` rows in a single atomic transaction. Library entry points: `Mig.apply`, `Mig.status`, `Mig.dry_run`, `Mig.down`, `Mig.down_dry_run`.

## Verification, proofs, and benchmarks

Pure modules (`model.bend`, `lexer.bend`, `schema.bend`, `binding.bend`, `checker.bend`, `generate.bend`, `scripts.bend`, `rows.bend`, `decode.bend`, `url.bend`, `tests/decode.bend`, `tests/fuzz.bend`, and `tests/benchmark.bend`) have zero foreign effects and zero `@unsafe`, and pass `bend <module>.bend --check-only` (`ALL PROOFS CHECK`). `main.bend` emits portable C11 with `#define BANGS 0`.

```sh
for mod in model lexer schema binding checker generate scripts rows decode url; do
  bend "$mod.bend" --check-only
done
bend tests/decode.bend --check-only
bend tests/fuzz.bend --check-only
for suite in lexer checker query_features schema_features files decode fuzz runtime migrations integration; do
  bend "tests/$suite.bend" -o "/tmp/typed-sql-$suite"
  "/tmp/typed-sql-$suite"
done
bend tests/decode.bend -o /tmp/typed-sql-decode.js && node /tmp/typed-sql-decode.js
sh tests/cli.sh
```

Run live PostgreSQL suites with `PORT USER DATABASE` arguments (`runtime`, `migrations`, `integration` also accept `PGHOST`, `PGPASSWORD`, `PGSSLMODE`, and `TEST_PG_UNIX_URL`).

### Benchmarks

Build and run `tests/benchmark.bend` natively (Linux `x86_64`, Bend 2.0.40, `clang -O3`):

```sh
bend tests/benchmark.bend -o /tmp/typed-sql-benchmark
/tmp/typed-sql-benchmark
```

Measured reference results:

| Benchmark | Workload | Elapsed | Throughput |
| --- | --- | --- | --- |
| Check + codegen (256 params) | 20 iterations (387,960 chars) | ~81 ms | ~4.1 ms / query (~4.8M chars/s) |
| Check + codegen (1024 params) | 20 iterations (1,526,600 chars) | ~363 ms | ~18.2 ms / query (~4.2M chars/s) |
| `DATABASE_URL` parser (`Url.parse`) | 5,000 iterations (IPv6 + percent-decoding) | ~50 ms | ~100,000 parses/s |
| Typed 5-col row decoder (`D.read_rows`) | 500 rows (`I64`, `F64`, `Blob`, `Date`, `Json`) | ~1.45 s | ~345 typed rows/s |

## 1.0.0 Stability Guarantee

Starting with `1.0.0` (`cameron-lyons-typed-sql@1.0.0.0`), `typed-sql` follows semantic versioning:

- **Frozen public APIs:** CLI commands and flags (`check`, `generate [--check] [--package]`, `migrate [--dry-run]`, `migrate status`, `migrate down [--dry-run] [--steps]`, `--help`, `--version`), generated `Row_<name>` / `q_<name>` function signatures, pure modules (`rows.bend`, `decode.bend`, `url.bend`, `model.bend`, `scripts.bend`), `runtime.bend` (`Db`, `Outcome`, `Action`, `PgConfig`, `Pool`, transactions/savepoints), and `migrations.bend` (`apply`, `status`, `dry_run`, `down`, `down_dry_run`) will not make breaking changes in `1.x`.
- **Journal compatibility:** `_bend_migrations` remains backward-compatible across `1.x` (and continues upgrading `v0.1.0` journals cleanly).
- **Safety invariants:** Zero `@unsafe` code repo-wide, `--check-only` proof checking on all pure modules, and `#define BANGS 0` portable C output are enforced in CI on every commit.

Note: Bend 2.0.40 can report `an arity over 247` when native compilation specializes large inline calls or closures involving several `I64` values; stage such calls in small top-level helpers (`tests/integration.bend` demonstrates this).

## License

[MIT License](LICENSE)
