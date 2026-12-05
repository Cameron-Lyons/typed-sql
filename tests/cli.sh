#!/bin/sh
# Run with an existing typed-sql binary, or build one from the current checkout.
set -eu

root=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
lib="$tmp/store/lib"
mkdir -p "$tmp/bin" "$lib/examples" "$tmp/project" "$tmp/invalid.lib"
cp "$root/runtime.bend" "$root/decode.bend" "$lib/"
cp "$lib/runtime.bend" "$lib/decode.bend" "$tmp/invalid.lib/"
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
    if ! grep -Fq "$message" "$tmp/error"; then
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
expect_usage generate --package cameron-lyons-typed-sql@0.1.0.0 "$schema" queries
expect_usage generate --package cameron-lyons-typed-sql@0.1.0.0 --package cameron-lyons-typed-sql@0.1.0.0 "$schema" queries "$output"
expect_usage generate --package cameron-lyons-typed-sql@0.1.0.0 "$schema" queries "$output" "$lib"
expect_usage generate --check "$schema" queries "$output" "$lib" extra
expect_usage migrate sqlite catalog.db
expect_usage migrate postgres migrations extra

typed-sql check "$schema" queries
test "$(typed-sql --version)" = 'typed-sql 0.1.0'
test "$(typed-sql -V)" = 'typed-sql 0.1.0'
typed-sql --help >"$tmp/help"
grep -Fq 'generate [--check]' "$tmp/help"
grep -Fq -- '--package' "$tmp/help"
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
test "$before" = "$(ls -ldin "$output")"

# BendHub --package mode emits portable package imports without needing local
# runtime files or importable directory names in the install/output paths.
mkdir -p "$tmp/install.0.1.0" "$tmp/out.v0.1.0"
cp "$lib/typed-sql" "$tmp/install.0.1.0/typed-sql"
pkg_out="$tmp/out.v0.1.0/queries.bend"
"$tmp/install.0.1.0/typed-sql" generate --package cameron-lyons-typed-sql@0.1.0.0 "$schema" queries "$pkg_out"
grep -Fxq 'import cameron-lyons-typed-sql@0.1.0.0/runtime.bend as R' "$pkg_out"
grep -Fxq 'import cameron-lyons-typed-sql@0.1.0.0/decode.bend as D' "$pkg_out"
"$tmp/install.0.1.0/typed-sql" generate --check --package cameron-lyons-typed-sql@0.1.0.0 "$schema" queries "$pkg_out"
"$tmp/install.0.1.0/typed-sql" generate --package cameron-lyons-typed-sql@0.1.0.0 --check "$schema" queries "$pkg_out"
hash_out="$tmp/out.v0.1.0/hashed.bend"
"$tmp/install.0.1.0/typed-sql" generate --package 0x0123456789abcdef0123456789abcdef "$schema" queries "$hash_out"
grep -Fxq 'import 0x0123456789abcdef0123456789abcdef/runtime.bend as R' "$hash_out"
grep -Fxq 'import 0x0123456789abcdef0123456789abcdef/decode.bend as D' "$hash_out"
"$tmp/install.0.1.0/typed-sql" generate --check --package 0x0123456789abcdef0123456789abcdef "$schema" queries "$hash_out"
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
expect_error 'no .sql migration files' env PGPORT=invalid typed-sql migrate postgres empty-migrations
mkdir duplicates
cp migrations/001_books.sql duplicates/001_books.sql
cp migrations/001_books.sql duplicates/1_duplicate.sql
expect_error 'duplicate migration version' typed-sql migrate sqlite unopened.db duplicates
test ! -e unopened.db
expect_error 'duplicate migration version' env PGPORT=invalid typed-sql migrate postgres duplicates
expect_error 'PGCONNECT_TIMEOUT' env PGCONNECT_TIMEOUT=invalid typed-sql migrate postgres migrations
expect_error 'PGCONNECT_TIMEOUT' env PGCONNECT_TIMEOUT=5000000 typed-sql migrate postgres migrations
expect_error 'TYPED_SQL_PG_TIMEOUT_MS' env TYPED_SQL_PG_TIMEOUT_MS=invalid typed-sql migrate postgres migrations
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
typed-sql migrate sqlite catalog.db migrations
test "$(typed-sql migrate sqlite catalog.db migrations)" = 'Applied 0 migrations.'
bend "$lib/examples/catalog.bend" catalog.db 'Café � 🐈' >"$tmp/actual"
printf '%s\n' 'Café � 🐈 by unknown' 'In print: False' >"$tmp/expected"
diff -u "$tmp/expected" "$tmp/actual"
echo 'CLI tests passed'
