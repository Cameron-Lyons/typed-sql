# Database sessions, prepared-statement caching, savepoints, pooling, and typed binding.
import Base
import bend-kit-sqlite@0.1.0.1/sqlite.bend as S
import bend-kit-postgres@0.3.1.1/postgres.bend as Pg
import bend-kit-postgres@0.3.1.1/codec.bend as Codec
import bend-kit-wire@0.4.8.0/wire.bend as Wire
import bend-kit-bytes@0.3.3.1/bytes.bend as Bytes
import bend-kit-encoding@0.5.0.1/encoding.bend as Enc
import ./rows.bend as RowData
import ./decode.bend as D
import ./url.bend as Url

def Cell() -> Data:
  RowData.Cell

def Row() -> Data:
  RowData.Row

def Rows() -> Data:
  RowData.Rows

def Param() -> Data:
  RowData.Param

def Params() -> Data:
  RowData.Params

def ColType() -> Data:
  RowData.ColType

def ColTypes() -> Data:
  RowData.ColTypes

def col_int() -> ColType:
  RowData.ColInt{}

def col_text() -> ColType:
  RowData.ColText{}

def col_bool() -> ColType:
  RowData.ColBool{}

def col_real() -> ColType:
  RowData.ColReal{}

def col_blob() -> ColType:
  RowData.ColBlob{}

def col_date() -> ColType:
  RowData.ColDate{}

def col_timestamp() -> ColType:
  RowData.ColTimestamp{}

def col_timestamptz() -> ColType:
  RowData.ColTimestamptz{}

def col_decimal() -> ColType:
  RowData.ColDecimal{}

def col_json() -> ColType:
  RowData.ColJson{}

type PreparedStmt is Data:
  PreparedStmt{name: String, oids: List<&2, U32>}

type PgCache is Data:
  PgCache{next_id: U32, count: U32, stmts: Map<&2, PreparedStmt>}

def empty_pg_cache() -> PgCache:
  PgCache{0, 0, Map.new(&2, PreparedStmt)}

def reset_pg_cache(cache: PgCache) -> PgCache:
  PgCache{next_id, _, _} = cache
  PgCache{next_id, 0, Map.new(&2, PreparedStmt)}

type Db is Type:
  SQLite{db: U32, sp_seq: U32}
  Postgres{conn: Pg.Conn, cache: PgCache, sp_seq: U32}

def is_sqlite(db: Db) -> Db & Bool:
  match db:
    case SQLite{id, sp}: (SQLite{id, sp}, True{})
    case Postgres{conn, cache, sp}: (Postgres{conn, cache, sp}, False{})

def is_postgres(db: Db) -> Db & Bool:
  match db:
    case SQLite{id, sp}: (SQLite{id, sp}, False{})
    case Postgres{conn, cache, sp}: (Postgres{conn, cache, sp}, True{})

def pg_prepared_count(db: Db) -> Db & U32:
  match db:
    case SQLite{id, sp}: (SQLite{id, sp}, 0)
    case Postgres{conn, PgCache{next_id, +count, stmts}, sp}:
      (Postgres{conn, PgCache{next_id, count, stmts}, sp}, count)

def clear_pg_cache(db: Db) -> Db:
  match db:
    case SQLite{id, sp}: SQLite{id, sp}
    case Postgres{conn, cache, sp}: Postgres{conn, reset_pg_cache(cache), sp}

# Bad returns the live connection, so its owner can roll back a transaction.
# The Postgres driver closes the connection on a transport/protocol failure.
type Outcome<-A: Data> is Type:
  Good{db: Db, value: A}
  Bad{db: Db, message: String}
  Disconnected{message: String}

def decoded(-A: Data, db: Db, name: String, result: D.Checked(A)) -> Outcome<A>:
  match result:
    case Fail{err}: Bad{db, name ++ ": " ++ err}
    case Done{value}: Good{db, value}

def decode_select(~A: Data, ~read_row: Row -> D.Checked(A), name: String, result: Outcome<Rows>) -> Outcome<List<&2, A>>:
  match result:
    case Disconnected{err}: Disconnected{name ++ ": " ++ err}
    case Bad{db, err}: Bad{db, name ++ ": " ++ err}
    case Good{db, rows}: decoded(List<&2, A>, db, name, D.read_rows(~A, ~read_row, rows))

def decode_command(name: String, result: Outcome<Rows>) -> Outcome<Unit>:
  match result:
    case Disconnected{err}: Disconnected{name ++ ": " ++ err}
    case Bad{db, err}: Bad{db, name ++ ": " ++ err}
    case Good{db, rows}: decoded(Unit, db, name, D.expect_empty(rows))

# Actions thread the affine session through queries and stop at the first error.
# Wrap a generated call as `db => q_name(db, args)` to compose it here.
def Action(-A: Data) -> Type:
  Db -> IO(Outcome<A>)

def Action.pure(-A: Data, value: A) -> Action(A):
  db => IO.pure(Outcome<A>, Good{db, value})

def Action.next(-A: Data, -B: Data, result: Outcome<A>, next: A -> Action(B)) -> IO(Outcome<B>):
  match result:
    case Good{db, value}: next(value, db)
    case Bad{db, reason}: IO.pure(Outcome<B>, Bad{db, reason})
    case Disconnected{reason}: IO.pure(Outcome<B>, Disconnected{reason})

def Action.bind(-A: Data, -B: Data, action: Action(A), next: A -> Action(B)) -> Action(B):
  db => IO.bind(Outcome<A>, Outcome<B>, action(db), result => Action.next(A, B, result, next))

def Action.fail(-A: Data, message: String) -> Action(A):
  db => IO.pure(Outcome<A>, Bad{db, message})

def Action.checked(-A: Data, result: Result<&2, &2, String, A>) -> Action(A):
  match result:
    case Done{value}: Action.pure(A, value)
    case Fail{message}: Action.fail(A, message)

def sqlite_message(e: U32 & String) -> String:
  (code, message) = e
  "SQLite " ++ U32.show(code) ++ ": " ++ message

def pg_bytes(s: String) -> String:
  Bytes.to_string(Enc.utf8.encode(s))

def pg_message(err: Pg.Err) -> String:
  Pg.Err{code, message} = err
  "Postgres " ++ code ++ ": " ++ Enc.utf8.decode(Bytes.from_string(message))

def pg_failure(err: Pg.Failure) -> String:
  match err:
    case Pg.IoFail{code, why}: "Postgres I/O " ++ U32.show(code) ++ ": " ++ why
    case Pg.Closed{}: "Postgres connection closed"
    case Pg.Malformed{}: "invalid Postgres protocol response"
    case Pg.NoTls{}: "Postgres server refused TLS"
    case Pg.Auth{why}: "Postgres authentication failed: " ++ why
    case Pg.Rejected{e}: pg_message(e)

def ignore_sqlite_close(r: Result<&1, &1, U32 & String, Unit>) -> Unit:
  match r:
    case Done{_}: Unit{}
    case Fail{_}: Unit{}

def close(db: Db) -> IO(Unit):
  match db:
    case SQLite{id, _}:
      do IO<Unit>:
        r : Result<&1, &1, U32 & String, Unit> <- S.db.close(id)
        return ignore_sqlite_close(r)
    case Postgres{conn, _, _}: Pg.close(conn)

def SqlIO(-A: Type) -> Type:
  IO(Result<&1, &1, U32 & String, A>)

def SqlIO.pure(-A: Type, value: A) -> SqlIO(A):
  IO.pure(Result<&1, &1, U32 & String, A>, Done{value})

def SqlIO.next(-A: Type, -B: Type, r: Result<&1, &1, U32 & String, A>, next: A -> SqlIO(B)) -> SqlIO(B):
  match r:
    case Done{x}: next(x)
    case Fail{e}: IO.pure(Result<&1, &1, U32 & String, B>, Fail{e})

def SqlIO.bind(-A: Type, -B: Type, action: SqlIO(A), next: A -> SqlIO(B)) -> SqlIO(B):
  do IO<Result<&1, &1, U32 & String, B>>:
    r : Result<&1, &1, U32 & String, A> <- action
    SqlIO.next(A, B, r, next)

def blob_len(bs: List<&2, U32>, acc: U32) -> U32:
  match bs:
    case Nil{}: acc
    case _ <> rest: blob_len(rest, (acc + 1 : U32))

def pack_blob_go(bs: List<&2, U32>, out: Enc.Out) -> Enc.Out:
  match bs:
    case Nil{}: out
    case b <> rest: pack_blob_go(rest, Enc.put(out, b))

def pack_blob(+bs: List<&2, U32>) -> Bytes.Bytes:
  Enc.done(pack_blob_go(bs, Enc.Out{Bytes.alloc(blob_len(bs, 0)), 0, 0}))

def bind_sqlite_packed(packed: Bytes.Bytes, stmt: U32, index: U32) -> SqlIO(Unit):
  Bytes.Bytes{len, words} = packed
  S.stmt.bind.blob(stmt, index, len, words)

def bind_sqlite_blob_ok(ok: Bool, bs: List<&2, U32>, stmt: U32, index: U32) -> SqlIO(Unit):
  match ok:
    case False{}: IO.pure(Result<&1, &1, U32 & String, Unit>, Fail{(20, "BLOB byte out of range (0..255)")})
    case True{}: bind_sqlite_packed(pack_blob(bs), stmt, index)

def bind_sqlite_real(r: D.Checked(String), stmt: U32, index: U32) -> SqlIO(Unit):
  match r:
    case Done{s}: S.stmt.bind.text(stmt, index, s)
    case Fail{msg}: IO.pure(Result<&1, &1, U32 & String, Unit>, Fail{(20, msg)})

def bind_param(p: Param, stmt: U32, index: U32) -> SqlIO(Unit):
  match p:
    case RowData.NullParam{}: S.stmt.bind.null(stmt, index)
    case RowData.TextParam{text}: S.stmt.bind.text(stmt, index, text)
    case RowData.RealParam{value}: bind_sqlite_real(D.real_sqlite_text(value), stmt, index)
    case RowData.BlobParam{+bs}: bind_sqlite_blob_ok(D.valid_blob_bytes(bs), bs, stmt, index)
    case RowData.BadParam{msg}: IO.pure(Result<&1, &1, U32 & String, Unit>, Fail{(20, msg)})

# The driver checks parameter and column indexes but exposes no count effects.
# A probe just past the expected end must return SQLITE_RANGE (25).
def expect_range(-A: Type, result: Result<&1, &1, U32 & String, A>, message: String) -> Result<&1, &1, U32 & String, Unit>:
  match result:
    case Fail{(25, _)}: Done{Unit{}}
    case Fail{error}: Fail{error}
    case Done{_}: Fail{(20, message)}

def bind_complete(stmt: U32, index: U32) -> SqlIO(Unit):
  do IO<Result<&1, &1, U32 & String, Unit>>:
    result : Result<&1, &1, U32 & String, Unit> <- S.stmt.bind.null(stmt, index)
    return expect_range(Unit, result, "missing SQLite query parameter")

def bind_params(params: Params, +stmt: U32, +index: U32) -> SqlIO(Unit):
  match params:
    case Nil{}: bind_complete(stmt, index)
    case param <> rest:
      do SqlIO<Unit>:
        bind_param(param, stmt, index)
        bind_params(rest, stmt, (index + 1 : U32))

# Generated SQLite projections return text or NULL. Reading any other storage
# class is a type error, including a BLOB whose bytes happen to spell a number.
def read_kind(kind: U32, stmt: U32, index: U32) -> SqlIO(Cell):
  match kind:
    case 5: SqlIO.pure(Cell, None{})
    case 3:
      do SqlIO<Cell>:
        text : String <- S.stmt.column.text(stmt, index)
        return Some{text}
    case _:
      IO.pure(Result<&1, &1, U32 & String, Cell>, Fail{(20, "unexpected SQLite storage class in a typed result")})

def read_row_go(remaining: Nat, +stmt: U32, +index: U32, acc: Row) -> SqlIO(Row):
  match remaining:
    case 0n: SqlIO.pure(Row, List.reverse(&2, Cell, acc))
    case 1n+tail:
      do SqlIO<Row>:
        kind : U32 <- S.stmt.column.kind(stmt, index)
        cell : Cell <- read_kind(kind, stmt, index)
        read_row_go(tail, stmt, (index + 1 : U32), cell <> acc)

type Output is Data:
  Read{width: Nat}
  ReadTyped{types: ColTypes}
  Discard{}

def output_width(output: Output) -> Nat:
  match output:
    case Read{width}: width
    case ReadTyped{types}: List.length(&2, ColType, types)
    case Discard{}: 0n

# The first row provides the result shape. With no rows, the SQLite driver has
# no column metadata to inspect. Width zero is the command/unchecked-row mode.
def check_width_count(ready: Bool, width: Nat, stmt: U32) -> SqlIO(Unit):
  match ready width:
    case True{} 1n+w:
      do IO<Result<&1, &1, U32 & String, Unit>>:
        result : Result<&1, &1, U32 & String, U32> <- S.stmt.column.kind(stmt, U32.from_nat(1n+w))
        return expect_range(U32, result, "unexpected SQLite result column count")
    case _ _: SqlIO.pure(Unit, Unit{})

def check_width(ready: Bool, output: Output, stmt: U32) -> SqlIO(Unit):
  match output:
    case Discard{}: SqlIO.pure(Unit, Unit{})
    case Read{width}: check_width_count(ready, width, stmt)
    case ReadTyped{types}: check_width_count(ready, List.length(&2, ColType, types), stmt)

def discard_rows(outer: Nat, inner: Nat, row_ready: Bool, +stmt: U32) -> SqlIO(Rows):
  match outer inner row_ready:
    case _ _ False{}: SqlIO.pure(Rows, Nil{})
    case 0n 0n True{}: IO.pure(Result<&1, &1, U32 & String, Rows>, Fail{(18, "too many result rows")})
    case 1n+o 0n True{}: discard_rows(o, 65536n, True{}, stmt)
    case o 1n+i True{}:
      do SqlIO<Rows>:
        ready : Bool <- S.stmt.step(stmt)
        discard_rows(o, i, ready, stmt)

def read_rows(outer: Nat, inner: Nat, row_ready: Bool, +stmt: U32, +width: Nat, rows: Rows) -> SqlIO(Rows):
  match outer inner row_ready:
    case _ _ False{}: SqlIO.pure(Rows, List.reverse(&2, Row, rows))
    case 0n 0n True{}: IO.pure(Result<&1, &1, U32 & String, Rows>, Fail{(18, "too many result rows")})
    case 1n+o 0n True{}: read_rows(o, 65536n, True{}, stmt, width, rows)
    case o 1n+i True{}:
      do SqlIO<Rows>:
        row : Row <- read_row_go(width, stmt, 0, Nil{})
        ready : Bool <- S.stmt.step(stmt)
        read_rows(o, i, ready, stmt, width, row <> rows)

def drain_rows(output: Output, ready: Bool, stmt: U32) -> SqlIO(Rows):
  match output:
    case Discard{}: discard_rows(65535n, 65536n, ready, stmt)
    case Read{width}: read_rows(65535n, 65536n, ready, stmt, width, Nil{})
    case ReadTyped{types}: read_rows(65535n, 65536n, ready, stmt, List.length(&2, ColType, types), Nil{})

def execute_stmt(+stmt: U32, params: Params, +output: Output) -> SqlIO(Rows):
  do SqlIO<Rows>:
    bind_params(params, stmt, 1)
    +ready : Bool <- S.stmt.step(stmt)
    check_width(ready, output, stmt)
    drain_rows(output, ready, stmt)

def sqlite_finished(r: Result<&1, &1, U32 & String, Rows>, finalized: Result<&1, &1, U32 & String, Unit>, db: U32, sp: U32) -> Outcome<Rows>:
  match r finalized:
    case Fail{e} _: Bad{SQLite{db, sp}, sqlite_message(e)}
    case Done{rows} Fail{e}: Bad{SQLite{db, sp}, sqlite_message(e)}
    case Done{rows} Done{_}: Good{SQLite{db, sp}, rows}

def sqlite_prepared(r: Result<&1, &1, U32 & String, U32>, db: U32, sp: U32, params: Params, output: Output) -> IO(Outcome<Rows>):
  match r:
    case Fail{e}: IO.pure(Outcome<Rows>, Bad{SQLite{db, sp}, sqlite_message(e)})
    case Done{+stmt}:
      do IO<Outcome<Rows>>:
        result : Result<&1, &1, U32 & String, Rows> <- execute_stmt(stmt, params, output)
        finalized : Result<&1, &1, U32 & String, Unit> <- S.stmt.finalize(stmt)
        return sqlite_finished(result, finalized, db, sp)

# ---- PostgreSQL encoding, OID validation, and prepared-statement caching

def pg_param_blob(ok: Bool, bs: List<&2, U32>) -> Result<&1, &1, String, Maybe<&1, Bytes.Bytes>>:
  match ok:
    case True{}: Done{Some{Enc.utf8.encode(D.write_blob(RowData.Blob{bs}))}}
    case False{}: Fail{"BLOB byte out of range (0..255)"}

def pg_param(p: Param) -> Result<&1, &1, String, Maybe<&1, Bytes.Bytes>>:
  match p:
    case RowData.NullParam{}: Done{None{}}
    case RowData.TextParam{s}: Done{Some{Enc.utf8.encode(s)}}
    case RowData.RealParam{v}: Done{Some{Enc.utf8.encode(D.real_pg_text(v))}}
    case RowData.BlobParam{+bs}: pg_param_blob(D.valid_blob_bytes(bs), bs)
    case RowData.BadParam{msg}: Fail{msg}

def pg_params_step(item: Result<&1, &1, String, Maybe<&1, Bytes.Bytes>>, acc: List<&1, Maybe<&1, Bytes.Bytes>>) -> Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>:
  match item:
    case Fail{msg}: Fail{msg}
    case Done{v}: Done{v <> acc}

def pg_params_go(params: Params, state: Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>) -> Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>:
  match params state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{acc}: Done{List.reverse(&1, Maybe<&1, Bytes.Bytes>, acc)}
    case p <> rest Done{acc}: pg_params_go(rest, pg_params_step(pg_param(p), acc))

def pg_params(params: Params) -> Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>:
  pg_params_go(params, Done{Nil{}})

def pg_cell(cell: Maybe<&1, Bytes.Bytes>) -> Cell:
  match cell:
    case None{}: None{}
    case Some{bytes}: Some{Enc.utf8.decode(bytes)}

def pg_row_go(cells: List<&1, Maybe<&1, Bytes.Bytes>>, acc: Row) -> Row:
  match cells:
    case Nil{}: List.reverse(&2, Cell, acc)
    case cell <> rest: pg_row_go(rest, pg_cell(cell) <> acc)

def pg_row(cells: List<&1, Maybe<&1, Bytes.Bytes>>) -> Row:
  pg_row_go(cells, Nil{})

def pg_rows(rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>, acc: Rows) -> Rows:
  match rows:
    case Nil{}: List.reverse(&2, Row, acc)
    case row <> rest: pg_rows(rest, pg_row(row) <> acc)

def fields_to_oids_go(fields: List<&1, Codec.Field>, acc: List<&2, U32>) -> List<&2, U32>:
  match fields:
    case Nil{}: List.reverse(&2, U32, acc)
    case Codec.Field{_, _, _, oid, _, _, _} <> rest:
      fields_to_oids_go(rest, oid <> acc)

def fields_to_oids(fields: List<&1, Codec.Field>) -> List<&2, U32>:
  fields_to_oids_go(fields, Nil{})

def pg_oid_ok(kind: ColType, +oid: U32) -> Bool:
  match kind:
    case RowData.ColInt{}: U32.is_eq(oid, 20) || U32.is_eq(oid, 21) || U32.is_eq(oid, 23)
    case RowData.ColText{}:
      U32.is_eq(oid, 25) || U32.is_eq(oid, 1043) || U32.is_eq(oid, 1042) || U32.is_eq(oid, 19) || U32.is_eq(oid, 705)
    case RowData.ColBool{}: U32.is_eq(oid, 16)
    case RowData.ColReal{}: U32.is_eq(oid, 700) || U32.is_eq(oid, 701)
    case RowData.ColBlob{}: U32.is_eq(oid, 17)
    case RowData.ColDate{}: U32.is_eq(oid, 1082)
    case RowData.ColTimestamp{}: U32.is_eq(oid, 1114)
    case RowData.ColTimestamptz{}: U32.is_eq(oid, 1184)
    case RowData.ColDecimal{}: U32.is_eq(oid, 1700)
    case RowData.ColJson{}: U32.is_eq(oid, 114) || U32.is_eq(oid, 3802)

def pg_oid_step(ok: Bool, oid: U32) -> D.Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{"unexpected Postgres result column OID " ++ U32.show(oid)}

def pg_check_oid_list_go(oids: List<&2, U32>, types: ColTypes, state: D.Checked(Unit)) -> D.Checked(Unit):
  match oids types state:
    case _ _ Fail{msg}: Fail{msg}
    case Nil{} Nil{} Done{_}: Done{Unit{}}
    case +oid <> ro t <> rt Done{_}:
      pg_check_oid_list_go(ro, rt, pg_oid_step(pg_oid_ok(t, oid), oid))
    case _ _ Done{_}: Fail{"unexpected Postgres result column count"}

def pg_check_oid_list(oids: List<&2, U32>, types: ColTypes) -> D.Checked(Unit):
  pg_check_oid_list_go(oids, types, Done{Unit{}})

def pg_return_checked(check: D.Checked(Unit), conn: Pg.Conn, cache: PgCache, sp: U32, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>) -> Outcome<Rows>:
  match check:
    case Done{_}: Good{Postgres{conn, cache, sp}, pg_rows(rows, Nil{})}
    case Fail{msg}: Bad{Postgres{conn, cache, sp}, msg}

def pg_return_rows(valid: Bool, conn: Pg.Conn, cache: PgCache, sp: U32, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>) -> Outcome<Rows>:
  match valid:
    case True{}: Good{Postgres{conn, cache, sp}, pg_rows(rows, Nil{})}
    case False{}: Bad{Postgres{conn, cache, sp}, "unexpected Postgres result column count"}

def pg_validate_oids(oids: List<&2, U32>, conn: Pg.Conn, cache: PgCache, sp: U32, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>, output: Output) -> Outcome<Rows>:
  match output:
    case Discard{}: Good{Postgres{conn, cache, sp}, Nil{}}
    case Read{+width}:
      valid = Nat.is_eq(width, 0n) || Nat.is_eq(width, List.length(&2, U32, oids))
      pg_return_rows(valid, conn, cache, sp, rows)
    case ReadTyped{Nil{}}: Good{Postgres{conn, cache, sp}, pg_rows(rows, Nil{})}
    case ReadTyped{t <> ts}:
      pg_return_checked(pg_check_oid_list(oids, t <> ts), conn, cache, sp, rows)

type LeadSkip is Data:
  LeadPlain{}
  LeadLine{}
  LeadBlock{}

def pg_skip_lead_go(s: String, mode: LeadSkip) -> String:
  match s mode:
    case SNil{} _: ""
    case SCon{Chr{10}, t} LeadLine{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{_, t} LeadLine{}: pg_skip_lead_go(t, LeadLine{})
    case SCon{Chr{42}, SCon{Chr{47}, t}} LeadBlock{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{_, t} LeadBlock{}: pg_skip_lead_go(t, LeadBlock{})
    case SCon{Chr{45}, SCon{Chr{45}, t}} LeadPlain{}: pg_skip_lead_go(t, LeadLine{})
    case SCon{Chr{47}, SCon{Chr{42}, t}} LeadPlain{}: pg_skip_lead_go(t, LeadBlock{})
    case SCon{Chr{32}, t} LeadPlain{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{Chr{10}, t} LeadPlain{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{Chr{9}, t} LeadPlain{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{Chr{13}, t} LeadPlain{}: pg_skip_lead_go(t, LeadPlain{})
    case SCon{c, t} _: SCon{c, t}

def pg_lead_step(ok: Bool, c: Char, acc: String) -> Bool & String:
  match ok:
    case True{}: (False{}, SCon{Char.to_upper(c), acc})
    case False{}: (True{}, acc)

def pg_lead_word_go(s: String, st: Bool & String) -> String:
  match s st:
    case _ Tuple{True{}, acc}: String.reverse(acc)
    case SNil{} Tuple{_, acc}: String.reverse(acc)
    case SCon{+c, t} Tuple{False{}, acc}:
      pg_lead_word_go(t, pg_lead_step(Char.is_alpha(c) || Char.is_eq(c, '_'), c, acc))

def pg_sql_lead(sql: String) -> String:
  pg_lead_word_go(pg_skip_lead_go(sql, LeadPlain{}), (False{}, ""))

def pg_is_dml(+lead: String) -> Bool:
  String.eq(lead, "SELECT") || String.eq(lead, "WITH") || String.eq(lead, "INSERT")
    || String.eq(lead, "UPDATE") || String.eq(lead, "DELETE") || String.eq(lead, "VALUES")

def pg_invalidates_lead(+lead: String) -> Bool:
  String.eq(lead, "ALTER") || String.eq(lead, "DROP") || String.eq(lead, "CREATE")
    || String.eq(lead, "SET") || String.eq(lead, "DISCARD")
    || String.eq(lead, "DEALLOCATE") || String.eq(lead, "RESET")

def pg_is_cacheable(sql: String, output: Output) -> Bool:
  match output:
    case Discard{}: False{}
    case _: pg_is_dml(pg_sql_lead(sql))

def pg_send_collect(conn: Pg.Conn, payload: Bytes.Bytes) -> IO(Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>):
  do IO<Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>>:
    s : Result<&1, &1, Pg.Failure, Pg.Conn> <- Pg.send(conn, payload)
    m : Result<&1, &1, Pg.Failure, Pg.Conn & Codec.Back> <- Pg.reply(s)
    Pg.collect(Nat.mul(65536n, 65536n), Pg.absorbed(Pg.Acc{Nil{}, Nil{}, Bytes.new(0), None{}}, m))

# First execution of a cached SQL statement: Parse(name) + Bind(name) + Describe(P) + Execute + Sync.
def pg_prepare_bytes(+stmt_name: String, sql_bytes: String, params: List<&1, Maybe<&1, Bytes.Bytes>>) -> Bytes.Bytes:
  Bytes.concat([
    Codec.encode(Codec.Parse{Pg.bytes(stmt_name), Pg.bytes(sql_bytes), Nil{}}),
    Codec.encode(Codec.Bind{Bytes.new(0), Pg.bytes(stmt_name), Nil{}, params, Nil{}}),
    Codec.encode(Codec.Describe{80, Bytes.new(0)}),
    Codec.encode(Codec.Execute{Bytes.new(0), 0}),
    Codec.encode(Codec.Sync{})])

# Subsequent executions of a cached SQL statement: Bind(name) + Execute + Sync (no Parse/Describe).
def pg_exec_prepared_bytes(+stmt_name: String, params: List<&1, Maybe<&1, Bytes.Bytes>>) -> Bytes.Bytes:
  Bytes.concat([
    Codec.encode(Codec.Bind{Bytes.new(0), Pg.bytes(stmt_name), Nil{}, params, Nil{}}),
    Codec.encode(Codec.Execute{Bytes.new(0), 0}),
    Codec.encode(Codec.Sync{})])

def pg_finished_unnamed_with(r: Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>, next_cache: PgCache, sp: U32, output: Output) -> Outcome<Rows>:
  match r:
    case Fail{e}: Disconnected{pg_failure(e)}
    case Done{(conn, Pg.Failed{e})}: Bad{Postgres{conn, next_cache, sp}, pg_message(e)}
    case Done{(conn, Pg.Rows{fields, rows, _})}:
      pg_validate_oids(fields_to_oids(fields), conn, next_cache, sp, rows, output)

def pg_finished_unnamed(r: Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>, +cache: PgCache, sp: U32, invalidates: Bool, output: Output) -> Outcome<Rows>:
  pg_finished_unnamed_with(r, Bool.pick(PgCache, invalidates, reset_pg_cache(cache), cache), sp, output)

def pg_exec_unnamed(conn: Pg.Conn, cache: PgCache, sp: U32, +pg_sql: String, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  invalidates = pg_invalidates_lead(pg_sql_lead(pg_sql))
  do IO<Outcome<Rows>>:
    result : Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply> <- Pg.query(conn, pg_bytes(pg_sql), params)
    return pg_finished_unnamed(result, cache, sp, invalidates, output)

def pg_finished_prepare_fail(conn: Pg.Conn, e: Pg.Err, cache: PgCache, sp: U32) -> Outcome<Rows>:
  PgCache{+next_id, count, stmts} = cache
  # Advance next_id even on error in case Parse succeeded before Bind/Execute failed.
  Bad{Postgres{conn, PgCache{(next_id + 1 : U32), count, stmts}, sp}, pg_message(e)}

def pg_finished_prepare_ok(conn: Pg.Conn, fields: List<&1, Codec.Field>, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>, pg_sql: String, stmt_name: String, cache: PgCache, sp: U32, output: Output) -> Outcome<Rows>:
  PgCache{+next_id, +count, stmts} = cache
  +oids : List<&2, U32> = fields_to_oids(fields)
  next_cache : PgCache = PgCache{(next_id + 1 : U32), (count + 1 : U32), Map.set(&2, PreparedStmt, stmts, pg_sql, PreparedStmt{stmt_name, oids})}
  pg_validate_oids(oids, conn, next_cache, sp, rows, output)

def pg_finished_prepare(r: Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>, pg_sql: String, stmt_name: String, cache: PgCache, sp: U32, output: Output) -> Outcome<Rows>:
  match r:
    case Fail{e}: Disconnected{pg_failure(e)}
    case Done{(conn, Pg.Failed{e})}: pg_finished_prepare_fail(conn, e, cache, sp)
    case Done{(conn, Pg.Rows{fields, rows, _})}:
      pg_finished_prepare_ok(conn, fields, rows, pg_sql, stmt_name, cache, sp, output)

def pg_prepare_with_cap(can_cache: Bool, conn: Pg.Conn, +next_id: U32, count: U32, stmts: Map<&2, PreparedStmt>, sp: U32, +pg_sql: String, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  match can_cache:
    case False{}: pg_exec_unnamed(conn, PgCache{next_id, count, stmts}, sp, pg_sql, params, output)
    case True{}:
      +stmt_name : String = "tsql_" ++ U32.show(next_id)
      payload : Bytes.Bytes = pg_prepare_bytes(stmt_name, pg_bytes(pg_sql), params)
      do IO<Outcome<Rows>>:
        result : Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply> <- pg_send_collect(conn, payload)
        return pg_finished_prepare(result, pg_sql, stmt_name, PgCache{next_id, count, stmts}, sp, output)

def pg_prepare_and_exec(conn: Pg.Conn, cache: PgCache, sp: U32, +pg_sql: String, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  PgCache{next_id, +count, stmts} = cache
  pg_prepare_with_cap(U32.is_lt(count, 256), conn, next_id, count, stmts, sp, pg_sql, params, output)

def pg_evict_cache(cache: PgCache, pg_sql: String) -> PgCache:
  PgCache{next_id, +count, stmts} = cache
  next_count = Bool.pick(U32, U32.is_gt(count, 0), (count - 1 : U32), 0)
  PgCache{next_id, next_count, Map.del(&2, PreparedStmt, stmts, pg_sql)}

def pg_is_stale_plan_err(+code: String) -> Bool:
  String.eq(code, "26000") || String.eq(code, "0A000")

def pg_retry_prepared(encoded: Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>, conn: Pg.Conn, cache: PgCache, sp: U32, pg_sql: String, output: Output) -> IO(Outcome<Rows>):
  match encoded:
    case Fail{msg}: IO.pure(Outcome<Rows>, Bad{Postgres{conn, cache, sp}, msg})
    case Done{params}: pg_prepare_and_exec(conn, cache, sp, pg_sql, params, output)

def pg_cached_failed(stale: Bool, idle: Bool, err: Pg.Err, conn: Pg.Conn, cache: PgCache, sp: U32, +pg_sql: String, raw_params: Params, output: Output) -> IO(Outcome<Rows>):
  match stale idle:
    case True{} True{}:
      pg_retry_prepared(pg_params(raw_params), conn, pg_evict_cache(cache, pg_sql), sp, pg_sql, output)
    case True{} False{}:
      IO.pure(Outcome<Rows>, Bad{Postgres{conn, pg_evict_cache(cache, pg_sql), sp}, pg_message(err)})
    case False{} _:
      IO.pure(Outcome<Rows>, Bad{Postgres{conn, cache, sp}, pg_message(err)})

def pg_conn_idle(conn: Pg.Conn) -> Pg.Conn & Bool:
  Pg.Conn{tls, sock, rd, key, ms, +status} = conn
  (Pg.Conn{tls, sock, rd, key, ms, status}, U32.is_eq(status, 73))

def pg_cached_err_check(err: Pg.Err, conn: Pg.Conn, cache: PgCache, sp: U32, pg_sql: String, raw_params: Params, output: Output) -> IO(Outcome<Rows>):
  Pg.Err{+code, message} = err
  Pg.Conn{tls, sock, rd, key, ms, +status} = conn
  pg_cached_failed(pg_is_stale_plan_err(code), U32.is_eq(status, 73), Pg.Err{code, message}, Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, pg_sql, raw_params, output)

def pg_finished_cached(r: Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>, cached_oids: List<&2, U32>, cache: PgCache, sp: U32, pg_sql: String, raw_params: Params, output: Output) -> IO(Outcome<Rows>):
  match r:
    case Fail{e}: IO.pure(Outcome<Rows>, Disconnected{pg_failure(e)})
    case Done{(conn, Pg.Failed{e})}:
      pg_cached_err_check(e, conn, cache, sp, pg_sql, raw_params, output)
    case Done{(conn, Pg.Rows{_, rows, _})}:
      IO.pure(Outcome<Rows>, pg_validate_oids(cached_oids, conn, cache, sp, rows, output))

def pg_lookup_dispatch(found: PreparedStmt, conn: Pg.Conn, cache: PgCache, sp: U32, pg_sql: String, raw_params: Params, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  match found:
    case PreparedStmt{SNil{}, _}:
      pg_prepare_and_exec(conn, cache, sp, pg_sql, params, output)
    case PreparedStmt{SCon{c, rest}, cached_oids}:
      payload : Bytes.Bytes = pg_exec_prepared_bytes(SCon{c, rest}, params)
      do IO<Outcome<Rows>>:
        result : Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply> <- pg_send_collect(conn, payload)
        pg_finished_cached(result, cached_oids, cache, sp, pg_sql, raw_params, output)

def pg_lookup_result(got: Map<&2, PreparedStmt> & PreparedStmt, conn: Pg.Conn, next_id: U32, count: U32, sp: U32, pg_sql: String, raw_params: Params, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  (stmts2, found) = got
  pg_lookup_dispatch(found, conn, PgCache{next_id, count, stmts2}, sp, pg_sql, raw_params, params, output)

def pg_execute_cacheable(cacheable: Bool, conn: Pg.Conn, cache: PgCache, sp: U32, +pg_sql: String, raw_params: Params, params: List<&1, Maybe<&1, Bytes.Bytes>>, output: Output) -> IO(Outcome<Rows>):
  match cacheable:
    case False{}: pg_exec_unnamed(conn, cache, sp, pg_sql, params, output)
    case True{}:
      PgCache{next_id, count, stmts} = cache
      pg_lookup_result(Map.get(PreparedStmt, PreparedStmt{"", Nil{}}, stmts, pg_sql), conn, next_id, count, sp, pg_sql, raw_params, params, output)

def pg_execute_encoded(conn: Pg.Conn, cache: PgCache, sp: U32, +pg_sql: String, raw_params: Params, encoded: Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>, +output: Output) -> IO(Outcome<Rows>):
  match encoded:
    case Fail{msg}: IO.pure(Outcome<Rows>, Bad{Postgres{conn, cache, sp}, msg})
    case Done{params}:
      pg_execute_cacheable(pg_is_cacheable(pg_sql, output), conn, cache, sp, pg_sql, raw_params, params, output)

def execute_params(db: Db, sqlite_sql: String, pg_sql: String, +params: Params, output: Output) -> IO(Outcome<Rows>):
  match db:
    case SQLite{+id, sp}:
      do IO<Outcome<Rows>>:
        prepared : Result<&1, &1, U32 & String, U32> <- S.stmt.prepare(id, sqlite_sql)
        sqlite_prepared(prepared, id, sp, params, output)
    case Postgres{conn, cache, sp}:
      pg_execute_encoded(conn, cache, sp, pg_sql, params, pg_params(params), output)

def cells_to_params_go(cells: Row, acc: Params) -> Params:
  match cells:
    case Nil{}: List.reverse(&2, Param, acc)
    case None{} <> rest: cells_to_params_go(rest, RowData.NullParam{} <> acc)
    case Some{s} <> rest: cells_to_params_go(rest, RowData.TextParam{s} <> acc)

def cells_to_params(cells: Row) -> Params:
  cells_to_params_go(cells, Nil{})

def execute(db: Db, sqlite_sql: String, pg_sql: String, params: Row, output: Output) -> IO(Outcome<Rows>):
  execute_params(db, sqlite_sql, pg_sql, cells_to_params(params), output)

def run(db: Db, sqlite_sql: String, pg_sql: String, params: Row, width: U32) -> IO(Outcome<Rows>):
  execute(db, sqlite_sql, pg_sql, params, Read{U32.to_nat(width)})

def run_typed(db: Db, sqlite_sql: String, pg_sql: String, params: Params, types: ColTypes) -> IO(Outcome<Rows>):
  execute_params(db, sqlite_sql, pg_sql, params, ReadTyped{types})

def discarded(r: Outcome<Rows>) -> Outcome<Unit>:
  match r:
    case Good{db, _}: Good{db, Unit{}}
    case Bad{db, why}: Bad{db, why}
    case Disconnected{why}: Disconnected{why}

# Migration statements may have RETURNING. Drain them without decoding cells.
def discard(db: Db, +sql: String) -> IO(Outcome<Unit>):
  do IO<Outcome<Unit>>:
    r : Outcome<Rows> <- execute_params(db, sql, sql, Nil{}, Discard{})
    return discarded(r)

def query(sqlite_sql: String, postgres_sql: String, params: Row, width: U32) -> Action(Rows):
  db => run(db, sqlite_sql, postgres_sql, params, width)

def query_typed(sqlite_sql: String, postgres_sql: String, params: Params, types: ColTypes) -> Action(Rows):
  db => run_typed(db, sqlite_sql, postgres_sql, params, types)

def command(sql: String) -> Action(Unit):
  db => discard(db, sql)

# ---- Transactions and savepoints

def pg_begin(idle: Bool, conn: Pg.Conn, cache: PgCache, sp: U32, context: String) -> IO(Outcome<Rows>):
  match idle:
    # A migrator waiting for the lock needs a fresh snapshot to read history.
    case True{}: run(Postgres{conn, cache, sp}, "", "BEGIN ISOLATION LEVEL READ COMMITTED", Nil{}, 0)
    case False{}: IO.pure(Outcome<Rows>, Bad{Postgres{conn, cache, sp}, context ++ " requires an idle connection"})

def begin(db: Db) -> IO(Outcome<Rows>):
  match db:
    case SQLite{id, sp}: run(SQLite{id, sp}, "BEGIN", "", Nil{}, 0)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}, cache, sp}:
      pg_begin(U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, "transaction")

# PostgreSQL accepts a nested BEGIN with a warning. Check ReadyForQuery's
# transaction status before letting the runner take ownership of a transaction.
def begin_migration(db: Db) -> IO(Outcome<Rows>):
  match db:
    case SQLite{id, sp}: run(SQLite{id, sp}, "BEGIN IMMEDIATE", "", Nil{}, 0)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}, cache, sp}:
      pg_begin(U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, "migration")

def rolled_back(-A: Data, reason: String, result: Outcome<Rows>) -> Outcome<A>:
  match result:
    case Good{db, _}: Bad{db, reason}
    case Bad{db, extra}: Bad{db, reason ++ " (rollback: " ++ extra ++ ")"}
    case Disconnected{extra}: Disconnected{reason ++ " (rollback: " ++ extra ++ ")"}

def rollback_active(-A: Data, idle: Bool, conn: Pg.Conn, cache: PgCache, sp: U32, reason: String) -> IO(Outcome<A>):
  match idle:
    case True{}: IO.pure(Outcome<A>, Bad{Postgres{conn, cache, sp}, reason})
    case False{}:
      do IO<Outcome<A>>:
        result : Outcome<Rows> <- run(Postgres{conn, cache, sp}, "", "ROLLBACK", Nil{}, 0)
        return rolled_back(A, reason, result)

def rollback(-A: Data, db: Db, reason: String) -> IO(Outcome<A>):
  match db:
    case SQLite{id, sp}:
      do IO<Outcome<A>>:
        result : Outcome<Rows> <- run(SQLite{id, sp}, "ROLLBACK", "", Nil{}, 0)
        return rolled_back(A, reason, result)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}, cache, sp}:
      rollback_active(A, U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, reason)

def committed(-A: Data, value: A, result: Outcome<Rows>) -> IO(Outcome<A>):
  match result:
    case Good{db, _}: IO.pure(Outcome<A>, Good{db, value})
    # SQLite can leave a transaction open after a deferred constraint fails at
    # COMMIT. PostgreSQL rolls back automatically and reports idle status 'I' (73).
    case Bad{db, reason}: rollback(A, db, reason)
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def commit(-A: Data, db: Db, value: A) -> IO(Outcome<A>):
  do IO<Outcome<A>>:
    result : Outcome<Rows> <- run(db, "COMMIT", "COMMIT", Nil{}, 0)
    committed(A, value, result)

# PostgreSQL COMMIT in an aborted transaction succeeds with a ROLLBACK tag.
# Do not report that as success if a callback swallowed the original failure.
def pg_commit(-A: Data, status: U32, conn: Pg.Conn, cache: PgCache, sp: U32, value: A) -> IO(Outcome<A>):
  match status:
    case 84: commit(A, Postgres{conn, cache, sp}, value)
    case 69: rollback(A, Postgres{conn, cache, sp}, "transaction was aborted before commit")
    case _: IO.pure(Outcome<A>, Bad{Postgres{conn, cache, sp}, "transaction ended before commit"})

def commit_owned(-A: Data, db: Db, value: A) -> IO(Outcome<A>):
  match db:
    case SQLite{id, sp}: commit(A, SQLite{id, sp}, value)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}, cache, sp}:
      pg_commit(A, status, Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, value)

def transaction_finished(-A: Data, result: Outcome<A>) -> IO(Outcome<A>):
  match result:
    case Good{db, value}: commit_owned(A, db, value)
    case Bad{db, reason}: rollback(A, db, reason)
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def transaction_started(-A: Data, result: Outcome<Rows>, action: Action(A)) -> IO(Outcome<A>):
  match result:
    case Good{db, _}:
      do IO<Outcome<A>>:
        result : Outcome<A> <- action(db)
        transaction_finished(A, result)
    # A failed BEGIN does not grant ownership of an existing transaction.
    case Bad{db, reason}: IO.pure(Outcome<A>, Bad{db, reason})
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def transact(-A: Data, start: Action(Rows), action: Action(A), db: Db) -> IO(Outcome<A>):
  do IO<Outcome<A>>:
    result : Outcome<Rows> <- start(db)
    transaction_started(A, result, action)

# The action must leave transaction control to this wrapper. A successful action
# commits; a failed action or commit rolls back. A failed BEGIN leaves db alone.
def transaction(-A: Data, action: Action(A), db: Db) -> IO(Outcome<A>):
  transact(A, begin, action, db)

def sp_tail_ok(s: String, +left: U32) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{+c, rest}:
      U32.is_ne(left, 0) && (Char.is_alpha(c) || Char.is_digit(c) || Char.is_eq(c, '_'))
        && sp_tail_ok(rest, (left - 1 : U32))

def valid_savepoint_name(name: String) -> Bool:
  match name:
    case SNil{}: False{}
    case SCon{+c, rest}: (Char.is_alpha(c) || Char.is_eq(c, '_')) && sp_tail_ok(rest, 62)

def sp_released_after_rollback(-A: Data, reason: String, r: Outcome<Rows>) -> Outcome<A>:
  match r:
    case Good{db, _}: Bad{db, reason}
    case Bad{db, extra}: Bad{db, reason ++ " (release savepoint: " ++ extra ++ ")"}
    case Disconnected{extra}: Disconnected{reason ++ " (release savepoint: " ++ extra ++ ")"}

def sp_rolled_back(-A: Data, name: String, reason: String, r: Outcome<Rows>) -> IO(Outcome<A>):
  match r:
    case Good{db, _}:
      +rel : String = "RELEASE SAVEPOINT " ++ name
      do IO<Outcome<A>>:
        r2 : Outcome<Rows> <- run(db, rel, rel, Nil{}, 0)
        return sp_released_after_rollback(A, reason, r2)
    case Bad{db, extra}: IO.pure(Outcome<A>, Bad{db, reason ++ " (rollback savepoint: " ++ extra ++ ")"})
    case Disconnected{extra}: IO.pure(Outcome<A>, Disconnected{reason ++ " (rollback savepoint: " ++ extra ++ ")"})

def sp_rollback(-A: Data, +name: String, db: Db, reason: String) -> IO(Outcome<A>):
  +rb : String = "ROLLBACK TO SAVEPOINT " ++ name
  do IO<Outcome<A>>:
    r : Outcome<Rows> <- run(db, rb, rb, Nil{}, 0)
    sp_rolled_back(A, name, reason, r)

def sp_release_done(-A: Data, name: String, value: A, r: Outcome<Rows>) -> IO(Outcome<A>):
  match r:
    case Good{db, _}: IO.pure(Outcome<A>, Good{db, value})
    case Bad{db, reason}: sp_rollback(A, name, db, reason)
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def sp_release_exec(-A: Data, +name: String, db: Db, value: A) -> IO(Outcome<A>):
  +rel : String = "RELEASE SAVEPOINT " ++ name
  do IO<Outcome<A>>:
    r : Outcome<Rows> <- run(db, rel, rel, Nil{}, 0)
    sp_release_done(A, name, value, r)

def sp_pg_release(-A: Data, status: U32, name: String, conn: Pg.Conn, cache: PgCache, sp: U32, value: A) -> IO(Outcome<A>):
  match status:
    case 84: sp_release_exec(A, name, Postgres{conn, cache, sp}, value)
    case 69: sp_rollback(A, name, Postgres{conn, cache, sp}, "savepoint transaction was aborted before release")
    case _: IO.pure(Outcome<A>, Bad{Postgres{conn, cache, sp}, "transaction ended before savepoint release"})

def sp_release(-A: Data, name: String, db: Db, value: A) -> IO(Outcome<A>):
  match db:
    case SQLite{id, sp}: sp_release_exec(A, name, SQLite{id, sp}, value)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}, cache, sp}:
      sp_pg_release(A, status, name, Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp, value)

def sp_finished(-A: Data, name: String, result: Outcome<A>) -> IO(Outcome<A>):
  match result:
    case Good{db, value}: sp_release(A, name, db, value)
    case Bad{db, reason}: sp_rollback(A, name, db, reason)
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def sp_started(-A: Data, name: String, result: Outcome<Rows>, action: Action(A)) -> IO(Outcome<A>):
  match result:
    case Good{db, _}:
      do IO<Outcome<A>>:
        r : Outcome<A> <- action(db)
        sp_finished(A, name, r)
    case Bad{db, reason}: IO.pure(Outcome<A>, Bad{db, reason})
    case Disconnected{reason}: IO.pure(Outcome<A>, Disconnected{reason})

def sp_run(-A: Data, ok: Bool, +name: String, action: Action(A), db: Db) -> IO(Outcome<A>):
  match ok:
    case False{}: IO.pure(Outcome<A>, Bad{db, "invalid savepoint name: " ++ name})
    case True{}:
      +sql : String = "SAVEPOINT " ++ name
      do IO<Outcome<A>>:
        started : Outcome<Rows> <- run(db, sql, sql, Nil{}, 0)
        sp_started(A, name, started, action)

# Run action inside a named SQL SAVEPOINT. On success it releases the savepoint;
# on Bad it rolls back to and releases the savepoint, keeping any outer transaction alive.
def savepoint(-A: Data, +name: String, action: Action(A)) -> Action(A):
  db => sp_run(A, valid_savepoint_name(name), name, action, db)

def sp_caught(-A: Data, result: Outcome<A>) -> Outcome<Result<&2, &2, String, A>>:
  match result:
    case Good{db, value}: Good{db, Done{value}}
    case Bad{db, reason}: Good{db, Fail{reason}}
    case Disconnected{reason}: Disconnected{reason}

# Like savepoint, but captures inner Bad errors as Done/Fail so an outer Action
# can handle inner rollback and continue committing the outer transaction.
def try_savepoint(-A: Data, name: String, action: Action(A)) -> Action(Result<&2, &2, String, A>):
  db => IO.bind(Outcome<A>, Outcome<Result<&2, &2, String, A>>, savepoint(A, name, action, db), r =>
    IO.pure(Outcome<Result<&2, &2, String, A>>, sp_caught(A, r)))

def next_sp_name(db: Db) -> Db & String:
  match db:
    case SQLite{id, +sp}:
      +next = (sp + 1 : U32)
      (SQLite{id, next}, "sp_" ++ U32.show(next))
    case Postgres{conn, cache, +sp}:
      +next = (sp + 1 : U32)
      (Postgres{conn, cache, next}, "sp_" ++ U32.show(next))

def nested_go(-A: Data, pair: Db & String, action: Action(A)) -> IO(Outcome<A>):
  (db2, name) = pair
  savepoint(A, name, action, db2)

# Auto-named savepoint (`sp_1`, `sp_2`, ...) safe for arbitrary nesting.
def nested(-A: Data, action: Action(A)) -> Action(A):
  db => nested_go(A, next_sp_name(db), action)

def try_nested_go(-A: Data, pair: Db & String, action: Action(A)) -> IO(Outcome<Result<&2, &2, String, A>>):
  (db2, name) = pair
  try_savepoint(A, name, action, db2)

# Auto-named savepoint that returns inner failures as Fail{msg} while preserving
# the outer transaction.
def try_nested(-A: Data, action: Action(A)) -> Action(Result<&2, &2, String, A>):
  db => try_nested_go(A, next_sp_name(db), action)

# ---- Opening connections (SQLite, PostgreSQL TCP/TLS, PostgreSQL Unix socket, DATABASE_URL)

def unix_connect(path: String, ms: U32) -> IO(Result<&1, &1, U32 & String, Socket>):
  import "./effs/unix_connect.c"
  import "./effs/unix_connect.js"

def configured(r: Outcome<Rows>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Good{db, _}: IO.pure(Result<&1, &1, String, Db>, Done{db})
    case Bad{db, error}:
      do IO<Result<&1, &1, String, Db>>:
        close(db)
        return Fail{error}
    case Disconnected{error}: IO.pure(Result<&1, &1, String, Db>, Fail{error})

def pg_bytea_configured(r: Outcome<Rows>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Good{db, _}:
      do IO<Result<&1, &1, String, Db>>:
        r2 : Outcome<Rows> <- run(db, "", "SET bytea_output TO 'hex'", Nil{}, 0)
        configured(r2)
    case Bad{db, error}:
      do IO<Result<&1, &1, String, Db>>:
        close(db)
        return Fail{error}
    case Disconnected{error}: IO.pure(Result<&1, &1, String, Db>, Fail{error})

# The protocol transports SQL, parameters and results as UTF-8, and BYTEA as
# canonical hex (\x...), including when the server uses other defaults.
def pg_opened(r: Result<&1, &1, Pg.Failure, Pg.Conn>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Fail{e}: IO.pure(Result<&1, &1, String, Db>, Fail{pg_failure(e)})
    case Done{conn}:
      do IO<Result<&1, &1, String, Db>>:
        r : Outcome<Rows> <- run(Postgres{conn, empty_pg_cache(), 0}, "", "SET client_encoding TO 'UTF8'", Nil{}, 0)
        pg_bytea_configured(r)

type PgConfig is Data:
  PgConfig{host: String, port: U32, tls: Bool, user: String, password: String, database: String, timeout_ms: U32}

# TLS on, 10 s connect/read deadline.
def pg_config(host: String, port: U32, user: String, password: String, database: String) -> PgConfig:
  PgConfig{host, port, True{}, user, password, database, 10000}

def pg_config_of_url(u: Url.PgUrl) -> PgConfig:
  Url.PgUrl{host, port, tls, user, password, database, timeout_ms, _} = u
  PgConfig{host, port, tls, user, password, database, timeout_ms}

def pg_config_from_url_of(r: Result<&2, &2, String, Url.PgUrl>) -> Result<&2, &2, String, PgConfig>:
  match r:
    case Fail{msg}: Fail{msg}
    case Done{u}: Done{pg_config_of_url(u)}

def pg_config_from_url(url: String) -> Result<&2, &2, String, PgConfig>:
  pg_config_from_url_of(Url.parse(url))

def pg_unix_dialed(r: Result<&1, &1, U32 & String, Socket>, sock_path: String, user: String, pass: String, db: String, ms: U32) -> IO(Result<&1, &1, Pg.Failure, Pg.Conn>):
  match r:
    case Fail{(code, why)}: IO.pure(Result<&1, &1, Pg.Failure, Pg.Conn>, Fail{Pg.IoFail{code, why}})
    case Done{sock}:
      Pg.startup(Pg.Conn{False{}, sock, Codec.reader(), "unix:" ++ sock_path, ms, 0},
        pg_bytes(user), pg_bytes(pass), pg_bytes(db))

def open_postgres_unix(tls: Bool, +sock_path: String, user: String, pass: String, db: String, +ms: U32) -> IO(Result<&1, &1, String, Db>):
  match tls:
    case True{}: IO.pure(Result<&1, &1, String, Db>, Fail{"TLS verify-full is not supported for Unix domain sockets"})
    case False{}:
      do IO<Result<&1, &1, String, Db>>:
        dialed : Result<&1, &1, U32 & String, Socket> <- unix_connect(sock_path, ms)
        started : Result<&1, &1, Pg.Failure, Pg.Conn> <- pg_unix_dialed(dialed, sock_path, user, pass, db, ms)
        pg_opened(started)

def open_postgres_dispatch(unix_opt: Maybe<&2, String>, host: String, port: U32, tls: Bool, user: String, pass: String, db: String, ms: U32) -> IO(Result<&1, &1, String, Db>):
  match unix_opt:
    case Some{sock_path}: open_postgres_unix(tls, sock_path, user, pass, db, ms)
    case None{}:
      do IO<Result<&1, &1, String, Db>>:
        r : Result<&1, &1, Pg.Failure, Pg.Conn> <- Pg.connect(Pg.Config{host, port, tls, pg_bytes(user), pg_bytes(pass), pg_bytes(db), ms})
        pg_opened(r)

def open_postgres(cfg: Pg.Config) -> IO(Result<&1, &1, String, Db>):
  Pg.Config{+host, +port, tls, user, pass, db, ms} = cfg
  open_postgres_dispatch(Url.unix_socket_path(host, port), host, port, tls, user, pass, db, ms)

def open_postgres_config(cfg: PgConfig) -> IO(Result<&1, &1, String, Db>):
  PgConfig{host, port, tls, user, password, database, timeout_ms} = cfg
  open_postgres(Pg.Config{host, port, tls, user, password, database, timeout_ms})

def open_postgres_params(host: String, port: U32, tls: Bool, user: String, password: String, database: String, timeout_ms: U32) -> IO(Result<&1, &1, String, Db>):
  open_postgres(Pg.Config{host, port, tls, user, password, database, timeout_ms})

def open_postgres_url_parsed(r: Result<&2, &2, String, PgConfig>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Fail{msg}: IO.pure(Result<&1, &1, String, Db>, Fail{msg})
    case Done{cfg}: open_postgres_config(cfg)

def open_postgres_url(url: String) -> IO(Result<&1, &1, String, Db>):
  open_postgres_url_parsed(pg_config_from_url(url))

# Foreign keys are per connection in SQLite. Enable them before any transaction.
def sqlite_opened(r: Result<&1, &1, U32 & String, U32>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Fail{e}: IO.pure(Result<&1, &1, String, Db>, Fail{sqlite_message(e)})
    case Done{db}:
      do IO<Result<&1, &1, String, Db>>:
        r : Outcome<Rows> <- run(SQLite{db, 0}, "PRAGMA foreign_keys = ON", "", Nil{}, 0)
        configured(r)

def open_sqlite(path: String) -> IO(Result<&1, &1, String, Db>):
  do IO<Result<&1, &1, String, Db>>:
    r : Result<&1, &1, U32 & String, U32> <- S.db.open(path)
    sqlite_opened(r)

def configured_unit(r: Outcome<Unit>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Good{db, _}: IO.pure(Result<&1, &1, String, Db>, Done{db})
    case Bad{db, error}:
      do IO<Result<&1, &1, String, Db>>:
        close(db)
        return Fail{error}
    case Disconnected{error}: IO.pure(Result<&1, &1, String, Db>, Fail{error})

def apply_busy_timeout(valid: Bool, id: U32, sp: U32, ms: U32) -> IO(Outcome<Unit>):
  match valid:
    case True{}: discard(SQLite{id, sp}, "PRAGMA busy_timeout = " ++ U32.show(ms))
    case False{}: IO.pure(Outcome<Unit>, Bad{SQLite{id, sp}, "SQLite busy_timeout must fit signed 32-bit milliseconds"})

# Configure SQLite's lock wait time in milliseconds (0 disables waiting).
def sqlite_busy_timeout(db: Db, +ms: U32) -> IO(Outcome<Unit>):
  match db:
    case SQLite{id, sp}: apply_busy_timeout(U32.is_le(ms, 2147483647), id, sp, ms)
    case Postgres{conn, cache, sp}: IO.pure(Outcome<Unit>, Bad{Postgres{conn, cache, sp}, "busy_timeout only applies to SQLite connections"})

def sqlite_with_timeout(r: Result<&1, &1, String, Db>, ms: U32) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Fail{error}: IO.pure(Result<&1, &1, String, Db>, Fail{error})
    case Done{db}:
      do IO<Result<&1, &1, String, Db>>:
        configured_ms : Outcome<Unit> <- sqlite_busy_timeout(db, ms)
        configured_unit(configured_ms)

def open_sqlite_with_timeout(path: String, busy_timeout_ms: U32) -> IO(Result<&1, &1, String, Db>):
  do IO<Result<&1, &1, String, Db>>:
    opened : Result<&1, &1, String, Db> <- open_sqlite(path)
    sqlite_with_timeout(opened, busy_timeout_ms)

# ---- Connection Pool (Chan-backed, safe under IO.fork concurrency)

type PoolSlot is Type:
  EmptySlot{}
  LiveSlot{db: Db}

type PoolBackend is Data:
  PoolSqlite{path: String, busy_timeout_ms: U32}
  PoolPostgres{config: PgConfig}

# A shareable (`Data`) bounded connection pool for SQLite or PostgreSQL.
type Pool is Data:
  Pool{backend: PoolBackend, max_conns: U32, slots: Chan(PoolSlot)}

def pool_open_backend(backend: PoolBackend) -> IO(Result<&1, &1, String, Db>):
  match backend:
    case PoolSqlite{path, ms}: open_sqlite_with_timeout(path, ms)
    case PoolPostgres{cfg}: open_postgres_config(cfg)

def pool_close_slot(slot: PoolSlot) -> IO(Unit):
  match slot:
    case EmptySlot{}: IO.pure(Unit, Unit{})
    case LiveSlot{db}: close(db)

def pool_send_done(r: Result<&1, &1, PoolSlot, Unit>) -> IO(Unit):
  match r:
    case Done{_}: IO.pure(Unit, Unit{})
    case Fail{slot}: pool_close_slot(slot)

def pool_put_slot(slots: Chan(PoolSlot), slot: PoolSlot) -> IO(Unit):
  do IO<Unit>:
    r : Result<&1, &1, PoolSlot, Unit> <- Chan.send(PoolSlot, slots, slot)
    pool_send_done(r)

def pool_fill_empty(remaining: Nat, +slots: Chan(PoolSlot)) -> IO(Unit):
  match remaining:
    case 0n: IO.pure(Unit, Unit{})
    case 1n+rest:
      do IO<Unit>:
        pool_put_slot(slots, EmptySlot{})
        pool_fill_empty(rest, slots)

def pool_seed_first(opened: Result<&1, &1, String, Db>, backend: PoolBackend, +max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  match opened:
    case Fail{msg}: IO.pure(Result<&1, &1, String, Pool>, Fail{msg})
    case Done{db0}:
      do IO<Result<&1, &1, String, Pool>>:
        +slots : Chan(PoolSlot) <- Chan.new(PoolSlot, max_conns)
        pool_put_slot(slots, LiveSlot{db0})
        pool_fill_empty(U32.to_nat((max_conns - 1 : U32)), slots)
        return Done{Pool{backend, max_conns, slots}}

def open_pool_backend(valid: Bool, +backend: PoolBackend, max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  match valid:
    case False{}: IO.pure(Result<&1, &1, String, Pool>, Fail{"pool max_conns must be at least 1"})
    case True{}:
      do IO<Result<&1, &1, String, Pool>>:
        first : Result<&1, &1, String, Db> <- pool_open_backend(backend)
        pool_seed_first(first, backend, max_conns)

def open_pool_sqlite_with_timeout(path: String, busy_timeout_ms: U32, +max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  open_pool_backend(U32.is_gt(max_conns, 0), PoolSqlite{path, busy_timeout_ms}, max_conns)

# Default 5 s busy_timeout so concurrent pooled SQLite writers serialize cleanly.
def open_pool_sqlite(path: String, max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  open_pool_sqlite_with_timeout(path, 5000, max_conns)

def open_pool_postgres(cfg: PgConfig, +max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  open_pool_backend(U32.is_gt(max_conns, 0), PoolPostgres{cfg}, max_conns)

def open_pool_postgres_url_parsed(r: Result<&2, &2, String, PgConfig>, max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  match r:
    case Fail{msg}: IO.pure(Result<&1, &1, String, Pool>, Fail{msg})
    case Done{cfg}: open_pool_postgres(cfg, max_conns)

def open_pool_postgres_url(url: String, max_conns: U32) -> IO(Result<&1, &1, String, Pool>):
  open_pool_postgres_url_parsed(pg_config_from_url(url), max_conns)

def pool_borrow_opened(r: Result<&1, &1, String, Db>, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Done{db}: IO.pure(Result<&1, &1, String, Db>, Done{db})
    case Fail{msg}:
      do IO<Result<&1, &1, String, Db>>:
        pool_put_slot(slots, EmptySlot{})
        return Fail{msg}

def pool_borrow_fresh(backend: PoolBackend, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  do IO<Result<&1, &1, String, Db>>:
    opened : Result<&1, &1, String, Db> <- pool_open_backend(backend)
    pool_borrow_opened(opened, slots)

def pool_check_pg_idle(quiet: Bool, tls: Bool, sock: Socket, rd: Codec.Reader, key: String, ms: U32, status: U32, cache: PgCache, sp: U32, backend: PoolBackend, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  match quiet:
    case True{}: IO.pure(Result<&1, &1, String, Db>, Done{Postgres{Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp}})
    case False{}:
      do IO<Result<&1, &1, String, Db>>:
        close(Postgres{Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp})
        pool_borrow_fresh(backend, slots)

def pool_check_pg_pair(pair: Socket & Bool, tls: Bool, rd: Codec.Reader, key: String, ms: U32, status: U32, cache: PgCache, sp: U32, backend: PoolBackend, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  (sock2, quiet) = pair
  pool_check_pg_idle(quiet, tls, sock2, rd, key, ms, status, cache, sp, backend, slots)

def pool_validate_live(db: Db, backend: PoolBackend, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  match db:
    case SQLite{id, sp}: IO.pure(Result<&1, &1, String, Db>, Done{SQLite{id, sp}})
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp}:
      do IO<Result<&1, &1, String, Db>>:
        pair : Socket & Bool <- Wire.idle(sock)
        pool_check_pg_pair(pair, tls, rd, key, ms, status, cache, sp, backend, slots)

def pool_borrow_slot(got: Maybe<&1, PoolSlot>, backend: PoolBackend, slots: Chan(PoolSlot)) -> IO(Result<&1, &1, String, Db>):
  match got:
    case None{}: IO.pure(Result<&1, &1, String, Db>, Fail{"connection pool is closed"})
    case Some{EmptySlot{}}: pool_borrow_fresh(backend, slots)
    case Some{LiveSlot{db}}: pool_validate_live(db, backend, slots)

# Borrow a connection from the pool, waiting if all max_conns slots are in use.
# Stale idle Postgres connections are transparently replaced before returning.
def pool_borrow(pool: Pool) -> IO(Result<&1, &1, String, Db>):
  Pool{backend, _, +slots} = pool
  do IO<Result<&1, &1, String, Db>>:
    got : Maybe<&1, PoolSlot> <- Chan.recv(PoolSlot, slots)
    pool_borrow_slot(got, backend, slots)

def pool_replaced(r: Result<&1, &1, String, Db>, slots: Chan(PoolSlot)) -> IO(Unit):
  match r:
    case Done{db}: pool_put_slot(slots, LiveSlot{db})
    case Fail{_}: pool_put_slot(slots, EmptySlot{})

# Return a slot to the pool after a connection broke (R.Disconnected), opening a
# fresh replacement connection or returning EmptySlot so capacity is never lost.
def pool_discard(pool: Pool) -> IO(Unit):
  Pool{backend, _, slots} = pool
  do IO<Unit>:
    fresh : Result<&1, &1, String, Db> <- pool_open_backend(backend)
    pool_replaced(fresh, slots)

def pool_release_pg_clean(clean: Bool, conn: Pg.Conn, cache: PgCache, sp: U32, slots: Chan(PoolSlot)) -> IO(Unit):
  match clean:
    case True{}: pool_put_slot(slots, LiveSlot{Postgres{conn, cache, sp}})
    case False{}:
      do IO<Unit>:
        close(Postgres{conn, cache, sp})
        pool_put_slot(slots, EmptySlot{})

def pool_release_pg_pair(pair: Socket & Bool, pending: U32, tls: Bool, rd: Codec.Reader, key: String, ms: U32, +status: U32, cache: PgCache, sp: U32, slots: Chan(PoolSlot)) -> IO(Unit):
  (sock2, quiet) = pair
  clean = quiet && U32.is_zero(pending) && U32.is_eq(status, 73)
  pool_release_pg_clean(clean, Pg.Conn{tls, sock2, rd, key, ms, status}, cache, sp, slots)

def pool_release_pg_rd(r: Codec.Reader & U32, tls: Bool, sock: Socket, key: String, ms: U32, status: U32, cache: PgCache, sp: U32, slots: Chan(PoolSlot)) -> IO(Unit):
  (rd2, pending) = r
  do IO<Unit>:
    pair : Socket & Bool <- Wire.idle(sock)
    pool_release_pg_pair(pair, pending, tls, rd2, key, ms, status, cache, sp, slots)

# Return a live connection to the pool. Any Postgres connection left inside a
# transaction, with unread bytes, or closed by the server is closed and replaced.
def pool_release(pool: Pool, db: Db) -> IO(Unit):
  match pool db:
    case Pool{_, _, slots} SQLite{id, sp}:
      pool_put_slot(slots, LiveSlot{SQLite{id, sp}})
    case Pool{_, _, slots} Postgres{Pg.Conn{tls, sock, rd, key, ms, status}, cache, sp}:
      pool_release_pg_rd(Codec.pending(rd), tls, sock, key, ms, status, cache, sp, slots)

def pool_with_ran(-A: Data, pool: Pool, result: Outcome<A>) -> IO(Result<&2, &2, String, A>):
  match result:
    case Good{db, value}:
      do IO<Result<&2, &2, String, A>>:
        pool_release(pool, db)
        return Done{value}
    case Bad{db, msg}:
      do IO<Result<&2, &2, String, A>>:
        pool_release(pool, db)
        return Fail{msg}
    case Disconnected{msg}:
      do IO<Result<&2, &2, String, A>>:
        pool_discard(pool)
        return Fail{msg}

def pool_with_borrowed(-A: Data, pool: Pool, action: Action(A), borrowed: Result<&1, &1, String, Db>) -> IO(Result<&2, &2, String, A>):
  match borrowed:
    case Fail{msg}: IO.pure(Result<&2, &2, String, A>, Fail{msg})
    case Done{db}:
      do IO<Result<&2, &2, String, A>>:
        result : Outcome<A> <- action(db)
        pool_with_ran(A, pool, result)

# Borrow a connection, run action, and return or replace the connection safely.
def pool_with(-A: Data, +pool: Pool, action: Action(A)) -> IO(Result<&2, &2, String, A>):
  do IO<Result<&2, &2, String, A>>:
    borrowed : Result<&1, &1, String, Db> <- pool_borrow(pool)
    pool_with_borrowed(A, pool, action, borrowed)

def pool_drain_go(remaining: Nat, +slots: Chan(PoolSlot), got: Maybe<&1, PoolSlot>) -> IO(Unit):
  match remaining got:
    case _ None{}: IO.pure(Unit, Unit{})
    case 0n Some{slot}: pool_close_slot(slot)
    case 1n+rest Some{slot}:
      do IO<Unit>:
        pool_close_slot(slot)
        next : Maybe<&1, PoolSlot> <- Chan.recv(PoolSlot, slots)
        pool_drain_go(rest, slots, next)

def pool_drain(remaining: Nat, +slots: Chan(PoolSlot)) -> IO(Unit):
  match remaining:
    case 0n: IO.pure(Unit, Unit{})
    case 1n+rest:
      do IO<Unit>:
        got : Maybe<&1, PoolSlot> <- Chan.recv(PoolSlot, slots)
        pool_drain_go(rest, slots, got)

# Close the pool: wake waiting borrowers and close all idle connections.
# Any connection currently checked out will be closed when released.
def pool_close(pool: Pool) -> IO(Unit):
  Pool{_, max_conns, +slots} = pool
  do IO<Unit>:
    Chan.close(PoolSlot, slots)
    pool_drain(U32.to_nat(max_conns), slots)
