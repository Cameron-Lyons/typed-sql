#!/bin/sh
# Run with an existing typed-sql binary, or build one from the current checkout.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
lib="$tmp/store/lib"
mkdir -p "$tmp/bin" "$lib/examples" "$tmp/project" "$tmp/invalid.lib"
cp "$root/runtime.bend" "$root/decode.bend" "$root/rows.bend" "$root/url.bend" "$lib/"
cp -R "$root/effs" "$lib/"
cp "$lib/runtime.bend" "$lib/decode.bend" "$lib/rows.bend" "$lib/url.bend" "$tmp/invalid.lib/"
cp -R "$root/effs" "$tmp/invalid.lib/"
if [ "$#" -eq 0 ]; then
    bend "$root/main.bend" -o "$lib/typed-sql"
else
    cp "$1" "$lib/typed-sql"
fi
ln -s ../store/lib/typed-sql "$tmp/bin/typed-sql"
export PATH="$tmp/bin:$PATH"

cd "$tmp/project"
ln -s ../store/lib/examples generated
cp "$root/examples/catalog.bend" generated/
cp -R "$root/examples/queries" "$root/examples/migrations" .
mkdir queries/nested.sql migrations/nested.sql
schema=migrations/001_books.sql
output=generated/queries.bend

expect_error() {
    message=$1
    shift
    if "$@" >"$tmp/error" 2>&1; then
        echo "Expected failure from $*" >&2
        exit 1
    fi
    if ! grep -Fq -- "$message" "$tmp/error"; then
        cat "$tmp/error" >&2
        exit 1
    fi
}

expect_usage() {
    status=0
    typed-sql "$@" >"$tmp/usage-error" 2>&1 || status=$?
    if [ "$status" -ne 2 ]; then
        cat "$tmp/usage-error" >&2
        echo "Expected usage exit status 2 from typed-sql $*" >&2
        exit 1
    fi
    grep -Fq 'typed-sql check' "$tmp/usage-error"
}

expect_usage
expect_usage unknown
expect_usage --help extra
expect_usage --version extra
expect_usage -V extra
expect_usage check "$schema"
expect_usage generate --check "$schema" queries
expect_usage generate --check --check "$schema" queries "$output"
expect_usage generate --package
expect_usage generate --package cameron-lyons-typed-sql@1.0.0.0 "$schema" queries
expect_usage generate --package cameron-lyons-typed-sql@1.0.0.0 --package cameron-lyons-typed-sql@1.0.0.0 "$schema" queries "$output"
expect_usage generate --package cameron-lyons-typed-sql@1.0.0.0 "$schema" queries "$output" "$lib"
expect_usage generate --check "$schema" queries "$output" "$lib" extra
expect_usage migrate
expect_usage migrate sqlite catalog.db
expect_usage migrate postgres migrations extra
expect_usage migrate status
expect_usage migrate status sqlite catalog.db
expect_usage migrate status postgres migrations extra
expect_usage migrate --dry-run
expect_usage migrate --dry-run sqlite catalog.db
expect_usage migrate --dry-run postgres migrations extra
expect_usage migrate --dry-run --dry-run sqlite catalog.db migrations
expect_usage migrate --dry-run status sqlite catalog.db migrations
expect_usage migrate status --dry-run sqlite catalog.db migrations
expect_usage migrate down
expect_usage migrate down sqlite catalog.db
expect_usage migrate down postgres
expect_usage migrate down --dry-run
expect_usage migrate down --dry-run --dry-run sqlite catalog.db migrations
expect_usage migrate --dry-run down --dry-run sqlite catalog.db migrations
expect_usage migrate down sqlite catalog.db migrations --steps
expect_usage migrate down sqlite catalog.db migrations --steps 1 --steps 2
expect_usage migrate down sqlite catalog.db migrations --unknown

typed-sql check "$schema" queries
typed-sql check migrations queries
test "$(typed-sql --version)" = 'typed-sql 1.0.0'
test "$(typed-sql -V)" = 'typed-sql 1.0.0'
typed-sql --help >"$tmp/help"
grep -Fq 'generate [--check]' "$tmp/help"
grep -Fq -- '--package' "$tmp/help"
grep -Fq -- '--dry-run' "$tmp/help"
grep -Fq 'migrate status' "$tmp/help"
grep -Fq 'migrate down' "$tmp/help"
grep -Fq -- '--steps' "$tmp/help"
grep -Fq 'DATABASE_URL' "$tmp/help"
grep -Fq -- '--version' "$tmp/help"
grep -Fq 'PGCONNECT_TIMEOUT' "$tmp/help"
grep -Fq 'TYPED_SQL_PG_TIMEOUT_MS' "$tmp/help"
typed-sql -h >"$tmp/help-short"
cmp "$tmp/help" "$tmp/help-short"
typed-sql help >"$tmp/help-word"
cmp "$tmp/help" "$tmp/help-word"
(unset PWD; typed-sql generate "$schema" queries "$output")
grep -Fxq 'import ../runtime.bend as R' "$output"
cp "$output" "$tmp/expected.bend"
PWD=/stale typed-sql generate "$schema" queries "$output" "$lib"
cmp "$tmp/expected.bend" "$output"

# Verification is suitable for CI: it detects stale or missing output without
# replacing the module or creating a missing one.
touch -t 200001010000 "$output"
before=$(ls -ldin "$output")
typed-sql generate --check "$schema" queries "$output"
typed-sql generate --check "$schema" queries "$output" "$lib"
typed-sql generate --check migrations queries "$output"
typed-sql generate --check migrations queries "$output" "$lib"
test "$before" = "$(ls -ldin "$output")"

# Migrations directory replay handles ALTER TABLE evolution (ADD/RENAME/DROP COLUMN, RENAME TO).
mkdir -p evolved-migrations evolved-queries
cat >evolved-migrations/001_init.sql <<'SQL'
CREATE TABLE items_v1 (id BIGINT PRIMARY KEY NOT NULL, old_name TEXT NOT NULL, obsolete TEXT);
SQL
cat >evolved-migrations/002_evolve.sql <<'SQL'
ALTER TABLE items_v1 RENAME COLUMN old_name TO label;
ALTER TABLE items_v1 ADD COLUMN rating DOUBLE PRECISION NOT NULL DEFAULT 0.0;
ALTER TABLE items_v1 DROP COLUMN obsolete;
ALTER TABLE items_v1 RENAME TO items_v2;
INSERT INTO items_v2 (id, label, rating) VALUES (1, 'ok', 4.5);
SQL
cat >evolved-queries/find_evolved.sql <<'SQL'
SELECT id, label, rating FROM items_v2 WHERE rating >= :min_rating ORDER BY id ASC;
SQL
typed-sql check evolved-migrations evolved-queries
typed-sql generate evolved-migrations evolved-queries generated/evolved.bend
typed-sql generate --check evolved-migrations evolved-queries generated/evolved.bend
printf '%s\n' 'SELECT obsolete FROM items_v2;' >evolved-queries/bad_dropped.sql
expect_error 'unknown column' typed-sql check evolved-migrations evolved-queries
rm evolved-queries/bad_dropped.sql generated/evolved.bend

# BendHub --package mode emits portable package imports without needing local
# runtime files or importable directory names in the install/output paths.
mkdir -p "$tmp/install.1.0.0" "$tmp/out.v1.0.0"
cp "$lib/typed-sql" "$tmp/install.1.0.0/typed-sql"
pkg_out="$tmp/out.v1.0.0/queries.bend"
"$tmp/install.1.0.0/typed-sql" generate --package cameron-lyons-typed-sql@1.0.0.0 "$schema" queries "$pkg_out"
grep -Fxq 'import cameron-lyons-typed-sql@1.0.0.0/runtime.bend as R' "$pkg_out"
grep -Fxq 'import cameron-lyons-typed-sql@1.0.0.0/decode.bend as D' "$pkg_out"
"$tmp/install.1.0.0/typed-sql" generate --check --package cameron-lyons-typed-sql@1.0.0.0 "$schema" queries "$pkg_out"
"$tmp/install.1.0.0/typed-sql" generate --package cameron-lyons-typed-sql@1.0.0.0 --check "$schema" queries "$pkg_out"
hash_out="$tmp/out.v1.0.0/hashed.bend"
"$tmp/install.1.0.0/typed-sql" generate --package 0x0123456789abcdef0123456789abcdef "$schema" queries "$hash_out"
grep -Fxq 'import 0x0123456789abcdef0123456789abcdef/runtime.bend as R' "$hash_out"
grep -Fxq 'import 0x0123456789abcdef0123456789abcdef/decode.bend as D' "$hash_out"
"$tmp/install.1.0.0/typed-sql" generate --check --package 0x0123456789abcdef0123456789abcdef "$schema" queries "$hash_out"
for bad_pkg in 'typed-sql@0.1.0' 'Bad@0.1.0.0' '0x' '0xABCDEF' 'typed-sql@0.1.0.0/sub'; do
    expect_error 'BendHub package' typed-sql generate --package "$bad_pkg" "$schema" queries "$pkg_out"
done
# PATH lookup must skip an earlier file that cannot be executed.
mkdir "$tmp/shadow"
cp "$lib/typed-sql" "$tmp/shadow/typed-sql"
chmod 644 "$tmp/shadow/typed-sql"
PATH="$tmp/shadow:$PATH" typed-sql generate --check "$schema" queries "$output"
printf '\n# stale\n' >>"$output"
cp "$output" "$tmp/stale.bend"
expect_error 'out of date' typed-sql generate --check "$schema" queries "$output"
cmp "$tmp/stale.bend" "$output"
cp "$tmp/expected.bend" "$output"
expect_error 'missing.bend' typed-sql generate --check "$schema" queries generated/missing.bend
test ! -e generated/missing.bend
cp queries/find_book.sql "$tmp/find_book.sql"
printf '%s\n' 'SELECT title FROM books WHERE title = :title;' >queries/find_book.sql
expect_error 'out of date' typed-sql generate --check "$schema" queries "$output"
cmp "$tmp/expected.bend" "$output"
cp "$tmp/find_book.sql" queries/find_book.sql

expect_error 'unsupported by Bend imports' typed-sql generate "$schema" queries "$output" "$tmp/invalid.lib"
cmp "$tmp/expected.bend" "$output"
cp "$output" generated/2bad.bend
expect_error 'output filename' typed-sql generate "$schema" queries generated/2bad.bend
cmp "$tmp/expected.bend" generated/2bad.bend
expect_error 'replace its own' typed-sql generate "$schema" queries "$lib/runtime.bend"
cmp "$root/runtime.bend" "$lib/runtime.bend"
expect_error 'replace its own' typed-sql generate "$schema" queries "$lib/rows.bend"
cmp "$root/rows.bend" "$lib/rows.bend"
expect_error 'replace its own' typed-sql generate "$schema" queries "$lib/url.bend"
cmp "$root/url.bend" "$lib/url.bend"
printf '%s\n' 'SELECT missing FROM books;' >queries/invalid.sql
expect_error 'unknown column' typed-sql generate "$schema" queries "$output"
cmp "$tmp/expected.bend" "$output"
# Overlong, surrogate, out-of-range, stray continuation, and truncated UTF-8.
for invalid in '\0300\0257' '\0355\0240\0200' '\0364\0220\0200\0200' '\0200' '\0360\0237'; do
    printf 'SELECT title FROM books; -- %b' "$invalid" >queries/invalid.sql
    expect_error 'invalid UTF-8' typed-sql generate "$schema" queries "$output"
    cmp "$tmp/expected.bend" "$output"
done
rm queries/invalid.sql

# A UTF-8 sequence may cross a 64 KiB input chunk; a bad continuation must
# still fail without replacing a generated module.
prefix='SELECT title FROM books; -- '
{
    printf '%s' "$prefix"
    awk -v n="$((65535 - ${#prefix}))" 'BEGIN { for (i = 0; i < n; i++) printf " " }'
} >"$tmp/boundary-prefix"
cp "$tmp/boundary-prefix" queries/boundary.sql
printf '\303\251\n' >>queries/boundary.sql
typed-sql check "$schema" queries
cp "$tmp/boundary-prefix" queries/boundary.sql
printf '\303(\n' >>queries/boundary.sql
expect_error 'invalid UTF-8' typed-sql generate "$schema" queries "$output"
cmp "$tmp/expected.bend" "$output"
rm queries/boundary.sql

# Invalid and empty migration directories fail before opening SQLite or PostgreSQL.
mkdir -p empty-migrations/nested.sql
printf 'not sql\n' >empty-migrations/README.txt
expect_error 'no .sql migration files' typed-sql migrate sqlite unopened-empty.db empty-migrations
test ! -e unopened-empty.db
expect_error 'no .sql migration files' typed-sql migrate status sqlite unopened-empty.db empty-migrations
test ! -e unopened-empty.db
expect_error 'no .sql migration files' typed-sql migrate --dry-run sqlite unopened-empty.db empty-migrations
test ! -e unopened-empty.db
expect_error 'no .sql migration files' env PGPORT=invalid typed-sql migrate postgres empty-migrations
expect_error 'no .sql migration files' env PGPORT=invalid typed-sql migrate status postgres empty-migrations
expect_error 'no .sql migration files' env PGPORT=invalid typed-sql migrate --dry-run postgres empty-migrations
mkdir duplicates
cp migrations/001_books.sql duplicates/001_books.sql
cp migrations/001_books.sql duplicates/1_duplicate.sql
expect_error 'duplicate migration version' typed-sql migrate sqlite unopened.db duplicates
test ! -e unopened.db
expect_error 'duplicate migration version' typed-sql migrate status sqlite unopened.db duplicates
test ! -e unopened.db
expect_error 'duplicate migration version' typed-sql migrate --dry-run sqlite unopened.db duplicates
test ! -e unopened.db
expect_error 'duplicate migration version' env PGPORT=invalid typed-sql migrate postgres duplicates
expect_error 'PGCONNECT_TIMEOUT' env PGCONNECT_TIMEOUT=invalid typed-sql migrate postgres migrations
expect_error 'PGCONNECT_TIMEOUT' env PGCONNECT_TIMEOUT=5000000 typed-sql migrate postgres migrations
expect_error 'TYPED_SQL_PG_TIMEOUT_MS' env TYPED_SQL_PG_TIMEOUT_MS=invalid typed-sql migrate postgres migrations
expect_error 'DATABASE_URL' env DATABASE_URL=mysql://user:pass@localhost/db typed-sql migrate postgres migrations
expect_error 'DATABASE_URL' env DATABASE_URL='postgres://user@localhost/db?sslmode=require' typed-sql migrate status postgres migrations
expect_error 'DATABASE_URL' env DATABASE_URL='postgres://user@localhost/db?sslmode=verify-full&host=/var/run/postgresql' typed-sql migrate down postgres migrations
expect_error '--steps' typed-sql migrate down sqlite unopened.db migrations --steps 0
expect_error '--steps' typed-sql migrate down sqlite unopened.db migrations --steps abc
expect_error 'nonexistent-lib' typed-sql generate "$schema" queries "$output" "$tmp/nonexistent-lib"

# Paths are passed literally, including shell syntax, quotes, and newlines.
odd='queries $(touch injected-dollar) `touch injected-backtick`'
odd="$odd 'quoted
directory"
cp -R queries "$odd"
typed-sql check "$schema" "$odd"
typed-sql generate --check "$schema" "$odd" "$output"
ln -s ../store/lib "$odd-library"
typed-sql generate --check "$schema" "$odd" "$output" "$odd-library"
ln -s ../store/lib/examples "$odd-output"
typed-sql generate --check "$schema" "$odd" "$odd-output/queries.bend"
test ! -e injected-dollar
test ! -e injected-backtick

# A real replacement character is valid input, as are two- and four-byte text.
cat >>migrations/002_catalog.sql <<'SQL'
INSERT INTO books (id, title, author, in_print) VALUES (2, 'Café � 🐈', NULL, FALSE);
SQL
# Fresh DB status and --dry-run must report all migrations pending without creating the file.
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-fresh"
printf '%s\n' '001_books.sql: pending' '002_catalog.sql: pending' >"$tmp/status-fresh-expected"
diff -u "$tmp/status-fresh-expected" "$tmp/status-fresh"
test ! -e catalog.db
typed-sql migrate --dry-run sqlite catalog.db migrations >"$tmp/dry-fresh"
printf '%s\n' 'Dry run: 2 pending migrations:' '  001_books.sql' '  002_catalog.sql' >"$tmp/dry-fresh-expected"
diff -u "$tmp/dry-fresh-expected" "$tmp/dry-fresh"
test ! -e catalog.db

# Existing empty DB file must not be written to by status or --dry-run.
: >empty.db
typed-sql migrate status sqlite empty.db migrations >"$tmp/status-empty"
diff -u "$tmp/status-fresh-expected" "$tmp/status-empty"
typed-sql migrate --dry-run sqlite empty.db migrations >"$tmp/dry-empty"
diff -u "$tmp/dry-fresh-expected" "$tmp/dry-empty"
test ! -s empty.db

# Missing parent directory fails cleanly on read-only modes.
expect_error 'no-such-dir/fresh.db' typed-sql migrate status sqlite no-such-dir/fresh.db migrations
expect_error 'no-such-dir/fresh.db' typed-sql migrate --dry-run sqlite no-such-dir/fresh.db migrations

# Paired *.down.sql scripts must be ignored by check, generate, migrate up, status, and --dry-run.
cat >migrations/002_catalog.down.sql <<'SQL'
DELETE FROM books WHERE id IN (1, 2);
DROP INDEX books_in_print;
SQL
typed-sql check migrations queries
typed-sql generate --check migrations queries "$output"
# Fresh DB down --dry-run reports 0 without creating the file.
test "$(typed-sql migrate down --dry-run sqlite catalog.db migrations)" = 'Dry run: 0 migrations to roll back.'
test ! -e catalog.db
test "$(typed-sql migrate --dry-run down sqlite catalog.db migrations --steps 2)" = 'Dry run: 0 migrations to roll back.'
test ! -e catalog.db

typed-sql migrate sqlite catalog.db migrations
test "$(typed-sql migrate sqlite catalog.db migrations)" = 'Applied 0 migrations.'
test "$(typed-sql migrate --dry-run sqlite catalog.db migrations)" = 'Dry run: 0 pending migrations.'
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-applied"
grep -Fq '001_books.sql: applied (' "$tmp/status-applied"
grep -Fq '002_catalog.sql: applied (' "$tmp/status-applied"
! grep -Fq 'applied (unknown)' "$tmp/status-applied"

# Down migration cycle: down --dry-run -> down --steps 1 -> status -> missing down error -> re-up.
typed-sql migrate down --dry-run sqlite catalog.db migrations >"$tmp/down-dry-1"
printf '%s\n' 'Dry run: 1 migration to roll back:' '  002_catalog.down.sql' >"$tmp/down-dry-1-expected"
diff -u "$tmp/down-dry-1-expected" "$tmp/down-dry-1"
typed-sql migrate --dry-run down sqlite catalog.db migrations >"$tmp/down-dry-1b"
diff -u "$tmp/down-dry-1-expected" "$tmp/down-dry-1b"
expect_error 'missing down migration file: 001_books.down.sql' typed-sql migrate down --dry-run sqlite catalog.db migrations --steps 2
test "$(typed-sql migrate down sqlite catalog.db migrations --steps 1)" = 'Rolled back 1 migrations.'
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-after-down"
grep -Fq '001_books.sql: applied (' "$tmp/status-after-down"
grep -Fxq '002_catalog.sql: pending' "$tmp/status-after-down"
expect_error 'missing down migration file: 001_books.down.sql' typed-sql migrate down sqlite catalog.db migrations
test "$(typed-sql migrate sqlite catalog.db migrations)" = 'Applied 1 migrations.'
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-reup"
grep -Fq '001_books.sql: applied (' "$tmp/status-reup"
grep -Fq '002_catalog.sql: applied (' "$tmp/status-reup"
rm migrations/002_catalog.down.sql

# Pending third migration shows in status and --dry-run without mutating the database.
printf '%s\n' "INSERT INTO books (id, title, author, in_print) VALUES (3, 'Pending Book', NULL, TRUE);" >migrations/003_extra.sql
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-partial"
grep -Fq '001_books.sql: applied (' "$tmp/status-partial"
grep -Fq '002_catalog.sql: applied (' "$tmp/status-partial"
grep -Fxq '003_extra.sql: pending' "$tmp/status-partial"
typed-sql migrate --dry-run sqlite catalog.db migrations >"$tmp/dry-one"
printf '%s\n' 'Dry run: 1 pending migration:' '  003_extra.sql' >"$tmp/dry-one-expected"
diff -u "$tmp/dry-one-expected" "$tmp/dry-one"
typed-sql migrate status sqlite catalog.db migrations >"$tmp/status-partial-after"
diff -u "$tmp/status-partial" "$tmp/status-partial-after"
rm migrations/003_extra.sql

# Checksum mismatch and missing applied migration fail cleanly in status and --dry-run.
cp migrations/002_catalog.sql "$tmp/002_catalog.sql.orig"
printf '%s\n' '-- edited' >>migrations/002_catalog.sql
expect_error 'differs' typed-sql migrate status sqlite catalog.db migrations
expect_error 'differs' typed-sql migrate --dry-run sqlite catalog.db migrations
cp "$tmp/002_catalog.sql.orig" migrations/002_catalog.sql
mkdir only-one
cp migrations/001_books.sql only-one/
expect_error 'missing' typed-sql migrate status sqlite catalog.db only-one
expect_error 'missing' typed-sql migrate --dry-run sqlite catalog.db only-one

# Legacy v0.1.0 SQLite DB without applied_at upgrades cleanly on migrate and stays untouched on status/--dry-run.
if command -v sqlite3 >/dev/null 2>&1; then
    mkdir legacy-migrations
    printf '%s' 'CREATE TABLE legacy_t(id BIGINT PRIMARY KEY);' >legacy-migrations/001_init.sql
    printf '%s' 'INSERT INTO legacy_t VALUES (1);' >legacy-migrations/002_seed.sql
    sqlite3 legacy.db "CREATE TABLE _bend_migrations (version BIGINT NOT NULL PRIMARY KEY, name TEXT NOT NULL, source TEXT NOT NULL); CREATE TABLE legacy_t(id BIGINT PRIMARY KEY); INSERT INTO _bend_migrations (version, name, source) VALUES (1, '001_init.sql', 'CREATE TABLE legacy_t(id BIGINT PRIMARY KEY);');"
    typed-sql migrate status sqlite legacy.db legacy-migrations >"$tmp/legacy-status-before"
    printf '%s\n' '001_init.sql: applied (unknown)' '002_seed.sql: pending' >"$tmp/legacy-status-before-expected"
    diff -u "$tmp/legacy-status-before-expected" "$tmp/legacy-status-before"
    typed-sql migrate --dry-run sqlite legacy.db legacy-migrations >"$tmp/legacy-dry"
    printf '%s\n' 'Dry run: 1 pending migration:' '  002_seed.sql' >"$tmp/legacy-dry-expected"
    diff -u "$tmp/legacy-dry-expected" "$tmp/legacy-dry"
    test -z "$(sqlite3 legacy.db "SELECT name FROM pragma_table_info('_bend_migrations') WHERE name = 'applied_at';")"
    test "$(typed-sql migrate sqlite legacy.db legacy-migrations)" = 'Applied 1 migrations.'
    typed-sql migrate status sqlite legacy.db legacy-migrations >"$tmp/legacy-status-after"
    grep -Fxq '001_init.sql: applied (unknown)' "$tmp/legacy-status-after"
    grep -Fq '002_seed.sql: applied (' "$tmp/legacy-status-after"
    ! grep -Fq '002_seed.sql: applied (unknown)' "$tmp/legacy-status-after"
fi
bend "$lib/examples/catalog.bend" catalog.db 'Café � 🐈' >"$tmp/actual"
printf '%s\n' 'Café � 🐈 by unknown' 'In print: False' >"$tmp/expected"
diff -u "$tmp/expected" "$tmp/actual"
echo 'CLI tests passed'
