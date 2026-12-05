# Changelog

All notable changes to `typed-sql` are documented in this file.

## [0.1.0] - 2026-12-04

Initial release of `typed-sql` for Bend 2 (tested with Bend 2.0.40; BendHub package version `0.1.0.0`).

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
- Rejected `CREATE UNIQUE INDEX` with `DESC` columns as foreign key targets to match PostgreSQL.
- Rejected empty migration directories before opening a database.
- Prevented SQLite `R.close` errors from aborting the process via `IO.try`.
- Skipped redundant `ROLLBACK` on PostgreSQL when `ReadyForQuery` already reports idle status (`'I'`) after a failed `COMMIT`.
