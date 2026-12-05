# Run without arguments for SQLite, or with a local Postgres port, user and db.
import Base
import bend-kit-files@0.4.0.1/files.bend as Fs
import ../runtime.bend as R
import ../decode.bend as D
import ../rows.bend as RowData

def assert(ok: Bool, msg: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, msg)

def rows_equal(rows: R.Rows) -> Bool:
  match rows:
    case [[Some{lo}, Some{name}, None{}], [Some{hi}, Some{z}, Some{empty}]]:
      String.eq(lo, "-9223372036854775808") && String.eq(name, "Zoë '😀'; --") &&
        String.eq(hi, "9223372036854775807") && String.eq(z, "z") && String.eq(empty, "")
    case _: False{}

def show_cell(c: R.Cell) -> String:
  match c:
    case None{}: "NULL"
    case Some{s}: String.quote(s)

def show_row_go(r: R.Row, acc: List<&2, String>) -> String:
  match r:
    case Nil{}: "[" ++ String.join(List.reverse(&2, String, acc), ", ") ++ "]"
    case c <> rest: show_row_go(rest, show_cell(c) <> acc)

def show_rows_go(rs: R.Rows, acc: List<&2, String>) -> String:
  match rs:
    case Nil{}: "[" ++ String.join(List.reverse(&2, String, acc), ", ") ++ "]"
    case r <> rest: show_rows_go(rest, show_row_go(r, Nil{}) <> acc)

def show_rows(rs: R.Rows) -> String:
  show_rows_go(rs, Nil{})

def assert_rows_msg(ok: Bool, db: R.Db, msg: String) -> IO(R.Db):
  match ok:
    case True{}: IO.pure(R.Db, db)
    case False{}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, msg)

def assert_rows(ok: Bool, db: R.Db) -> IO(R.Db):
  assert_rows_msg(ok, db, "unexpected rows")

def success(result: R.Outcome<R.Rows>, inspect: Bool) -> IO(R.Db):
  match result:
    case R.Good{db, rows}: assert_rows(Bool.not(inspect) || rows_equal(rows), db)
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def rejected(result: R.Outcome<R.Rows>) -> IO(R.Db):
  match result:
    case R.Bad{db, _}: IO.pure(R.Db, db)
    case R.Good{db, _}: assert_rows(False{}, db)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def storage_classes(db: R.Db) -> IO(R.Db):
  match db:
    case R.Postgres{conn, cache, sp}: IO.pure(R.Db, R.Postgres{conn, cache, sp})
    case R.SQLite{id, sp}:
      do IO<R.Db>:
        blob : R.Outcome<R.Rows> <- R.run(R.SQLite{id, sp}, "SELECT X'31'", "", Nil{}, 1)
        d1 : R.Db <- rejected(blob)
        real : R.Outcome<R.Rows> <- R.run(d1, "SELECT 1.5", "", Nil{}, 1)
        d2 : R.Db <- rejected(real)
        integer : R.Outcome<R.Rows> <- R.run(d2, "SELECT 1", "", Nil{}, 1)
        rejected(integer)

def shape_checks(db: R.Db) -> IO(R.Db):
  do IO<R.Db>:
    missing : R.Outcome<R.Rows> <- R.run(db, "SELECT ?1", "SELECT $1::text", Nil{}, 1)
    a : R.Db <- rejected(missing)
    # A missing nullable value must fail before the statement changes the table.
    missing_write : R.Outcome<R.Rows> <- R.run(a, "INSERT INTO test_runtime(id, name) VALUES (0, ?1)", "INSERT INTO test_runtime(id, name) VALUES (0, $1)", Nil{}, 0)
    unwritten : R.Db <- rejected(missing_write)
    extra : R.Outcome<R.Rows> <- R.run(unwritten, "SELECT ?1", "SELECT $1::text", [Some{"one"}, Some{"two"}], 1)
    b : R.Db <- rejected(extra)
    short : R.Outcome<R.Rows> <- R.run(b, "SELECT 'one', 'two'", "SELECT 'one', 'two'", Nil{}, 1)
    c : R.Db <- rejected(short)
    wide : R.Outcome<R.Rows> <- R.run(c, "SELECT 'one'", "SELECT 'one'", Nil{}, 2)
    rejected(wide)

def action_value(result: R.Outcome<U32>, expected: U32) -> IO(R.Db):
  match result:
    case R.Good{db, value}: assert_rows(U32.is_eq(value, expected), db)
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def action_failed(result: R.Outcome<U32>, part: String) -> IO(R.Db):
  match result:
    case R.Bad{db, error}: assert_rows(String.contains(String.to_lower(error), part), db)
    case R.Good{db, _}: assert_rows(False{}, db)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def counted(result: R.Outcome<R.Rows>, expected: String) -> IO(R.Db):
  match result:
    case R.Good{db, [[Some{count}]]}: assert_rows(String.eq(count, expected), db)
    case R.Good{db, _}: assert_rows(False{}, db)
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def count_rows(db: R.Db, expected: String) -> IO(R.Db):
  do IO<R.Db>:
    +sql : String = "SELECT CAST(COUNT(*) AS TEXT) FROM test_transactions"
    result : R.Outcome<R.Rows> <- R.run(db, sql, sql, Nil{}, 1)
    counted(result, expected)

# Deliberately hide a database failure to check PostgreSQL's aborted status.
def swallowed(result: R.Outcome<R.Rows>) -> R.Outcome<U32>:
  match result:
    case R.Good{db, _}: R.Good{db, 1}
    case R.Bad{db, _}: R.Good{db, 1}
    case R.Disconnected{error}: R.Disconnected{error}

def aborted(db: R.Db) -> IO(R.Db):
  match db:
    case R.SQLite{id, sp}: IO.pure(R.Db, R.SQLite{id, sp})
    case R.Postgres{conn, cache, sp}:
      act = do R.Action<U32>:
        R.command("INSERT INTO test_transactions(id) VALUES (2)")
        db => do IO<R.Outcome<U32>>:
          +sql : String = "INSERT INTO test_transactions(id) VALUES (1)"
          r : R.Outcome<R.Rows> <- R.run(db, sql, sql, Nil{}, 0)
          return swallowed(r)
      do IO<R.Db>:
        result : R.Outcome<U32> <- R.transaction(U32, act, R.Postgres{conn, cache, sp})
        clean : R.Db <- action_failed(result, "aborted")
        count_rows(clean, "1")

def transactions(db: R.Db) -> IO(R.Db):
  do IO<R.Db>:
    +ddl : String = "CREATE TEMPORARY TABLE test_transactions(id BIGINT PRIMARY KEY, parent BIGINT REFERENCES test_transactions(id) DEFERRABLE INITIALLY DEFERRED)"
    created : R.Outcome<R.Rows> <- R.run(db, ddl, ddl, Nil{}, 0)
    a : R.Db <- success(created, False{})
    committed : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_transactions(id) VALUES (1)")
      return 37, a)
    b : R.Db <- action_value(committed, 37)
    c : R.Db <- count_rows(b, "1")
    failed : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_transactions(id) VALUES (2)")
      R.Action.fail(U32, "business rule"), c)
    d : R.Db <- action_failed(failed, "business rule")
    e : R.Db <- count_rows(d, "1")
    duplicate : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_transactions(id) VALUES (2)")
      R.command("INSERT INTO test_transactions(id) VALUES (1)")
      R.command("INSERT INTO test_transactions(id) VALUES (3)")
      return 0, e)
    f : R.Db <- action_failed(duplicate, "unique")
    g : R.Db <- count_rows(f, "1")
    deferred : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_transactions(id, parent) VALUES (2, 99)")
      return 0, g)
    h : R.Db <- action_failed(deferred, "foreign key")
    i : R.Db <- count_rows(h, "1")
    outer : R.Outcome<R.Rows> <- R.begin(i)
    j : R.Db <- success(outer, False{})
    +insert : String = "INSERT INTO test_transactions(id) VALUES (2)"
    changed : R.Outcome<R.Rows> <- R.run(j, insert, insert, Nil{}, 0)
    k : R.Db <- success(changed, False{})
    nested : R.Outcome<U32> <- R.transaction(U32, R.Action.pure(U32, 42), k)
    l : R.Db <- action_failed(nested, "transaction")
    m : R.Db <- count_rows(l, "2")
    rolled : R.Outcome<R.Rows> <- R.run(m, "ROLLBACK", "ROLLBACK", Nil{}, 0)
    n : R.Db <- success(rolled, False{})
    o : R.Db <- count_rows(n, "1")
    aborted(o)

# ---- Savepoints / Nested transactions

def sp_is_fail(r: Result<&2, &2, String, U32>, part: String) -> Bool:
  match r:
    case Fail{msg}: String.contains(String.to_lower(msg), part)
    case Done{_}: False{}

def sp_is_done(r: Result<&2, &2, String, U32>, want: U32) -> Bool:
  match r:
    case Done{v}: U32.is_eq(v, want)
    case Fail{_}: False{}

def sp_ensure(ok: Bool, msg: String) -> R.Action(Unit):
  R.Action.checked(Unit, Bool.pick(Result<&2, &2, String, Unit>, ok, Done{Unit{}}, Fail{msg}))

def sp_count(db: R.Db, expected: String) -> IO(R.Db):
  do IO<R.Db>:
    +sql : String = "SELECT CAST(COUNT(*) AS TEXT) FROM test_savepoints"
    r : R.Outcome<R.Rows> <- R.run(db, sql, sql, Nil{}, 1)
    counted(r, expected)

def sp_pg_swallowed(db: R.Db) -> IO(R.Db):
  match db:
    case R.SQLite{id, sp}: IO.pure(R.Db, R.SQLite{id, sp})
    case R.Postgres{conn, cache, sp}:
      outer = do R.Action<U32>:
        R.command("INSERT INTO test_savepoints(id, label) VALUES (50, 'outer_ok')")
        sw : Result<&2, &2, String, U32> <- R.try_savepoint(U32, "sp_swallow", do R.Action<U32>:
          R.command("INSERT INTO test_savepoints(id, label) VALUES (51, 'inner_before')")
          db => do IO<R.Outcome<U32>>:
            +sql : String = "INSERT INTO test_savepoints(id, label) VALUES (1, 'dup')"
            r : R.Outcome<R.Rows> <- R.run(db, sql, sql, Nil{}, 0)
            return swallowed(r))
        sp_ensure(sp_is_fail(sw, "aborted"), "Postgres swallowed error in savepoint must fail and roll back savepoint")
        R.command("INSERT INTO test_savepoints(id, label) VALUES (52, 'outer_after')")
        return 52
      do IO<R.Db>:
        r : R.Outcome<U32> <- R.transaction(U32, outer, R.Postgres{conn, cache, sp})
        d1 : R.Db <- action_value(r, 52)
        sp_count(d1, "10")

def savepoint_checks(db: R.Db) -> IO(R.Db):
  do IO<R.Db>:
    +ddl : String = "CREATE TEMPORARY TABLE test_savepoints(id BIGINT PRIMARY KEY, label TEXT NOT NULL)"
    c0 : R.Outcome<R.Rows> <- R.run(db, ddl, ddl, Nil{}, 0)
    d0 : R.Db <- success(c0, False{})
    # 1. Named savepoint commit inside transaction
    t1 : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_savepoints(id, label) VALUES (1, 'outer1')")
      v : U32 <- R.savepoint(U32, "sp_commit", do R.Action<U32>:
        R.command("INSERT INTO test_savepoints(id, label) VALUES (2, 'inner1')")
        return 2)
      return v, d0)
    d1 : R.Db <- action_value(t1, 2)
    d2 : R.Db <- sp_count(d1, "2")
    # 2. Inner application failure rolls back savepoint; outer transaction commits
    t2 : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_savepoints(id, label) VALUES (3, 'outer2')")
      r_app : Result<&2, &2, String, U32> <- R.try_savepoint(U32, "sp_app_err", do R.Action<U32>:
        R.command("INSERT INTO test_savepoints(id, label) VALUES (4, 'rolled_back')")
        R.Action.fail(U32, "inner business failure"))
      sp_ensure(sp_is_fail(r_app, "inner business failure"), "expected inner failure")
      # 3. Inner DB constraint violation rolls back savepoint (and clears PG aborted state!)
      r_dup : Result<&2, &2, String, U32> <- R.try_savepoint(U32, "sp_dup_err", do R.Action<U32>:
        R.command("INSERT INTO test_savepoints(id, label) VALUES (5, 'rolled_back2')")
        R.command("INSERT INTO test_savepoints(id, label) VALUES (1, 'dup')")
        return 5)
      sp_ensure(sp_is_fail(r_dup, "unique"), "expected unique violation inside savepoint")
      R.command("INSERT INTO test_savepoints(id, label) VALUES (6, 'outer_after')")
      return 6, d2)
    d3 : R.Db <- action_value(t2, 6)
    d4 : R.Db <- sp_count(d3, "4")
    # 4. Arbitrarily nested auto-named savepoints (R.nested + R.try_nested)
    t3 : R.Outcome<U32> <- R.transaction(U32, do R.Action<U32>:
      R.command("INSERT INTO test_savepoints(id, label) VALUES (10, 'lvl0')")
      mid : U32 <- R.nested(U32, do R.Action<U32>:
        R.command("INSERT INTO test_savepoints(id, label) VALUES (11, 'lvl1')")
        deep_fail : Result<&2, &2, String, U32> <- R.try_nested(U32, do R.Action<U32>:
          R.command("INSERT INTO test_savepoints(id, label) VALUES (12, 'lvl2_bad')")
          R.Action.fail(U32, "deep rollback"))
        sp_ensure(sp_is_fail(deep_fail, "deep rollback"), "expected deep nested rollback")
        deep_ok : Result<&2, &2, String, U32> <- R.try_nested(U32, do R.Action<U32>:
          R.command("INSERT INTO test_savepoints(id, label) VALUES (13, 'lvl2_ok')")
          return 13)
        sp_ensure(sp_is_done(deep_ok, 13), "expected deep nested commit")
        return 13)
      R.command("INSERT INTO test_savepoints(id, label) VALUES (14, 'lvl0_end')")
      return mid, d4)
    d5 : R.Db <- action_value(t3, 13)
    d6 : R.Db <- sp_count(d5, "8")
    # 5. Invalid savepoint names rejected before SQL
    bad1 : R.Outcome<U32> <- R.savepoint(U32, "", R.Action.pure(U32, 0), d6)
    d7 : R.Db <- action_failed(bad1, "invalid savepoint name")
    bad2 : R.Outcome<U32> <- R.savepoint(U32, "sp; DROP TABLE test_savepoints", R.Action.pure(U32, 0), d7)
    d8 : R.Db <- action_failed(bad2, "invalid savepoint name")
    d9 : R.Db <- sp_count(d8, "8")
    sp_pg_swallowed(d9)

# ---- PostgreSQL prepared-statement caching checks

def assert_prep_count_pair(pair: R.Db & U32, +expected: U32, msg: String) -> IO(R.Db):
  (db2, +actual) = pair
  do IO<R.Db>:
    assert(U32.is_eq(actual, expected), msg ++ " (got " ++ U32.show(actual) ++ ", want " ++ U32.show(expected) ++ ")")
    return db2

def assert_prep_count(db: R.Db, expected: U32, msg: String) -> IO(R.Db):
  assert_prep_count_pair(R.pg_prepared_count(db), expected, msg)

def expect_text_row(r: R.Outcome<R.Rows>, expected: String) -> IO(R.Db):
  match r:
    case R.Good{db, [[Some{actual}]]}: assert_rows(String.eq(actual, expected), db)
    case R.Good{db, _}: assert_rows(False{}, db)
    case R.Bad{db, err}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, err)
    case R.Disconnected{err}: IO.die(R.Db, 1, err)

def prepared_cache_checks(db: R.Db) -> IO(R.Db):
  match db:
    case R.SQLite{id, sp}: assert_prep_count(R.SQLite{id, sp}, 0, "SQLite prepared count is 0")
    case R.Postgres{conn, cache, sp}:
      +ins_pg : String = "INSERT INTO test_prep(id, label) VALUES ($1::bigint, $2::text)"
      +sel_pg : String = "SELECT label FROM test_prep WHERE id = $1::bigint"
      do IO<R.Db>:
        d0 : R.Db = R.clear_pg_cache(R.Postgres{conn, cache, sp})
        d1 : R.Db <- assert_prep_count(d0, 0, "cleared cache starts at 0")
        c0 : R.Outcome<R.Rows> <- R.run(d1, "", "CREATE TEMPORARY TABLE test_prep(id BIGINT PRIMARY KEY, label TEXT NOT NULL)", Nil{}, 0)
        d2 : R.Db <- success(c0, False{})
        d3 : R.Db <- assert_prep_count(d2, 0, "DDL is not cached")
        # Repeat same INSERT 3 times: prepared once, reused twice via Bind/Execute/Sync
        i1 : R.Outcome<R.Rows> <- R.run_typed(d3, "", ins_pg, [RowData.TextParam{"1"}, RowData.TextParam{"alpha"}], Nil{})
        d4 : R.Db <- success(i1, False{})
        d5 : R.Db <- assert_prep_count(d4, 1, "first INSERT caches 1 statement")
        i2 : R.Outcome<R.Rows> <- R.run_typed(d5, "", ins_pg, [RowData.TextParam{"2"}, RowData.TextParam{"beta"}], Nil{})
        d6 : R.Db <- success(i2, False{})
        i3 : R.Outcome<R.Rows> <- R.run_typed(d6, "", ins_pg, [RowData.TextParam{"3"}, RowData.TextParam{"gamma"}], Nil{})
        d7 : R.Db <- success(i3, False{})
        d8 : R.Db <- assert_prep_count(d7, 1, "repeated INSERT reuses cached statement")
        # Repeat same SELECT 3 times with OID validation on cached OIDs
        s1 : R.Outcome<R.Rows> <- R.run_typed(d8, "", sel_pg, [RowData.TextParam{"1"}], [R.col_text])
        d9 : R.Db <- expect_text_row(s1, "alpha")
        s2 : R.Outcome<R.Rows> <- R.run_typed(d9, "", sel_pg, [RowData.TextParam{"2"}], [R.col_text])
        d10 : R.Db <- expect_text_row(s2, "beta")
        s3 : R.Outcome<R.Rows> <- R.run_typed(d10, "", sel_pg, [RowData.TextParam{"3"}], [R.col_text])
        d11 : R.Db <- expect_text_row(s3, "gamma")
        d12 : R.Db <- assert_prep_count(d11, 2, "repeated SELECT reuses cached statement")
        # Wrong expected column OID must STILL be rejected on cached prepared statement!
        bad_oid : R.Outcome<R.Rows> <- R.run_typed(d12, "", sel_pg, [RowData.TextParam{"1"}], [R.col_int])
        d13 : R.Db <- rejected(bad_oid)
        # Verify server-side pg_prepared_statements actually holds tsql_* named statements
        srv : R.Outcome<R.Rows> <- R.run(d13, "", "SELECT CAST(COUNT(*) AS TEXT) FROM pg_prepared_statements WHERE name LIKE 'tsql_%'", Nil{}, 1)
        d14 : R.Db <- success(srv, False{})
        # DDL invalidates local cache and fresh re-prepare succeeds without 42P05 collision
        ddl2 : R.Outcome<R.Rows> <- R.run(d14, "", "CREATE TEMPORARY TABLE test_prep_extra(x BIGINT)", Nil{}, 0)
        d15 : R.Db <- success(ddl2, False{})
        d16 : R.Db <- assert_prep_count(d15, 0, "DDL invalidates prepared statement cache")
        s4 : R.Outcome<R.Rows> <- R.run_typed(d16, "", sel_pg, [RowData.TextParam{"2"}], [R.col_text])
        d17 : R.Db <- expect_text_row(s4, "beta")
        assert_prep_count(d17, 1, "query cleanly re-prepares after DDL invalidation")

def outer_transaction(db: R.Db) -> IO(R.Db):
  do IO<R.Db>:
    +change : String = "UPDATE test_runtime SET name = 'uncommitted'"
    opened : R.Outcome<R.Rows> <- R.run(db, "BEGIN", "BEGIN", Nil{}, 0)
    d1 : R.Db <- success(opened, False{})
    changed : R.Outcome<R.Rows> <- R.run(d1, change, change, Nil{}, 0)
    d2 : R.Db <- success(changed, False{})
    nested : R.Outcome<R.Rows> <- R.begin_migration(d2)
    d3 : R.Db <- rejected(nested)
    rolled : R.Outcome<R.Rows> <- R.run(d3, "ROLLBACK", "ROLLBACK", Nil{}, 0)
    success(rolled, False{})

def check_busy_timeout(db: R.Db, expected: String) -> IO(R.Db):
  do IO<R.Db>:
    result : R.Outcome<R.Rows> <- R.run(db, "SELECT CAST(timeout AS TEXT) FROM pragma_busy_timeout", "", Nil{}, 1)
    counted(result, expected)

def busy_timeout_ok(result: R.Outcome<Unit>) -> IO(R.Db):
  match result:
    case R.Good{db, _}: IO.pure(R.Db, db)
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def busy_timeout_rejected(result: R.Outcome<Unit>) -> IO(R.Db):
  match result:
    case R.Bad{db, _}: IO.pure(R.Db, db)
    case R.Good{db, _}: assert_rows(False{}, db)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def busy_timeout_checks(db: R.Db) -> IO(R.Db):
  match db:
    case R.Postgres{conn, cache, sp}:
      do IO<R.Db>:
        r : R.Outcome<Unit> <- R.sqlite_busy_timeout(R.Postgres{conn, cache, sp}, 1000)
        busy_timeout_rejected(r)
    case R.SQLite{id, sp}:
      do IO<R.Db>:
        set : R.Outcome<Unit> <- R.sqlite_busy_timeout(R.SQLite{id, sp}, 1234)
        d1 : R.Db <- busy_timeout_ok(set)
        d2 : R.Db <- check_busy_timeout(d1, "1234")
        overflow : R.Outcome<Unit> <- R.sqlite_busy_timeout(d2, 3000000000)
        d3 : R.Db <- busy_timeout_rejected(overflow)
        check_busy_timeout(d3, "1234")

def opened_timeout(r: Result<&1, &1, String, R.Db>) -> IO(Unit):
  match r:
    case Fail{why}: IO.die(Unit, 1, why)
    case Done{db}:
      do IO<Unit>:
        checked : R.Db <- check_busy_timeout(db, "2500")
        R.close(checked)

def sqlite_helpers_check(db: R.Db) -> IO(R.Db):
  match db:
    case R.Postgres{conn, cache, sp}: IO.pure(R.Db, R.Postgres{conn, cache, sp})
    case R.SQLite{id, sp}:
      do IO<R.Db>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite_with_timeout(":memory:", 2500)
        opened_timeout(r)
        # Closing an invalid SQLite handle must not abort the process.
        R.close(R.SQLite{999999, 0})
        return R.SQLite{id, sp}

def unwrap_real(r: D.Checked(D.F64)) -> D.F64:
  match r:
    case Done{x}: x
    case Fail{_}: D.real_from_u32(0)

def typed_blob_ok(rows: R.Rows) -> Bool:
  match rows:
    case [[Some{a}], [Some{b}]]:
      String.eq(a, "\\x") && String.eq(b, "\\x00017f80ff")
    case _: False{}

def typed_real_ok(is_sq: Bool, rows: R.Rows) -> Bool:
  match rows:
    case [[Some{+a}], [Some{+b}], [Some{+c}]]:
      # SQLite < 3.53.4 formats CAST(REAL AS TEXT) with %.15g ("0.3");
      # SQLite >= 3.53.4 and PostgreSQL emit shortest round-trip ("0.30000000000000004").
      fin_ok = String.eq(a, "0.30000000000000004") || (is_sq && String.eq(a, "0.3"))
      fin_ok &&
        (String.eq(b, "Inf") || String.eq(b, "Infinity")) &&
        (String.eq(c, "-Inf") || String.eq(c, "-Infinity"))
    case _: False{}

def check_blob_res(result: R.Outcome<R.Rows>) -> IO(R.Db):
  match result:
    case R.Good{db, +rows}:
      assert_rows_msg(typed_blob_ok(rows), db, "unexpected blob rows: " ++ show_rows(rows))
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def check_real_pair(pair: R.Db & Bool, +rows: R.Rows) -> IO(R.Db):
  (db, is_sq) = pair
  assert_rows_msg(typed_real_ok(is_sq, rows), db, "unexpected real rows: " ++ show_rows(rows))

def check_real_res(result: R.Outcome<R.Rows>) -> IO(R.Db):
  match result:
    case R.Good{db, rows}: check_real_pair(R.is_sqlite(db), rows)
    case R.Bad{db, error}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, error)
    case R.Disconnected{error}: IO.die(R.Db, 1, error)

def sqlite_nan_check(db: R.Db) -> IO(R.Db):
  match db:
    case R.Postgres{conn, cache, sp}: IO.pure(R.Db, R.Postgres{conn, cache, sp})
    case R.SQLite{id, sp}:
      do IO<R.Db>:
        nan_v : D.F64 = unwrap_real(D.read_real("NaN"))
        res : R.Outcome<R.Rows> <- R.run_typed(R.SQLite{id, sp},
          "INSERT INTO test_typed (id, score) VALUES (99, CAST(?1 AS REAL))",
          "", [D.param_real(nan_v)], Nil{})
        rejected(res)

def typed_params_checks(db: R.Db) -> IO(R.Db):
  +ddl : String = "CREATE TEMPORARY TABLE test_typed (id INTEGER PRIMARY KEY, score DOUBLE PRECISION, raw BYTEA)"
  +ins_sq : String = "INSERT INTO test_typed (id, score, raw) VALUES (?1, CAST(?2 AS REAL), ?3)"
  +ins_pg : String = "INSERT INTO test_typed (id, score, raw) VALUES ($1::bigint, $2::double precision, $3::bytea)"
  +sel_blob_sq : String = "SELECT CASE typeof(raw) WHEN 'blob' THEN '\\x' || lower(hex(raw)) WHEN 'null' THEN NULL ELSE X'' END FROM test_typed WHERE raw IS NOT NULL ORDER BY id"
  +sel_blob_pg : String = "SELECT raw FROM test_typed WHERE raw IS NOT NULL ORDER BY id"
  +sel_real_sq : String = "SELECT CASE typeof(score) WHEN 'real' THEN CAST(score AS TEXT) WHEN 'integer' THEN CAST(score AS TEXT) WHEN 'null' THEN NULL ELSE X'' END FROM test_typed WHERE score IS NOT NULL ORDER BY id"
  +sel_real_pg : String = "SELECT score FROM test_typed WHERE score IS NOT NULL ORDER BY id"
  do IO<R.Db>:
    c0 : R.Outcome<R.Rows> <- R.run_typed(db, ddl, ddl, Nil{}, Nil{})
    d0 : R.Db <- success(c0, False{})
    r_fin : D.F64 = unwrap_real(D.read_real("0.30000000000000004"))
    r_inf : D.F64 = unwrap_real(D.read_real("Inf"))
    r_ninf : D.F64 = unwrap_real(D.read_real("-Inf"))
    i1 : R.Outcome<R.Rows> <- R.run_typed(d0, ins_sq, ins_pg,
      [RowData.TextParam{"1"}, D.param_real(r_fin), D.param_blob(RowData.Blob{Nil{}})], Nil{})
    d1 : R.Db <- success(i1, False{})
    i2 : R.Outcome<R.Rows> <- R.run_typed(d1, ins_sq, ins_pg,
      [RowData.TextParam{"2"}, D.param_real(r_inf), D.param_blob(RowData.Blob{[0, 1, 127, 128, 255]})], Nil{})
    d2 : R.Db <- success(i2, False{})
    i3 : R.Outcome<R.Rows> <- R.run_typed(d2, ins_sq, ins_pg,
      [RowData.TextParam{"3"}, D.param_real(r_ninf), RowData.NullParam{}], Nil{})
    d3 : R.Db <- success(i3, False{})
    # BadParam fails cleanly before executing SQL
    bad_p : R.Outcome<R.Rows> <- R.run_typed(d3, ins_sq, ins_pg,
      [RowData.TextParam{"4"}, RowData.NullParam{}, D.param_blob(RowData.Blob{[256]})], Nil{})
    d4 : R.Db <- rejected(bad_p)
    d5 : R.Db <- sqlite_nan_check(d4)
    rb : R.Outcome<R.Rows> <- R.run_typed(d5, sel_blob_sq, sel_blob_pg, Nil{}, [R.col_blob])
    d6 : R.Db <- check_blob_res(rb)
    rr : R.Outcome<R.Rows> <- R.run_typed(d6, sel_real_sq, sel_real_pg, Nil{}, [R.col_real])
    check_real_res(rr)

# ---- Pool & URL checks (concurrent IO.fork + broken connection replacement)

def pool_unwrap(r: Result<&1, &1, String, R.Pool>) -> IO(R.Pool):
  match r:
    case Done{p}: IO.pure(R.Pool, p)
    case Fail{why}: IO.die(R.Pool, 1, why)

def must_pool(action: IO(Result<&1, &1, String, R.Pool>)) -> IO(R.Pool):
  do IO<R.Pool>:
    r : Result<&1, &1, String, R.Pool> <- action
    pool_unwrap(r)

def must_fail_pool(r: Result<&1, &1, String, R.Pool>, part: String) -> IO(Unit):
  match r:
    case Fail{+why}: assert(String.contains(String.to_lower(why), part), "unexpected pool error: " ++ why)
    case Done{p}:
      do IO<Unit>:
        R.pool_close(p)
        IO.die(Unit, 1, "expected pool open failure")

def must_fail_db(r: Result<&1, &1, String, R.Db>, part: String) -> IO(Unit):
  match r:
    case Fail{+why}: assert(String.contains(String.to_lower(why), part), "unexpected open error: " ++ why)
    case Done{db}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, "expected open failure")

def res_unwrap(-A: Data, r: Result<&2, &2, String, A>) -> IO(A):
  match r:
    case Done{v}: IO.pure(A, v)
    case Fail{why}: IO.die(A, 1, why)

def must_res(-A: Data, action: IO(Result<&2, &2, String, A>)) -> IO(A):
  do IO<A>:
    r : Result<&2, &2, String, A> <- action
    res_unwrap(A, r)

def must_fail_res(-A: Data, r: Result<&2, &2, String, A>) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, "expected pool_with failure")

def tag_row_eq(rows: R.Rows, expected: String) -> Bool:
  match rows:
    case [[Some{t}]]: String.eq(t, expected)
    case _: False{}

def sqlite_pool_worker(pool: R.Pool, +id: U32) -> IO(Result<&2, &2, String, U32>):
  R.pool_with(U32, pool, db => R.transaction(U32, do R.Action<U32>:
    _ : R.Rows <- R.query(
      "INSERT INTO pool_items (id, tag) VALUES (?1, ?2)",
      "", [Some{U32.show(id)}, Some{"w" ++ U32.show(id)}], 0)
    rows : R.Rows <- R.query(
      "SELECT tag FROM pool_items WHERE id = ?1",
      "", [Some{U32.show(id)}], 1)
    sp_ensure(tag_row_eq(rows, "w" ++ U32.show(id)), "pool worker readback mismatch")
    return id, db))

def remove_if_present(path: String) -> IO(Unit):
  do IO<Unit>:
    _ : Result<&1, &1, U32 & String, Unit> <- Fs.remove(path)
    return Unit{}

def expect_pool_count(rows: R.Rows, expected: String) -> IO(Unit):
  match rows:
    case [[Some{+n}]]: assert(String.eq(n, expected), "unexpected pool row count: " ++ n)
    case _: IO.die(Unit, 1, "invalid pool count rows")

def sqlite_pool_tests() -> IO(Unit):
  do IO<Unit>:
    # Bad URL & nonexistent Unix socket must fail cleanly before any live PG check
    bad_url : Result<&1, &1, String, R.Db> <- R.open_postgres_url("mysql://u:p@localhost/db")
    must_fail_db(bad_url, "scheme")
    bad_unix : Result<&1, &1, String, R.Db> <- R.open_postgres_url("postgres://u@/db?host=/nonexistent/typed-sql-sock&connect_timeout=1")
    must_fail_db(bad_unix, "postgres i/o")
    zero_p : Result<&1, &1, String, R.Pool> <- R.open_pool_sqlite(":memory:", 0)
    must_fail_pool(zero_p, "at least 1")
    +dir : String <- IO.try(String, Fs.temp_dir())
    +path : String = Fs.path.join(dir, "pool.db")
    +pool : R.Pool <- must_pool(R.open_pool_sqlite(path, 3))
    _ : Unit <- must_res(Unit, R.pool_with(Unit, pool, R.command("CREATE TABLE pool_items (id BIGINT PRIMARY KEY, tag TEXT NOT NULL)")))
    # Fork 8 concurrent workers sharing 3 pooled SQLite connections
    +c1 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 1))
    +c2 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 2))
    +c3 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 3))
    +c4 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 4))
    +c5 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 5))
    +c6 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 6))
    +c7 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 7))
    +c8 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, sqlite_pool_worker(pool, 8))
    v1 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c1))
    v2 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c2))
    v3 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c3))
    v4 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c4))
    v5 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c5))
    v6 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c6))
    v7 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c7))
    v8 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c8))
    assert(U32.is_eq((((((((v1 + v2 : U32) + v3 : U32) + v4 : U32) + v5 : U32) + v6 : U32) + v7 : U32) + v8 : U32), 36), "SQLite pool worker sum mismatch")
    cnt_rows : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool, R.query("SELECT CAST(COUNT(*) AS TEXT) FROM pool_items", "", Nil{}, 1)))
    expect_pool_count(cnt_rows, "8")
    R.pool_close(pool)
    after_close : Result<&1, &1, String, R.Db> <- R.pool_borrow(pool)
    must_fail_db(after_close, "closed")
    remove_if_present(path)
    remove_if_present(dir)

def pg_pool_worker(pool: R.Pool, +id: U32) -> IO(Result<&2, &2, String, U32>):
  R.pool_with(U32, pool, db => R.transaction(U32, do R.Action<U32>:
    rows : R.Rows <- R.query("", "SELECT CAST($1::bigint + 10 AS TEXT)", [Some{U32.show(id)}], 1)
    sp_ensure(tag_row_eq(rows, U32.show((id + 10 : U32))), "PG pool worker result mismatch")
    return id, db))

def pg_pid_of(rows: R.Rows) -> IO(String):
  match rows:
    case [[Some{pid}]]: IO.pure(String, pid)
    case _: IO.die(String, 1, "expected pg_backend_pid row")

def pg_borrow_dirty_got(r: Result<&1, &1, String, R.Db>, pool: R.Pool) -> IO(Unit):
  match r:
    case Fail{why}: IO.die(Unit, 1, why)
    case Done{db}:
      do IO<Unit>:
        beg : R.Outcome<R.Rows> <- R.begin(db)
        d1 : R.Db <- success(beg, False{})
        # Releasing a connection still inside a transaction must close and replace it
        R.pool_release(pool, d1)

def pg_borrow_dirty(+pool: R.Pool) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, String, R.Db> <- R.pool_borrow(pool)
    pg_borrow_dirty_got(r, pool)

def pg_kill_pid_got(admin_r: Result<&1, &1, String, R.Db>, pool1: R.Pool, pid1: String) -> IO(Unit):
  match admin_r:
    case Fail{why}:
      do IO<Unit>:
        R.pool_close(pool1)
        IO.die(Unit, 1, why)
    case Done{admin}:
      do IO<Unit>:
        k : R.Outcome<R.Rows> <- R.run(admin, "", "SELECT CAST(pg_terminate_backend($1::int4) AS TEXT)", [Some{pid1}], 1)
        a1 : R.Db <- success(k, False{})
        R.close(a1)

def pg_url_from_cfg(cfg: R.PgConfig) -> String:
  R.PgConfig{host, port, tls, user, password, database, timeout_ms} = cfg
  ssl = Bool.pick(String, tls, "verify-full", "disable")
  secs = (timeout_ms / 1000 : U32)
  "postgres://" ++ user ++ ":" ++ password ++ "@" ++ host ++ ":" ++ U32.show(port)
    ++ "/" ++ database ++ "?sslmode=" ++ ssl ++ "&connect_timeout=" ++ U32.show(secs)

def pg_unix_env_test(r: Result<&1, &1, U32 & String, String>) -> IO(Unit):
  match r:
    case Done{SCon{c, rest}}:
      +unix_url : String = SCon{c, rest}
      do IO<Unit>:
        +pool : R.Pool <- must_pool(R.open_pool_postgres_url(unix_url, 2))
        r1 : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool, R.query("", "SELECT CAST($1::bigint * 3 AS TEXT)", [Some{"7"}], 1)))
        expect_pool_count(r1, "21")
        r2 : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool, R.query("", "SELECT CAST($1::bigint * 3 AS TEXT)", [Some{"9"}], 1)))
        expect_pool_count(r2, "27")
        R.pool_close(pool)
    case _: IO.pure(Unit, Unit{})

def pg_pool_and_url_tests(+cfg: R.PgConfig) -> IO(Unit):
  do IO<Unit>:
    +url : String = pg_url_from_cfg(cfg)
    # 1. Open via DATABASE_URL + pooled concurrent IO.fork callers
    +pool : R.Pool <- must_pool(R.open_pool_postgres_url(url, 3))
    +c1 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 1))
    +c2 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 2))
    +c3 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 3))
    +c4 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 4))
    +c5 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 5))
    +c6 : Chan(Result<&2, &2, String, U32>) <- IO.fork(Result<&2, &2, String, U32>, pg_pool_worker(pool, 6))
    v1 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c1))
    v2 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c2))
    v3 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c3))
    v4 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c4))
    v5 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c5))
    v6 : U32 <- must_res(U32, IO.join(Result<&2, &2, String, U32>, c6))
    assert(U32.is_eq((((((v1 + v2 : U32) + v3 : U32) + v4 : U32) + v5 : U32) + v6 : U32), 21), "PG pool worker sum mismatch")
    # 2. Dirty transaction released back to pool gets closed & cleanly replaced
    pg_borrow_dirty(pool)
    after_dirty : U32 <- must_res(U32, pg_pool_worker(pool, 7))
    assert(U32.is_eq(after_dirty, 7), "pool must replace dirty transaction connection")
    R.pool_close(pool)
    after_close : Result<&1, &1, String, R.Db> <- R.pool_borrow(pool)
    must_fail_db(after_close, "closed")
    # 3. Broken-connection replacement on a 1-slot pool (idle kill AND mid-flight Disconnected)
    +pool1 : R.Pool <- must_pool(R.open_pool_postgres(cfg, 1))
    pid1_rows : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool1, R.query("", "SELECT CAST(pg_backend_pid() AS TEXT)", Nil{}, 1)))
    +pid1 : String <- pg_pid_of(pid1_rows)
    # Terminate idle pooled backend from an admin connection -> Wire.idle detects and replaces on next borrow
    admin_r : Result<&1, &1, String, R.Db> <- R.open_postgres_config(cfg)
    pg_kill_pid_got(admin_r, pool1, pid1)
    IO.sleep(50)
    pid2_rows : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool1, R.query("", "SELECT CAST(pg_backend_pid() AS TEXT)", Nil{}, 1)))
    +pid2 : String <- pg_pid_of(pid2_rows)
    assert(Bool.not(String.eq(pid1, pid2)), "idle terminated PG pooled connection must be transparently replaced")
    # Mid-flight Disconnected inside pool_with -> pool_discard replaces the slot cleanly
    killed : Result<&2, &2, String, R.Rows> <- R.pool_with(R.Rows, pool1, R.query("", "SELECT CAST(pg_terminate_backend(pg_backend_pid()) AS TEXT)", Nil{}, 1))
    must_fail_res(R.Rows, killed)
    pid3_rows : R.Rows <- must_res(R.Rows, R.pool_with(R.Rows, pool1, R.query("", "SELECT CAST(pg_backend_pid() AS TEXT)", Nil{}, 1)))
    +pid3 : String <- pg_pid_of(pid3_rows)
    assert(Bool.not(String.eq(pid2, pid3)), "mid-flight Disconnected PG pooled connection must be replaced")
    R.pool_close(pool1)
    # 4. Optional Unix domain socket test when TEST_PG_UNIX_URL is set
    unix_env : Result<&1, &1, U32 & String, String> <- IO.get_env("TEST_PG_UNIX_URL")
    pg_unix_env_test(unix_env)

def exercise(db: R.Db) -> IO(Unit):
  +ddl : String = "CREATE TEMPORARY TABLE test_runtime (id BIGINT PRIMARY KEY, name TEXT, note TEXT, parent BIGINT REFERENCES test_runtime(id))"
  +sqlite_insert : String = "INSERT INTO test_runtime (id, name, note) VALUES (?1, ?2, ?3)"
  +pg_insert : String = "INSERT INTO test_runtime (id, name, note) VALUES ($1, $2, $3)"
  +first : R.Row = [Some{"-9223372036854775808"}, Some{"Zoë '😀'; --"}, None{}]
  +second : R.Row = [Some{"9223372036854775807"}, Some{"z"}, Some{""}]
  do IO<Unit>:
    a : R.Outcome<R.Rows> <- R.run(db, ddl, ddl, Nil{}, 0)
    db1 : R.Db <- success(a, False{})
    b : R.Outcome<R.Rows> <- R.run(db1, sqlite_insert, pg_insert, first, 0)
    db2 : R.Db <- success(b, False{})
    c : R.Outcome<R.Rows> <- R.run(db2, sqlite_insert, pg_insert, first, 0)
    db3 : R.Db <- rejected(c)
    +bad_fk : String = "UPDATE test_runtime SET parent = 0"
    fk : R.Outcome<R.Rows> <- R.run(db3, bad_fk, bad_fk, Nil{}, 0)
    valid : R.Db <- rejected(fk)
    d : R.Outcome<R.Rows> <- R.run(valid, sqlite_insert, pg_insert, second, 0)
    db4 : R.Db <- success(d, False{})
    dbtx : R.Db <- outer_transaction(db4)
    dbshape : R.Db <- shape_checks(dbtx)
    dbactions : R.Db <- transactions(dbshape)
    dbsp : R.Db <- savepoint_checks(dbactions)
    dbprep : R.Db <- prepared_cache_checks(dbsp)
    dbbusy : R.Db <- busy_timeout_checks(dbprep)
    dbhelpers : R.Db <- sqlite_helpers_check(dbbusy)
    clean : R.Db <- storage_classes(dbhelpers)
    dbtyped : R.Db <- typed_params_checks(clean)
    e : R.Outcome<R.Rows> <- R.run(dbtyped, "SELECT CAST(id AS TEXT), name, note FROM test_runtime ORDER BY id", "SELECT id, name, note FROM test_runtime ORDER BY id", Nil{}, 3)
    db5 : R.Db <- success(e, True{})
    R.close(db5)

def opened(r: Result<&1, &1, String, R.Db>) -> IO(Unit):
  match r:
    case Done{db}: exercise(db)
    case Fail{why}: IO.die(Unit, 1, why)

def env_value(r: Result<&1, &1, U32 & String, String>, fallback: String) -> String:
  match r:
    case Done{s}: s
    case Fail{_}: fallback

def env(key: String, fallback: String) -> IO(String):
  do IO<String>:
    r : Result<&1, &1, U32 & String, String> <- IO.get_env(key)
    return env_value(r, fallback)

def pg_tls_mode(mode: String) -> IO(Bool):
  match mode:
    case "verify-full": IO.pure(Bool, True{})
    case "disable": IO.pure(Bool, False{})
    case _: IO.die(Bool, 1, "PGSSLMODE: expected verify-full or disable")

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_]:
      do IO<Unit>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite(":memory:")
        opened(r)
        sqlite_pool_tests()
        IO.print("runtime tests passed")
    case [_, port, user, db]:
      do IO<Unit>:
        host : String <- env("PGHOST", "127.0.0.1")
        password : String <- env("PGPASSWORD", "")
        mode : String <- env("PGSSLMODE", "disable")
        tls : Bool <- pg_tls_mode(mode)
        +cfg : R.PgConfig = R.PgConfig{host, Maybe.default(&2, U32, U32.read(port), 5432), tls, user, password, db, 10000}
        r : Result<&1, &1, String, R.Db> <- R.open_postgres_config(cfg)
        opened(r)
        pg_pool_and_url_tests(cfg)
        IO.print("runtime tests passed")
    case _: IO.die(Unit, 1, "usage: runtime [LOCAL_PG_PORT USER DATABASE]")

def main() -> IO(Unit):
  do IO<Unit>:
    args : List<String> <- IO.args()
    run(args)
