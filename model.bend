import Base

type SqlType is Data:
  SqlInt{}
  SqlText{}
  SqlBool{}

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

def same_kind(a: SqlType, b: SqlType) -> Bool:
  match a b:
    case SqlInt{} SqlInt{}: True{}
    case SqlText{} SqlText{}: True{}
    case SqlBool{} SqlBool{}: True{}
    case _ _: False{}

def strip_bom(s: String) -> String:
  match s:
    case SCon{Chr{65279}, t}: t
    case text: text

def push(s: String, acc: String) -> String:
  String.reverse.go(s, acc)
