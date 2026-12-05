# Deterministic seeded fuzz and property suite (pure; passes --check-only).
import Base
import ../model.bend as M
import ../lexer.bend as L
import ../schema.bend as Sch
import ../checker.bend as C
import ../generate.bend as G
import ../scripts.bend as S
import ../rows.bend as RowData
import ../decode.bend as D
import ../url.bend as Url

def bool_eq(a: Bool, b: Bool) -> Bool:
  match a b:
    case True{} True{}: True{}
    case False{} False{}: True{}
    case _ _: False{}

def assert(ok: Bool, msg: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, msg)

def rng_next(seed: U32) -> U32:
  (((seed * 1664525 : U32) + 1013904223 : U32) : U32)

def rng_mod(seed: U32, mod: U32) -> U32:
  (((seed / 256 : U32) % mod : U32) : U32)

def is_done(-A: Data, r: M.Checked(A)) -> Bool:
  match r:
    case Done{_}: True{}
    case Fail{_}: False{}

def is_fail(-A: Data, r: M.Checked(A)) -> Bool:
  match r:
    case Done{_}: False{}
    case Fail{_}: True{}

def decided(-A: Data, r: M.Checked(A)) -> Bool:
  match r:
    case Done{_}: True{}
    case Fail{_}: True{}

def nth_str(xs: List<&2, String>, idx: Nat, fallback: String) -> String:
  match xs idx:
    case x <> _ 0n: x
    case _ <> rest 1n+k: nth_str(rest, k, fallback)
    case Nil{} _: fallback

# ---- 1. SQL Lexer fuzzing

def lex_chunk(+k: U32) -> String:
  nth_str([
    "SELECT ", "FROM ", "WHERE ", "JOIN ", "LEFT ", "GROUP BY ", "HAVING ",
    "ON CONFLICT ", "UNION ALL ", "WITH ", "EXISTS ", "RETURNING ",
    "id", "col_1", "'abc'", "'it''s'", "''", "42", "-9223372036854775808",
    "3.14e-2", "X'00ff'", ":p1", ":foo", "(", ")", ",", ";", ".", "=", "<=", ">=", "<>", "!=",
    "||", "+", "-", "*", "/", "-- c\n", "/* ok */", "/* bad", "'unterm", "'a\\b'",
    "/* /* nest */ */", "\"ident\"", "$1", "?", "@x", "   \t\r\n"
  ], U32.to_nat((k % 48 : U32)), " ")

def build_lex_input(len: Nat, +seed: U32, acc: String) -> U32 & String:
  match len:
    case 0n: (seed, acc)
    case 1n+rest:
      +s1 : U32 = rng_next(seed)
      build_lex_input(rest, s1, acc ++ lex_chunk(rng_mod(s1, 48)))

def fuzz_lex_go(n: Nat, +seed: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 : U32 = rng_next(seed)
      len : Nat = U32.to_nat(((rng_mod(s1, 10) + 1 : U32)))
      sample = Pair.snd(U32, String, build_lex_input(len, s1, ""))
      decided(L.Tokens, L.tokenize(sample)) && fuzz_lex_go(rest, rng_next(s1))

def lex_adversarial_ok() -> Bool:
  is_fail(L.Tokens, L.tokenize("SELECT 'unterminated"))
    && is_fail(L.Tokens, L.tokenize("SELECT 'a\\b'"))
    && is_fail(L.Tokens, L.tokenize("SELECT /* unclosed"))
    && is_fail(L.Tokens, L.tokenize("SELECT /* /* nested */ */ 1"))
    && is_fail(L.Tokens, L.tokenize("SELECT 1 -- cr\r"))
    && is_fail(L.Tokens, L.tokenize("SELECT " ++ SCon{Chr{0}, "1"}))
    && is_done(L.Tokens, L.tokenize("SELECT 'it''s; -- not comment' /* ok */ FROM t"))

# ---- 2. Schema parser & ALTER TABLE migration replay fuzzing

def type_decl(k: U32) -> String:
  nth_str([
    "BIGINT", "INTEGER", "TEXT", "BOOLEAN", "DOUBLE PRECISION",
    "BLOB", "DATE", "TIMESTAMP", "TIMESTAMPTZ", "NUMERIC(10, 2)", "JSONB"
  ], U32.to_nat((k % 11 : U32)), "TEXT")

def has_col_named(fields: M.Fields, +target: String) -> Bool:
  match fields:
    case Nil{}: False{}
    case M.Field{name, _, _} <> rest: String.eq(name, target) || has_col_named(rest, target)

def find_table(tables: M.Schema, +target: String) -> Maybe<&2, M.Table>:
  match tables:
    case Nil{}: None{}
    case M.Table{+name, fields, pks, uqs} <> rest:
      Bool.pick(Maybe<&2, M.Table>, String.eq(name, target), Some{M.Table{name, fields, pks, uqs}}, find_table(rest, target))

def evolved_table_ok(found: Maybe<&2, M.Table>, +kept: String, +added: String, +dropped: String) -> Bool:
  match found:
    case None{}: False{}
    case Some{M.Table{_, +fields, _, _}}:
      has_col_named(fields, "id")
        && has_col_named(fields, kept)
        && has_col_named(fields, added)
        && Bool.not(has_col_named(fields, dropped))

def evolved_schema_ok(res: M.Checked(M.Schema), +tbl: String, +kept: String, +added: String, +dropped: String) -> Bool:
  match res:
    case Fail{_}: False{}
    case Done{schema}: evolved_table_ok(find_table(schema, tbl), kept, added, dropped)

def check_evolved_pair(m1: M.Checked(S.Migration), m2: M.Checked(S.Migration), tbl: String, kept: String, added: String, dropped: String) -> Bool:
  match m1 m2:
    case Done{a} Done{b}:
      evolved_schema_ok(C.schema_from_migrations([a, b]), tbl, kept, added, dropped)
    case _ _: False{}

def fuzz_schema_one(+seed: U32, +idx: U32) -> Bool:
  +s1 = rng_next(seed)
  +s2 = rng_next(s1)
  +s3 = rng_next(s2)
  +t1 = type_decl(rng_mod(s1, 11))
  +t2 = type_decl(rng_mod(s2, 11))
  +t3 = type_decl(rng_mod(s3, 11))
  +old_tbl = "t_old_" ++ U32.show(idx)
  +new_tbl = "t_new_" ++ U32.show(idx)
  +c_old = "c_old_" ++ U32.show(idx)
  +c_ren = "c_ren_" ++ U32.show(idx)
  +c_drop = "c_drop_" ++ U32.show(idx)
  +c_add = "c_add_" ++ U32.show(idx)
  ddl1 = "CREATE TABLE " ++ old_tbl ++ " (id BIGINT PRIMARY KEY NOT NULL, "
    ++ c_old ++ " " ++ t1 ++ " NOT NULL, " ++ c_drop ++ " " ++ t2 ++ ");"
  ddl2 = "ALTER TABLE " ++ old_tbl ++ " RENAME COLUMN " ++ c_old ++ " TO " ++ c_ren ++ ";\n"
    ++ "ALTER TABLE " ++ old_tbl ++ " ADD COLUMN " ++ c_add ++ " " ++ t3 ++ ";\n"
    ++ "ALTER TABLE " ++ old_tbl ++ " DROP COLUMN " ++ c_drop ++ ";\n"
    ++ "ALTER TABLE " ++ old_tbl ++ " RENAME TO " ++ new_tbl ++ ";"
  check_evolved_pair(S.parse("001_init.sql", ddl1), S.parse("002_evolve.sql", ddl2), new_tbl, c_ren, c_add, c_drop)

def fuzz_schema_go(n: Nat, +seed: U32, +idx: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 = rng_next(seed)
      fuzz_schema_one(s1, idx) && fuzz_schema_go(rest, s1, (idx + 1 : U32))

def schema_adversarial_ok() -> Bool:
  is_fail(M.Schema, Sch.parse("CREATE TABLE dup (id BIGINT NOT NULL, id TEXT);"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT NOT NULL PRIMARY KEY); ALTER TABLE a DROP COLUMN missing;"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT NOT NULL PRIMARY KEY, x TEXT); ALTER TABLE a RENAME COLUMN x TO id;"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT NOT NULL PRIMARY KEY); CREATE TABLE b (a_id BIGINT REFERENCES a(id)); ALTER TABLE a DROP COLUMN id;"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT NOT NULL PRIMARY KEY); CREATE TABLE b (id BIGINT NOT NULL PRIMARY KEY); ALTER TABLE a RENAME TO b;"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT DEFAULT 'not-an-int');"))
    && is_fail(M.Schema, Sch.parse("CREATE TABLE a (id BIGINT REFERENCES missing(id));"))

# ---- 3. Query checker & codegen fuzzing

def fuzz_base_ddl() -> String:
  "CREATE TABLE users (id BIGINT PRIMARY KEY NOT NULL, email TEXT NOT NULL UNIQUE, score DOUBLE PRECISION NOT NULL, bio TEXT, active BOOLEAN NOT NULL, created DATE NOT NULL, payload BLOB, meta JSONB NOT NULL);\n"
    ++ "CREATE TABLE orders (id BIGINT PRIMARY KEY NOT NULL, user_id BIGINT NOT NULL REFERENCES users(id), amount NUMERIC(12, 2) NOT NULL, qty BIGINT NOT NULL, note TEXT, placed TIMESTAMP NOT NULL, updated TIMESTAMPTZ);\n"

def check_field_null(fields: M.Fields, idx: Nat, want: Bool) -> Bool:
  match fields idx:
    case M.Field{_, _, n} <> _ 0n: bool_eq(n, want)
    case _ <> rest 1n+k: check_field_null(rest, k, want)
    case Nil{} _: False{}

def query_emits_ok(r: M.Checked(M.Query)) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{q}:
      +out = G.emit([q], "./runtime.bend", "./decode.bend")
      String.starts_with(out, "# Generated by typed-sql.") && String.contains(out, "R.run_typed(")

def join_nullability_ok(r: M.Checked(M.Query), want_right_null: Bool) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{M.Query{_, _, _, _, +cols, _}}:
      check_field_null(cols, 0n, False{})
        && check_field_null(cols, 1n, want_right_null)
        && check_field_null(cols, 2n, True{})

def union_nullability_ok(r: M.Checked(M.Query), want_null: Bool) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{M.Query{_, _, _, _, cols, _}}:
      check_field_null(cols, 0n, want_null)

def fuzz_queries_with_schema(+schema: M.Schema) -> Bool:
  +q_inner = C.query(schema, "q_inner",
    "SELECT u.id, o.qty, o.note FROM users u INNER JOIN orders o ON o.user_id = u.id WHERE u.active = :act ORDER BY u.id ASC")
  +q_left = C.query(schema, "q_left",
    "SELECT u.id, o.qty, o.note FROM users u LEFT JOIN orders o ON o.user_id = u.id WHERE u.score >= :min_score ORDER BY u.id ASC LIMIT :lim OFFSET :off")
  q_agg = C.query(schema, "q_agg",
    "SELECT o.user_id, COUNT(*) AS cnt, COUNT(DISTINCT o.qty) AS dqty, SUM(o.qty) AS tot, AVG(o.qty) AS avg_qty, MIN(o.qty) AS lo, MAX(o.qty) AS hi FROM orders o GROUP BY o.user_id HAVING COUNT(*) >= :min_c ORDER BY o.user_id ASC")
  q_upsert = C.query(schema, "q_upsert",
    "INSERT INTO users (id, email, score, bio, active, created, payload, meta) VALUES (:id, :email, :score, :bio, :active, :created, :payload, :meta) ON CONFLICT (email) DO UPDATE SET score = excluded.score, bio = COALESCE(excluded.bio, users.bio) RETURNING id, email, score, bio")
  q_nothing = C.query(schema, "q_nothing",
    "INSERT INTO users (id, email, score, bio, active, created, payload, meta) VALUES (:id, :email, :score, NULL, :active, :created, NULL, :meta) ON CONFLICT DO NOTHING RETURNING id")
  q_union_nn = C.query(schema, "q_union_nn",
    "SELECT email FROM users UNION SELECT email FROM users ORDER BY email ASC LIMIT 5")
  q_union_null = C.query(schema, "q_union_null",
    "SELECT email AS label FROM users UNION ALL SELECT note AS label FROM orders ORDER BY label ASC")
  q_cte = C.query(schema, "q_cte",
    "WITH high_users (uid, uemail) AS (SELECT id, email FROM users WHERE score >= :s) SELECT h.uid, h.uemail, o.amount FROM high_users h LEFT JOIN orders o ON o.user_id = h.uid ORDER BY h.uid ASC")
  q_subq = C.query(schema, "q_subq",
    "SELECT u.id, (SELECT COUNT(*) FROM orders o WHERE o.user_id = u.id) AS order_cnt FROM users u WHERE u.id IN (SELECT user_id FROM orders WHERE qty >= :min_q) AND EXISTS (SELECT 1 FROM orders o2 WHERE o2.user_id = u.id) ORDER BY u.id ASC")
  q_subq_not = C.query(schema, "q_subq_not",
    "SELECT u.id FROM users u WHERE u.id NOT IN (SELECT user_id FROM orders) AND NOT EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.id)")
  # Adversarial invalid queries that MUST fail cleanly
  bad_ambig = C.query(schema, "bad1", "SELECT id FROM users INNER JOIN orders ON orders.user_id = users.id")
  bad_gb = C.query(schema, "bad2", "SELECT user_id, note, COUNT(*) FROM orders GROUP BY user_id")
  bad_union_cnt = C.query(schema, "bad3", "SELECT id, email FROM users UNION SELECT id FROM orders")
  bad_union_ty = C.query(schema, "bad4", "SELECT id FROM users UNION SELECT email FROM users")
  bad_conflict = C.query(schema, "bad5", "INSERT INTO users (id, email, score, active, created, meta) VALUES (:id, :e, :s, :a, :c, :m) ON CONFLICT (bio) DO NOTHING")
  bad_scalar = C.query(schema, "bad6", "SELECT (SELECT id, user_id FROM orders) AS pair FROM users")
  bad_cmp = C.query(schema, "bad7", "SELECT id FROM users WHERE email = 42")
  bad_having = C.query(schema, "bad8", "SELECT user_id FROM orders GROUP BY user_id HAVING note = 'x'")
  join_nullability_ok(q_inner, False{})
    && join_nullability_ok(q_left, True{})
    && query_emits_ok(q_inner)
    && query_emits_ok(q_left)
    && query_emits_ok(q_agg)
    && query_emits_ok(q_upsert)
    && query_emits_ok(q_nothing)
    && union_nullability_ok(q_union_nn, False{})
    && union_nullability_ok(q_union_null, True{})
    && query_emits_ok(q_cte)
    && query_emits_ok(q_subq)
    && query_emits_ok(q_subq_not)
    && is_fail(M.Query, bad_ambig)
    && is_fail(M.Query, bad_gb)
    && is_fail(M.Query, bad_union_cnt)
    && is_fail(M.Query, bad_union_ty)
    && is_fail(M.Query, bad_conflict)
    && is_fail(M.Query, bad_scalar)
    && is_fail(M.Query, bad_cmp)
    && is_fail(M.Query, bad_having)

def fuzz_corrupt_queries(n: Nat, +seed: U32, +schema: M.Schema) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 : U32 = rng_next(seed)
      len : Nat = U32.to_nat(((rng_mod(s1, 12) + 1 : U32)))
      pair = build_lex_input(len, s1, "")
      decided(M.Query, C.query(schema, "fuzz_q", Pair.snd(U32, String, pair)))
        && fuzz_corrupt_queries(rest, rng_next(s1), schema)

def query_fuzz_of(parsed: M.Checked(M.Schema)) -> Bool:
  match parsed:
    case Fail{_}: False{}
    case Done{+schema}:
      fuzz_queries_with_schema(schema) && fuzz_corrupt_queries(60n, 987654321, schema)

def query_fuzz_ok() -> Bool:
  query_fuzz_of(Sch.parse(fuzz_base_ddl()))

# ---- 4. DATABASE_URL parser fuzz & property tests

def url_matches(r: M.Checked(Url.PgUrl), host: String, port: U32, tls: Bool, user: String, pass: String, db: String, ms: U32, is_unix: Bool) -> Bool:
  match r:
    case Fail{_}: False{}
    case Done{Url.PgUrl{h, p, t, u, pw, d, m, ux}}:
      String.eq(h, host) && U32.is_eq(p, port) && bool_eq(t, tls)
        && String.eq(u, user) && String.eq(pw, pass) && String.eq(d, db)
        && U32.is_eq(m, ms) && bool_eq(ux, is_unix)

def unix_path_is(r: Maybe<&2, String>, want: Maybe<&2, String>) -> Bool:
  match r want:
    case None{} None{}: True{}
    case Some{a} Some{b}: String.eq(a, b)
    case _ _: False{}

def url_core_tests_ok() -> Bool:
  url_matches(Url.parse("postgres://"), "localhost", 5432, True{}, "postgres", "", "postgres", 10000, False{})
    && url_matches(Url.parse("postgresql://alice:s%40cr%3Aet@db.example.com:5433/app%20db?sslmode=verify-full&connect_timeout=15"),
      "db.example.com", 5433, True{}, "alice", "s@cr:et", "app db", 15000, False{})
    && url_matches(Url.parse("POSTGRES://bob:caf%C3%A9@[::1]:5434/mydb?sslmode=disable&connect_timeout=0"),
      "::1", 5434, False{}, "bob", "café", "mydb", 0, False{})
    && url_matches(Url.parse("postgres://alice@localhost/mydb?host=/var/run/postgresql&connect_timeout=7"),
      "/var/run/postgresql", 5432, False{}, "alice", "", "mydb", 7000, True{})
    && url_matches(Url.parse("postgres:///mydb?host=%2Ftmp%2Fpgsock&port=5439"),
      "/tmp/pgsock", 5439, False{}, "postgres", "", "mydb", 10000, True{})
    && url_matches(Url.parse("postgres://user:pass@%2Fvar%2Frun%2Fpostgresql:5432/db?sslmode=disable"),
      "/var/run/postgresql", 5432, False{}, "user", "pass", "db", 10000, True{})
    && url_matches(Url.parse("postgres://u1:p1@h1:5432/d1?user=u2&password=p2&dbname=d2&host=h2&port=5435&application_name=tsql"),
      "h2", 5435, True{}, "u2", "p2", "d2", 10000, False{})
    && unix_path_is(Url.unix_socket_path("localhost", 5432), None{})
    && unix_path_is(Url.unix_socket_path("/var/run/postgresql", 5432), Some{"/var/run/postgresql/.s.PGSQL.5432"})
    && unix_path_is(Url.unix_socket_path("/var/run/postgresql/", 5433), Some{"/var/run/postgresql/.s.PGSQL.5433"})
    && unix_path_is(Url.unix_socket_path("/tmp/.s.PGSQL.5432", 9999), Some{"/tmp/.s.PGSQL.5432"})
    && unix_path_is(Url.unix_socket_path("/tmp/custom.sock", 5432), Some{"/tmp/custom.sock"})

def url_adversarial_ok() -> Bool:
  is_fail(Url.PgUrl, Url.parse(""))
    && is_fail(Url.PgUrl, Url.parse("mysql://user:pass@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@localhost:0/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@localhost:65536/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@localhost:abc/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@[::1/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@[]/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@[::1]extra/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@::1:5432/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@localhost/a/b"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user:pass@localhost/db#frag"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user%00@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user%2@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user%GG@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user%FF@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user%C0%AF@localhost/db"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user@localhost/db?sslmode=require"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user@localhost/db?sslmode=verify-full&host=/var/run/postgresql"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user@localhost/db?connect_timeout=5000000"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user@localhost/db?unknown_param=1"))
    && is_fail(Url.PgUrl, Url.parse("postgres://user@localhost/db?flagonly"))

def url_fuzz_one(+seed: U32) -> Bool:
  +s1 = rng_next(seed)
  +s2 = rng_next(s1)
  +s3 = rng_next(s2)
  +s4 = rng_next(s3)
  +scheme = Bool.pick(String, U32.is_eq(rng_mod(s1, 2), 0), "postgres://", "postgresql://")
  +port = ((rng_mod(s2, 60000) + 1024 : U32))
  +secs = rng_mod(s3, 120)
  +tls = U32.is_eq(rng_mod(s4, 2), 0)
  +ssl = Bool.pick(String, tls, "verify-full", "disable")
  +use_v6 = U32.is_eq(rng_mod(s1, 3), 0)
  +host = Bool.pick(String, use_v6, "::1", "db" ++ U32.show(rng_mod(s2, 100)) ++ ".internal")
  +host_wire = Bool.pick(String, use_v6, "[::1]", host)
  +user = "usr_" ++ U32.show(rng_mod(s3, 999))
  +pass_raw = "p@:" ++ U32.show(rng_mod(s4, 999))
  +pass_wire = "p%40%3A" ++ U32.show(rng_mod(s4, 999))
  +db = "db_" ++ U32.show(rng_mod(s1, 999))
  url = scheme ++ user ++ ":" ++ pass_wire ++ "@" ++ host_wire ++ ":" ++ U32.show(port)
    ++ "/" ++ db ++ "?sslmode=" ++ ssl ++ "&connect_timeout=" ++ U32.show(secs)
  url_matches(Url.parse(url), host, port, tls, user, pass_raw, db, (secs * 1000 : U32), False{})

def url_fuzz_go(n: Nat, +seed: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 = rng_next(seed)
      url_fuzz_one(s1) && url_fuzz_go(rest, s1)

def url_junk_chunk(k: U32) -> String:
  nth_str(["postgres://", "http://", ":", "@", "/", "?", "&", "=", "%", "%20", "%ZZ", "%00", "[", "]", "::1", "#", "host", "sslmode=disable", "5432"],
    U32.to_nat((k % 19 : U32)), "x")

def build_url_junk(len: Nat, +seed: U32, acc: String) -> U32 & String:
  match len:
    case 0n: (seed, acc)
    case 1n+rest:
      +s1 = rng_next(seed)
      build_url_junk(rest, s1, acc ++ url_junk_chunk(rng_mod(s1, 19)))

def url_junk_go(n: Nat, +seed: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 = rng_next(seed)
      len = U32.to_nat(((rng_mod(s1, 10) + 1 : U32)))
      raw = Pair.snd(U32, String, build_url_junk(len, s1, ""))
      decided(Url.PgUrl, Url.parse(raw)) && url_junk_go(rest, rng_next(s1))

# ---- 5. Decode & Scripts property fuzzing

def int_rt_of(r: D.Checked(D.I64), s: String) -> Bool:
  match r:
    case Done{v}: String.eq(D.write_int(v), s)
    case Fail{_}: False{}

def int_rt(+s: String) -> Bool:
  int_rt_of(D.read_int(s), s)

def fuzz_int_go(n: Nat, +seed: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 = rng_next(seed)
      +s2 = rng_next(s1)
      neg = U32.is_eq(rng_mod(s1, 2), 0)
      +mag = U32.show(rng_mod(s2, 1000000000))
      text = Bool.pick(String, neg && Bool.not(String.eq(mag, "0")), "-" ++ mag, mag)
      int_rt(text) && fuzz_int_go(rest, s2)

def bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case x <> xs y <> ys: U32.is_eq(x, y) && bytes_eq(xs, ys)
    case _ _: False{}

def gen_bytes(len: Nat, +seed: U32, acc: List<&2, U32>) -> U32 & List<&2, U32>:
  match len:
    case 0n: (seed, acc)
    case 1n+rest:
      +s1 = rng_next(seed)
      gen_bytes(rest, s1, rng_mod(s1, 256) <> acc)

def blob_rt_of(r: D.Checked(D.Blob), bs: List<&2, U32>) -> Bool:
  match r:
    case Done{RowData.Blob{out}}: bytes_eq(bs, out)
    case Fail{_}: False{}

def blob_rt_check(+bs: List<&2, U32>) -> Bool:
  blob_rt_of(D.read_blob(D.write_blob(RowData.Blob{bs})), bs)

def fuzz_blob_go(n: Nat, +seed: U32) -> Bool:
  match n:
    case 0n: True{}
    case 1n+rest:
      +s1 = rng_next(seed)
      len = U32.to_nat(rng_mod(s1, 24))
      bs = Pair.snd(U32, List<&2, U32>, gen_bytes(len, s1, Nil{}))
      blob_rt_check(bs) && fuzz_blob_go(rest, rng_next(s1))

def real_idemp_2(r2: D.Checked(D.F64), s1: String) -> Bool:
  match r2:
    case Done{v2}: String.eq(D.write_real(v2), s1)
    case Fail{_}: False{}

def real_idemp_1(r1: D.Checked(D.F64)) -> Bool:
  match r1:
    case Fail{_}: False{}
    case Done{v1}:
      +s1 = D.write_real(v1)
      real_idemp_2(D.read_real(s1), s1)

def real_idemp(raw: String) -> Bool:
  real_idemp_1(D.read_real(raw))

def decode_adversarial_ok() -> Bool:
  real_idemp("0") && real_idemp("-0.5") && real_idemp("12345.6789") && real_idemp("1e-20")
    && real_idemp("Inf") && real_idemp("-Inf") && real_idemp("NaN")
    && is_fail(D.I64, D.read_int("9223372036854775808"))
    && is_fail(D.I64, D.read_int("-9223372036854775809"))
    && is_fail(D.Blob, D.read_blob("\\x0"))
    && is_fail(D.Blob, D.read_blob("\\xzz"))
    && is_fail(D.Blob, D.read_blob("00ff"))
    && is_done(D.Date, D.read_date("2024-02-29"))
    && is_fail(D.Date, D.read_date("2025-02-29"))
    && is_fail(D.Date, D.read_date("2026-13-01"))
    && is_fail(D.Date, D.read_date("2026-04-31"))
    && is_done(D.Timestamp, D.read_timestamp("2026-05-10 23:59:59.123456"))
    && is_fail(D.Timestamp, D.read_timestamp("2026-05-10 24:00:00"))
    && is_done(D.Timestamptz, D.read_timestamptz("2026-05-10T14:30:05+02:00"))
    && is_fail(D.Timestamptz, D.read_timestamptz("2026-05-10 14:30:05"))
    && is_done(D.Decimal, D.read_decimal("-12345678901234567890.0050"))
    && is_fail(D.Decimal, D.read_decimal("12.3.4"))
    && is_done(D.Json, D.read_json("{\"a\":[1,true,false,null,\"hi\\n\"]}"))
    && is_fail(D.Json, D.read_json("{\"a\":1,}"))
    && is_fail(D.Json, D.read_json("{\"a\":1} trailing"))

def scripts_down_ok() -> Bool:
  String.eq(S.down_name("001_init.sql"), "001_init.down.sql")
    && S.is_down_file("001_init.down.sql")
    && Bool.not(S.is_down_file("001_init.sql"))
    && is_done(S.DownMigration, S.parse_down("001_init.sql", "DROP TABLE books;"))
    && is_fail(S.DownMigration, S.parse_down("001_init.sql", "/* empty */"))
    && is_fail(S.DownMigration, S.parse_down("001_init.sql", "DROP TABLE books; COMMIT;"))
    && is_fail(S.DownMigration, S.parse_down("001_init.sql", "DELETE FROM books WHERE id = :id;"))

def main() -> IO(Unit):
  do IO<Unit>:
    assert(fuzz_lex_go(120n, 42), "lexer seeded fuzz failed")
    assert(lex_adversarial_ok(), "lexer adversarial checks failed")
    assert(fuzz_schema_go(30n, 1337, 1), "schema ALTER TABLE evolution fuzz failed")
    assert(schema_adversarial_ok(), "schema adversarial checks failed")
    assert(query_fuzz_ok(), "query checker & codegen fuzz failed")
    assert(url_core_tests_ok(), "DATABASE_URL core checks failed")
    assert(url_adversarial_ok(), "DATABASE_URL adversarial checks failed")
    assert(url_fuzz_go(60n, 20261205), "DATABASE_URL property roundtrip fuzz failed")
    assert(url_junk_go(80n, 777777), "DATABASE_URL junk fuzz failed")
    assert(fuzz_int_go(60n, 314159), "I64 decode roundtrip fuzz failed")
    assert(fuzz_blob_go(60n, 271828), "BLOB decode roundtrip fuzz failed")
    assert(decode_adversarial_ok(), "decode adversarial checks failed")
    assert(scripts_down_ok(), "down migration script checks failed")
    IO.print("fuzz and property tests passed")
