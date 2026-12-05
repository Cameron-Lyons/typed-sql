import Base

type SqlType is Data:
  SqlInt{}
  SqlText{}
  SqlBool{}
  SqlReal{}
  SqlBlob{}
  SqlDate{}
  SqlTimestamp{}
  SqlTimestamptz{}
  SqlDecimal{}
  SqlJson{}

type Field is Data:
  Field{name: String, kind: SqlType, nullable: Bool}

def Fields() -> Data:
  List<&2, Field>

type Table is Data:
  Table{name: String, fields: Fields, defaults: List<&2, String>, keys: List<&2, List<&2, String>>}

def Schema() -> Data:
  List<&2, Table>

type Query is Data:
  Query{name: String, sqlite_sql: String, postgres_sql: String, params: Fields, columns: Fields, bounds: List<&2, String>}

def Checked(-A: Data) -> Data:
  Result<&2, &2, String, A>

def Checked.pure(-A: Data, x: A) -> Checked(A):
  Done{x}

def Checked.bind(-A: Data, -B: Data, r: Checked(A), f: A -> Checked(B)) -> Checked(B):
  match r:
    case Done{x}: f(x)
    case Fail{msg}: Fail{msg}

def require(ok: Bool, msg: String) -> Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{msg}

def sql_type_tag(k: SqlType) -> U32:
  match k:
    case SqlInt{}: 0
    case SqlText{}: 1
    case SqlBool{}: 2
    case SqlReal{}: 3
    case SqlBlob{}: 4
    case SqlDate{}: 5
    case SqlTimestamp{}: 6
    case SqlTimestamptz{}: 7
    case SqlDecimal{}: 8
    case SqlJson{}: 9

def same_kind(a: SqlType, b: SqlType) -> Bool:
  U32.is_eq(sql_type_tag(a), sql_type_tag(b))

def is_numeric_kind(k: SqlType) -> Bool:
  match k:
    case SqlInt{}: True{}
    case SqlReal{}: True{}
    case SqlDecimal{}: True{}
    case _: False{}

def is_ordered_kind(k: SqlType) -> Bool:
  match k:
    case SqlBool{}: False{}
    case SqlJson{}: False{}
    case _: True{}

def strip_bom(s: String) -> String:
  match s:
    case SCon{Chr{65279}, t}: t
    case text: text

def push(s: String, acc: String) -> String:
  String.reverse.go(s, acc)
