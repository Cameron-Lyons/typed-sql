# Database sessions and typed parameter binding for generated queries.
import Base
import bend-kit-sqlite@0.1.0.1/sqlite.bend as S
import bend-kit-postgres@0.3.1.1/postgres.bend as Pg
import bend-kit-postgres@0.3.1.1/codec.bend as Codec
import bend-kit-bytes@0.3.3.1/bytes.bend as Bytes
import bend-kit-encoding@0.5.0.1/encoding.bend as Enc
import ./rows.bend as RowData
import ./decode.bend as D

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

type Db is Type:
  SQLite{db: U32}
  Postgres{conn: Pg.Conn}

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
    case SQLite{id}:
      do IO<Unit>:
        r : Result<&1, &1, U32 & String, Unit> <- S.db.close(id)
        return ignore_sqlite_close(r)
    case Postgres{conn}: Pg.close(conn)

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

def sqlite_finished(r: Result<&1, &1, U32 & String, Rows>, finalized: Result<&1, &1, U32 & String, Unit>, db: U32) -> Outcome<Rows>:
  match r finalized:
    case Fail{e} _: Bad{SQLite{db}, sqlite_message(e)}
    case Done{rows} Fail{e}: Bad{SQLite{db}, sqlite_message(e)}
    case Done{rows} Done{_}: Good{SQLite{db}, rows}

def sqlite_prepared(r: Result<&1, &1, U32 & String, U32>, db: U32, params: Params, output: Output) -> IO(Outcome<Rows>):
  match r:
    case Fail{e}: IO.pure(Outcome<Rows>, Bad{SQLite{db}, sqlite_message(e)})
    case Done{+stmt}:
      do IO<Outcome<Rows>>:
        result : Result<&1, &1, U32 & String, Rows> <- execute_stmt(stmt, params, output)
        finalized : Result<&1, &1, U32 & String, Unit> <- S.stmt.finalize(stmt)
        return sqlite_finished(result, finalized, db)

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

def pg_check_oids_go(fields: List<&1, Codec.Field>, types: ColTypes, state: D.Checked(Unit)) -> D.Checked(Unit):
  match fields types state:
    case _ _ Fail{msg}: Fail{msg}
    case Nil{} Nil{} Done{_}: Done{Unit{}}
    case Codec.Field{_, _, _, +oid, _, _, _} <> rf t <> rt Done{_}:
      pg_check_oids_go(rf, rt, pg_oid_step(pg_oid_ok(t, oid), oid))
    case _ _ Done{_}: Fail{"unexpected Postgres result column count"}

def pg_check_oids(fields: List<&1, Codec.Field>, types: ColTypes) -> D.Checked(Unit):
  pg_check_oids_go(fields, types, Done{Unit{}})

def pg_return_checked(check: D.Checked(Unit), conn: Pg.Conn, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>) -> Outcome<Rows>:
  match check:
    case Done{_}: Good{Postgres{conn}, pg_rows(rows, Nil{})}
    case Fail{msg}: Bad{Postgres{conn}, msg}

def pg_return_rows(valid: Bool, conn: Pg.Conn, rows: List<&1, List<&1, Maybe<&1, Bytes.Bytes>>>) -> Outcome<Rows>:
  match valid:
    case True{}: Good{Postgres{conn}, pg_rows(rows, Nil{})}
    case False{}: Bad{Postgres{conn}, "unexpected Postgres result column count"}

def pg_finished(r: Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply>, output: Output) -> Outcome<Rows>:
  match r output:
    case Fail{e} _: Disconnected{pg_failure(e)}
    case Done{(conn, Pg.Failed{e})} _: Bad{Postgres{conn}, pg_message(e)}
    case Done{(conn, Pg.Rows{_, _, _})} Discard{}: Good{Postgres{conn}, Nil{}}
    case Done{(conn, Pg.Rows{fields, rows, _})} Read{+width}:
      valid = Nat.is_eq(width, 0n) || Nat.is_eq(width, List.length(&1, Codec.Field, fields))
      pg_return_rows(valid, conn, rows)
    case Done{(conn, Pg.Rows{fields, rows, _})} ReadTyped{Nil{}}:
      Good{Postgres{conn}, pg_rows(rows, Nil{})}
    case Done{(conn, Pg.Rows{fields, rows, _})} ReadTyped{t <> ts}:
      pg_return_checked(pg_check_oids(fields, t <> ts), conn, rows)

def pg_execute_encoded(conn: Pg.Conn, pg_sql: String, encoded: Result<&1, &1, String, List<&1, Maybe<&1, Bytes.Bytes>>>, output: Output) -> IO(Outcome<Rows>):
  match encoded:
    case Fail{msg}: IO.pure(Outcome<Rows>, Bad{Postgres{conn}, msg})
    case Done{params}:
      do IO<Outcome<Rows>>:
        result : Result<&1, &1, Pg.Failure, Pg.Conn & Pg.Reply> <- Pg.query(conn, pg_bytes(pg_sql), params)
        return pg_finished(result, output)

def execute_params(db: Db, sqlite_sql: String, pg_sql: String, params: Params, output: Output) -> IO(Outcome<Rows>):
  match db:
    case SQLite{+id}:
      do IO<Outcome<Rows>>:
        prepared : Result<&1, &1, U32 & String, U32> <- S.stmt.prepare(id, sqlite_sql)
        sqlite_prepared(prepared, id, params, output)
    case Postgres{conn}:
      pg_execute_encoded(conn, pg_sql, pg_params(params), output)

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

def pg_begin(idle: Bool, conn: Pg.Conn, context: String) -> IO(Outcome<Rows>):
  match idle:
    # A migrator waiting for the lock needs a fresh snapshot to read history.
    case True{}: run(Postgres{conn}, "", "BEGIN ISOLATION LEVEL READ COMMITTED", Nil{}, 0)
    case False{}: IO.pure(Outcome<Rows>, Bad{Postgres{conn}, context ++ " requires an idle connection"})

def begin(db: Db) -> IO(Outcome<Rows>):
  match db:
    case SQLite{id}: run(SQLite{id}, "BEGIN", "", Nil{}, 0)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}}:
      pg_begin(U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, "transaction")

# PostgreSQL accepts a nested BEGIN with a warning. Check ReadyForQuery's
# transaction status before letting the runner take ownership of a transaction.
def begin_migration(db: Db) -> IO(Outcome<Rows>):
  match db:
    case SQLite{id}: run(SQLite{id}, "BEGIN IMMEDIATE", "", Nil{}, 0)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}}:
      pg_begin(U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, "migration")

def rolled_back(-A: Data, reason: String, result: Outcome<Rows>) -> Outcome<A>:
  match result:
    case Good{db, _}: Bad{db, reason}
    case Bad{db, extra}: Bad{db, reason ++ " (rollback: " ++ extra ++ ")"}
    case Disconnected{extra}: Disconnected{reason ++ " (rollback: " ++ extra ++ ")"}

def rollback_active(-A: Data, idle: Bool, conn: Pg.Conn, reason: String) -> IO(Outcome<A>):
  match idle:
    case True{}: IO.pure(Outcome<A>, Bad{Postgres{conn}, reason})
    case False{}:
      do IO<Outcome<A>>:
        result : Outcome<Rows> <- run(Postgres{conn}, "", "ROLLBACK", Nil{}, 0)
        return rolled_back(A, reason, result)

def rollback(-A: Data, db: Db, reason: String) -> IO(Outcome<A>):
  match db:
    case SQLite{id}:
      do IO<Outcome<A>>:
        result : Outcome<Rows> <- run(SQLite{id}, "ROLLBACK", "", Nil{}, 0)
        return rolled_back(A, reason, result)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}}:
      rollback_active(A, U32.is_eq(status, 73), Pg.Conn{tls, sock, rd, key, ms, status}, reason)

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
def pg_commit(-A: Data, status: U32, conn: Pg.Conn, value: A) -> IO(Outcome<A>):
  match status:
    case 84: commit(A, Postgres{conn}, value)
    case 69: rollback(A, Postgres{conn}, "transaction was aborted before commit")
    case _: IO.pure(Outcome<A>, Bad{Postgres{conn}, "transaction ended before commit"})

def commit_owned(-A: Data, db: Db, value: A) -> IO(Outcome<A>):
  match db:
    case SQLite{id}: commit(A, SQLite{id}, value)
    case Postgres{Pg.Conn{tls, sock, rd, key, ms, +status}}:
      pg_commit(A, status, Pg.Conn{tls, sock, rd, key, ms, status}, value)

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
        r : Outcome<Rows> <- run(Postgres{conn}, "", "SET client_encoding TO 'UTF8'", Nil{}, 0)
        pg_bytea_configured(r)

type PgConfig is Data:
  PgConfig{host: String, port: U32, tls: Bool, user: String, password: String, database: String, timeout_ms: U32}

# TLS on, 10 s connect/read deadline.
def pg_config(host: String, port: U32, user: String, password: String, database: String) -> PgConfig:
  PgConfig{host, port, True{}, user, password, database, 10000}

def open_postgres(cfg: Pg.Config) -> IO(Result<&1, &1, String, Db>):
  Pg.Config{host, port, tls, user, pass, db, ms} = cfg
  do IO<Result<&1, &1, String, Db>>:
    r : Result<&1, &1, Pg.Failure, Pg.Conn> <- Pg.connect(Pg.Config{host, port, tls, pg_bytes(user), pg_bytes(pass), pg_bytes(db), ms})
    pg_opened(r)

def open_postgres_config(cfg: PgConfig) -> IO(Result<&1, &1, String, Db>):
  PgConfig{host, port, tls, user, password, database, timeout_ms} = cfg
  open_postgres(Pg.Config{host, port, tls, user, password, database, timeout_ms})

def open_postgres_params(host: String, port: U32, tls: Bool, user: String, password: String, database: String, timeout_ms: U32) -> IO(Result<&1, &1, String, Db>):
  open_postgres(Pg.Config{host, port, tls, user, password, database, timeout_ms})

# Foreign keys are per connection in SQLite. Enable them before any transaction.
def sqlite_opened(r: Result<&1, &1, U32 & String, U32>) -> IO(Result<&1, &1, String, Db>):
  match r:
    case Fail{e}: IO.pure(Result<&1, &1, String, Db>, Fail{sqlite_message(e)})
    case Done{db}:
      do IO<Result<&1, &1, String, Db>>:
        r : Outcome<Rows> <- run(SQLite{db}, "PRAGMA foreign_keys = ON", "", Nil{}, 0)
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

def apply_busy_timeout(valid: Bool, id: U32, ms: U32) -> IO(Outcome<Unit>):
  match valid:
    case True{}: discard(SQLite{id}, "PRAGMA busy_timeout = " ++ U32.show(ms))
    case False{}: IO.pure(Outcome<Unit>, Bad{SQLite{id}, "SQLite busy_timeout must fit signed 32-bit milliseconds"})

# Configure SQLite's lock wait time in milliseconds (0 disables waiting).
def sqlite_busy_timeout(db: Db, +ms: U32) -> IO(Outcome<Unit>):
  match db:
    case SQLite{id}: apply_busy_timeout(U32.is_le(ms, 2147483647), id, ms)
    case Postgres{conn}: IO.pure(Outcome<Unit>, Bad{Postgres{conn}, "busy_timeout only applies to SQLite connections"})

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
