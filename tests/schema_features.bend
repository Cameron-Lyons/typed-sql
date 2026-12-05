import Base
import ../schema.bend as S
import ../model.bend as M
import ../lexer.bend as L
import ../scripts.bend as Scripts

def unwrap(-A: Data, r: M.Checked(A)) -> IO(A):
  match r:
    case Fail{msg}: IO.die(A, 1, msg)
    case Done{x}: IO.pure(A, x)

def ensure(ok: Bool, why: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, why)

def rejected(result: M.Checked(M.Schema), sql: String) -> IO(Unit):
  match result:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, "unexpected schema acceptance: " ++ sql)

def rejects(xs: L.Tokens) -> IO(Unit):
  match xs:
    case Nil{}: IO.pure(Unit, Unit{})
    case +sql <> t:
      do IO<Unit>:
        rejected(S.parse(sql), sql)
        rejects(t)

def nonnull(fields: M.Fields) -> IO(Unit):
  match fields:
    case [M.Field{"id", M.SqlInt{}, False{}}, M.Field{"active", M.SqlBool{}, False{}}, M.Field{"title", M.SqlText{}, False{}}, M.Field{"memo", M.SqlText{}, True{}}]:
      IO.pure(Unit, Unit{})
    case _: IO.die(Unit, 1, "default or primary key changed field types")

def fields_equal(a: M.Fields, b: M.Fields) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case M.Field{an, ak, az} <> at M.Field{bn, bk, bz} <> bt:
      String.eq(an, bn) && M.same_kind(ak, bk) && Bool.not(Bool.xor(az, bz)) && fields_equal(at, bt)
    case _ _: False{}

def all_new_types_ok(fields: M.Fields) -> IO(Unit):
  ensure(fields_equal(fields, [
    M.Field{"id", M.SqlInt{}, False{}},
    M.Field{"r1", M.SqlReal{}, False{}},
    M.Field{"r2", M.SqlReal{}, True{}},
    M.Field{"r3", M.SqlReal{}, False{}},
    M.Field{"b1", M.SqlBlob{}, False{}},
    M.Field{"b2", M.SqlBlob{}, True{}},
    M.Field{"d1", M.SqlDate{}, False{}},
    M.Field{"ts1", M.SqlTimestamp{}, False{}},
    M.Field{"ts2", M.SqlTimestamp{}, True{}},
    M.Field{"tz1", M.SqlTimestamptz{}, False{}},
    M.Field{"tz2", M.SqlTimestamptz{}, True{}},
    M.Field{"dec1", M.SqlDecimal{}, False{}},
    M.Field{"dec2", M.SqlDecimal{}, False{}},
    M.Field{"j1", M.SqlJson{}, False{}},
    M.Field{"j2", M.SqlJson{}, True{}}
  ]), "new SQL column types parsed incorrectly")

def evolved_table_ok(fields: M.Fields) -> IO(Unit):
  ensure(fields_equal(fields, [
    M.Field{"id", M.SqlInt{}, False{}},
    M.Field{"full_name", M.SqlText{}, False{}},
    M.Field{"score", M.SqlReal{}, False{}},
    M.Field{"meta", M.SqlJson{}, True{}}
  ]), "ALTER TABLE evolution produced wrong columns")

def main() -> IO(Unit):
  do IO<Unit>:
    +schema : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE books (id INTEGER DEFAULT 42, active BOOL NOT NULL DEFAULT TRUE, title TEXT NOT NULL DEFAULT ('don''t, split; this'), memo TEXT DEFAULT NULL, CONSTRAINT books_pk PRIMARY KEY (id), UNIQUE (title, active)); CREATE INDEX books_title ON books(title DESC, id ASC);"))
    fields : M.Fields <- unwrap(M.Fields, S.find_table(schema, "books"))
    nonnull(fields)
    defaults : L.Tokens <- unwrap(L.Tokens, S.default_columns(schema, "books"))
    ensure(String.eq(String.join(defaults, ","), "id,active,title,memo"), "default columns are missing or reordered")
    # All 10 SQL column types + typed DEFAULTs
    +typed_schema : M.Schema <- unwrap(M.Schema, S.parse(
      "CREATE TABLE all_types (" ++
      "id INTEGER PRIMARY KEY, " ++
      "r1 REAL NOT NULL DEFAULT 3.14, " ++
      "r2 DOUBLE DEFAULT -1e-5, " ++
      "r3 DOUBLE PRECISION NOT NULL DEFAULT 0.5, " ++
      "b1 BLOB NOT NULL DEFAULT X'deadbeef', " ++
      "b2 BYTEA DEFAULT NULL, " ++
      "d1 DATE NOT NULL DEFAULT '2026-05-10', " ++
      "ts1 TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP, " ++
      "ts2 TIMESTAMP WITHOUT TIME ZONE DEFAULT '2026-05-10 14:30:05', " ++
      "tz1 TIMESTAMPTZ NOT NULL DEFAULT '2026-05-10T14:30:05Z', " ++
      "tz2 TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP, " ++
      "dec1 NUMERIC(18, 4) NOT NULL DEFAULT '12345678901234.5678', " ++
      "dec2 DECIMAL(10) NOT NULL DEFAULT 42.5, " ++
      "j1 JSON NOT NULL DEFAULT '{\"ok\":true}', " ++
      "j2 JSONB DEFAULT NULL);"))
    new_fs : M.Fields <- unwrap(M.Fields, S.find_table(typed_schema, "all_types"))
    all_new_types_ok(new_fs)
    # ALTER TABLE ADD/DROP/RENAME COLUMN/RENAME TO with FK and key updates
    +evolved : M.Schema <- unwrap(M.Schema, S.parse(
      "CREATE TABLE orgs (org_id INTEGER PRIMARY KEY, code TEXT NOT NULL UNIQUE);" ++
      "CREATE TABLE members (id INTEGER PRIMARY KEY, name TEXT NOT NULL, legacy TEXT, org_ref INTEGER REFERENCES orgs(org_id));" ++
      "ALTER TABLE orgs RENAME COLUMN org_id TO id;" ++
      "ALTER TABLE orgs RENAME TO teams;" ++
      "ALTER TABLE members ADD COLUMN score DOUBLE PRECISION NOT NULL DEFAULT 0.0;" ++
      "ALTER TABLE members ADD meta JSON;" ++
      "ALTER TABLE members RENAME COLUMN name TO full_name;" ++
      "ALTER TABLE members DROP COLUMN legacy;" ++
      "ALTER TABLE members DROP org_ref;" ++
      "ALTER TABLE members RENAME TO users;"))
    evolved_fs : M.Fields <- unwrap(M.Fields, S.find_table(evolved, "users"))
    evolved_table_ok(evolved_fs)
    _ : M.Fields <- unwrap(M.Fields, S.find_table(evolved, "teams"))
    rejected(S.parse("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT); ALTER TABLE t DROP COLUMN a; ALTER TABLE t DROP COLUMN id;"), "drop last column")
    # Migrations-directory replay via S.parse_migrations (including seed DML and DROP TABLE/INDEX)
    m1 : Scripts.Migration <- unwrap(Scripts.Migration, Scripts.parse("001_init.sql",
      "CREATE TABLE accounts (id BIGINT PRIMARY KEY NOT NULL, handle TEXT NOT NULL UNIQUE, tmp_col TEXT); CREATE INDEX idx_tmp ON accounts(tmp_col);"))
    m2 : Scripts.Migration <- unwrap(Scripts.Migration, Scripts.parse("002_evolve.sql",
      "DROP INDEX idx_tmp; ALTER TABLE accounts DROP COLUMN tmp_col; ALTER TABLE accounts ADD COLUMN balance NUMERIC(18, 2) NOT NULL DEFAULT '0.00'; INSERT INTO accounts (id, handle) VALUES (1, 'alice');"))
    m3 : Scripts.Migration <- unwrap(Scripts.Migration, Scripts.parse("003_cleanup.sql",
      "CREATE TABLE scratch (id INTEGER PRIMARY KEY); DROP TABLE scratch; DROP TABLE IF EXISTS nonexistent; DROP INDEX IF EXISTS no_idx;"))
    +replayed : M.Schema <- unwrap(M.Schema, S.parse_migrations([m1, m2, m3]))
    acc_fs : M.Fields <- unwrap(M.Fields, S.find_table(replayed, "accounts"))
    ensure(Nat.is_eq(List.length(&2, M.Field, acc_fs), 3n), "migration replay column count")
    # Reject DROP TABLE on FK-referenced parent in migration replay
    bad_m1 : Scripts.Migration <- unwrap(Scripts.Migration, Scripts.parse("001_fk.sql",
      "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id));"))
    bad_m2 : Scripts.Migration <- unwrap(Scripts.Migration, Scripts.parse("002_drop_p.sql", "DROP TABLE p;"))
    rejected(S.parse_migrations([bad_m1, bad_m2]), "migration DROP TABLE referenced by FK")
    # Existing v0.2.0 schema feature checks
    refs : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE children (id INTEGER PRIMARY KEY, parent BIGINT REFERENCES parents(id) ON DELETE CASCADE ON UPDATE NO ACTION, code TEXT NOT NULL, tenant BIGINT NOT NULL, CONSTRAINT parent_code FOREIGN KEY (code, tenant) REFERENCES parents(code, tenant)); CREATE TABLE parents (id BIGINT NOT NULL PRIMARY KEY, tenant BIGINT NOT NULL, code TEXT NOT NULL, UNIQUE (tenant, code));"))
    indexed_asc : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE parent (code TEXT NOT NULL); CREATE UNIQUE INDEX IF NOT EXISTS parent_code ON parent (code ASC); CREATE TABLE child (code TEXT REFERENCES parent (code) ON DELETE SET NULL ON UPDATE RESTRICT);"))
    indexed_desc : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE parent (code TEXT NOT NULL); CREATE UNIQUE INDEX IF NOT EXISTS parent_code ON parent (code DESC); CREATE TABLE child (code TEXT REFERENCES parent (code) ON DELETE SET NULL ON UPDATE RESTRICT);"))
    indexed_default : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE parent (code TEXT NOT NULL); CREATE UNIQUE INDEX parent_code ON parent (code); CREATE TABLE child (code TEXT REFERENCES parent (code));"))
    indexed_pair : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE parent (a INTEGER NOT NULL, b TEXT NOT NULL); CREATE UNIQUE INDEX parent_ab ON parent (a ASC, b DESC); CREATE TABLE child (a INTEGER, b TEXT, FOREIGN KEY (a, b) REFERENCES parent (a, b));"))
    self : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE nodes (id INTEGER CONSTRAINT nodes_pk PRIMARY KEY, parent INTEGER CONSTRAINT nodes_parent REFERENCES nodes(id), label TEXT CONSTRAINT nodes_label UNIQUE);"))
    composite : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE pairs (a INTEGER NOT NULL, b BIGINT NOT NULL, PRIMARY KEY(a,b));"))
    signed : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE limits (lo BIGINT DEFAULT (-9223372036854775808), hi BIGINT DEFAULT +0009223372036854775807, zero INTEGER DEFAULT -0);"))
    narrow : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE narrow (lo INT DEFAULT -2147483648, hi INTEGER DEFAULT +0002147483647, absent INTEGER DEFAULT NULL);"))
    local_names : M.Schema <- unwrap(M.Schema, S.parse("CREATE TABLE one (id INTEGER CONSTRAINT required NOT NULL); CREATE TABLE two (id INTEGER CONSTRAINT required NOT NULL);"))
    rejects(["CREATE TABLE t (x TEXT DEFAULT 1)",
      "CREATE TABLE t (x BOOL DEFAULT 1)", "CREATE TABLE t (x INT DEFAULT TRUE)",
      "CREATE TABLE t (x INT DEFAULT '1')", "CREATE TABLE t (x BIGINT DEFAULT 9223372036854775808)",
      "CREATE TABLE t (x BIGINT DEFAULT -9223372036854775809)", "CREATE TABLE t (x TEXT NOT NULL DEFAULT NULL)",
      "CREATE TABLE t (x INT DEFAULT 2147483648)", "CREATE TABLE t (x INTEGER DEFAULT -2147483649)",
      "CREATE TABLE t (x INTEGER DEFAULT +0002147483648)",
      "CREATE TABLE t (x INTEGER DEFAULT NULL, PRIMARY KEY(x))",
      "CREATE TABLE t (x INTEGER DEFAULT 1 DEFAULT 2)", "CREATE TABLE t (x TEXT DEFAULT :value)",
      "CREATE TABLE t (x TEXT DEFAULT upper('x'))", "CREATE TABLE t (x TEXT DEFAULT ('a', 'b'))",
      "CREATE TABLE t (x INT, PRIMARY KEY(x))", "CREATE TABLE t (x INTEGER NULL, PRIMARY KEY(x))",
      "CREATE TABLE t (x INTEGER, y INTEGER, PRIMARY KEY(x,y))", "CREATE TABLE t (x INTEGER PRIMARY KEY, PRIMARY KEY(x))",
      "CREATE TABLE t (x TEXT, UNIQUE(missing))", "CREATE TABLE t (x TEXT, UNIQUE(x,x))",
      "CREATE TABLE t (x TEXT, UNIQUE())", "CREATE TABLE t (x TEXT, UNIQUE(x), y TEXT)",
      "CREATE TABLE t (x TEXT CONSTRAINT same UNIQUE, y TEXT CONSTRAINT same UNIQUE)",
      "CREATE TABLE clash (id INTEGER CONSTRAINT clash PRIMARY KEY)",
      "CREATE TABLE clash (id TEXT CONSTRAINT clash UNIQUE)",
      "CREATE TABLE a (id INTEGER CONSTRAINT same PRIMARY KEY); CREATE TABLE b (id INTEGER CONSTRAINT same PRIMARY KEY)",
      "CREATE TABLE a (id TEXT CONSTRAINT same UNIQUE); CREATE TABLE b (id TEXT CONSTRAINT same UNIQUE)",
      "CREATE TABLE a (id INTEGER, CONSTRAINT key_name PRIMARY KEY(id)); CREATE TABLE key_name (id INT)",
      "CREATE TABLE a (id TEXT CONSTRAINT key_name UNIQUE); CREATE INDEX key_name ON a(id)",
      "CREATE TABLE a (id TEXT); CREATE INDEX key_name ON a(id); CREATE TABLE b (id TEXT CONSTRAINT key_name UNIQUE)",
      "CREATE TABLE t (x TEXT CONSTRAINT trailing)", "CREATE TABLE t (x TEXT CONSTRAINT a CONSTRAINT b UNIQUE)",
      "CREATE TABLE t (x INT REFERENCES absent(id))", "CREATE TABLE t (x INT REFERENCES t(x))",
      "CREATE TABLE p (x TEXT UNIQUE); CREATE TABLE c (x INT REFERENCES p(x))",
      "CREATE TABLE p (x INT UNIQUE); CREATE TABLE c (x INT REFERENCES p(missing))",
      "CREATE TABLE p (x INT UNIQUE); CREATE TABLE c (x INT, FOREIGN KEY(missing) REFERENCES p(x))",
      "CREATE TABLE p (x INT, y INT, UNIQUE(x,y)); CREATE TABLE c (x INT REFERENCES p(x,y))",
      "CREATE TABLE p (x INT UNIQUE); CREATE TABLE c (x INT REFERENCES p(x) ON DELETE CASCADE ON DELETE RESTRICT)",
      "CREATE TABLE p (code TEXT NOT NULL); CREATE INDEX p_code ON p (code ASC); CREATE TABLE c (code TEXT REFERENCES p (code))",
      "CREATE TABLE t (x INT REFERENCES t(x) ON FETCH CASCADE)",
      "CREATE TABLE t (x INT); CREATE INDEX t ON t(x)", "CREATE INDEX missing ON t(x)",
      "CREATE TABLE t (x INT); CREATE INDEX i ON t(missing)", "CREATE TABLE t (x INT); CREATE INDEX i ON t()",
      "CREATE TABLE t (x INT); CREATE INDEX i ON t(x,x)", "CREATE TABLE t (x INT); CREATE INDEX i ON t(x NULLS FIRST)",
      "CREATE TABLE t (x INT); CREATE INDEX i ON t(x); CREATE INDEX i ON t(x)",
      "CREATE TABLE t (x INT); CREATE INDEX i ON t(x) WHERE x > 0", "CREATE TABLE t (x INT))",
      "CREATE TABLE t (x INT", "CREATE TABLE t (é TEXT)", "CREATE TABLE t (x INT, FOREIGN KEY(x) REFERENCES t(x),)",
      # New type & ALTER TABLE rejections
      "CREATE TABLE t (x NUMERIC(0))", "CREATE TABLE t (x NUMERIC(5, 6))",
      "CREATE TABLE t (x DATE DEFAULT '2026-02-29')",
      "CREATE TABLE t (x TIMESTAMP DEFAULT '2026-05-10T14:30:05Z')",
      "CREATE TABLE t (x TIMESTAMPTZ DEFAULT '2026-05-10 14:30:05')",
      "CREATE TABLE t (x JSON DEFAULT '[1,]')",
      "CREATE TABLE t (x BLOB DEFAULT X'0')",
      "CREATE TABLE t (x REAL DEFAULT 'notnum')",
      "CREATE TABLE t (x DECIMAL DEFAULT 'NaN')",
      "ALTER TABLE missing ADD COLUMN x TEXT",
      "CREATE TABLE t (id INTEGER PRIMARY KEY); ALTER TABLE t ADD COLUMN id TEXT",
      "CREATE TABLE t (id INTEGER PRIMARY KEY); ALTER TABLE t ADD COLUMN k INTEGER PRIMARY KEY",
      "CREATE TABLE t (id INTEGER PRIMARY KEY); ALTER TABLE t DROP COLUMN missing",
      "CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT); ALTER TABLE t RENAME COLUMN missing TO b",
      "CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT); ALTER TABLE t RENAME COLUMN a TO id",
      "CREATE TABLE a (id INTEGER PRIMARY KEY); CREATE TABLE b (id INTEGER PRIMARY KEY); ALTER TABLE a RENAME TO b",
      "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES p(id)); ALTER TABLE p DROP COLUMN id"])
    IO.print("schema feature tests passed")
