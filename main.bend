import Base
import bend-kit-files@0.4.0.1/files.bend as Fs
import ./checker.bend as C
import ./generate.bend as G
import ./model.bend as M
import ./runtime.bend as R
import ./files.bend as F
import ./scripts.bend as S
import ./migrations.bend as Mig

def Queries() -> Data:
  List<&2, M.Query>

def read_migrations(names: F.Strings, +dir: String, acc: S.History) -> IO(S.History):
  match names:
    case Nil{}: IO.pure(S.History, acc)
    case +name <> tail:
      do IO<S.History>:
        +path : String = Fs.path.join(dir, name)
        source : String <- F.read(path)
        m : S.Migration <- F.checked(S.Migration, path, S.parse(name, source))
        read_migrations(tail, dir, m <> acc)

def load_migrations(+dir: String) -> IO(S.History):
  do IO<S.History>:
    +names : F.Strings <- F.sql_files(dir)
    F.checked(Unit, dir, M.require(Bool.not(List.is_empty(&2, String, names)), "no .sql migration files"))
    ms : S.History <- read_migrations(names, dir, Nil{})
    F.checked(S.History, dir, S.ordered(ms))

def load_schema_kind(is_dir: Bool, +path: String) -> IO(M.Schema):
  match is_dir:
    case True{}:
      do IO<M.Schema>:
        history : S.History <- load_migrations(path)
        F.checked(M.Schema, path, C.schema_from_migrations(history))
    case False{}:
      do IO<M.Schema>:
        ddl : String <- F.read(path)
        F.checked(M.Schema, path, C.schema(ddl))

def load_schema(+path: String) -> IO(M.Schema):
  do IO<M.Schema>:
    dir : Bool <- F.is_directory(path)
    load_schema_kind(dir, path)

def read_queries(~A: Data, ~collect: A -> String -> C.Plan -> A,
  names: F.Strings, +dir: String, +tables: M.Schema, acc: A) -> IO(A):
  match names:
    case Nil{}: IO.pure(A, acc)
    case +filename <> rest:
      do IO<A>:
        +path : String = Fs.path.join(dir, filename)
        +name : String = F.stem(filename)
        sql : String <- F.read(path)
        plan : C.Plan <- F.checked(C.Plan, path, C.analyze(tables, name, sql))
        read_queries(~A, ~collect, rest, dir, tables, collect(acc, name, plan))

def load_queries(~A: Data, ~collect: A -> String -> C.Plan -> A,
  +schema: String, +dir: String, initial: A) -> IO(A):
  do IO<A>:
    tables : M.Schema <- load_schema(schema)
    +names : F.Strings <- F.sql_files(dir)
    F.checked(Unit, dir, M.require(Bool.not(List.is_empty(&2, String, names)), "no .sql query files"))
    read_queries(~A, ~collect, names, dir, tables, initial)

def count_query(n: U32, name: String, plan: C.Plan) -> U32:
  U32.inc(n)

def collect_query(acc: Queries, name: String, plan: C.Plan) -> Queries:
  C.checked(name, plan) <> acc

def check_cmd(schema: String, dir: String) -> IO(Unit):
  do IO<Unit>:
    count : U32 <- load_queries(~U32, ~count_query, schema, dir, 0)
    IO.print("Checked " ++ U32.show(count) ++ " queries.")

def generated(+out: String, contents: String, verify: Bool) -> IO(Unit):
  match verify:
    case True{}:
      do IO<Unit>:
        existing : String <- F.read(out)
        F.checked(Unit, out, M.require(String.eq(existing, contents), "generated module is out of date; regenerate it"))
        IO.print("Verified " ++ out)
    case False{}:
      do IO<Unit>:
        F.replace(out, contents)
        IO.print("Generated " ++ out)

type ImportTarget is Data:
  DefaultLib{}
  LocalLib{dir: String}
  PackageLib{pkg: String}

def generate_with_prefix(schema: String, dir: String, +out: String, resolve_prefix: IO(String), verify: Bool) -> IO(Unit):
  do IO<Unit>:
    reversed : Queries <- load_queries(~Queries, ~collect_query, schema, dir, Nil{})
    qs : Queries = List.reverse(&2, M.Query, reversed)
    +prefix : String <- resolve_prefix
    generated(out, G.emit(qs, prefix ++ "runtime.bend", prefix ++ "decode.bend"), verify)

def default_prefix(program: String, out: String) -> IO(String):
  do IO<String>:
    lib : String <- F.default_library(program)
    F.library_prefix(out, lib)

def generate_for_target(target: ImportTarget, program: String, schema: String, dir: String, +out: String, verify: Bool) -> IO(Unit):
  match target:
    case PackageLib{+pkg}:
      do IO<Unit>:
        prefix : String <- F.checked(String, pkg, F.package_prefix(pkg))
        generate_with_prefix(schema, dir, out, IO.pure(String, prefix), verify)
    case DefaultLib{}: generate_with_prefix(schema, dir, out, default_prefix(program, out), verify)
    case LocalLib{lib}: generate_with_prefix(schema, dir, out, F.library_prefix(out, lib), verify)

def generate_cmd(program: String, schema: String, dir: String, +out: String, target: ImportTarget, verify: Bool) -> IO(Unit):
  do IO<Unit>:
    F.checked(Unit, out, M.require(F.valid_output(out), "expected an importable .bend output filename"))
    generate_for_target(target, program, schema, dir, out, verify)

type MigrateMode is Data:
  MigrateApply{}
  MigrateDryRun{}
  MigrateStatus{}

def print_status_entry(entry: Mig.StatusEntry) -> IO(Unit):
  match entry:
    case Mig.StatusEntry{_, name, Mig.Applied{Some{ts}}}:
      IO.print(name ++ ": applied (" ++ ts ++ ")")
    case Mig.StatusEntry{_, name, Mig.Applied{None{}}}:
      IO.print(name ++ ": applied (unknown)")
    case Mig.StatusEntry{_, name, Mig.Pending{}}:
      IO.print(name ++ ": pending")

def print_statuses(entries: Mig.Statuses) -> IO(Unit):
  match entries:
    case Nil{}: IO.pure(Unit, Unit{})
    case entry <> rest:
      do IO<Unit>:
        print_status_entry(entry)
        print_statuses(rest)

def print_pending_names(xs: S.History) -> IO(Unit):
  match xs:
    case Nil{}: IO.pure(Unit, Unit{})
    case S.Migration{_, name, _, _} <> rest:
      do IO<Unit>:
        IO.print("  " ++ name)
        print_pending_names(rest)

def print_dry_run(todo: S.History) -> IO(Unit):
  match todo:
    case Nil{}: IO.print("Dry run: 0 pending migrations.")
    case [S.Migration{_, name, _, _}]:
      do IO<Unit>:
        IO.print("Dry run: 1 pending migration:")
        IO.print("  " ++ name)
    case first <> rest:
      +xs : S.History = first <> rest
      do IO<Unit>:
        IO.print("Dry run: " ++ Nat.show(List.length(&2, S.Migration, xs)) ++ " pending migrations:")
        print_pending_names(xs)

def migrated(r: R.Outcome<U32>) -> IO(Unit):
  match r:
    case R.Good{db, n}:
      do IO<Unit>:
        R.close(db)
        IO.print("Applied " ++ U32.show(n) ++ " migrations.")
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def dry_ran(r: R.Outcome<S.History>) -> IO(Unit):
  match r:
    case R.Good{db, todo}:
      do IO<Unit>:
        R.close(db)
        print_dry_run(todo)
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def status_checked(r: R.Outcome<Mig.Statuses>) -> IO(Unit):
  match r:
    case R.Good{db, entries}:
      do IO<Unit>:
        R.close(db)
        print_statuses(entries)
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def run_migrate_mode(mode: MigrateMode, ms: S.History, db: R.Db) -> IO(Unit):
  match mode:
    case MigrateApply{}:
      do IO<Unit>:
        result : R.Outcome<U32> <- Mig.apply(ms, db)
        migrated(result)
    case MigrateDryRun{}:
      do IO<Unit>:
        result : R.Outcome<S.History> <- Mig.dry_run(ms, db)
        dry_ran(result)
    case MigrateStatus{}:
      do IO<Unit>:
        result : R.Outcome<Mig.Statuses> <- Mig.status(ms, db)
        status_checked(result)

def with_db(mode: MigrateMode, r: Result<&1, &1, String, R.Db>, ms: S.History) -> IO(Unit):
  match r:
    case Fail{why}: IO.die(Unit, 1, why)
    case Done{db}: run_migrate_mode(mode, ms, db)

def migrate(mode: MigrateMode, +dir: String, open_db: IO(Result<&1, &1, String, R.Db>)) -> IO(Unit):
  do IO<Unit>:
    ordered : S.History <- load_migrations(dir)
    r : Result<&1, &1, String, R.Db> <- open_db
    with_db(mode, r, ordered)

def sqlite_missing_parent(path: String, parent_stat: Result<&1, &1, U32 & String, Fs.Info>, mode: MigrateMode, ordered: S.History) -> IO(Unit):
  match parent_stat:
    case Done{Fs.Info{Fs.Directory{}, _, _}}:
      match mode:
        case MigrateStatus{}: print_statuses(Mig.pending_statuses_go(ordered, Nil{}))
        case MigrateDryRun{}: print_dry_run(ordered)
        case MigrateApply{}: IO.die(Unit, 1, path ++ ": unexpected mode")
    case Done{_}: IO.die(Unit, 1, path ++ ": parent is not a directory")
    case Fail{(_, msg)}: IO.die(Unit, 1, path ++ ": " ++ msg)

def sqlite_readonly_stat(+path: String, st: Result<&1, &1, U32 & String, Fs.Info>, mode: MigrateMode, ordered: S.History) -> IO(Unit):
  match st:
    case Done{_}:
      do IO<Unit>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite(path)
        with_db(mode, r, ordered)
    case Fail{(2, _)}:
      do IO<Unit>:
        parent_stat : Result<&1, &1, U32 & String, Fs.Info> <- Fs.stat(F.output_parent(String.reverse(path)))
        sqlite_missing_parent(path, parent_stat, mode, ordered)
    case Fail{(_, msg)}: IO.die(Unit, 1, path ++ ": " ++ msg)

def sqlite_readonly(special: Bool, +path: String, mode: MigrateMode, ordered: S.History) -> IO(Unit):
  match special:
    case True{}:
      do IO<Unit>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite(path)
        with_db(mode, r, ordered)
    case False{}:
      do IO<Unit>:
        st : Result<&1, &1, U32 & String, Fs.Info> <- Fs.stat(path)
        sqlite_readonly_stat(path, st, mode, ordered)

def migrate_sqlite(mode: MigrateMode, +path: String, +dir: String) -> IO(Unit):
  match mode:
    case MigrateApply{}: migrate(MigrateApply{}, dir, R.open_sqlite(path))
    case MigrateDryRun{}:
      do IO<Unit>:
        ordered : S.History <- load_migrations(dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateDryRun{}, ordered)
    case MigrateStatus{}:
      do IO<Unit>:
        ordered : S.History <- load_migrations(dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateStatus{}, ordered)

def env_value(r: Result<&1, &1, U32 & String, String>, fallback: String) -> String:
  match r:
    case Done{s}: s
    case Fail{_}: fallback

def env(key: String, fallback: String) -> IO(String):
  do IO<String>:
    r : Result<&1, &1, U32 & String, String> <- IO.get_env(key)
    return env_value(r, fallback)

def ssl_mode(mode: String) -> M.Checked(Bool):
  match mode:
    case "verify-full": Done{True{}}
    case "disable": Done{False{}}
    case _: Fail{"expected verify-full or disable"}

def tcp_port_range(ok: Bool, n: U32) -> M.Checked(U32):
  match ok:
    case True{}: Done{n}
    case False{}: Fail{"expected a TCP port from 1 to 65535"}

def tcp_port(parsed: Maybe<&2, U32>) -> M.Checked(U32):
  match parsed:
    case Some{+n}: tcp_port_range(U32.is_gt(n, 0) && U32.is_le(n, 65535), n)
    case None{}: tcp_port_range(False{}, 0)

def pg_timeout_ms_value(parsed: Maybe<&2, U32>) -> M.Checked(U32):
  match parsed:
    case Some{ms}: Done{ms}
    case None{}: Fail{"expected a timeout in milliseconds (0 for none)"}

def pg_timeout_secs_range(ok: Bool, secs: U32) -> M.Checked(U32):
  match ok:
    case True{}: Done{(secs * 1000 : U32)}
    case False{}: Fail{"expected a timeout in seconds from 0 to 4294967"}

def pg_timeout_secs_value(parsed: Maybe<&2, U32>) -> M.Checked(U32):
  match parsed:
    case Some{+secs}: pg_timeout_secs_range(U32.is_le(secs, 4294967), secs)
    case None{}: pg_timeout_secs_range(False{}, 0)

def pg_connect_timeout(r: Result<&1, &1, U32 & String, String>) -> IO(U32):
  match r:
    case Done{s}: F.checked(U32, "PGCONNECT_TIMEOUT", pg_timeout_secs_value(U32.read(s)))
    case Fail{_}: IO.pure(U32, 10000)

def pg_timeout_env(r: Result<&1, &1, U32 & String, String>) -> IO(U32):
  match r:
    case Done{s}: F.checked(U32, "TYPED_SQL_PG_TIMEOUT_MS", pg_timeout_ms_value(U32.read(s)))
    case Fail{_}:
      do IO<U32>:
        secs : Result<&1, &1, U32 & String, String> <- IO.get_env("PGCONNECT_TIMEOUT")
        pg_connect_timeout(secs)

def pg_timeout() -> IO(U32):
  do IO<U32>:
    ms : Result<&1, &1, U32 & String, String> <- IO.get_env("TYPED_SQL_PG_TIMEOUT_MS")
    pg_timeout_env(ms)

def pg_open() -> IO(Result<&1, &1, String, R.Db>):
  do IO<Result<&1, &1, String, R.Db>>:
    host : String <- env("PGHOST", "localhost")
    +user : String <- env("PGUSER", "postgres")
    database : String <- env("PGDATABASE", user)
    password : String <- env("PGPASSWORD", "")
    number : String <- env("PGPORT", "5432")
    port : U32 <- F.checked(U32, "PGPORT", tcp_port(U32.read(number)))
    mode : String <- env("PGSSLMODE", "verify-full")
    tls : Bool <- F.checked(Bool, "PGSSLMODE", ssl_mode(mode))
    timeout_ms : U32 <- pg_timeout()
    R.open_postgres_config(R.PgConfig{host, port, tls, user, password, database, timeout_ms})

def version() -> String:
  "typed-sql 0.2.0"

def usage() -> String:
  "typed-sql check SCHEMA_OR_MIGRATIONS QUERY_DIR\n"
    ++ "typed-sql generate [--check] [--package PACKAGE] SCHEMA_OR_MIGRATIONS QUERY_DIR OUTPUT.bend [LIB_DIR]\n"
    ++ "typed-sql migrate [--dry-run] sqlite DATABASE MIGRATION_DIR\n"
    ++ "typed-sql migrate [--dry-run] postgres MIGRATION_DIR\n"
    ++ "typed-sql migrate status sqlite DATABASE MIGRATION_DIR\n"
    ++ "typed-sql migrate status postgres MIGRATION_DIR\n"
    ++ "typed-sql --help | -h | help\n"
    ++ "typed-sql --version | -V\n\n"
    ++ "generate --check verifies that OUTPUT.bend is current without changing it.\n"
    ++ "generate --package emits BendHub imports (<name>@<a>.<b>.<c>.<d> or 0x<hex>) instead of local LIB_DIR.\n"
    ++ "migrate --dry-run validates history and lists pending migrations without modifying the database.\n"
    ++ "migrate status validates history and prints applied/pending status without modifying the database.\n"
    ++ "migrate postgres reads PGHOST, PGPORT, PGUSER, PGDATABASE, PGPASSWORD, PGSSLMODE,\n"
    ++ "and PGCONNECT_TIMEOUT (seconds) or TYPED_SQL_PG_TIMEOUT_MS (milliseconds, default 10000)."

def help_args(args: List<String>) -> IO(Unit):
  match args:
    case Nil{}: IO.print(usage)
    case _: IO.die(Unit, 2, usage)

def version_args(args: List<String>) -> IO(Unit):
  match args:
    case Nil{}: IO.print(version)
    case _: IO.die(Unit, 2, usage)

def check_args(args: List<String>) -> IO(Unit):
  match args:
    case [schema, dir]: check_cmd(schema, dir)
    case _: IO.die(Unit, 2, usage)

def generate_package_args(pkg: String, program: String, args: List<String>, verify: Bool) -> IO(Unit):
  match args:
    case [schema, dir, out]: generate_cmd(program, schema, dir, out, PackageLib{pkg}, verify)
    case _: IO.die(Unit, 2, usage)

def generate_local_args(program: String, args: List<String>, verify: Bool) -> IO(Unit):
  match args:
    case [schema, dir, out]: generate_cmd(program, schema, dir, out, DefaultLib{}, verify)
    case [schema, dir, out, lib]: generate_cmd(program, schema, dir, out, LocalLib{lib}, verify)
    case _: IO.die(Unit, 2, usage)

def generate_args(pkg: Maybe<&2, String>, program: String, args: List<String>, verify: Bool) -> IO(Unit):
  match pkg:
    case Some{p}: generate_package_args(p, program, args, verify)
    case None{}: generate_local_args(program, args, verify)

def generate_options(args: List<String>, program: String, verify: Bool, pkg: Maybe<&2, String>) -> IO(Unit):
  match args:
    case "--check" <> rest:
      match verify:
        case False{}: generate_options(rest, program, True{}, pkg)
        case True{}: IO.die(Unit, 2, usage)
    case "--package" <> tail:
      match tail pkg:
        case value <> rest None{}: generate_options(rest, program, verify, Some{value})
        case _ _: IO.die(Unit, 2, usage)
    case rest: generate_args(pkg, program, rest, verify)

def sqlite_args(mode: MigrateMode, args: List<String>) -> IO(Unit):
  match args:
    case [path, dir]: migrate_sqlite(mode, path, dir)
    case _: IO.die(Unit, 2, usage)

def postgres_args(mode: MigrateMode, args: List<String>) -> IO(Unit):
  match args:
    case [dir]: migrate(mode, dir, pg_open)
    case _: IO.die(Unit, 2, usage)

def migrate_kind(arg: String) -> U32:
  match arg:
    case "sqlite": 1
    case "postgres": 2
    case "--dry-run": 3
    case "status": 4
    case _: 0

def migrate_backend(mode: MigrateMode, args: List<String>) -> IO(Unit):
  match args:
    case "sqlite" <> rest: sqlite_args(mode, rest)
    case "postgres" <> rest: postgres_args(mode, rest)
    case _: IO.die(Unit, 2, usage)

def migrate_dispatch(kind: U32, rest: List<String>) -> IO(Unit):
  match kind:
    case 1: sqlite_args(MigrateApply{}, rest)
    case 2: postgres_args(MigrateApply{}, rest)
    case 3: migrate_backend(MigrateDryRun{}, rest)
    case 4: migrate_backend(MigrateStatus{}, rest)
    case _: IO.die(Unit, 2, usage)

def migrate_args(args: List<String>) -> IO(Unit):
  match args:
    case first <> rest: migrate_dispatch(migrate_kind(first), rest)
    case Nil{}: IO.die(Unit, 2, usage)

# Classify the command before matching its arguments. Deep, overlapping
# string/list patterns otherwise expand the compiler's decision tree.
def command_kind(command: String) -> U32:
  match command:
    case "--help": 1
    case "-h": 1
    case "help": 1
    case "--version": 5
    case "-V": 5
    case "check": 2
    case "generate": 3
    case "migrate": 4
    case _: 0

def command_args(program: String, kind: U32, args: List<String>) -> IO(Unit):
  match kind:
    case 1: help_args(args)
    case 2: check_args(args)
    case 3: generate_options(args, program, False{}, None{})
    case 4: migrate_args(args)
    case 5: version_args(args)
    case _: IO.die(Unit, 2, usage)

def dispatch(args: List<String>) -> IO(Unit):
  match args:
    case program <> command <> rest: command_args(program, command_kind(command), rest)
    case _: IO.die(Unit, 2, usage)

def main() -> IO(Unit):
  do IO<Unit>:
    args : List<String> <- IO.args()
    dispatch(args)
