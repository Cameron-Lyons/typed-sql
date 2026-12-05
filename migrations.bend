import Base
import ./model.bend as M
import ./runtime.bend as R
import ./scripts.bend as S

type EntryStatus is Data:
  Applied{applied_at: Maybe<&2, String>}
  Pending{}

type StatusEntry is Data:
  StatusEntry{version: U32, name: String, state: EntryStatus}

def Statuses() -> Data:
  List<&2, StatusEntry>

type JournalState is Data:
  JournalMissing{}
  JournalLegacy{}
  JournalCurrent{}

def annotate(-A: Data, name: String, r: R.Outcome<A>) -> R.Outcome<A>:
  match r:
    case R.Good{db, x}: R.Good{db, x}
    case R.Bad{db, e}: R.Bad{db, name ++ ": " ++ e}
    case R.Disconnected{e}: R.Disconnected{name ++ ": " ++ e}

def statements_at(xs: S.Strings, +index: U32) -> R.Action(Unit):
  match xs:
    case Nil{}: R.Action.pure(Unit, Unit{})
    case sql <> rest:
      do R.Action<Unit>:
        db => IO.bind(R.Outcome<Unit>, R.Outcome<Unit>, R.command(sql, db), r =>
          IO.pure(R.Outcome<Unit>, annotate(Unit, "statement " ++ U32.show(index), r)))
        statements_at(rest, (index + 1 : U32))

def statements(xs: S.Strings) -> R.Action(Unit):
  statements_at(xs, 1)

def apply_one(m: S.Migration) -> R.Action(Unit):
  S.Migration{version, +name, source, sql} = m
  act = do R.Action<Unit>:
    statements(sql)
    _ : R.Rows <- R.query(
      "INSERT INTO _bend_migrations (version, name, source, applied_at) VALUES (?1, ?2, ?3, CAST(CURRENT_TIMESTAMP AS TEXT))",
      "INSERT INTO _bend_migrations (version, name, source, applied_at) VALUES ($1, $2, $3, CAST(CURRENT_TIMESTAMP AS TEXT))",
      [Some{U32.show(version)}, Some{name}, Some{source}], 0)
    return Unit{}
  db => IO.bind(R.Outcome<Unit>, R.Outcome<Unit>, act(db), r => IO.pure(R.Outcome<Unit>, annotate(Unit, name, r)))

def apply_each(xs: S.History, count: U32) -> R.Action(U32):
  match xs:
    case Nil{}: R.Action.pure(U32, count)
    case m <> rest:
      do R.Action<U32>:
        apply_one(m)
        apply_each(rest, (count + 1 : U32))

def has_column(rows: R.Rows, +target: String) -> Bool:
  match rows:
    case Nil{}: False{}
    case [Some{col}] <> rest: String.eq(String.to_lower(col), target) || has_column(rest, target)
    case _ <> rest: has_column(rest, target)

def journal_state_of(+rows: R.Rows) -> JournalState:
  match rows:
    case Nil{}: JournalMissing{}
    case Con{_, _}:
      Bool.pick(JournalState, has_column(rows, "applied_at"), JournalCurrent{}, JournalLegacy{})

# Read-only catalog check that resolves _bend_migrations via the active search path
# without creating or mutating any table or aborting a PostgreSQL transaction.
def inspect_journal() -> R.Action(JournalState):
  do R.Action<JournalState>:
    rows : R.Rows <- R.query(
      "SELECT name FROM pragma_table_info('_bend_migrations')",
      "SELECT a.attname::text FROM pg_catalog.pg_attribute a WHERE a.attrelid = to_regclass('_bend_migrations') AND a.attnum > 0 AND NOT a.attisdropped",
      Nil{}, 1)
    return journal_state_of(rows)

# Fresh databases get NOT NULL DEFAULT CURRENT_TIMESTAMP; legacy v0.1.0 tables
# are upgraded in-place with a nullable applied_at column (SQLite rejects
# non-constant defaults in ALTER TABLE ADD COLUMN).
def ensure_journal(state: JournalState) -> R.Action(Unit):
  match state:
    case JournalMissing{}:
      R.command("CREATE TABLE IF NOT EXISTS _bend_migrations (version BIGINT NOT NULL PRIMARY KEY, name TEXT NOT NULL, source TEXT NOT NULL, applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)")
    case JournalLegacy{}:
      R.command("ALTER TABLE _bend_migrations ADD COLUMN applied_at TEXT")
    case JournalCurrent{}:
      R.Action.pure(Unit, Unit{})

def read_journal_rows(state: JournalState) -> R.Action(R.Rows):
  match state:
    case JournalMissing{}: R.Action.pure(R.Rows, Nil{})
    case JournalLegacy{}:
      +sql : String = "SELECT CAST(version AS TEXT), name, source, CAST(NULL AS TEXT) FROM _bend_migrations ORDER BY version"
      R.query(sql, sql, Nil{}, 4)
    case JournalCurrent{}:
      +sql : String = "SELECT CAST(version AS TEXT), name, source, CAST(applied_at AS TEXT) FROM _bend_migrations ORDER BY version"
      R.query(sql, sql, Nil{}, 4)

# Compare complete sources, including comments, so a changed migration cannot
# pass because of a checksum collision. Applied history must be a local prefix.
def pending(rows: R.Rows, xs: S.History) -> M.Checked(S.History):
  match rows xs:
    case Nil{} ms: Done{ms}
    case row <> rs Nil{}: Fail{"database has migrations missing from the local directory"}
    case [Some{v}, Some{+n}, Some{src}] <> rs S.Migration{version, +name, source, _} <> rest:
      do M.Checked<S.History>:
        M.require(String.eq(v, U32.show(version)) && String.eq(n, name) && String.eq(src, source), "migration history differs at " ++ name ++ " (database has " ++ n ++ ")")
        pending(rs, rest)
    case [Some{v}, Some{+n}, Some{src}, _] <> rs S.Migration{version, +name, source, _} <> rest:
      do M.Checked<S.History>:
        M.require(String.eq(v, U32.show(version)) && String.eq(n, name) && String.eq(src, source), "migration history differs at " ++ name ++ " (database has " ++ n ++ ")")
        pending(rs, rest)
    case _ _: Fail{"invalid row in _bend_migrations"}

def pending_statuses_go(xs: S.History, acc: Statuses) -> Statuses:
  match xs:
    case Nil{}: List.reverse(&2, StatusEntry, acc)
    case S.Migration{version, name, _, _} <> rest:
      pending_statuses_go(rest, StatusEntry{version, name, Pending{}} <> acc)

def classify_go(rows: R.Rows, xs: S.History, acc: Statuses) -> M.Checked(Statuses):
  match rows xs:
    case Nil{} ms: Done{pending_statuses_go(ms, acc)}
    case row <> rs Nil{}: Fail{"database has migrations missing from the local directory"}
    case [Some{v}, Some{+n}, Some{src}, applied_at] <> rs S.Migration{+version, +name, source, _} <> rest:
      do M.Checked<Statuses>:
        M.require(String.eq(v, U32.show(version)) && String.eq(n, name) && String.eq(src, source), "migration history differs at " ++ name ++ " (database has " ++ n ++ ")")
        classify_go(rs, rest, StatusEntry{version, name, Applied{applied_at}} <> acc)
    case [Some{v}, Some{+n}, Some{src}] <> rs S.Migration{+version, +name, source, _} <> rest:
      do M.Checked<Statuses>:
        M.require(String.eq(v, U32.show(version)) && String.eq(n, name) && String.eq(src, source), "migration history differs at " ++ name ++ " (database has " ++ n ++ ")")
        classify_go(rs, rest, StatusEntry{version, name, Applied{None{}}} <> acc)
    case _ _: Fail{"invalid row in _bend_migrations"}

def classify(rows: R.Rows, xs: S.History) -> M.Checked(Statuses):
  classify_go(rows, xs, Nil{})

def lock(db: R.Db) -> IO(R.Outcome<Unit>):
  match db:
    case R.SQLite{id}: IO.pure(R.Outcome<Unit>, R.Good{R.SQLite{id}, Unit{}})
    case R.Postgres{conn}:
      act = do R.Action<Unit>:
        _ : R.Rows <- R.query("", "SELECT pg_advisory_xact_lock(1650814564, 1936813164)", Nil{}, 1)
        return Unit{}
      act(R.Postgres{conn})

def apply_locked(xs: S.History) -> R.Action(U32):
  do R.Action<U32>:
    lock
    state : JournalState <- inspect_journal()
    ensure_journal(state)
    +sql : String = "SELECT CAST(version AS TEXT), name, source FROM _bend_migrations ORDER BY version"
    rows : R.Rows <- R.query(sql, sql, Nil{}, 3)
    todo : S.History <- R.Action.checked(S.History, pending(rows, xs))
    count : U32 <- apply_each(todo, 0)
    return count

# Begin outside the rollback handler: a failed BEGIN never gives us ownership
# of a transaction. BEGIN IMMEDIATE also serializes competing SQLite writers.
def transaction(xs: S.History) -> R.Action(U32):
  db => R.transact(U32, R.begin_migration, apply_locked(xs), db)

def apply(xs: S.History, db: R.Db) -> IO(R.Outcome<U32>):
  act = do R.Action<U32>:
    ordered : S.History <- R.Action.checked(S.History, S.ordered(xs))
    transaction(ordered)
  act(db)

def status(xs: S.History, db: R.Db) -> IO(R.Outcome<Statuses>):
  act = do R.Action<Statuses>:
    ordered : S.History <- R.Action.checked(S.History, S.ordered(xs))
    state : JournalState <- inspect_journal()
    rows : R.Rows <- read_journal_rows(state)
    R.Action.checked(Statuses, classify(rows, ordered))
  act(db)

def dry_run(xs: S.History, db: R.Db) -> IO(R.Outcome<S.History>):
  act = do R.Action<S.History>:
    ordered : S.History <- R.Action.checked(S.History, S.ordered(xs))
    state : JournalState <- inspect_journal()
    rows : R.Rows <- read_journal_rows(state)
    R.Action.checked(S.History, pending(rows, ordered))
  act(db)
