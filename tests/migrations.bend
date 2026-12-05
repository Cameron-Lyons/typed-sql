import Base
import bend-kit-files@0.4.0.1/files.bend as Fs
import ../files.bend as F
import ../model.bend as M
import ../runtime.bend as R
import ../schema.bend as Sch
import ../scripts.bend as S
import ../migrations.bend as Mig

def assert(ok: Bool, message: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, message)

def counts(r: R.Outcome<U32>, expected: U32) -> IO(R.Db):
  match r:
    case R.Good{db, n}:
      do IO<R.Db>:
        assert(U32.is_eq(n, expected), "wrong number applied")
        return db
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def fails(-A: Data, r: R.Outcome<A>, part: String) -> IO(R.Db):
  match r:
    case R.Bad{db, +e}:
      do IO<R.Db>:
        assert(String.contains(String.to_lower(e), part), "unexpected error: " ++ e)
        return db
    case R.Disconnected{e}: IO.die(R.Db, 1, e)
    case R.Good{db, _}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, "expected migration failure")

def check_rows(r: R.Outcome<R.Rows>) -> IO(R.Db):
  match r:
    case R.Good{db, [[Some{"1"}, Some{"a;'b"}]]}: IO.pure(R.Db, db)
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Good{db, _}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, "the failed batch changed the database")
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def check_view(r: R.Outcome<R.Rows>) -> IO(R.Db):
  match r:
    case R.Good{db, [[Some{"3"}, Some{"staged"}]]}: IO.pure(R.Db, db)
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Good{db, _}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, "view or temporary staging migration failed")
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def rejected(-A: Data, r: M.Checked(A)) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def kept_sql(r: M.Checked(S.Migration), expected: String) -> Bool:
  match r:
    case Done{S.Migration{_, _, _, [stmt]}}: String.eq(stmt, expected)
    case _: False{}

def same_journal(a: Mig.JournalState, b: Mig.JournalState) -> Bool:
  match a b:
    case Mig.JournalMissing{} Mig.JournalMissing{}: True{}
    case Mig.JournalLegacy{} Mig.JournalLegacy{}: True{}
    case Mig.JournalCurrent{} Mig.JournalCurrent{}: True{}
    case _ _: False{}

def expect_journal(r: R.Outcome<Mig.JournalState>, expected: Mig.JournalState, message: String) -> IO(R.Db):
  match r:
    case R.Good{db, actual}:
      do IO<R.Db>:
        assert(same_journal(actual, expected), message)
        return db
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def check_journal(db: R.Db, expected: Mig.JournalState, message: String) -> IO(R.Db):
  do IO<R.Db>:
    r : R.Outcome<Mig.JournalState> <- Mig.inspect_journal()(db)
    expect_journal(r, expected, message)

def expect_status(r: R.Outcome<Mig.Statuses>, check_fn: Mig.Statuses -> Bool, message: String) -> IO(R.Db):
  match r:
    case R.Good{db, entries}:
      do IO<R.Db>:
        assert(check_fn(entries), message)
        return db
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def expect_dry_run(r: R.Outcome<S.History>, check_fn: S.History -> Bool, message: String) -> IO(R.Db):
  match r:
    case R.Good{db, todo}:
      do IO<R.Db>:
        assert(check_fn(todo), message)
        return db
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def nonempty_ts(ts: Maybe<&2, String>) -> Bool:
  match ts:
    case Some{s}: Bool.not(String.is_empty(s))
    case None{}: False{}

def two_pending_status(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Pending{}},
          Mig.StatusEntry{2, n2, Mig.Pending{}}]:
      String.eq(n1, "1_create.sql") && String.eq(n2, "2_seed.sql")
    case _: False{}

def two_pending_history(xs: S.History) -> Bool:
  match xs:
    case [S.Migration{1, n1, _, _},
          S.Migration{2, n2, _, _}]:
      String.eq(n1, "1_create.sql") && String.eq(n2, "2_seed.sql")
    case _: False{}

def two_applied_one_pending(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Applied{ts1}},
          Mig.StatusEntry{2, n2, Mig.Applied{ts2}},
          Mig.StatusEntry{3, n3, Mig.Pending{}}]:
      String.eq(n1, "1_create.sql") && String.eq(n2, "2_seed.sql") && String.eq(n3, "3_more.sql") &&
        nonempty_ts(ts1) && nonempty_ts(ts2)
    case _: False{}

def one_pending_three(xs: S.History) -> Bool:
  match xs:
    case [S.Migration{3, n3, _, _}]: String.eq(n3, "3_more.sql")
    case _: False{}

def legacy_before_status(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Applied{None{}}},
          Mig.StatusEntry{2, n2, Mig.Pending{}}]:
      String.eq(n1, "1_legacy.sql") && String.eq(n2, "2_next.sql")
    case _: False{}

def legacy_after_status(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Applied{None{}}},
          Mig.StatusEntry{2, n2, Mig.Applied{ts2}}]:
      String.eq(n1, "1_legacy.sql") && String.eq(n2, "2_next.sql") && nonempty_ts(ts2)
    case _: False{}

def legacy_pending_two(xs: S.History) -> Bool:
  match xs:
    case [S.Migration{2, n2, _, _}]: String.eq(n2, "2_next.sql")
    case _: False{}

def classified_matches(r: M.Checked(Mig.Statuses), check_fn: Mig.Statuses -> Bool) -> Bool:
  match r:
    case Done{entries}: check_fn(entries)
    case Fail{_}: False{}

def sample_status_applied_pending(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Applied{Some{ts}}},
          Mig.StatusEntry{3, n3, Mig.Pending{}}]:
      String.eq(n1, "1_first.sql") && String.eq(ts, "2026-12-05 00:00:00") && String.eq(n3, "3_third.sql")
    case _: False{}

def sample_status_legacy(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Applied{None{}}},
          Mig.StatusEntry{3, n3, Mig.Pending{}}]:
      String.eq(n1, "1_first.sql") && String.eq(n3, "3_third.sql")
    case _: False{}

def sample_status_all_pending(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, n1, Mig.Pending{}},
          Mig.StatusEntry{3, n3, Mig.Pending{}}]:
      String.eq(n1, "1_first.sql") && String.eq(n3, "3_third.sql")
    case _: False{}

def history_tests() -> IO(Unit):
  do IO<Unit>:
    +sql : String = "CREATE TABLE sample(id BIGINT)"
    +one : S.Migration <- F.checked(S.Migration, "first", S.parse("1_first.sql", sql))
    +three : S.Migration <- F.checked(S.Migration, "third", S.parse("3_third.sql", "DROP TABLE sample"))
    +two : S.Migration <- F.checked(S.Migration, "inserted", S.parse("2_inserted.sql", "CREATE INDEX idx ON sample(id)"))
    +renamed : S.Migration <- F.checked(S.Migration, "renamed", S.parse("1_renamed.sql", sql))
    +changed : S.Migration <- F.checked(S.Migration, "changed", S.parse("1_first.sql", sql ++ " -- changed"))
    +first : R.Row = [Some{"1"}, Some{"1_first.sql"}, Some{sql}]
    +first_ts : R.Row = [Some{"1"}, Some{"1_first.sql"}, Some{sql}, Some{"2026-12-05 00:00:00"}]
    +first_null_ts : R.Row = [Some{"1"}, Some{"1_first.sql"}, Some{sql}, None{}]
    +third : R.Row = [Some{"3"}, Some{"3_third.sql"}, Some{"DROP TABLE sample"}]
    assert(Bool.not(rejected(S.History, Mig.pending([first], [one, three]))), "pending suffix must be accepted")
    assert(Bool.not(rejected(S.History, Mig.pending([first_ts], [one, three]))), "pending must accept 4-column row with timestamp")
    assert(Bool.not(rejected(S.History, Mig.pending([first_null_ts], [one, three]))), "pending must accept 4-column row with NULL timestamp")
    assert(rejected(S.History, Mig.pending([first], [renamed])), "renamed migration must be rejected")
    assert(rejected(S.History, Mig.pending([first], [changed])), "comment-only migration change must be rejected")
    assert(rejected(S.History, Mig.pending([first, third], [one, two, three])), "migration inserted before applied version must be rejected")
    assert(rejected(S.History, Mig.pending([[None{}, Some{"1_first.sql"}, Some{sql}]], [one])), "NULL history fields must be rejected")
    assert(rejected(S.History, Mig.pending([[Some{"1"}, Some{"1_first.sql"}]], [one])), "short history rows must be rejected")
    assert(classified_matches(Mig.classify(Nil{}, [one, three]), sample_status_all_pending), "classify on empty rows marks all pending")
    assert(classified_matches(Mig.classify([first_ts], [one, three]), sample_status_applied_pending), "classify preserves applied_at timestamp")
    assert(classified_matches(Mig.classify([first_null_ts], [one, three]), sample_status_legacy), "classify preserves NULL legacy applied_at")
    assert(classified_matches(Mig.classify([first], [one, three]), sample_status_legacy), "classify handles 3-column legacy row")
    assert(rejected(Mig.Statuses, Mig.classify([first_ts], [renamed])), "classify must reject renamed migration")
    assert(rejected(Mig.Statuses, Mig.classify([first_ts], [changed])), "classify must reject changed migration")
    assert(rejected(Mig.Statuses, Mig.classify([first, third], [one])), "classify must reject missing local migration")
    assert(rejected(Mig.Statuses, Mig.classify([first, third], [one, two, three])), "classify must reject inserted earlier migration")
    assert(rejected(Mig.Statuses, Mig.classify([[None{}, Some{"1_first.sql"}, Some{sql}, None{}]], [one])), "classify must reject NULL version")

def live_schema_ddl() -> String:
  "CREATE TABLE ddl_books (id INTEGER DEFAULT 42, active BOOL NOT NULL DEFAULT TRUE, title TEXT NOT NULL DEFAULT ('don''t, split; this'), memo TEXT DEFAULT NULL, CONSTRAINT ddl_books_pk PRIMARY KEY (id), UNIQUE (title, active));\n"
    ++ "CREATE INDEX ddl_books_title ON ddl_books(title DESC, id ASC);\n"
    ++ "CREATE TABLE ddl_parents (id BIGINT NOT NULL PRIMARY KEY, tenant BIGINT NOT NULL, code TEXT NOT NULL, UNIQUE (tenant, code));\n"
    ++ "CREATE TABLE ddl_children (id INTEGER PRIMARY KEY, parent BIGINT REFERENCES ddl_parents(id) ON DELETE CASCADE ON UPDATE NO ACTION, code TEXT NOT NULL, tenant BIGINT NOT NULL, CONSTRAINT ddl_parent_code FOREIGN KEY (code, tenant) REFERENCES ddl_parents(code, tenant));\n"
    ++ "CREATE TABLE ddl_parent_asc (code TEXT NOT NULL);\n"
    ++ "CREATE UNIQUE INDEX IF NOT EXISTS ddl_parent_asc_code ON ddl_parent_asc (code ASC);\n"
    ++ "CREATE TABLE ddl_child_asc (code TEXT REFERENCES ddl_parent_asc (code) ON DELETE SET NULL ON UPDATE RESTRICT);\n"
    ++ "CREATE TABLE ddl_parent_def (code TEXT NOT NULL);\n"
    ++ "CREATE UNIQUE INDEX ddl_parent_def_code ON ddl_parent_def (code);\n"
    ++ "CREATE TABLE ddl_child_def (code TEXT REFERENCES ddl_parent_def (code));\n"
    ++ "CREATE TABLE ddl_parent_pair (a INTEGER NOT NULL, b TEXT NOT NULL);\n"
    ++ "CREATE UNIQUE INDEX ddl_parent_pair_ab ON ddl_parent_pair (a ASC, b DESC);\n"
    ++ "CREATE TABLE ddl_child_pair (a INTEGER, b TEXT, FOREIGN KEY (a, b) REFERENCES ddl_parent_pair (a, b));\n"
    ++ "CREATE TABLE ddl_parent_desc (code TEXT NOT NULL);\n"
    ++ "CREATE UNIQUE INDEX ddl_parent_desc_code ON ddl_parent_desc (code DESC);\n"
    ++ "CREATE TABLE ddl_child_desc (code TEXT REFERENCES ddl_parent_desc (code));\n"
    ++ "CREATE TABLE ddl_nodes (id INTEGER CONSTRAINT ddl_nodes_pk PRIMARY KEY, parent INTEGER CONSTRAINT ddl_nodes_parent REFERENCES ddl_nodes(id), label TEXT CONSTRAINT ddl_nodes_label UNIQUE);\n"
    ++ "CREATE TABLE ddl_pairs (a INTEGER NOT NULL, b BIGINT NOT NULL, PRIMARY KEY(a,b));\n"
    ++ "CREATE TABLE ddl_limits (lo BIGINT DEFAULT (-9223372036854775808), hi BIGINT DEFAULT +0009223372036854775807, zero INTEGER DEFAULT -0);\n"
    ++ "CREATE TABLE ddl_narrow (lo INT DEFAULT -2147483648, hi INTEGER DEFAULT +0002147483647, absent INTEGER DEFAULT NULL);\n"
    ++ "CREATE TABLE ddl_one (id INTEGER CONSTRAINT required NOT NULL);\n"
    ++ "CREATE TABLE ddl_two (id INTEGER CONSTRAINT required NOT NULL);"

def check_pg_nonunique_fk(db: R.Db) -> IO(R.Db):
  match db:
    case R.SQLite{id, sp}: IO.pure(R.Db, R.SQLite{id, sp})
    case R.Postgres{conn, cache, sp}:
      act = do R.Action<U32>:
        R.command("CREATE TABLE ddl_bad_nonunique_p (code TEXT NOT NULL)")
        R.command("CREATE INDEX ddl_bad_nonunique_idx ON ddl_bad_nonunique_p (code ASC)")
        R.command("CREATE TABLE ddl_bad_nonunique_c (code TEXT REFERENCES ddl_bad_nonunique_p (code))")
        return 0
      do IO<R.Db>:
        r : R.Outcome<U32> <- R.transaction(U32, act, R.Postgres{conn, cache, sp})
        fails(U32, r, "unique")

def ok_rows(r: R.Outcome<R.Rows>) -> IO(R.Db):
  match r:
    case R.Good{db, _}: IO.pure(R.Db, db)
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def ok_unit(r: R.Outcome<Unit>) -> IO(R.Db):
  match r:
    case R.Good{db, _}: IO.pure(R.Db, db)
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def must_run(db: R.Db, sqlite_sql: String, pg_sql: String, params: R.Row, width: U32) -> IO(R.Db):
  do IO<R.Db>:
    r : R.Outcome<R.Rows> <- R.run(db, sqlite_sql, pg_sql, params, width)
    ok_rows(r)

def must_discard(db: R.Db, sql: String) -> IO(R.Db):
  do IO<R.Db>:
    r : R.Outcome<Unit> <- R.discard(db, sql)
    ok_unit(r)

def must_begin_migration(db: R.Db) -> IO(R.Db):
  do IO<R.Db>:
    r : R.Outcome<R.Rows> <- R.begin_migration(db)
    ok_rows(r)

def opened_db(r: Result<&1, &1, String, R.Db>) -> IO(R.Db):
  match r:
    case Done{db}: IO.pure(R.Db, db)
    case Fail{e}: IO.die(R.Db, 1, e)

def must_open(action: IO(Result<&1, &1, String, R.Db>)) -> IO(R.Db):
  do IO<R.Db>:
    r : Result<&1, &1, String, R.Db> <- action
    opened_db(r)

def checked_u32(r: M.Checked(U32)) -> IO(U32):
  match r:
    case Done{n}: IO.pure(U32, n)
    case Fail{e}: IO.die(U32, 1, e)

def must_join(+ch: Chan(M.Checked(U32))) -> IO(U32):
  do IO<U32>:
    r : M.Checked(U32) <- IO.join(M.Checked(U32), ch)
    checked_u32(r)

def check_count_row(r: R.Outcome<R.Rows>, +expected: String, message: String) -> IO(R.Db):
  match r:
    case R.Good{db2, [[Some{+actual}]]}:
      do IO<R.Db>:
        assert(String.eq(actual, expected), message ++ " (got " ++ actual ++ ", want " ++ expected ++ ")")
        return db2
    case R.Good{db2, _}:
      do IO<R.Db>:
        R.close(db2)
        IO.die(R.Db, 1, message)
    case R.Bad{db2, e}:
      do IO<R.Db>:
        R.close(db2)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def expect_count_sql(db: R.Db, +sql: String, expected: String, message: String) -> IO(R.Db):
  do IO<R.Db>:
    r : R.Outcome<R.Rows> <- R.run(db, sql, sql, Nil{}, 1)
    check_count_row(r, expected, message)

def exercise_legacy_checks(db: R.Db, +m1: S.Migration, +m1_bad: S.Migration, +m2: S.Migration) -> IO(R.Db):
  do IO<R.Db>:
    d3 : R.Db <- check_journal(db, Mig.JournalLegacy{}, "legacy setup should have no applied_at column")
    st_before : R.Outcome<Mig.Statuses> <- Mig.status([m1, m2], d3)
    d4 : R.Db <- expect_status(st_before, legacy_before_status, "status on v0.1.0 DB should show applied(None) + pending")
    d5 : R.Db <- check_journal(d4, Mig.JournalLegacy{}, "status must not mutate v0.1.0 journal schema")
    dr_before : R.Outcome<S.History> <- Mig.dry_run([m1, m2], d5)
    d6 : R.Db <- expect_dry_run(dr_before, legacy_pending_two, "dry_run on v0.1.0 DB should list 2_next.sql")
    d7 : R.Db <- check_journal(d6, Mig.JournalLegacy{}, "dry_run must not mutate v0.1.0 journal schema")
    st_bad : R.Outcome<Mig.Statuses> <- Mig.status([m1_bad, m2], d7)
    d8 : R.Db <- fails(Mig.Statuses, st_bad, "differs")
    ap_bad : R.Outcome<U32> <- Mig.apply([m1_bad, m2], d8)
    d9 : R.Db <- fails(U32, ap_bad, "differs")
    check_journal(d9, Mig.JournalLegacy{}, "failed apply on v0.1.0 DB must roll back ALTER TABLE")

def exercise_legacy(db: R.Db) -> IO(Unit):
  do IO<Unit>:
    +src1 : String = "CREATE TABLE legacy_items(id BIGINT PRIMARY KEY);"
    +m1 : S.Migration <- F.checked(S.Migration, "legacy1", S.parse("1_legacy.sql", src1))
    +m1_bad : S.Migration <- F.checked(S.Migration, "legacy1_bad", S.parse("1_legacy.sql", src1 ++ " -- edited"))
    +m2 : S.Migration <- F.checked(S.Migration, "legacy2", S.parse("2_next.sql", "INSERT INTO legacy_items VALUES (7);"))
    +create_old : String = "CREATE TABLE _bend_migrations (version BIGINT NOT NULL PRIMARY KEY, name TEXT NOT NULL, source TEXT NOT NULL)"
    d0 : R.Db <- must_discard(db, create_old)
    d1 : R.Db <- must_discard(d0, "CREATE TABLE legacy_items(id BIGINT PRIMARY KEY)")
    d2 : R.Db <- must_run(d1,
      "INSERT INTO _bend_migrations (version, name, source) VALUES (?1, ?2, ?3)",
      "INSERT INTO _bend_migrations (version, name, source) VALUES ($1, $2, $3)",
      [Some{"1"}, Some{"1_legacy.sql"}, Some{src1}], 0)
    d10 : R.Db <- exercise_legacy_checks(d2, m1, m1_bad, m2)
    ap_ok : R.Outcome<U32> <- Mig.apply([m1, m2], d10)
    d11 : R.Db <- counts(ap_ok, 1)
    d12 : R.Db <- check_journal(d11, Mig.JournalCurrent{}, "successful apply must upgrade v0.1.0 journal with applied_at")
    st_after : R.Outcome<Mig.Statuses> <- Mig.status([m1, m2], d12)
    d13 : R.Db <- expect_status(st_after, legacy_after_status, "upgraded v0.1.0 journal should keep legacy NULL and record new applied_at")
    d14 : R.Db <- expect_count_sql(d13, "SELECT CAST(COUNT(*) AS TEXT) FROM legacy_items", "1", "legacy_items row should be inserted")
    ap_zero : R.Outcome<U32> <- Mig.apply([m1, m2], d14)
    d15 : R.Db <- counts(ap_zero, 0)
    R.close(d15)

def exercise_status_phase(db: R.Db, +one: S.Migration, +two: S.Migration, +changed: S.Migration, +three: S.Migration) -> IO(R.Db):
  do IO<R.Db>:
    st_fresh : R.Outcome<Mig.Statuses> <- Mig.status([two, one], db)
    db_s1 : R.Db <- expect_status(st_fresh, two_pending_status, "fresh DB status must report all migrations pending in order")
    db_s2 : R.Db <- check_journal(db_s1, Mig.JournalMissing{}, "fresh DB status must not create _bend_migrations")
    dr_fresh : R.Outcome<S.History> <- Mig.dry_run([two, one], db_s2)
    db_s3 : R.Db <- expect_dry_run(dr_fresh, two_pending_history, "fresh DB dry_run must report all migrations pending in order")
    db_s4 : R.Db <- check_journal(db_s3, Mig.JournalMissing{}, "fresh DB dry_run must not create _bend_migrations")
    first : R.Outcome<U32> <- Mig.apply([two, one], db_s4)
    a : R.Db <- counts(first, 2)
    st_mid : R.Outcome<Mig.Statuses> <- Mig.status([one, two, three], a)
    a1 : R.Db <- expect_status(st_mid, two_applied_one_pending, "applied status must include non-empty timestamps and pending tail")
    dr_mid : R.Outcome<S.History> <- Mig.dry_run([one, two, three], a1)
    a2 : R.Db <- expect_dry_run(dr_mid, one_pending_three, "dry_run must report only pending migration")
    st_drift : R.Outcome<Mig.Statuses> <- Mig.status([one, changed], a2)
    a3 : R.Db <- fails(Mig.Statuses, st_drift, "differs")
    dr_drift : R.Outcome<S.History> <- Mig.dry_run([one, changed], a3)
    a4 : R.Db <- fails(S.History, dr_drift, "differs")
    st_missing : R.Outcome<Mig.Statuses> <- Mig.status([one], a4)
    a5 : R.Db <- fails(Mig.Statuses, st_missing, "missing")
    dr_missing : R.Outcome<S.History> <- Mig.dry_run([one], a5)
    a6 : R.Db <- fails(S.History, dr_missing, "missing")
    st_dupe : R.Outcome<Mig.Statuses> <- Mig.status([one, two, two], a6)
    a7 : R.Db <- fails(Mig.Statuses, st_dupe, "duplicate migration version")
    dr_dupe : R.Outcome<S.History> <- Mig.dry_run([one, two, two], a7)
    fails(S.History, dr_dupe, "duplicate migration version")

def exercise_views_phase(db: R.Db, +one: S.Migration, +two: S.Migration, +three: S.Migration, +fixed: S.Migration) -> IO(R.Db):
  do IO<R.Db>:
    +views : S.Migration <- F.checked(S.Migration, "views", S.parse("5_views.sql", "CREATE TEMPORARY TABLE stage_items(id BIGINT, label TEXT); INSERT INTO stage_items VALUES (3, 'staged'); CREATE TEMP VIEW stage_view AS SELECT id, label FROM stage_items; INSERT INTO items SELECT id, label FROM stage_view; DROP VIEW stage_view; DROP TABLE stage_items; CREATE VIEW \"item;view\" AS SELECT id, label FROM items;"))
    staged : R.Outcome<U32> <- Mig.apply([one, two, three, fixed, views], db)
    k : R.Db <- counts(staged, 1)
    +view_sql : String = "SELECT CAST(id AS TEXT), label FROM \"item;view\" WHERE id = 3"
    from_view : R.Outcome<R.Rows> <- R.run(k, view_sql, view_sql, Nil{}, 2)
    l : R.Db <- check_view(from_view)
    failed_drop : S.Migration <- F.checked(S.Migration, "failed drop", S.parse("6_drop.sql", "DROP VIEW \"item;view\"; INSERT INTO items VALUES (1, 'duplicate');"))
    dropped : R.Outcome<U32> <- Mig.apply([one, two, three, fixed, views, failed_drop], l)
    m : R.Db <- fails(U32, dropped, "6_drop.sql: statement 2")
    restored : R.Outcome<R.Rows> <- R.run(m, view_sql, view_sql, Nil{}, 2)
    n : R.Db <- check_view(restored)
    +drop : S.Migration <- F.checked(S.Migration, "drop", S.parse("6_drop.sql", "DROP VIEW \"item;view\";"))
    finished : R.Outcome<U32> <- Mig.apply([one, two, three, fixed, views, drop], n)
    o : R.Db <- counts(finished, 1)
    +ddl : String = live_schema_ddl()
    _ : M.Schema <- F.checked(M.Schema, "live_schema_ddl", Sch.parse(ddl))
    schema_mig : S.Migration <- F.checked(S.Migration, "schema ddl", S.parse("7_schema_ddl.sql", ddl))
    applied_ddl : R.Outcome<U32> <- Mig.apply([one, two, three, fixed, views, drop, schema_mig], o)
    p : R.Db <- counts(applied_ddl, 1)
    check_pg_nonunique_fk(p)

def exercise(db: R.Db) -> IO(Unit):
  do IO<Unit>:
    +one : S.Migration <- F.checked(S.Migration, "create", S.parse("1_create.sql", "CREATE/* ;ignored */TABLE items(id BIGINT PRIMARY KEY, label TEXT);"))
    +two : S.Migration <- F.checked(S.Migration, "seed", S.parse("2_seed.sql", "-- ;ignored\n INSERT INTO items VALUES (1, 'a;''b') RETURNING id; /* ;ignored */"))
    +changed : S.Migration <- F.checked(S.Migration, "changed", S.parse("2_seed.sql", "INSERT INTO items VALUES (1, 'other');"))
    +three : S.Migration <- F.checked(S.Migration, "third", S.parse("3_more.sql", "INSERT INTO items VALUES (2, 'pending');"))
    four : S.Migration <- F.checked(S.Migration, "fourth", S.parse("4_fail.sql", "INSERT INTO items VALUES (3, 'first'); INSERT INTO items VALUES (1, 'duplicate');"))
    a8 : R.Db <- exercise_status_phase(db, one, two, changed, three)
    again : R.Outcome<U32> <- Mig.apply([one, two], a8)
    b : R.Db <- counts(again, 0)
    drift : R.Outcome<U32> <- Mig.apply([one, changed], b)
    c : R.Db <- fails(U32, drift, "differs")
    missing : R.Outcome<U32> <- Mig.apply([one], c)
    d : R.Db <- fails(U32, missing, "missing")
    dupe : R.Outcome<U32> <- Mig.apply([one, two, two], d)
    e : R.Db <- fails(U32, dupe, "duplicate migration version")
    partial : R.Outcome<U32> <- Mig.apply([one, two, three, four], e)
    f : R.Db <- fails(U32, partial, "4_fail.sql: statement 2")
    +sql : String = "SELECT CAST(id AS TEXT), label FROM items ORDER BY id"
    rows : R.Outcome<R.Rows> <- R.run(f, sql, sql, Nil{}, 2)
    g : R.Db <- check_rows(rows)
    retry : R.Outcome<U32> <- Mig.apply([one, two, three], g)
    h : R.Db <- counts(retry, 1)
    bad : S.Migration <- F.checked(S.Migration, "deferred", S.parse("4_deferred.sql", "CREATE TABLE links(id BIGINT REFERENCES items(id) DEFERRABLE INITIALLY DEFERRED); INSERT INTO links VALUES (42);"))
    deferred : R.Outcome<U32> <- Mig.apply([one, two, three, bad], h)
    i : R.Db <- fails(U32, deferred, "foreign key")
    +fixed : S.Migration <- F.checked(S.Migration, "fixed", S.parse("4_deferred.sql", "CREATE TABLE links(id BIGINT REFERENCES items(id) DEFERRABLE INITIALLY DEFERRED); INSERT INTO links VALUES (1);"))
    corrected : R.Outcome<U32> <- Mig.apply([one, two, three, fixed], i)
    j : R.Db <- counts(corrected, 1)
    q : R.Db <- exercise_views_phase(j, one, two, three, fixed)
    R.close(q)

# ---- Concurrent lock contention tests (SQLite and PostgreSQL via IO.fork)

def close_checked(r: R.Outcome<U32>) -> IO(M.Checked(U32)):
  match r:
    case R.Good{db, n}:
      do IO<M.Checked(U32)>:
        R.close(db)
        return Done{n}
    case R.Bad{db, why}:
      do IO<M.Checked(U32)>:
        R.close(db)
        return Fail{why}
    case R.Disconnected{why}: IO.pure(M.Checked(U32), Fail{why})

def sqlite_retry_branch(locked: Bool, db: R.Db, why: String, retry: R.Db -> IO(M.Checked(U32))) -> IO(M.Checked(U32)):
  match locked:
    case True{}:
      do IO<M.Checked(U32)>:
        IO.sleep(10)
        retry(db)
    case False{}:
      do IO<M.Checked(U32)>:
        R.close(db)
        return Fail{why}

def sqlite_retry_outcome(r: R.Outcome<U32>, retry: R.Db -> IO(M.Checked(U32))) -> IO(M.Checked(U32)):
  match r:
    case R.Good{db2, n}:
      do IO<M.Checked(U32)>:
        R.close(db2)
        return Done{n}
    case R.Bad{db2, +why}:
      sqlite_retry_branch(String.contains(String.to_lower(why), "locked"), db2, why, retry)
    case R.Disconnected{why}: IO.pure(M.Checked(U32), Fail{why})

def sqlite_apply_retry(tries: Nat, +ms: S.History, db: R.Db) -> IO(M.Checked(U32)):
  match tries:
    case 0n:
      do IO<M.Checked(U32)>:
        R.close(db)
        return Fail{"SQLite migration stayed locked after retries"}
    case 1n+left:
      do IO<M.Checked(U32)>:
        r : R.Outcome<U32> <- Mig.apply(ms, db)
        sqlite_retry_outcome(r, db2 => sqlite_apply_retry(left, ms, db2))

def sqlite_contention_after_bad(locked: Bool, db: R.Db, why: String, ms: S.History, +blocked: Chan(Unit), +released: Chan(Unit)) -> IO(M.Checked(U32)):
  match locked:
    case False{}:
      do IO<M.Checked(U32)>:
        R.close(db)
        _ : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, blocked, Unit{})
        return Fail{"expected SQLITE_BUSY locked error, got: " ++ why}
    case True{}:
      do IO<M.Checked(U32)>:
        _ : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, blocked, Unit{})
        _ : Maybe<&1, Unit> <- Chan.recv(Unit, released)
        second : R.Outcome<U32> <- Mig.apply(ms, db)
        close_checked(second)

def sqlite_contention_first(first: R.Outcome<U32>, ms: S.History, +blocked: Chan(Unit), +released: Chan(Unit)) -> IO(M.Checked(U32)):
  match first:
    case R.Good{db2, _}:
      do IO<M.Checked(U32)>:
        R.close(db2)
        _ : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, blocked, Unit{})
        return Fail{"expected SQLite second writer to encounter SQLITE_BUSY"}
    case R.Disconnected{why}:
      do IO<M.Checked(U32)>:
        _ : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, blocked, Unit{})
        return Fail{why}
    case R.Bad{db2, +why}:
      sqlite_contention_after_bad(String.contains(String.to_lower(why), "locked"), db2, why, ms, blocked, released)

def sqlite_contention_worker(db: R.Db, +ms: S.History, +blocked: Chan(Unit), +released: Chan(Unit)) -> IO(M.Checked(U32)):
  do IO<M.Checked(U32)>:
    first : R.Outcome<U32> <- Mig.apply(ms, db)
    sqlite_contention_first(first, ms, blocked, released)

def sqlite_race_opened(opened: Result<&1, &1, String, R.Db>, ms: S.History) -> IO(M.Checked(U32)):
  match opened:
    case Fail{why}: IO.pure(M.Checked(U32), Fail{why})
    case Done{db}: sqlite_apply_retry(20n, ms, db)

def sqlite_race_worker(path: String, ms: S.History) -> IO(M.Checked(U32)):
  do IO<M.Checked(U32)>:
    opened : Result<&1, &1, String, R.Db> <- R.open_sqlite_with_timeout(path, 25)
    sqlite_race_opened(opened, ms)

def remove_if_present(path: String) -> IO(Unit):
  do IO<Unit>:
    _ : Result<&1, &1, U32 & String, Unit> <- Fs.remove(path)
    return Unit{}

def sqlite_contention_test(+path1: String, +m1: S.Migration, m2: S.Migration) -> IO(Unit):
  do IO<Unit>:
    db1 : R.Db <- must_open(R.open_sqlite_with_timeout(path1, 0))
    db2 : R.Db <- must_open(R.open_sqlite_with_timeout(path1, 25))
    held : R.Db <- must_begin_migration(db1)
    +blocked : Chan(Unit) <- Chan.new(Unit, 1)
    +released : Chan(Unit) <- Chan.new(Unit, 1)
    +worker : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), sqlite_contention_worker(db2, [m1, m2], blocked, released))
    _ : Maybe<&1, Unit> <- Chan.recv(Unit, blocked)
    unheld : R.Db <- must_run(held, "ROLLBACK", "", Nil{}, 0)
    n1_res : R.Outcome<U32> <- Mig.apply([m1], unheld)
    db1_done : R.Db <- counts(n1_res, 1)
    R.close(db1_done)
    _ : Result<&1, &1, Unit, Unit> <- Chan.send(Unit, released, Unit{})
    n2 : U32 <- must_join(worker)
    Chan.close(Unit, blocked)
    Chan.close(Unit, released)
    assert(U32.is_eq(n2, 1), "SQLite contended retry must apply only the remaining migration")
    verify1 : R.Db <- must_open(R.open_sqlite(path1))
    verify1a : R.Db <- expect_count_sql(verify1, "SELECT CAST(COUNT(*) AS TEXT) FROM _bend_migrations", "2", "SQLite contention journal count")
    verify1b : R.Db <- expect_count_sql(verify1a, "SELECT CAST(COUNT(*) AS TEXT) FROM conc_items", "1", "SQLite contention data count")
    R.close(verify1b)

def sqlite_race_test(+path2: String, +ms: S.History) -> IO(Unit):
  do IO<Unit>:
    +ch_a : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), sqlite_race_worker(path2, ms))
    +ch_b : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), sqlite_race_worker(path2, ms))
    ra : U32 <- must_join(ch_a)
    rb : U32 <- must_join(ch_b)
    assert(U32.is_eq((ra + rb : U32), 3), "SQLite concurrent race must apply exact total count of 3")
    verify2 : R.Db <- must_open(R.open_sqlite(path2))
    verify2a : R.Db <- expect_count_sql(verify2, "SELECT CAST(COUNT(*) AS TEXT) FROM _bend_migrations", "3", "SQLite race journal count")
    verify2b : R.Db <- expect_count_sql(verify2a, "SELECT CAST(COUNT(*) AS TEXT) FROM conc_items", "2", "SQLite race data count")
    R.close(verify2b)

def sqlite_concurrent_tests() -> IO(Unit):
  do IO<Unit>:
    +m1 : S.Migration <- F.checked(S.Migration, "c1", S.parse("1_c1.sql", "CREATE TABLE conc_items(id BIGINT PRIMARY KEY, note TEXT);"))
    +m2 : S.Migration <- F.checked(S.Migration, "c2", S.parse("2_c2.sql", "INSERT INTO conc_items VALUES (1, 'one');"))
    +m3 : S.Migration <- F.checked(S.Migration, "c3", S.parse("3_c3.sql", "INSERT INTO conc_items VALUES (2, 'two');"))
    +dir : String <- IO.try(String, Fs.temp_dir())
    +path1 : String = Fs.path.join(dir, "contention.db")
    +path2 : String = Fs.path.join(dir, "race.db")
    sqlite_contention_test(path1, m1, m2)
    sqlite_race_test(path2, [m1, m2, m3])
    remove_if_present(path1)
    remove_if_present(path2)
    remove_if_present(dir)

def pg_scoped_result(scoped: R.Outcome<R.Rows>) -> IO(Result<&1, &1, String, R.Db>):
  match scoped:
    case R.Good{db2, _}: IO.pure(Result<&1, &1, String, R.Db>, Done{db2})
    case R.Bad{db2, why}:
      do IO<Result<&1, &1, String, R.Db>>:
        R.close(db2)
        return Fail{why}
    case R.Disconnected{why}: IO.pure(Result<&1, &1, String, R.Db>, Fail{why})

def pg_open_scoped_done(opened: Result<&1, &1, String, R.Db>, schema_name: String) -> IO(Result<&1, &1, String, R.Db>):
  match opened:
    case Fail{why}: IO.pure(Result<&1, &1, String, R.Db>, Fail{why})
    case Done{db}:
      do IO<Result<&1, &1, String, R.Db>>:
        scoped : R.Outcome<R.Rows> <- R.run(db, "", "SET search_path TO " ++ schema_name, Nil{}, 0)
        pg_scoped_result(scoped)

def pg_open_scoped(cfg: R.PgConfig, +schema_name: String) -> IO(Result<&1, &1, String, R.Db>):
  do IO<Result<&1, &1, String, R.Db>>:
    opened : Result<&1, &1, String, R.Db> <- R.open_postgres_config(cfg)
    pg_open_scoped_done(opened, schema_name)

def pg_race_opened(opened: Result<&1, &1, String, R.Db>, ms: S.History) -> IO(M.Checked(U32)):
  match opened:
    case Fail{why}: IO.pure(M.Checked(U32), Fail{why})
    case Done{db}:
      do IO<M.Checked(U32)>:
        r : R.Outcome<U32> <- Mig.apply(ms, db)
        close_checked(r)

def pg_race_worker(cfg: R.PgConfig, schema_name: String, ms: S.History) -> IO(M.Checked(U32)):
  do IO<M.Checked(U32)>:
    opened : Result<&1, &1, String, R.Db> <- pg_open_scoped(cfg, schema_name)
    pg_race_opened(opened, ms)

def pg_drop_schema(cfg: R.PgConfig, schema_name: String) -> IO(Unit):
  do IO<Unit>:
    db : R.Db <- must_open(R.open_postgres_config(cfg))
    done : R.Db <- must_discard(db, "DROP SCHEMA IF EXISTS " ++ schema_name ++ " CASCADE")
    R.close(done)

def assert_blocked(p: Poll<&1, &1, Maybe<&1, M.Checked(U32)>, Unit>) -> IO(Unit):
  match p:
    case Wait{_}: IO.pure(Unit, Unit{})
    case Ready{_}: IO.die(Unit, 1, "expected concurrent Postgres migration to block on pg_advisory_xact_lock")

def pg_race_test(+cfg: R.PgConfig, +ms: S.History) -> IO(Unit):
  do IO<Unit>:
    salt1 : U32 <- IO.try(U32, IO.random_u32())
    +race_schema : String = "typed_sql_race_" ++ U32.show(salt1)
    admin1 : R.Db <- must_open(R.open_postgres_config(cfg))
    admin1a : R.Db <- must_discard(admin1, "CREATE SCHEMA " ++ race_schema)
    R.close(admin1a)
    +ch1 : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), pg_race_worker(cfg, race_schema, ms))
    +ch2 : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), pg_race_worker(cfg, race_schema, ms))
    r1 : U32 <- must_join(ch1)
    r2 : U32 <- must_join(ch2)
    assert(U32.is_eq((r1 + r2 : U32), 3), "PostgreSQL concurrent race must apply exact total count of 3")
    check1 : R.Db <- must_open(pg_open_scoped(cfg, race_schema))
    check1a : R.Db <- expect_count_sql(check1, "SELECT CAST(COUNT(*) AS TEXT) FROM _bend_migrations WHERE applied_at IS NOT NULL", "3", "PostgreSQL race journal count")
    check1b : R.Db <- expect_count_sql(check1a, "SELECT CAST(COUNT(*) AS TEXT) FROM pg_conc_items", "2", "PostgreSQL race data count")
    R.close(check1b)
    pg_drop_schema(cfg, race_schema)

def pg_lock_test(+cfg: R.PgConfig, ms: S.History) -> IO(Unit):
  do IO<Unit>:
    salt2 : U32 <- IO.try(U32, IO.random_u32())
    +lock_schema : String = "typed_sql_lock_" ++ U32.show(salt2)
    admin2 : R.Db <- must_open(R.open_postgres_config(cfg))
    admin2a : R.Db <- must_discard(admin2, "CREATE SCHEMA " ++ lock_schema)
    R.close(admin2a)
    holder : R.Db <- must_open(pg_open_scoped(cfg, lock_schema))
    h1 : R.Db <- must_begin_migration(holder)
    h2 : R.Db <- must_run(h1, "", "SELECT pg_advisory_xact_lock(1650814564, 1936813164)", Nil{}, 1)
    +waiter : Chan(M.Checked(U32)) <- IO.fork(M.Checked(U32), pg_race_worker(cfg, lock_schema, ms))
    poll : Poll<&1, &1, Maybe<&1, M.Checked(U32)>, Unit> <- Chan.try_recv(M.Checked(U32), waiter, 150)
    assert_blocked(poll)
    h3 : R.Db <- must_discard(h2, "CREATE TABLE _bend_migrations (version BIGINT NOT NULL PRIMARY KEY, name TEXT NOT NULL, source TEXT NOT NULL, applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
    h4 : R.Db <- must_discard(h3, "CREATE TABLE pg_conc_items(id BIGINT PRIMARY KEY, note TEXT)")
    h5 : R.Db <- must_run(h4, "",
      "INSERT INTO _bend_migrations (version, name, source, applied_at) VALUES ($1, $2, $3, CAST(CURRENT_TIMESTAMP AS TEXT))",
      [Some{"1"}, Some{"1_p1.sql"}, Some{"CREATE TABLE pg_conc_items(id BIGINT PRIMARY KEY, note TEXT);"}], 0)
    h6 : R.Db <- must_run(h5, "", "COMMIT", Nil{}, 0)
    R.close(h6)
    waiter_count : U32 <- must_join(waiter)
    assert(U32.is_eq(waiter_count, 1), "PostgreSQL contended waiter must see committed m1 and apply only m2")
    check2 : R.Db <- must_open(pg_open_scoped(cfg, lock_schema))
    check2a : R.Db <- expect_count_sql(check2, "SELECT CAST(COUNT(*) AS TEXT) FROM _bend_migrations WHERE applied_at IS NOT NULL", "2", "PostgreSQL lock test journal count")
    check2b : R.Db <- expect_count_sql(check2a, "SELECT CAST(COUNT(*) AS TEXT) FROM pg_conc_items", "1", "PostgreSQL lock test data count")
    R.close(check2b)
    pg_drop_schema(cfg, lock_schema)

def pg_concurrent_tests(+cfg: R.PgConfig) -> IO(Unit):
  do IO<Unit>:
    +m1 : S.Migration <- F.checked(S.Migration, "p1", S.parse("1_p1.sql", "CREATE TABLE pg_conc_items(id BIGINT PRIMARY KEY, note TEXT);"))
    +m2 : S.Migration <- F.checked(S.Migration, "p2", S.parse("2_p2.sql", "INSERT INTO pg_conc_items VALUES (1, 'one');"))
    +m3 : S.Migration <- F.checked(S.Migration, "p3", S.parse("3_p3.sql", "INSERT INTO pg_conc_items VALUES (2, 'two');"))
    pg_race_test(cfg, [m1, m2, m3])
    pg_lock_test(cfg, [m1, m2])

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

def pg_test_config(port: String, user: String, db: String) -> IO(R.PgConfig):
  do IO<R.PgConfig>:
    host : String <- env("PGHOST", "127.0.0.1")
    password : String <- env("PGPASSWORD", "")
    mode : String <- env("PGSSLMODE", "disable")
    tls : Bool <- pg_tls_mode(mode)
    return R.PgConfig{host, Maybe.default(&2, U32, U32.read(port), 5432), tls, user, password, db, 10000}

def pg_open_temp(cfg: R.PgConfig) -> IO(R.Db):
  do IO<R.Db>:
    db : R.Db <- must_open(R.open_postgres_config(cfg))
    must_run(db, "", "SET search_path TO pg_temp", Nil{}, 0)

def expect_down_dry(r: R.Outcome<S.DownHistory>, check_fn: S.DownHistory -> Bool, message: String) -> IO(R.Db):
  match r:
    case R.Good{db, plan}:
      do IO<R.Db>:
        assert(check_fn(plan), message)
        return db
    case R.Bad{db, e}:
      do IO<R.Db>:
        R.close(db)
        IO.die(R.Db, 1, e)
    case R.Disconnected{e}: IO.die(R.Db, 1, e)

def down_plan_empty(xs: S.DownHistory) -> Bool:
  match xs:
    case Nil{}: True{}
    case _: False{}

def down_plan_three(xs: S.DownHistory) -> Bool:
  match xs:
    case [S.DownMigration{3, _, d3, _}]: String.eq(d3, "3_d3.down.sql")
    case _: False{}

def down_plan_three_two(xs: S.DownHistory) -> Bool:
  match xs:
    case [S.DownMigration{3, _, d3, _}, S.DownMigration{2, _, d2, _}]:
      String.eq(d3, "3_d3.down.sql") && String.eq(d2, "2_d2.down.sql")
    case _: False{}

def down_status_two_applied(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, _, Mig.Applied{_}},
          Mig.StatusEntry{2, _, Mig.Applied{_}},
          Mig.StatusEntry{3, _, Mig.Pending{}}]: True{}
    case _: False{}

def down_status_one_applied(entries: Mig.Statuses) -> Bool:
  match entries:
    case [Mig.StatusEntry{1, _, Mig.Applied{_}},
          Mig.StatusEntry{2, _, Mig.Pending{}},
          Mig.StatusEntry{3, _, Mig.Pending{}}]: True{}
    case _: False{}

def exercise_down_steps(db: R.Db, +all_up: S.History, +downs: Mig.DownMap, +bad_downs: Mig.DownMap) -> IO(R.Db):
  do IO<R.Db>:
    # Missing .down.sql for step 3 fails both dry-run and real down without modifying DB
    dr_miss : R.Outcome<S.DownHistory> <- Mig.down_dry_run(all_up, downs, 3, db)
    d1 : R.Db <- fails(S.DownHistory, dr_miss, "missing down migration file: 1_d1.down.sql")
    dn_miss : R.Outcome<U32> <- Mig.down(all_up, downs, 3, d1)
    d2 : R.Db <- fails(U32, dn_miss, "missing down migration file: 1_d1.down.sql")
    d3 : R.Db <- expect_count_sql(d2, "SELECT CAST(COUNT(*) AS TEXT) FROM down_items", "2", "failed missing down must keep rows")
    # Dry-run 1 and 2 steps in reverse order without mutating DB
    dr1 : R.Outcome<S.DownHistory> <- Mig.down_dry_run(all_up, downs, 1, d3)
    d4 : R.Db <- expect_down_dry(dr1, down_plan_three, "down dry_run 1 must list 3_d3.down.sql")
    dr2 : R.Outcome<S.DownHistory> <- Mig.down_dry_run(all_up, downs, 2, d4)
    d5 : R.Db <- expect_down_dry(dr2, down_plan_three_two, "down dry_run 2 must list 3 then 2")
    # Failing statement in multi-step down rolls back the entire down batch atomically
    dn_fail : R.Outcome<U32> <- Mig.down(all_up, bad_downs, 2, d5)
    d6 : R.Db <- fails(U32, dn_fail, "2_d2.down.sql")
    d7 : R.Db <- expect_count_sql(d6, "SELECT CAST(COUNT(*) AS TEXT) FROM down_items", "2", "atomic rollback of failed down batch")
    d8 : R.Db <- expect_count_sql(d7, "SELECT CAST(COUNT(*) AS TEXT) FROM _bend_migrations", "3", "journal unchanged after failed down batch")
    # Roll back 1 step -> status -> re-apply -> roll back 2 steps -> status -> re-apply
    dn1 : R.Outcome<U32> <- Mig.down(all_up, downs, 1, d8)
    d9 : R.Db <- counts(dn1, 1)
    d10 : R.Db <- expect_count_sql(d9, "SELECT CAST(COUNT(*) AS TEXT) FROM down_items", "1", "down 1 removes row from step 3")
    st1 : R.Outcome<Mig.Statuses> <- Mig.status(all_up, d10)
    d11 : R.Db <- expect_status(st1, down_status_two_applied, "status after down 1 must show 3 pending")
    re1 : R.Outcome<U32> <- Mig.apply(all_up, d11)
    d12 : R.Db <- counts(re1, 1)
    dn2 : R.Outcome<U32> <- Mig.down(all_up, downs, 2, d12)
    d13 : R.Db <- counts(dn2, 2)
    d14 : R.Db <- expect_count_sql(d13, "SELECT CAST(COUNT(*) AS TEXT) FROM down_items", "0", "down 2 removes rows from steps 3 and 2")
    st2 : R.Outcome<Mig.Statuses> <- Mig.status(all_up, d14)
    d15 : R.Db <- expect_status(st2, down_status_one_applied, "status after down 2 must show 2 and 3 pending")
    re2 : R.Outcome<U32> <- Mig.apply(all_up, d15)
    d16 : R.Db <- counts(re2, 2)
    expect_count_sql(d16, "SELECT CAST(COUNT(*) AS TEXT) FROM down_items", "2", "re-applying after down 2 restores both rows")

def exercise_down(db: R.Db) -> IO(Unit):
  do IO<Unit>:
    +m1 : S.Migration <- F.checked(S.Migration, "d1", S.parse("1_d1.sql", "CREATE TABLE down_items(id BIGINT PRIMARY KEY, name TEXT NOT NULL);"))
    +m2 : S.Migration <- F.checked(S.Migration, "d2", S.parse("2_d2.sql", "INSERT INTO down_items VALUES (1, 'one');"))
    +m3 : S.Migration <- F.checked(S.Migration, "d3", S.parse("3_d3.sql", "INSERT INTO down_items VALUES (2, 'two');"))
    +dm2 : S.DownMigration <- F.checked(S.DownMigration, "dm2", S.parse_down("2_d2.sql", "DELETE FROM down_items WHERE id = 1;"))
    +dm3 : S.DownMigration <- F.checked(S.DownMigration, "dm3", S.parse_down("3_d3.sql", "DELETE FROM down_items WHERE id = 2;"))
    +dm2_bad : S.DownMigration <- F.checked(S.DownMigration, "dm2_bad", S.parse_down("2_d2.sql", "DROP TABLE nonexistent_down_table;"))
    +all_up : S.History = [m1, m2, m3]
    +downs : Mig.DownMap = Mig.down_map_from_list([dm2, dm3])
    +bad_downs : Mig.DownMap = Mig.down_map_from_list([dm2_bad, dm3])
    # Fresh DB: 0 rolled back without creating _bend_migrations; steps=0 rejected
    z_step : R.Outcome<U32> <- Mig.down(all_up, downs, 0, db)
    d0 : R.Db <- fails(U32, z_step, "at least 1")
    dr0 : R.Outcome<S.DownHistory> <- Mig.down_dry_run(all_up, downs, 1, d0)
    d1 : R.Db <- expect_down_dry(dr0, down_plan_empty, "fresh DB down_dry_run must be empty")
    d2 : R.Db <- check_journal(d1, Mig.JournalMissing{}, "fresh DB down_dry_run must not create _bend_migrations")
    dn0 : R.Outcome<U32> <- Mig.down(all_up, downs, 1, d2)
    d3 : R.Db <- counts(dn0, 0)
    d4 : R.Db <- check_journal(d3, Mig.JournalMissing{}, "fresh DB down must not create _bend_migrations")
    ap : R.Outcome<U32> <- Mig.apply(all_up, d4)
    d5 : R.Db <- counts(ap, 3)
    d6 : R.Db <- exercise_down_steps(d5, all_up, downs, bad_downs)
    R.close(d6)

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_]:
      do IO<Unit>:
        db : R.Db <- must_open(R.open_sqlite(":memory:"))
        exercise(db)
        legacy_db : R.Db <- must_open(R.open_sqlite(":memory:"))
        exercise_legacy(legacy_db)
        down_db : R.Db <- must_open(R.open_sqlite(":memory:"))
        exercise_down(down_db)
        sqlite_concurrent_tests()
        IO.print("migration tests passed")
    case [_, port, user, db]:
      do IO<Unit>:
        +cfg : R.PgConfig <- pg_test_config(port, user, db)
        main_db : R.Db <- pg_open_temp(cfg)
        exercise(main_db)
        legacy_db : R.Db <- pg_open_temp(cfg)
        exercise_legacy(legacy_db)
        down_db : R.Db <- pg_open_temp(cfg)
        exercise_down(down_db)
        pg_concurrent_tests(cfg)
        IO.print("migration tests passed")
    case _: IO.die(Unit, 1, "usage: migrations [LOCAL_PG_PORT USER DATABASE]")

def main() -> IO(Unit):
  do IO<Unit>:
    +continued : String = "INSERT INTO t VALUES ('first'-- comment with ;\r\n'second')"
    assert(kept_sql(S.parse("1_comments.sql", "/* header */" ++ continued ++ "; -- trailing"), continued), "inline SQL comments and newlines changed")
    +rename : String = "ALTER INDEX old_name RENAME TO new_name"
    assert(kept_sql(S.parse("1_rename.sql", rename), rename), "index DDL must be accepted")
    +view_rename : String = "ALTER VIEW old_name RENAME TO new_name"
    assert(kept_sql(S.parse("1_view.sql", view_rename), view_rename), "view DDL must be accepted")
    +temp : String = "CREATE TEMP/* modifiers */TABLE scratch(id BIGINT)"
    assert(kept_sql(S.parse("1_temp.sql", temp), temp), "temporary table with comments must be accepted")
    +quote_edges : String = "INSERT INTO t VALUES ('a'''';b', \"a\"\";b\")"
    assert(kept_sql(S.parse("1_quotes.sql", quote_edges ++ "; -- end"), quote_edges), "doubled quote boundaries changed")
    +cast : String = "INSERT INTO t VALUES (1::bigint)"
    assert(kept_sql(S.parse("1_cast.sql", cast), cast), "double colon cast was treated as a parameter")
    +block_edges : String = "INSERT/***/INTO t VALUES (1) /* /x **/"
    assert(kept_sql(S.parse("1_blocks.sql", block_edges), block_edges), "block delimiter boundaries changed")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES ('a''")), "escaped quote does not close a literal")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES (1):")), "trailing colon must be rejected")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES (1) -- comment\r")), "trailing CR in a line comment must be rejected")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES (1) /* /* nested */")), "nested block must be rejected")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES (1) /* open*")), "pending block close must be rejected")
    assert(rejected(S.Migration, S.parse("1_bad.sql", "INSERT INTO t VALUES ('" ++ SCon{Chr{0}, "')"})), "NUL inside a quoted token must be rejected")
    assert(kept_sql(S.parse("1_bom.sql", SCon{Chr{65279}, rename}), rename), "UTF-8 BOM before the first statement")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "COMMIT;")), "transaction control must be rejected")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "INSERT INTO t VALUES (1); /* separator */ COMMIT")), "a supported statement hid a transaction command")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "CREATE UNIQUE thing")), "expected UNIQUE INDEX")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "CREATE TABLE_2 x")), "expected a complete TABLE keyword")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "CREATE TEMPORARY_TABLE x")), "expected a complete TEMPORARY keyword")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "CREATE TEMP INDEX x ON t(id)")), "temporary modifier requires table or view")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "CREATE VIEW \"odd;\"\"name\" AS SELECT ';''literal'; COMMIT")), "quoted view names cannot hide transaction commands")
    assert(rejected(S.Migration, S.parse("001_bad.sql", "INSERT INTO t VALUES (:p)")), "unbound migration parameter")
    assert(kept_sql(S.parse("004294967295_last.sql", rename), rename), "maximum migration version with leading zeros")
    assert(rejected(S.Migration, S.parse("4294967296_large.sql", "DROP TABLE x")), "version overflow")
    assert(rejected(S.Migration, S.parse("1x_malformed.sql", "DROP TABLE x")), "non-decimal migration version")
    assert(rejected(S.Migration, S.parse("000_zero.sql", "DROP TABLE x")), "zero migration version")
    assert(rejected(S.Migration, S.parse("1_empty.sql", "/* empty */")), "empty migration")
    history_tests()
    args : List<String> <- IO.args()
    run(args)
