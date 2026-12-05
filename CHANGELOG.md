# Changelog

All notable changes to `typed-sql` are documented in this file.

## [1.0.0] - 2026-12-05

First stable `1.0.0` release (`typed-sql 1.0.0`, BendHub package `cameron-lyons-typed-sql@1.0.0.0`), with zero `@unsafe` code across the repository, all pure modules verified with `bend --check-only` (`ALL PROOFS CHECK`), and portable `#define BANGS 0` C11 output.

### Added
- **Expanded SQL types:** `REAL` / `DOUBLE` / `DOUBLE PRECISION` (`D.F64`), `BLOB` / `BYTEA` (`D.Blob` with native SQLite blob binding and PostgreSQL `\x` hex wire transport), `DATE` (`D.Date`), `TIMESTAMP` (`D.Timestamp`), `TIMESTAMPTZ` (`D.Timestamptz`), `NUMERIC` / `DECIMAL` (`D.Decimal`), and `JSON` / `JSONB` (`D.Json`), with strict SQLite storage-class guards and PostgreSQL OID validation.
- **Schema evolution & migrations-dir replay:** `ALTER TABLE` (`ADD COLUMN`, `DROP COLUMN`, `RENAME COLUMN`, `RENAME TO`) with PK/UNIQUE/FK tracking; `typed-sql check` and `typed-sql generate` accept either a single `.sql` schema file or a migrations directory replayed in version order.
- **Richer checked SQL:** chained `INNER JOIN` and `LEFT [OUTER] JOIN` (aliases, qualified columns, ambiguity rejection, automatic `Maybe` promotion on `LEFT JOIN` right side); aggregates (`COUNT(*)`, `COUNT(col)`, `COUNT(DISTINCT col)`, `SUM`, `AVG`, `MIN`, `MAX`) with `GROUP BY` and `HAVING`; `ON CONFLICT [(cols)] DO NOTHING` and `DO UPDATE SET` (`excluded.*`, `RETURNING`); `UNION` / `UNION ALL` with nullability unification and outer `ORDER BY` / `LIMIT` / `OFFSET`; non-recursive `WITH` CTEs; `IN` / `NOT IN` / `[NOT] EXISTS` / scalar subqueries.
- **Connection pool (`R.Pool`):** `Chan`-backed `Data` pool safe under `IO.fork` concurrency (`R.open_pool_sqlite`, `R.open_pool_sqlite_with_timeout`, `R.open_pool_postgres`, `R.open_pool_postgres_url`, `R.pool_with`, `R.pool_borrow`, `R.pool_release`, `R.pool_discard`, `R.pool_close`) with idle-socket liveness probing (`Wire.idle`), dirty-transaction cleanup, and automatic broken-connection replacement on `R.Disconnected`.
- **PostgreSQL prepared-statement caching:** per-session named prepared statement cache (`tsql_0`, `tsql_1`, ...) sending `Bind`/`Execute`/`Sync` without re-sending `Parse`/`Describe` on repeated calls, preserving cached column OID validation, automatic invalidation on DDL/`SET`/`DEALLOCATE`, stale-plan recovery (`26000`/`0A000`), and clean re-preparation on reconnect (`R.pg_prepared_count`, `R.clear_pg_cache`).
- **Pure `DATABASE_URL` parser (`url.bend`) & PostgreSQL Unix domain sockets:** `postgres://` and `postgresql://` parsing (strict UTF-8 percent-decoding, IPv6 `[::1]`, query parameters `sslmode`, `connect_timeout`, `host`, `port`, `user`, `password`, `dbname`), POSIX `AF_UNIX` transport (`effs/unix_connect.{c,js}`), `R.open_postgres_url`, `R.pg_config_from_url`, and `DATABASE_URL` / `PGHOST=/path` support in `typed-sql migrate postgres`.
- **Savepoints / nested transactions:** `R.savepoint`, `R.try_savepoint`, `R.nested`, and `R.try_nested` using `SAVEPOINT` / `RELEASE SAVEPOINT` / `ROLLBACK TO SAVEPOINT` on both SQLite and PostgreSQL.
- **Down migrations:** optional paired `VERSION_description.down.sql` scripts (ignored during `migrate` up, `status`, `--dry-run`, `check`, and `generate`) and `typed-sql migrate down [--dry-run] <sqlite DB|postgres> MIGRATION_DIR [--steps N]` (default `--steps 1`) plus `Mig.down`, `Mig.down_dry_run`, and `S.parse_down`.
- **Deterministic fuzz & property testing:** pure `tests/fuzz.bend` (passes `bend tests/fuzz.bend --check-only` `ALL PROOFS CHECK`) exercising the SQL lexer, `ALTER TABLE` schema evolution, query checker/codegen, `DATABASE_URL` parser, decoders, and migration script splitter.

### Changed
- Bumped CLI `--version` output to `typed-sql 1.0.0`, updated `package.bend` for `cameron-lyons-typed-sql@1.0.0.0` (including `url.bend` and `effs/unix_connect.{c,js}`), and updated release tarballs and CI (adding `url.bend` and `tests/fuzz.bend` proof checks, `DATABASE_URL`, `migrate down`, savepoints, pooling, prepared-statement reuse, and live PostgreSQL 18 Unix socket testing).

## [0.2.0] - 2026-12-05

BendHub package `cameron-lyons-typed-sql@0.2.0.0`.

### Added
- Pure root module `rows.bend` (`Cell`, `Row`, `Rows`, `Checked`) so `decode.bend` and `tests/decode.bend` have zero foreign dependencies and pass `bend --check-only` (`ALL PROOFS CHECK`); included `rows.bend` in `package.bend`, `files.bend` library checks, and release tarballs.
- Pure command empty-row check `D.expect_empty` in `decode.bend`, with `R.decode_select` and `R.decode_command` wrappers in `runtime.bend` preserving `R.Outcome` (`R.Good`, `R.Bad`, `R.Disconnected`) compatibility.
- Migration timestamp tracking (`applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP`) in `_bend_migrations`, with automatic in-place upgrade (`ALTER TABLE _bend_migrations ADD COLUMN applied_at TEXT`) for existing `v0.1.0` databases while preserving `NULL` on legacy rows.
- Read-only `typed-sql migrate status <sqlite DB|postgres> MIGRATION_DIR` and `typed-sql migrate --dry-run <sqlite DB|postgres> MIGRATION_DIR` CLI commands plus `Mig.status` and `Mig.dry_run` library helpers; both validate full-source history without mutating the database or creating `_bend_migrations` (or an uncreated SQLite file).
- Concurrent `IO.fork` migration lock contention tests in `tests/migrations.bend` for both SQLite (`BEGIN IMMEDIATE` / `busy_timeout` / `SQLITE_BUSY` retry serialization) and PostgreSQL (`pg_advisory_xact_lock` racing and fresh `READ COMMITTED` snapshot verification).
- Live GitHub Actions CI tests for PostgreSQL 18 `SCRAM-SHA-256` authentication and `PGSSLMODE=verify-full` TLS certificate/hostname verification (both `SSL_CERT_FILE` and system CA trust store), plus `rows.bend`, `decode.bend`, and `tests/decode.bend` `--check-only` proof checks.

### Changed
- Bumped CLI `--version` output to `typed-sql 0.2.0` and updated generated query modules (`examples/queries.bend`, `tests/fixtures/generated.bend`) to call `R.decode_select` / `R.decode_command`.

## [0.1.0] - 2026-12-04

Initial release of `typed-sql` for Bend 2 (tested with Bend 2.0.40; BendHub package `cameron-lyons-typed-sql@0.1.0.0`).

### Added
- Offline SQL schema parser and typed query checker (`model.bend`, `lexer.bend`, `schema.bend`, `binding.bend`, `checker.bend`) covering `CREATE TABLE`, `CREATE [UNIQUE] INDEX`, foreign keys with referential actions, single-table `SELECT` / `INSERT` / `UPDATE` / `DELETE`, `RETURNING`, `DISTINCT`, `ORDER BY` with `NULLS FIRST`/`NULLS LAST`, `LIMIT`/`OFFSET`, `IN`, `BETWEEN`, and `LIKE ... ESCAPE`.
- Typed Bend code generator (`generate.bend`) emitting parameterized SQLite and PostgreSQL query functions and row decoders (`decode.bend`).
- BendHub package support: root `package.bend` entry point covering all library modules (`runtime.bend`, `decode.bend`, `migrations.bend`, `scripts.bend`, etc.) and `typed-sql generate --package <pkg>` (`<name>@<a>.<b>.<c>.<d>` or `0x<lowercase-hex>`).
- Database runtime (`runtime.bend`) with prepared-statement SQLite and PostgreSQL adapters, `R.Action` transaction composition, `R.PgConfig` / `R.pg_config` / `R.open_postgres_config` / `R.open_postgres_params` helpers, and `R.open_sqlite_with_timeout` / `R.sqlite_busy_timeout` helpers.
- Transactional SQL migration runner (`scripts.bend`, `migrations.bend`) with full-source drift detection, SQLite write locking, and PostgreSQL advisory locking.
- CLI (`main.bend`, `files.bend`) with `check`, `generate` (`--check`, `--package`), `migrate sqlite`, `migrate postgres`, `--help`/`-h`/`help`, `--version`/`-V`, configurable PostgreSQL timeout (`PGCONNECT_TIMEOUT` / `TYPED_SQL_PG_TIMEOUT_MS`), and portable `PATH`-based utility lookup.
- GitHub Actions CI (Linux SQLite + PostgreSQL, macOS pure + SQLite + CLI) and `v*` tag release workflow publishing Linux `x86_64` and macOS `arm64` tarballs with `SHA256SUMS`.

### Fixed
- Removed GNU-only `/usr/bin/realpath -e`, `/usr/bin/test -x`, and `stat -c` dependencies for macOS/BSD portability.
- Rejected empty migration directories before opening a database.
- Prevented SQLite `R.close` errors from aborting the process via `IO.try`.
- Skipped redundant `ROLLBACK` on PostgreSQL when `ReadyForQuery` already reports idle status (`'I'`) after a failed `COMMIT`.
