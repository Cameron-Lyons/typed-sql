# Typed SQL for Bend

Turn a directory of SQL queries into typed Bend functions for SQLite and PostgreSQL. The checker reads a SQL schema offline. The migration runner applies numbered SQL files to a live database.

The checker, generator, CLI, runtime adapters and migration runner are written in Bend 2. The adapters use bend-kit's prepared-statement drivers. SQLite needs system `libsqlite3` (SQLite >= 3.35.0, required for `RETURNING` and `NULLS FIRST`/`NULLS LAST`). PostgreSQL uses bend-kit's client over TCP or TLS (no Unix domain sockets). Tested with Bend 2.0.40. [bend-kit](https://github.com/paymog/bend-kit)

## Try it with SQLite

Run these commands from this folder. The example uses its first migration as the schema and its second migration to seed a book.

```sh
bend main.bend -o typed-sql
./typed-sql check examples/migrations/001_books.sql examples/queries
./typed-sql generate examples/migrations/001_books.sql examples/queries examples/queries.bend
./typed-sql migrate sqlite catalog.db examples/migrations
bend examples/catalog.bend catalog.db "Invisible Cities"
```

The example prints the book's title, author and print status. Running the migration command again reports `Applied 0 migrations.` Check the installed CLI version with `./typed-sql --version` (or `-V`), and print usage with `./typed-sql --help` (or `-h` / `help`). You can also invoke any CLI command directly with `bend main.bend`; pass `--` before CLI flags so Bend forwards them (for example `bend main.bend -- generate --check examples/migrations/001_books.sql examples/queries examples/queries.bend .` or `bend main.bend -- --version`).

## Write a query

Give each query its own `.sql` file. The filename supplies the function name. For example, `find_book.sql` contains this query.

```sql
SELECT title, author, in_print FROM books WHERE title = :title;
```

Its generated interface is shown below. A caller passes an open SQLite or PostgreSQL session and a Bend string. Both drivers bind the parameter separately from the SQL.

```bend
type Row_find_book is Data:
  Row_find_book{col_title: String, col_author: Maybe<&2, String>, col_in_print: Bool}

def q_find_book(db: R.Db, p_title: String) -> IO(R.Outcome<List<&2, Row_find_book>>):
  # Generated implementation in examples/queries.bend
```

A successful call returns `R.Good{db, value}`. Pass the returned session to the next call or close it with `R.close`. A database or decoding error returns `R.Bad{db, message}`. A lost PostgreSQL connection returns `R.Disconnected{message}`. See the complete [SQLite Bend caller](examples/catalog.bend).

To open a SQLite connection with a busy timeout (in milliseconds, up to 2147483647), call `R.open_sqlite_with_timeout(path, 5000)` or configure an open session with `R.sqlite_busy_timeout(db, 5000)`.

To connect to PostgreSQL without importing `bend-kit-postgres` directly, use `R.open_postgres_config` with `R.PgConfig` (or `R.pg_config` for TLS + 10 s defaults, or `R.open_postgres_params`):

```bend
import Base
import ./runtime.bend as R
import ./examples/queries.bend as Q

def fetched(res: R.Outcome<List<&2, Q.Row_find_book>>) -> IO(Unit):
  match res:
    case R.Good{db, _}: R.close(db)
    case R.Bad{db, msg}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, msg)
    case R.Disconnected{msg}: IO.die(Unit, 1, msg)

def opened(r: Result<&1, &1, String, R.Db>) -> IO(Unit):
  match r:
    case Fail{why}: IO.die(Unit, 1, why)
    case Done{db}:
      do IO<Unit>:
        res : R.Outcome<List<&2, Q.Row_find_book>> <- Q.q_find_book(db, "Invisible Cities")
        fetched(res)

def run_pg() -> IO(Unit):
  do IO<Unit>:
    cfg : R.PgConfig = R.PgConfig{"localhost", 5432, True{}, "app", "secret", "catalog", 10000}
    r : Result<&1, &1, String, R.Db> <- R.open_postgres_config(cfg)
    opened(r)
```

| SQL column | Generated Bend value |
| --- | --- |
| `BIGINT`, `INTEGER`, `INT` | Signed 64-bit `D.I64`, an alias for bend-kit-int's `I64` |
| `TEXT` | `String` |
| `BOOL`, `BOOLEAN` | `Bool` |
| Nullable column | `Maybe<&2, T>` |

Use `BIGINT` for the full signed 64-bit range on both databases. PostgreSQL enforces its 32-bit range on writes to `INT` and `INTEGER`. Both drivers preserve SQL NULL separately from an empty string.

### Checked SQL

- Supply a schema snapshot containing `CREATE TABLE` statements. Put all column definitions before table constraints inside `CREATE TABLE`. The checker understands column and table `PRIMARY KEY`/`UNIQUE` constraints, named constraints, `NULL`/`NOT NULL`, typed literal `DEFAULT` values, foreign keys with explicit referenced columns and referential actions, and `CREATE [UNIQUE] INDEX` on columns. Foreign keys must reference compatible primary or unique keys (including `CREATE UNIQUE INDEX` targets, but not non-unique indexes). Forward references in the snapshot are allowed. Put explicit `NOT NULL` on primary keys other than SQLite's special `INTEGER PRIMARY KEY`. When an `ALTER TABLE` migration changes a column, update the snapshot used for generation.
- Use single-table `SELECT`, `INSERT INTO … (columns) VALUES (values), …` or `INSERT INTO … DEFAULT VALUES`, `UPDATE … SET`, or `DELETE FROM`. Projections accept column names, `AS` aliases, and `*`. `SELECT DISTINCT` is supported; its `ORDER BY` columns must also be projected. Inserts can omit nullable columns and columns with defaults. Writes can include `RETURNING`. A query with result columns returns a list of typed rows, and a write without result columns returns `Unit`.
- A `WHERE` clause accepts typed comparisons between columns, literals, or named parameters; `IS [NOT] NULL`; `[NOT] IN` lists; `[NOT] BETWEEN`; and text `[NOT] LIKE` with optional single-character `ESCAPE`. Combine predicates with `AND`, `OR`, `NOT`, and parentheses using SQL precedence. Literal `NULL` comparisons and literal `NULL` entries in `IN` lists are rejected; use `IS NULL` explicitly. `LIKE` retains engine semantics: SQLite normally ignores ASCII case, while PostgreSQL is case-sensitive; PostgreSQL also treats backslash as an implicit escape. Use an explicit `ESCAPE` when patterns require portable escaping. Repeated parameter names share a binding. Incompatible types, missing required insert columns, unknown names, ambiguous output names, and unsupported SQL fail the check. Joins, aggregates, subqueries, and dialect-specific expressions are outside the checked grammar.
- A `SELECT` can sort by one or more columns or output aliases and take a page, for example `SELECT id AS book_id, title FROM books ORDER BY title ASC, book_id DESC LIMIT 20 OFFSET 40`. An output alias takes precedence over a source column of the same name. Both engines sort integers numerically and put NULLs last for ascending order and first for descending order. Use `NULLS FIRST` or `NULLS LAST` to choose explicitly. `LIMIT` and its optional `OFFSET` accept nonnegative integer literals up to 9223372036854775807 or named parameters. Page parameters become required `D.I64` arguments, and generated functions reject negative bounds before executing SQL.
- Use ASCII unquoted identifiers of up to 63 characters. Query filenames follow the same identifier shape. SQL identifiers and parameter names fold to lowercase. Use single quotes with doubled apostrophes for SQL strings. Backslashes inside query string literals are rejected for SQLite/PostgreSQL portability; pass values containing backslashes via a parameter instead. Parameters can carry arbitrary supported text without literal escaping.

Generation checks the SQL files and library paths before replacing the output module. For local library imports, the CLI checks path existence with `stat`, searches `PATH` in Bend, and passes literal arguments to `realpath` and `test` resolved from `PATH` (including symlinks, without invoking a shell). Input is read in 64 KiB chunks with strict UTF-8 validation across chunk boundaries. By default it looks for `runtime.bend`, `decode.bend`, and `rows.bend` beside the executable. If you install the binary separately, pass the library directory as the last argument, or pass `--package` to emit BendHub package imports instead of relative paths. Choose a Bend module filename such as `generated.bend`. In local `LIB_DIR` mode, each name in the relative import path must begin with an ASCII letter or underscore and may also contain digits and hyphens; `--package` mode lifts that filesystem path restriction.

```sh
typed-sql generate schema.sql queries generated.bend /path/to/typed-sql
# Fail if the checked-in generated module is stale; never rewrite it.
typed-sql generate --check schema.sql queries generated.bend /path/to/typed-sql
# Emit portable BendHub package imports (BendHub uses 4-part versions like 0.2.0.0, or 0x<hex>).
typed-sql generate --package cameron-lyons-typed-sql@0.2.0.0 schema.sql queries generated.bend
typed-sql generate --check --package cameron-lyons-typed-sql@0.2.0.0 schema.sql queries generated.bend
```

`package.bend` at the repository root imports all library modules (`rows.bend`, `runtime.bend`, `decode.bend`, `migrations.bend`, `scripts.bend`, etc.) as the entry point for BendHub publishing (`bend package.bend --publish cameron-lyons-typed-sql@0.2.0.0`; note BendHub requires four-part versions such as `0.2.0.0`, while Git tags and `--version` use `v0.2.0` / `0.2.0`).

Pure modules (`model.bend`, `lexer.bend`, `schema.bend`, `binding.bend`, `checker.bend`, `generate.bend`, `scripts.bend`, `rows.bend`, `decode.bend`, and `tests/decode.bend`) have zero foreign effects and zero `@unsafe` code, and pass `bend <module>.bend --check-only` (`ALL PROOFS CHECK`). `rows.bend` holds the pure `Cell`, `Row`, `Rows`, and `Checked` data types shared by `decode.bend` and `runtime.bend` (`runtime.bend` re-exposes `R.Cell`, `R.Row`, and `R.Rows` as aliases and wraps pure decoders over `R.Outcome` via `R.decode_select` and `R.decode_command`).

## Compose transactions

Generated calls work with `R.Action`, which passes the database session through each step and stops on the first error:

```bend
act = do R.Action<Unit>:
  db => Q.q_add_book(db, id, title, author, in_print)
  return Unit{}
result : R.Outcome<Unit> <- R.transaction(Unit, act, db)
```

`R.transaction` commits a successful action and rolls back an action or commit failure. It rejects a connection already in a transaction without rolling back the caller's work. Return `R.Action.fail(A, message)` for an application error. Let the wrapper own transaction control; callbacks must not issue `BEGIN`, `COMMIT`, or `ROLLBACK` themselves. Returned sessions remain available on `R.Good` and `R.Bad`.

## Apply migrations

Name each file `VERSION_description.sql`, for example `001_books.sql` or `12_add_index.sql`. Versions are positive 32-bit unsigned integers and sort numerically. Pass the complete migration directory each time.

```sh
./typed-sql migrate status sqlite catalog.db examples/migrations
./typed-sql migrate --dry-run sqlite catalog.db examples/migrations
./typed-sql migrate sqlite catalog.db examples/migrations
PGHOST=localhost PGPORT=5432 PGUSER=app PGDATABASE=catalog \
  ./typed-sql migrate status postgres examples/migrations
PGHOST=localhost PGPORT=5432 PGUSER=app PGDATABASE=catalog \
  ./typed-sql migrate --dry-run postgres examples/migrations
PGHOST=localhost PGPORT=5432 PGUSER=app PGDATABASE=catalog \
  ./typed-sql migrate postgres examples/migrations
```

The PostgreSQL command connects over TCP or TLS (Unix domain sockets are not supported) and reads `PGPASSWORD` when authentication requires it. Supported authentication methods are `trust`, cleartext password, and `SCRAM-SHA-256` (`md5` is refused by `bend-kit-postgres`). It defaults to `localhost:5432`, user `postgres`, database matching the user, `PGSSLMODE=verify-full` (no silent fallback to plaintext; verifies the server certificate chain against the system CA trust store or `SSL_CERT_FILE` and checks the hostname against `PGHOST`), and a 10 s connect/read deadline. Use `PGSSLMODE=disable` for a local server configured for plaintext. Override the connect/read timeout with `PGCONNECT_TIMEOUT` (seconds, `0` to `4294967`) or `TYPED_SQL_PG_TIMEOUT_MS` (milliseconds, takes precedence, `0` disables deadlines). Empty migration directories are rejected before opening the database.

`migrate status` validates applied history and prints each migration as `<name>: applied (<timestamp>)` (or `applied (unknown)` for legacy v0.1.0 rows) or `<name>: pending`. `migrate --dry-run` validates applied history and prints the pending migrations that would be applied. Neither `status` nor `--dry-run` mutates the database or creates `_bend_migrations` (or an uncreated SQLite file) on a fresh database. Both operations are also exposed in `migrations.bend` as `Mig.status` and `Mig.dry_run`.

The runner takes a SQLite write lock or a PostgreSQL transaction-level advisory lock before inspecting history. Fresh databases create `_bend_migrations` with an `applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP` column; existing v0.1.0 databases without `applied_at` are upgraded in place on `migrate` (`ALTER TABLE _bend_migrations ADD COLUMN applied_at TEXT`), preserving `NULL` on legacy rows and recording timestamps on newly applied migrations. It compares each applied filename and its full UTF-8 source with the journal in `_bend_migrations`. Duplicate versions, renamed or edited files, missing history, and inserting a version before an applied migration all produce errors. Keep the journal table reserved for the runner.

All pending statements and their history entries commit in one transaction. A failing statement rolls back the pending batch, and statement errors identify their file and statement number. After correcting a pending migration, rerun the same command. SQLite can report a busy lock if another writer is active.

Migration files accept table, index, and view DDL, including temporary tables and views for staging, plus `INSERT`, `UPDATE`, and `DELETE`. Multiple statements may share a file. The splitter respects SQL doubled quotes and semicolons in literals and comments. Use ordinary single-quoted strings and double-quoted identifiers. The runner rejects explicit transaction commands, parameters, dollar quoting, backslash-escaped strings, and nested comments. Keep migrations portable when applying the same directory to both databases.

## Tests

```sh
for mod in model lexer schema binding checker generate scripts rows decode; do
  bend "$mod.bend" --check-only
done
bend tests/decode.bend --check-only
bend tests/lexer.bend
bend tests/checker.bend
bend tests/query_features.bend
bend tests/schema_features.bend
bend tests/files.bend
bend tests/decode.bend
bend tests/runtime.bend
bend tests/migrations.bend
bend tests/integration.bend
sh tests/cli.sh
```

To exercise PostgreSQL on a local instance configured for passwordless access, run `bend tests/runtime.bend PORT USER DATABASE` and `bend tests/migrations.bend PORT USER DATABASE` (which also supports optional `PGHOST`, `PGPASSWORD`, and `PGSSLMODE` environment variables and includes concurrent `IO.fork` migration lock contention tests on both SQLite and PostgreSQL). The runtime, migration, and integration suites use session-local test tables (and temporary uniquely named schemas for PostgreSQL concurrency tests). Run `bend tests/integration.bend PORT USER DATABASE` for the generated caller suite. Its checked-in module is regenerated with `bend main.bend generate tests/fixtures/schema.sql tests/fixtures/queries tests/fixtures/generated.bend .` and verified with `bend main.bend -- generate --check tests/fixtures/schema.sql tests/fixtures/queries tests/fixtures/generated.bend .`.

Bend 2.0.40 can report `an arity over 247` when native compilation specializes large inline calls or closures involving several `I64` values. Keep such calls in small top-level session helpers and pass runtime values; the integration suite demonstrates this with multi-row inserts and pagination. The generated function signatures stay the same.

The schema checker checks the documented grammar and types; it is not a replacement for applying DDL to the target database. Engine-specific restrictions, automatically generated index names, collations, and database limits still apply. SQLite's driver cannot validate the column width of an empty result; nonempty results and all PostgreSQL results are checked.

To measure checking and generation without compiler startup overhead:

```sh
bend tests/benchmark.bend -o /tmp/typed-sql-benchmark
/tmp/typed-sql-benchmark 256 20
/tmp/typed-sql-benchmark 1024 20
```

Named parameter collection and SQL rendering use indexes instead of repeatedly scanning all parameters. The benchmark reports elapsed milliseconds and generated character counts for reproducibility.

## License

[MIT License](LICENSE)
