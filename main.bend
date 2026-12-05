import Base
import bend-kit-files@0.4.0.1/files.bend as Fs
import ./checker.bend as C
import ./generate.bend as G
import ./model.bend as M
import ./runtime.bend as R
import ./files.bend as F
import ./scripts.bend as S
import ./migrations.bend as Mig
import ./url.bend as Url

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
    +names : F.Strings <- F.migration_files(dir)
    F.checked(Unit, dir, M.require(Bool.not(List.is_empty(&2, String, names)), "no .sql migration files"))
    ms : S.History <- read_migrations(names, dir, Nil{})
    F.checked(S.History, dir, S.ordered(ms))

def parse_down_entry(+dname: String, parsed: M.Checked(S.DownMigration)) -> Mig.DownScript:
  match parsed:
    case Done{dm}: Mig.DownPresent{dm}
    case Fail{err}: Mig.DownInvalid{dname, err}

def down_entry_of(up_name: String, +dname: String, opt: Maybe<&2, String>) -> Mig.DownScript:
  match opt:
    case None{}: Mig.DownMissing{dname}
    case Some{src}: parse_down_entry(dname, S.parse_down(up_name, src))

def load_downs_go(ms: S.History, +dir: String, acc: Mig.DownMap) -> IO(Mig.DownMap):
  match ms:
    case Nil{}: IO.pure(Mig.DownMap, acc)
    case S.Migration{_, +name, _, _} <> rest:
      do IO<Mig.DownMap>:
        +dname : String = S.down_name(name)
        opt : Maybe<&2, String> <- F.read_optional(Fs.path.join(dir, dname))
        entry : Mig.DownScript = down_entry_of(name, dname, opt)
        load_downs_go(rest, dir, Map.set(&2, Mig.DownScript, acc, name, entry))

def load_downs(ms: S.History, dir: String) -> IO(Mig.DownMap):
  load_downs_go(ms, dir, Mig.empty_downs())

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
  MigrateDown{steps: U32}
  MigrateDownDryRun{steps: U32}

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

def print_down_names(xs: S.DownHistory) -> IO(Unit):
  match xs:
    case Nil{}: IO.pure(Unit, Unit{})
    case S.DownMigration{_, _, down_name, _} <> rest:
      do IO<Unit>:
        IO.print("  " ++ down_name)
        print_down_names(rest)

def print_down_dry_run(plan: S.DownHistory) -> IO(Unit):
  match plan:
    case Nil{}: IO.print("Dry run: 0 migrations to roll back.")
    case [S.DownMigration{_, _, down_name, _}]:
      do IO<Unit>:
        IO.print("Dry run: 1 migration to roll back:")
        IO.print("  " ++ down_name)
    case first <> rest:
      +xs : S.DownHistory = first <> rest
      do IO<Unit>:
        IO.print("Dry run: " ++ Nat.show(List.length(&2, S.DownMigration, xs)) ++ " migrations to roll back:")
        print_down_names(xs)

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

def rolled_back(r: R.Outcome<U32>) -> IO(Unit):
  match r:
    case R.Good{db, n}:
      do IO<Unit>:
        R.close(db)
        IO.print("Rolled back " ++ U32.show(n) ++ " migrations.")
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

def down_dry_ran(r: R.Outcome<S.DownHistory>) -> IO(Unit):
  match r:
    case R.Good{db, plan}:
      do IO<Unit>:
        R.close(db)
        print_down_dry_run(plan)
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

def run_migrate_mode(mode: MigrateMode, ms: S.History, downs: Mig.DownMap, db: R.Db) -> IO(Unit):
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
    case MigrateDown{steps}:
      do IO<Unit>:
        result : R.Outcome<U32> <- Mig.down(ms, downs, steps, db)
        rolled_back(result)
    case MigrateDownDryRun{steps}:
      do IO<Unit>:
        result : R.Outcome<S.DownHistory> <- Mig.down_dry_run(ms, downs, steps, db)
        down_dry_ran(result)

def with_db(mode: MigrateMode, r: Result<&1, &1, String, R.Db>, ms: S.History, downs: Mig.DownMap) -> IO(Unit):
  match r:
    case Fail{why}: IO.die(Unit, 1, why)
    case Done{db}: run_migrate_mode(mode, ms, downs, db)

def load_downs_for(mode: MigrateMode, ms: S.History, dir: String) -> IO(Mig.DownMap):
  match mode:
    case MigrateDown{_}: load_downs(ms, dir)
    case MigrateDownDryRun{_}: load_downs(ms, dir)
    case _: IO.pure(Mig.DownMap, Mig.empty_downs())

def migrate(+mode: MigrateMode, +dir: String, open_db: IO(Result<&1, &1, String, R.Db>)) -> IO(Unit):
  do IO<Unit>:
    +ordered : S.History <- load_migrations(dir)
    downs : Mig.DownMap <- load_downs_for(mode, ordered, dir)
    r : Result<&1, &1, String, R.Db> <- open_db
    with_db(mode, r, ordered, downs)

def sqlite_missing_parent(path: String, parent_stat: Result<&1, &1, U32 & String, Fs.Info>, mode: MigrateMode, ordered: S.History) -> IO(Unit):
  match parent_stat:
    case Done{Fs.Info{Fs.Directory{}, _, _}}:
      match mode:
        case MigrateStatus{}: print_statuses(Mig.pending_statuses_go(ordered, Nil{}))
        case MigrateDryRun{}: print_dry_run(ordered)
        case MigrateDownDryRun{_}: print_down_dry_run(Nil{})
        case MigrateDown{_}: IO.print("Rolled back 0 migrations.")
        case MigrateApply{}: IO.die(Unit, 1, path ++ ": unexpected mode")
    case Done{_}: IO.die(Unit, 1, path ++ ": parent is not a directory")
    case Fail{(_, msg)}: IO.die(Unit, 1, path ++ ": " ++ msg)

def sqlite_readonly_stat(+path: String, st: Result<&1, &1, U32 & String, Fs.Info>, mode: MigrateMode, ordered: S.History, downs: Mig.DownMap) -> IO(Unit):
  match st:
    case Done{_}:
      do IO<Unit>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite(path)
        with_db(mode, r, ordered, downs)
    case Fail{(2, _)}:
      do IO<Unit>:
        parent_stat : Result<&1, &1, U32 & String, Fs.Info> <- Fs.stat(F.output_parent(String.reverse(path)))
        sqlite_missing_parent(path, parent_stat, mode, ordered)
    case Fail{(_, msg)}: IO.die(Unit, 1, path ++ ": " ++ msg)

def sqlite_readonly(special: Bool, +path: String, mode: MigrateMode, ordered: S.History, downs: Mig.DownMap) -> IO(Unit):
  match special:
    case True{}:
      do IO<Unit>:
        r : Result<&1, &1, String, R.Db> <- R.open_sqlite(path)
        with_db(mode, r, ordered, downs)
    case False{}:
      do IO<Unit>:
        st : Result<&1, &1, U32 & String, Fs.Info> <- Fs.stat(path)
        sqlite_readonly_stat(path, st, mode, ordered, downs)

def migrate_sqlite(mode: MigrateMode, +path: String, +dir: String) -> IO(Unit):
  match mode:
    case MigrateApply{}: migrate(MigrateApply{}, dir, R.open_sqlite(path))
    case MigrateDryRun{}:
      do IO<Unit>:
        ordered : S.History <- load_migrations(dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateDryRun{}, ordered, Mig.empty_downs())
    case MigrateStatus{}:
      do IO<Unit>:
        ordered : S.History <- load_migrations(dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateStatus{}, ordered, Mig.empty_downs())
    case MigrateDown{steps}:
      do IO<Unit>:
        +ordered : S.History <- load_migrations(dir)
        downs : Mig.DownMap <- load_downs(ordered, dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateDown{steps}, ordered, downs)
    case MigrateDownDryRun{steps}:
      do IO<Unit>:
        +ordered : S.History <- load_migrations(dir)
        downs : Mig.DownMap <- load_downs(ordered, dir)
        sqlite_readonly(String.eq(path, ":memory:") || String.is_empty(path), path, MigrateDownDryRun{steps}, ordered, downs)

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

def pg_open_env() -> IO(Result<&1, &1, String, R.Db>):
  do IO<Result<&1, &1, String, R.Db>>:
    +host : String <- env("PGHOST", "localhost")
    +user : String <- env("PGUSER", "postgres")
    database : String <- env("PGDATABASE", user)
    password : String <- env("PGPASSWORD", "")
    number : String <- env("PGPORT", "5432")
    port : U32 <- F.checked(U32, "PGPORT", tcp_port(U32.read(number)))
    default_ssl : String = Bool.pick(String, String.starts_with(host, "/"), "disable", "verify-full")
    mode : String <- env("PGSSLMODE", default_ssl)
    tls : Bool <- F.checked(Bool, "PGSSLMODE", ssl_mode(mode))
    timeout_ms : U32 <- pg_timeout()
    R.open_postgres_config(R.PgConfig{host, port, tls, user, password, database, timeout_ms})

def pg_open_from_url(r: Result<&1, &1, U32 & String, String>) -> IO(Result<&1, &1, String, R.Db>):
  match r:
    case Done{SCon{c, rest}}:
      do IO<Result<&1, &1, String, R.Db>>:
        parsed : Url.PgUrl <- F.checked(Url.PgUrl, "DATABASE_URL", Url.parse(SCon{c, rest}))
        R.open_postgres_config(R.pg_config_of_url(parsed))
    case _: pg_open_env()

def pg_open() -> IO(Result<&1, &1, String, R.Db>):
  do IO<Result<&1, &1, String, R.Db>>:
    db_url : Result<&1, &1, U32 & String, String> <- IO.get_env("DATABASE_URL")
    pg_open_from_url(db_url)

def version() -> String:
  "typed-sql 1.0.0"

def usage_cmds() -> String:
  "typed-sql check SCHEMA_OR_MIGRATIONS QUERY_DIR\n"
    ++ "typed-sql generate [--check] [--package PACKAGE] SCHEMA_OR_MIGRATIONS QUERY_DIR OUTPUT.bend [LIB_DIR]\n"
    ++ "typed-sql migrate [--dry-run] sqlite DATABASE MIGRATION_DIR\n"
    ++ "typed-sql migrate [--dry-run] postgres MIGRATION_DIR\n"
    ++ "typed-sql migrate status sqlite DATABASE MIGRATION_DIR\n"
    ++ "typed-sql migrate status postgres MIGRATION_DIR\n"
    ++ "typed-sql migrate down [--dry-run] sqlite DATABASE MIGRATION_DIR [--steps N]\n"
    ++ "typed-sql migrate down [--dry-run] postgres MIGRATION_DIR [--steps N]\n"
    ++ "typed-sql --help | -h | help\n"
    ++ "typed-sql --version | -V\n\n"

def usage_notes() -> String:
  "generate --check verifies that OUTPUT.bend is current without changing it.\n"
    ++ "generate --package emits BendHub imports (<name>@<a>.<b>.<c>.<d> or 0x<hex>) instead of local LIB_DIR.\n"
    ++ "migrate --dry-run validates history and lists pending migrations without modifying the database.\n"
    ++ "migrate status validates history and prints applied/pending status without modifying the database.\n"
    ++ "migrate down rolls back applied migrations using paired *.down.sql files (default --steps 1).\n"
    ++ "migrate postgres reads DATABASE_URL (postgres:// or postgresql://, including ?host=/path Unix sockets)\n"
    ++ "or falls back to PGHOST, PGPORT, PGUSER, PGDATABASE, PGPASSWORD, PGSSLMODE,\n"
    ++ "and PGCONNECT_TIMEOUT (seconds) or TYPED_SQL_PG_TIMEOUT_MS (milliseconds, default 10000)."

def usage() -> String:
  usage_cmds() ++ usage_notes()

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

def parse_steps_val(parsed: Maybe<&2, U32>) -> M.Checked(U32):
  match parsed:
    case Some{0}: Fail{"expected a positive integer (>= 1)"}
    case Some{n}: Done{n}
    case None{}: Fail{"expected a positive integer (>= 1)"}

def down_mode_of(dry: Bool, steps: U32) -> MigrateMode:
  match dry:
    case False{}: MigrateDown{steps}
    case True{}: MigrateDownDryRun{steps}

def down_opt_kind(+arg: String) -> U32:
  Bool.pick(U32, String.eq(arg, "--dry-run"), 1,
    Bool.pick(U32, String.eq(arg, "--steps"), 2, 0))

def down_tail_step(kind: U32, rest: List<String>, dry: Bool, steps: Maybe<&2, U32>) -> IO(Bool & (Maybe<&2, U32> & List<String>)):
  match kind rest dry steps:
    case 1 _ False{} _: IO.pure(Bool & (Maybe<&2, U32> & List<String>), (True{}, (steps, rest)))
    case 2 raw <> tail _ None{}:
      do IO<Bool & (Maybe<&2, U32> & List<String>)>:
        n : U32 <- F.checked(U32, "--steps", parse_steps_val(U32.read(raw)))
        return (dry, (Some{n}, tail))
    case _ _ _ _: IO.die(Bool & (Maybe<&2, U32> & List<String>), 2, usage)

def down_tail_finish(pair: Bool & (Maybe<&2, U32> & List<String>), run_mode: MigrateMode -> IO(Unit)) -> IO(Unit):
  (dry, (steps, rest)) = pair
  match rest:
    case Nil{}: run_mode(down_mode_of(dry, Maybe.default(&2, U32, steps, 1)))
    case _: IO.die(Unit, 2, usage)

def down_tail_second(pair: Bool & (Maybe<&2, U32> & List<String>), run_mode: MigrateMode -> IO(Unit)) -> IO(Unit):
  (dry, (steps, rest)) = pair
  match rest:
    case Nil{}: run_mode(down_mode_of(dry, Maybe.default(&2, U32, steps, 1)))
    case flag <> tail:
      do IO<Unit>:
        next : Bool & (Maybe<&2, U32> & List<String>) <- down_tail_step(down_opt_kind(flag), tail, dry, steps)
        down_tail_finish(next, run_mode)

def down_tail_opts(args: List<String>, dry: Bool, steps: Maybe<&2, U32>, run_mode: MigrateMode -> IO(Unit)) -> IO(Unit):
  match args:
    case Nil{}: run_mode(down_mode_of(dry, Maybe.default(&2, U32, steps, 1)))
    case flag <> tail:
      do IO<Unit>:
        next : Bool & (Maybe<&2, U32> & List<String>) <- down_tail_step(down_opt_kind(flag), tail, dry, steps)
        down_tail_second(next, run_mode)

def down_sqlite_args(dry: Bool, args: List<String>) -> IO(Unit):
  match args:
    case path <> dir <> rest: down_tail_opts(rest, dry, None{}, m => migrate_sqlite(m, path, dir))
    case _: IO.die(Unit, 2, usage)

def down_postgres_args(dry: Bool, args: List<String>) -> IO(Unit):
  match args:
    case dir <> rest: down_tail_opts(rest, dry, None{}, m => migrate(m, dir, pg_open))
    case _: IO.die(Unit, 2, usage)

def down_kind(+arg: String) -> U32:
  Bool.pick(U32, String.eq(arg, "sqlite"), 1,
    Bool.pick(U32, String.eq(arg, "postgres"), 2,
      Bool.pick(U32, String.eq(arg, "--dry-run"), 3, 0)))

def down_backend_dispatch(kind: U32, dry: Bool, rest: List<String>) -> IO(Unit):
  match kind:
    case 1: down_sqlite_args(dry, rest)
    case 2: down_postgres_args(dry, rest)
    case _: IO.die(Unit, 2, usage)

def down_dispatch(kind: U32, dry: Bool, rest: List<String>) -> IO(Unit):
  match kind dry:
    case 1 _: down_sqlite_args(dry, rest)
    case 2 _: down_postgres_args(dry, rest)
    case 3 False{}:
      match rest:
        case first <> tail: down_backend_dispatch(down_kind(first), True{}, tail)
        case Nil{}: IO.die(Unit, 2, usage)
    case _ _: IO.die(Unit, 2, usage)

def migrate_down_args(dry: Bool, args: List<String>) -> IO(Unit):
  match args:
    case first <> rest: down_dispatch(down_kind(first), dry, rest)
    case Nil{}: IO.die(Unit, 2, usage)

def migrate_kind(arg: String) -> U32:
  match arg:
    case "sqlite": 1
    case "postgres": 2
    case "--dry-run": 3
    case "status": 4
    case "down": 5
    case _: 0

def migrate_backend(mode: MigrateMode, args: List<String>) -> IO(Unit):
  match args:
    case "sqlite" <> rest: sqlite_args(mode, rest)
    case "postgres" <> rest: postgres_args(mode, rest)
    case _: IO.die(Unit, 2, usage)

def migrate_dry_kind(+arg: String) -> U32:
  Bool.pick(U32, String.eq(arg, "sqlite"), 1,
    Bool.pick(U32, String.eq(arg, "postgres"), 2,
      Bool.pick(U32, String.eq(arg, "down"), 3, 0)))

def migrate_dry_dispatch(kind: U32, rest: List<String>) -> IO(Unit):
  match kind:
    case 1: sqlite_args(MigrateDryRun{}, rest)
    case 2: postgres_args(MigrateDryRun{}, rest)
    case 3: migrate_down_args(True{}, rest)
    case _: IO.die(Unit, 2, usage)

def migrate_dry_args(args: List<String>) -> IO(Unit):
  match args:
    case first <> rest: migrate_dry_dispatch(migrate_dry_kind(first), rest)
    case Nil{}: IO.die(Unit, 2, usage)

def migrate_dispatch(kind: U32, rest: List<String>) -> IO(Unit):
  match kind:
    case 1: sqlite_args(MigrateApply{}, rest)
    case 2: postgres_args(MigrateApply{}, rest)
    case 3: migrate_dry_args(rest)
    case 4: migrate_backend(MigrateStatus{}, rest)
    case 5: migrate_down_args(False{}, rest)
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
