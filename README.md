# Typed SQL for Bend

Turn a directory of SQL queries into typed Bend functions for SQLite and PostgreSQL. The checker verifies schemas offline from either a single DDL file or an ordered directory of `ALTER TABLE` migrations, then generates typed parameter bindings and row decoders. The runtime adds connection pooling, PostgreSQL prepared-statement caching, savepoints, `DATABASE_URL` and Unix domain socket support, and transactional up and down migrations.

The checker, generator, CLI, runtime adapters, URL parser, and migration runner are written in Bend 2 with zero `@unsafe` across the repository. SQLite uses `bend-kit-sqlite` from [bend-kit](https://github.com/paymog/bend-kit) and requires system `libsqlite3` >= 3.35.0 for `RETURNING`, `NULLS FIRST`, and `NULLS LAST`. PostgreSQL uses `bend-kit-postgres` over TCP, TLS (`verify-full`), or POSIX Unix domain sockets (`effs/unix_connect.{c,js}`). CI tests this repository with Bend 2.0.40.

## Try it with SQLite

Run these commands from the repository root. The example uses its migrations directory (or first migration file) as the schema and seeds a book.

```sh
bend main.bend -o typed-sql
./typed-sql check examples/migrations examples/queries
./typed-sql generate examples/migrations examples/queries examples/queries.bend
./typed-sql migrate sqlite catalog.db examples/migrations
bend examples/catalog.bend catalog.db "Invisible Cities"
```

The example prints the book's title, author, and print status. Running the migration command again prints `Applied 0 migrations.` Check the CLI version with `./typed-sql --version` or `./typed-sql -V` to print `typed-sql 1.0.0`, and print usage with `./typed-sql --help`, `-h`, or `help`. To run commands directly with `bend main.bend`, put `--` before CLI flags so Bend forwards them, such as `bend main.bend -- generate --check examples/migrations examples/queries examples/queries.bend .` or `bend main.bend -- --version`.

## Write a query

Give each query its own `.sql` file. The filename supplies the function name. For example, `find_book.sql` contains:

```sql
SELECT title, author, in_print FROM books WHERE title = :title;
```

The generator emits this interface. Both drivers bind parameters separately from SQL and validate result column types with SQLite storage-class guards and PostgreSQL column OID checks.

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
| `BIGINT`, `INTEGER`, `INT` | `D.I64` | Signed 64-bit integer (`bend-kit-int`); PostgreSQL enforces 32-bit range on `INT` and `INTEGER` |
| `TEXT` | `String` | UTF-8; SQL NULL stays separate from `""` |
| `BOOL`, `BOOLEAN` | `Bool` | Accepts `0`, `1`, `t`, `f`, `true`, and `false` |
| `REAL`, `DOUBLE`, `DOUBLE PRECISION` | `D.F64` | IEEE 754 float64 (`bend-kit-f64`); SQLite rejects `NaN` parameters |
| `BLOB`, `BYTEA` | `D.Blob` | Native SQLite `bind_blob`; PostgreSQL canonical `\x...` hex wire format |
| `DATE` | `D.Date` | ISO-8601 `YYYY-MM-DD` with calendar and leap-year validation |
| `TIMESTAMP` | `D.Timestamp` | Local ISO timestamp without offset |
| `TIMESTAMPTZ` | `D.Timestamptz` | ISO timestamp with required timezone offset (`Z` or `±HH:MM`) |
| `NUMERIC`, `DECIMAL` | `D.Decimal` | Exact decimal string representation with arbitrary precision |
| `JSON`, `JSONB` | `D.Json` | Validated RFC 8259 JSON text |
| Nullable column | `Maybe<&2, T>` | Automatic `Maybe` promotion on right-side `LEFT JOIN` columns and `UNION` |

### Checked SQL

- **Schemas and `ALTER TABLE` migration replay.** Pass either a single `.sql` schema file or a migrations directory to `check` and `generate`. Directories replay numbered `VERSION_description.sql` files in version order and ignore paired `*.down.sql` files and non-DDL statements. Supported DDL includes `CREATE TABLE`, `CREATE [UNIQUE] INDEX`, column and table `PRIMARY KEY`, `UNIQUE`, named constraints, `NULL` and `NOT NULL`, typed `DEFAULT` literals, foreign keys with referential actions, and `ALTER TABLE` (`ADD COLUMN`, `DROP COLUMN`, `RENAME COLUMN`, and `RENAME TO`) with primary key, unique, and foreign key tracking.
- **Queries and mutations.** Supported statements are `SELECT` (including `DISTINCT`), `INSERT INTO ... (columns) VALUES (...), ...`, `INSERT INTO ... DEFAULT VALUES`, `INSERT ... ON CONFLICT [(cols)] DO NOTHING` and `DO UPDATE SET` (with `excluded.*` and `COALESCE`), `UPDATE ... SET`, and `DELETE FROM`. All writes support optional `RETURNING`.
- **Joins, aggregates, set operations, CTEs, and subqueries.**
  - Chained `INNER JOIN` and `LEFT [OUTER] JOIN` support table aliases, qualified columns, ambiguity rejection, and automatic `Maybe` promotion for right-hand `LEFT JOIN` columns.
  - Aggregates (`COUNT(*)`, `COUNT(col)`, `COUNT(DISTINCT col)`, `SUM`, `AVG`, `MIN`, `MAX`) work with `GROUP BY` and `HAVING`.
  - `UNION` and `UNION ALL` check column counts and types, unify nullability, and support outer `ORDER BY`, `LIMIT`, and `OFFSET`.
  - Non-recursive `WITH` CTEs, including column alias lists, work in `SELECT`, joins, and writes.
  - Subqueries support `IN`, `NOT IN`, correlated `EXISTS` and `NOT EXISTS`, and scalar subqueries in projections and `WHERE`.
- **Predicates, sorting, and pagination.** Predicates include typed comparisons, `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE` with an optional single-character `ESCAPE`, and `AND`, `OR`, `NOT`, and parentheses with SQL precedence. `ORDER BY` supports `ASC`, `DESC`, `NULLS FIRST`, and `NULLS LAST`. `LIMIT` and `OFFSET` accept literals or named `D.I64` parameters that the runtime checks for nonnegativity before executing SQL.
- **Portability.** Unquoted ASCII identifiers allow up to 63 characters and fold to lowercase. Single-quoted string literals escape apostrophes by doubling (`''`) and disallow backslash escapes; pass backslashes through bound parameters.

### Code generation and BendHub package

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

`package.bend` at the repository root is the BendHub entry point for `cameron-lyons-typed-sql@1.0.0.0`. It ships all library modules: `model.bend`, `lexer.bend`, `schema.bend`, `binding.bend`, `checker.bend`, `generate.bend`, `scripts.bend`, `rows.bend`, `url.bend`, `runtime.bend` (with `effs/unix_connect.{c,js}`), `decode.bend`, `migrations.bend`, and `files.bend`. Local `LIB_DIR` mode checks for `runtime.bend`, `decode.bend`, `rows.bend`, `url.bend`, and `effs/unix_connect.{c,js}` beside the library directory.

## Runtime

### Opening connections

- **SQLite.** `R.open_sqlite(path)` enables `PRAGMA foreign_keys = ON`. Call `R.open_sqlite_with_timeout(path, 5000)` or `R.sqlite_busy_timeout(db, 5000)` to set SQLite's busy timeout in milliseconds (`0` to `2147483647`).
- **PostgreSQL configuration.** Open a connection with `R.open_postgres_config(R.pg_config(host, port, user, pass, db))` (TLS `verify-full` and a 10 s deadline), `R.open_postgres_config(R.PgConfig{...})`, or `R.open_postgres_params(...)`.
- **`DATABASE_URL` and Unix domain sockets.** `url.bend` provides a pure parser (`Url.parse`) for `postgres://` and `postgresql://` URLs. It validates UTF-8 percent-encoding, IPv6 literals (`[::1]`), and query parameters (`sslmode=verify-full|disable`, `connect_timeout=<secs>`, `host`, `port`, `user`, `password`, `dbname`, and `application_name`). Host paths starting with `/`, such as `?host=/var/run/postgresql` or `PGHOST=/var/run/postgresql`, connect over POSIX `AF_UNIX` stream sockets (`<dir>/.s.PGSQL.<port>` or an explicit `.s.PGSQL.*` or `.sock` path). Unix socket connections disable TLS by default and reject an explicit `sslmode=verify-full` instead of downgrading.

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

`R.Pool` is a shareable (`Data`), `Chan`-backed bounded connection pool for concurrent `IO.fork` tasks:

- `R.open_pool_sqlite(path, max_conns)` (default 5 s `busy_timeout`) and `R.open_pool_sqlite_with_timeout(path, busy_timeout_ms, max_conns)` open SQLite pools.
- `R.open_pool_postgres(cfg, max_conns)` and `R.open_pool_postgres_url(url, max_conns)` open PostgreSQL pools.
- `R.pool_with(A, pool, action)` borrows a connection, runs `R.Action(A)`, releases the connection on `Good` or `Bad`, and replaces broken connections on `R.Disconnected` so pool capacity does not shrink.
- `R.pool_borrow(pool)`, `R.pool_release(pool, db)`, `R.pool_discard(pool)`, and `R.pool_close(pool)` manage the pool manually. On PostgreSQL, `pool_borrow` probes idle sockets with `Wire.idle` and replaces dead idle connections. `pool_release` closes and replaces any connection left inside a transaction or with unread bytes. `pool_close` wakes waiting borrowers and closes all idle connections, while checked-out connections close on release.

For SQLite, use a file-backed path when sharing tables across multiple pooled connections, or set `max_conns = 1` with `:memory:` because each `:memory:` handle opens a private database.

### PostgreSQL prepared-statement caching

Each PostgreSQL `R.Db` session caches up to 256 named prepared statements (`tsql_0`, `tsql_1`, ...) keyed by SQL text alongside their validated result column OIDs:

- The first execution sends `Parse`, `Bind`, `Describe(P)`, `Execute`, and `Sync` in a single write.
- Repeated executions send only `Bind`, `Execute`, and `Sync` instead of repeating `Parse` and `Describe`, and still validate column OIDs and parameter counts.
- DDL and session commands (`CREATE`, `ALTER`, `DROP`, `SET`, `DISCARD`, `DEALLOCATE`, and `RESET`) run unnamed and clear the session cache.
- Stale-plan errors (`26000` and `0A000`) outside an aborted transaction evict the entry and re-prepare once. Reconnected pool sessions start with an empty cache. Call `R.pg_prepared_count(db)` to inspect the cache size and `R.clear_pg_cache(db)` to reset it.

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

- `R.transaction(A, action, db)` commits on `Good` and rolls back on `Bad` or commit failure. It rejects nested `BEGIN` calls without disturbing an outer transaction.
- `R.savepoint(A, name, action)` and `R.try_savepoint(A, name, action)` run inner work inside `SAVEPOINT`, `RELEASE SAVEPOINT`, and `ROLLBACK TO SAVEPOINT`. Both validate `name` as a safe identifier, clear PostgreSQL's aborted `'E'` state on rollback, and pop the savepoint on SQLite and PostgreSQL.
- `R.nested(A, action)` and `R.try_nested(A, action)` allocate sequential savepoint names (`sp_1`, `sp_2`, ...) for arbitrary nesting depth.

## Apply and roll back migrations

Name each up migration `VERSION_description.sql` with a positive `U32` version sorted numerically, and optionally pair it with `VERSION_description.down.sql` for rollbacks. The `check`, `generate`, `migrate`, `migrate status`, and `migrate --dry-run` commands ignore paired `*.down.sql` files.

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

- When `DATABASE_URL` is set and non-empty, `migrate postgres` parses it with `url.bend` and rejects invalid URLs immediately instead of falling back to `PG*` variables. Otherwise it reads `PGHOST` (default `localhost`; paths starting with `/` use Unix sockets with `PGSSLMODE` defaulting to `disable`), `PGPORT` (default `5432`), `PGUSER` (default `postgres`), `PGDATABASE` (default `PGUSER`), `PGPASSWORD`, `PGSSLMODE` (`verify-full` or `disable`, defaulting to `verify-full` for TCP), and `TYPED_SQL_PG_TIMEOUT_MS` or `PGCONNECT_TIMEOUT` (default 10 s). Supported authentication methods are `trust`, cleartext password, and `SCRAM-SHA-256`.
- `migrate status` and `migrate --dry-run` are read-only and never create `_bend_migrations` or a missing SQLite file.
- `migrate` takes a SQLite write lock (`BEGIN IMMEDIATE`) or a PostgreSQL transaction advisory lock (`pg_advisory_xact_lock`), checks full-source history without checksum collisions, upgrades legacy `v0.1.0` journals in place by adding `applied_at`, and commits all pending migrations in one transaction.
- `migrate down` defaults to `--steps 1` and supports `--dry-run`. It checks full-source history and resolves paired `*.down.sql` scripts for the most recently applied migrations in reverse order. If a required `.down.sql` file is missing, it fails before modifying the database; otherwise it runs the down scripts and deletes their `_bend_migrations` rows in one transaction. Library entry points are `Mig.apply`, `Mig.status`, `Mig.dry_run`, `Mig.down`, and `Mig.down_dry_run`.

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

Run live PostgreSQL suites with `PORT USER DATABASE` arguments. The `runtime`, `migrations`, and `integration` suites also read `PGHOST`, `PGPASSWORD`, `PGSSLMODE`, and `TEST_PG_UNIX_URL`.

### Benchmarks

Build and run `tests/benchmark.bend`:

```sh
bend tests/benchmark.bend -o /tmp/typed-sql-benchmark
/tmp/typed-sql-benchmark
```

Measured on Linux `x86_64` with Bend 2.0.40 and `clang -O3`:

| Benchmark | Workload | Elapsed | Throughput |
| --- | --- | --- | --- |
| Check and codegen (256 params) | 20 iterations (387,960 chars) | ~81 ms | ~4.1 ms / query (~4.8M chars/s) |
| Check and codegen (1024 params) | 20 iterations (1,526,600 chars) | ~363 ms | ~18.2 ms / query (~4.2M chars/s) |
| `DATABASE_URL` parser (`Url.parse`) | 5,000 iterations (IPv6 and percent-decoding) | ~50 ms | ~100,000 parses/s |
| Typed 5-column row decoder (`D.read_rows`) | 500 rows (`I64`, `F64`, `Blob`, `Date`, `Json`) | ~1.45 s | ~345 typed rows/s |

## 1.0.0 stability guarantee

Starting with `1.0.0` (`cameron-lyons-typed-sql@1.0.0.0`), `typed-sql` follows semantic versioning:

- **Frozen public APIs.** Breaking changes will not land in `1.x` for CLI commands and flags (`check`, `generate [--check] [--package]`, `migrate [--dry-run]`, `migrate status`, `migrate down [--dry-run] [--steps]`, `--help`, `--version`), generated `Row_<name>` and `q_<name>` signatures, pure modules (`rows.bend`, `decode.bend`, `url.bend`, `model.bend`, `scripts.bend`), `runtime.bend` (`Db`, `Outcome`, `Action`, `PgConfig`, `Pool`, transactions, and savepoints), or `migrations.bend` (`apply`, `status`, `dry_run`, `down`, and `down_dry_run`).
- **Journal compatibility.** `_bend_migrations` stays backward-compatible across `1.x` and continues to upgrade `v0.1.0` journals in place.
- **Safety invariants.** CI checks every commit for zero `@unsafe` code across the repository, `--check-only` proofs on all pure modules, and `#define BANGS 0` in the generated C output.

Bend 2.0.40 may report `an arity over 247` when native compilation specializes large inline calls or closures that take several `I64` values. Stage those calls in small top-level helpers, as shown in `tests/integration.bend`.

## License

[MIT License](LICENSE)
