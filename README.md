# Typed SQL for Bend

Turn a directory of SQL queries into typed Bend functions for SQLite and PostgreSQL. The checker reads a SQL schema offline. The migration runner applies numbered SQL files to a live database.

The checker, generator, CLI, runtime adapters and migration runner are written in Bend 2. The adapters use the prepared-statement drivers from [bend-kit](https://github.com/paymog/bend-kit). SQLite needs the system SQLite library. PostgreSQL uses bend-kit's client over TCP. The project is tested with Bend 2.0.40.

## Try it with SQLite

Run these commands from this folder. The example uses its first migration as the schema and its second migration to seed a book.

```sh
bend main.bend -o typed-sql
./typed-sql check examples/migrations/001_books.sql examples/queries
./typed-sql generate examples/migrations/001_books.sql examples/queries examples/queries.bend
./typed-sql migrate sqlite catalog.db examples/migrations
bend examples/catalog.bend catalog.db "Invisible Cities"
```

The example prints the book's title, author and print status. Running the migration command again reports `Applied 0 migrations.` You can also run any CLI command through `bend main.bend` without building the binary.

## Write a query

Give each query its own `.sql` file. The filename supplies the function name. For example, `find_book.sql` contains this query.

```sql
SELECT title, author, in_print FROM books WHERE title = :title;
```

The generator emits this interface for it. A caller passes an open SQLite or PostgreSQL session and a Bend string. Both drivers bind the parameter separately from the SQL.

```bend
type Row_find_book is Data:
  Row_find_book{col_title: String, col_author: Maybe<&2, String>, col_in_print: Bool}

def q_find_book(db: R.Db, p_title: String) -> IO(R.Outcome<List<&2, Row_find_book>>):
  # Generated implementation in examples/queries.bend
```

A successful call returns `R.Good{db, value}`. Pass the returned session to the next call or close it with `R.close`. A database or decoding error returns `R.Bad{db, message}`. A lost PostgreSQL connection returns `R.Disconnected{message}`. See the complete [Bend caller](examples/catalog.bend).

| SQL column | Generated Bend value |
| --- | --- |
| `BIGINT`, `INTEGER`, `INT` | Signed 64-bit `D.I64`, an alias for bend-kit-int's `I64` |
| `TEXT` | `String` |
| `BOOL`, `BOOLEAN` | `Bool` |
| Nullable column | `Maybe<&2, T>` |

Use `BIGINT` for the full signed 64-bit range on both databases. PostgreSQL enforces its 32-bit range on writes to `INT` and `INTEGER`. Both drivers preserve SQL NULL separately from an empty string.

### Checked SQL

- Supply a schema snapshot containing `CREATE TABLE` statements. The checker understands column and table `PRIMARY KEY`/`UNIQUE` constraints, named constraints, `NULL`/`NOT NULL`, typed literal `DEFAULT` values, foreign keys with explicit referenced columns and referential actions, and `CREATE [UNIQUE] INDEX` on columns. Foreign keys must reference compatible primary or unique keys. A foreign key can reference a table that appears later in the snapshot. Put explicit `NOT NULL` on primary keys other than SQLite's rowid alias, a single `INTEGER PRIMARY KEY` column. When an `ALTER TABLE` migration changes a column, update the snapshot used for generation.
- Use single-table `SELECT`, `INSERT INTO … (columns) VALUES (values), …` or `INSERT INTO … DEFAULT VALUES`, `UPDATE … SET`, or `DELETE FROM`. Projections accept column names, `AS` aliases, and `*`. A `SELECT DISTINCT` query must also project its `ORDER BY` columns. Inserts can omit nullable columns and columns with defaults. Writes can include `RETURNING`. A query with result columns returns a list of typed rows, and a write without result columns returns `Unit`.
- A `WHERE` clause accepts typed comparisons between columns, literals, or named parameters; `IS [NOT] NULL`; `[NOT] IN` lists; `[NOT] BETWEEN`; and text `[NOT] LIKE` with optional single-character `ESCAPE`. Combine predicates with `AND`, `OR`, `NOT`, and parentheses using SQL precedence. The checker rejects literal `NULL` comparisons and literal `NULL` entries in `IN` lists. Use `IS NULL` instead. `LIKE` keeps each engine's semantics. SQLite ignores ASCII case by default, and PostgreSQL is case-sensitive. PostgreSQL also treats backslash as an implicit escape character. Add an explicit `ESCAPE` clause for portable escaping. Repeated parameter names share a binding. Incompatible types, missing required insert columns, unknown names, ambiguous output names, and unsupported SQL fail the check. Joins, aggregates, subqueries, and dialect-specific expressions are outside the checked grammar.
- A `SELECT` can sort by one or more columns or output aliases and return one page of rows, for example `SELECT id AS book_id, title FROM books ORDER BY title ASC, book_id DESC LIMIT 20 OFFSET 40`. An output alias takes precedence over a source column of the same name. Both engines sort integers numerically and put NULLs last for ascending order and first for descending order. Use `NULLS FIRST` or `NULLS LAST` to override that order. `LIMIT` and its optional `OFFSET` accept nonnegative integer literals up to 9223372036854775807 or named parameters. Page parameters become required `D.I64` arguments, and generated functions reject negative bounds before executing SQL.
- Use ASCII unquoted identifiers of up to 63 characters. Query filenames follow the same identifier rules. SQL identifiers and parameter names fold to lowercase. Use single quotes with doubled apostrophes for SQL strings. A parameter value can hold any supported text without escaping.

The `generate` command checks the SQL files and library paths before it replaces the output module. The CLI searches `PATH` in Bend code. It resolves paths, including symlinks, with `/usr/bin/realpath` and checks executables with `/usr/bin/test`. Both utilities receive literal arguments, and the CLI does not evaluate shell code. The CLI reads input in 64 KiB chunks and validates UTF-8 strictly, including sequences that cross chunk boundaries. By default the CLI looks for `runtime.bend` and `decode.bend` beside the executable. If you install the binary separately, pass the library directory as the last argument. Generated imports are relative to the output file. Choose a Bend module filename such as `generated.bend`. Each name in its import path must begin with an ASCII letter or underscore and can also contain digits and hyphens.

```sh
typed-sql generate schema.sql queries generated.bend /path/to/typed-sql
# Fail if the checked-in generated module is stale; never rewrite it.
typed-sql generate --check schema.sql queries generated.bend /path/to/typed-sql
```

## Compose transactions

Generated calls work with `R.Action`, which passes the database session through each step and stops on the first error:

```bend
act = do R.Action<Unit>:
  db => Q.q_add_book(db, id, title, author, in_print)
  return Unit{}
result : R.Outcome<Unit> <- R.transaction(Unit, act, db)
```

`R.transaction` commits a successful action and rolls back an action or commit failure. It rejects a connection already in a transaction without rolling back the caller's work. Return `R.Action.fail(A, message)` for an application error. Callbacks must not issue `BEGIN`, `COMMIT`, or `ROLLBACK`, because `R.transaction` controls the transaction. Both `R.Good` and `R.Bad` return the session.

## Apply migrations

Name each file `VERSION_description.sql`, for example `001_books.sql` or `12_add_index.sql`. Versions are positive 32-bit unsigned integers and sort numerically. Pass the complete migration directory each time.

```sh
./typed-sql migrate sqlite catalog.db examples/migrations
PGHOST=localhost PGPORT=5432 PGUSER=app PGDATABASE=catalog \
  ./typed-sql migrate postgres examples/migrations
```

The PostgreSQL command reads `PGPASSWORD` when authentication requires it. It defaults to `localhost:5432`, user `postgres`, a database named after the user, and `PGSSLMODE=verify-full`. Use `PGSSLMODE=disable` for a local server configured for plaintext.

The runner takes a SQLite write lock or a PostgreSQL transaction-level advisory lock before it reads the migration history. It compares each applied filename and its full UTF-8 source with the journal in `_bend_migrations`. Duplicate versions, renamed or edited files, missing history, and inserting a version before an applied migration all produce errors. Keep the journal table reserved for the runner.

All pending statements and their history entries commit in one transaction. A failing statement rolls back the pending batch. Each statement error names its file and statement number. After correcting a pending migration, rerun the same command. SQLite can report a busy lock if another writer is active.

Migration files can contain table, index, and view DDL, including temporary tables and views for staging. They can also contain `INSERT`, `UPDATE`, and `DELETE`. A file can hold several statements. The runner splits statements at semicolons outside literals and comments, and it handles SQL doubled quotes. Use ordinary single-quoted strings and double-quoted identifiers. The runner rejects explicit transaction commands, parameters, dollar quoting, backslash-escaped strings, and nested comments. Keep migrations portable when applying the same directory to both databases.

## Tests

```sh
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

To test PostgreSQL on a local instance configured for passwordless access, run `bend tests/runtime.bend PORT USER DATABASE` and `bend tests/migrations.bend PORT USER DATABASE`. The runtime, migration, and integration suites use session-local test tables. Run `bend tests/integration.bend PORT USER DATABASE` for the generated caller suite. To regenerate its checked-in module, run `bend main.bend generate tests/fixtures/schema.sql tests/fixtures/queries tests/fixtures/generated.bend .`.

Bend 2.0.40 can report `an arity over 247` when native compilation specializes large inline calls or closures involving several `I64` values. Keep such calls in small top-level session helpers and pass runtime values. The integration suite does this for multi-row inserts and pagination. This workaround does not change the generated function signatures.

The checker covers the documented grammar and types. It does not replace applying the DDL to the target database. Engine-specific restrictions, automatically generated index names, collations, and database limits still apply. The SQLite driver cannot check the column count of an empty result. The runtime checks the column count of nonempty SQLite results and of all PostgreSQL results.

To measure checking and generation without compiler startup overhead, build the benchmark once and run the binary with a parameter count and an iteration count:

```sh
bend tests/benchmark.bend -o /tmp/typed-sql-benchmark
/tmp/typed-sql-benchmark 256 20
/tmp/typed-sql-benchmark 1024 20
```

Named parameter collection and SQL rendering use indexes instead of repeatedly scanning all parameters. The benchmark reports elapsed milliseconds and the total number of generated characters, so you can confirm that two runs produced the same output size.

## License

[MIT License](LICENSE)
