# Changelog

All notable changes to `typed-sql` are documented in this file.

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
