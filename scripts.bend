import Base
import ./model.bend as M

def Strings() -> Data:
  List<&2, String>

type Migration is Data:
  Migration{version: U32, name: String, source: String, statements: Strings}

def History() -> Data:
  List<&2, Migration>

def require(ok: Bool, reason: String) -> M.Checked(Unit):
  M.require(ok, reason)

type TriviaMode is Data:
  Plain{}
  LineComment{}
  BlockComment{}

# Inspect only the leading keywords. Keep the original comments and newlines
# in the executed SQL, since PostgreSQL uses newlines between string literals.
def skip_trivia_go(s: String, mode: TriviaMode) -> String:
  match s mode:
    case SNil{} _: ""
    case SCon{Chr{10}, t} LineComment{}: skip_trivia_go(t, Plain{})
    case SCon{_, t} LineComment{}: skip_trivia_go(t, LineComment{})
    case SCon{Chr{42}, SCon{Chr{47}, t}} BlockComment{}: skip_trivia_go(t, Plain{})
    case SCon{_, t} BlockComment{}: skip_trivia_go(t, BlockComment{})
    case SCon{Chr{45}, SCon{Chr{45}, t}} Plain{}: skip_trivia_go(t, LineComment{})
    case SCon{Chr{47}, SCon{Chr{42}, t}} Plain{}: skip_trivia_go(t, BlockComment{})
    case SCon{Chr{32}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{Chr{10}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{Chr{9}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{Chr{13}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{Chr{11}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{Chr{12}, t} Plain{}: skip_trivia_go(t, Plain{})
    case SCon{c, t} _: SCon{c, t}

def skip_trivia(s: String) -> String:
  skip_trivia_go(s, Plain{})

def word_part(+c: Char) -> Bool:
  Char.is_alpha(c) || Char.is_digit(c) || Char.is_eq(c, '_') || U32.is_ge(Char.to_u32(c), 128)

def first_word_step(part: Bool, c: Char, acc: String) -> Bool & String:
  match part:
    case True{}: (False{}, SCon{Char.to_upper(c), acc})
    case False{}: (True{}, acc)

def first_word_go(s: String, state: Bool & String) -> String:
  match s state:
    case _ Tuple{True{}, acc}: String.reverse(acc)
    case SNil{} Tuple{_, acc}: String.reverse(acc)
    case SCon{+c, t} Tuple{False{}, acc}:
      first_word_go(t, first_word_step(word_part(c), c, acc))

def first_word(s: String) -> String:
  first_word_go(s, (False{}, ""))

def after_word(s: String, word: String) -> String:
  skip_trivia(String.drop(s, String.length(word)))

def table_or_view(+s: String) -> Bool:
  String.eq(s, "TABLE") || String.eq(s, "VIEW")

def create_allowed(+kind: String, +s: String) -> Bool:
  table_or_view(kind) || String.eq(kind, "INDEX") ||
    (String.eq(kind, "UNIQUE") && String.eq(first_word(after_word(s, "UNIQUE")), "INDEX")) ||
    ((String.eq(kind, "TEMP") || String.eq(kind, "TEMPORARY")) && table_or_view(first_word(after_word(s, kind))))

def table_index_or_view(+s: String) -> Bool:
  table_or_view(s) || String.eq(s, "INDEX")

def allowed(+first: String, s: String) -> Bool:
  match first:
    case "CREATE":
      +tail = after_word(s, "CREATE")
      create_allowed(first_word(tail), tail)
    case "ALTER": table_index_or_view(first_word(after_word(s, "ALTER")))
    case "DROP": table_index_or_view(first_word(after_word(s, "DROP")))
    case "INSERT": True{}
    case "UPDATE": True{}
    case "DELETE": True{}
    case _: False{}

def admit(sql: String, acc: Strings) -> M.Checked(Strings):
  match sql:
    case SNil{}: Done{acc}
    case SCon{c, t}:
      +statement : String = SCon{c, t}
      +first = first_word(statement)
      do M.Checked<Strings>:
        M.require(allowed(first, statement), "unsupported migration statement starting with " ++ first)
        return statement <> acc

def finish_stmt(buf: String, acc: Strings) -> M.Checked(Strings):
  admit(skip_trivia(String.reverse(String.trim_start(buf))), acc)

# Split one character per step. Pending delimiters stay in the state, avoiding
# the compiler expansion from matching deep source strings against every mode.
type ScanMode is Data:
  SqlPlain{}
  Prefix{code: U32}
  Quoted{delimiter: U32}
  QuoteEnd{delimiter: U32}
  SqlLine{}
  SqlLineCR{}
  SqlBlock{}
  SqlBlockSlash{}
  SqlBlockStar{}

type SplitScan is Data:
  SplitScan{mode: ScanMode, reversed: String, statements: Strings}
  SplitErr{msg: String}

def keep(mode: ScanMode, c: Char, buf: String, acc: Strings) -> SplitScan:
  SplitScan{mode, SCon{c, buf}, acc}

def finish_semicolon(res: M.Checked(Strings)) -> SplitScan:
  match res:
    case Done{next}: SplitScan{SqlPlain{}, "", next}
    case Fail{msg}: SplitErr{msg}

def plain_code(code: U32, c: Char, buf: String, acc: Strings) -> SplitScan:
  match code:
    case 45: keep(Prefix{45}, c, buf, acc) # '-'
    case 47: keep(Prefix{47}, c, buf, acc) # '/'
    case 58: keep(Prefix{58}, c, buf, acc) # ':'
    case 39: keep(Quoted{39}, c, buf, acc) # '\''
    case 34: keep(Quoted{34}, c, buf, acc) # '"'
    case 59: finish_semicolon(finish_stmt(buf, acc)) # ';'
    case 63: SplitErr{"parameters are unsupported in migrations"} # '?'
    case 64: SplitErr{"parameters are unsupported in migrations"} # '@'
    case 36: SplitErr{"dollar quoting and parameters are unsupported in migrations"} # '$'
    case 91: SplitErr{"use double quotes for migration identifiers"} # '['
    case 96: SplitErr{"use double quotes for migration identifiers"} # '`'
    case _: keep(SqlPlain{}, c, buf, acc)

def plain_char(+c: Char, buf: String, acc: Strings) -> SplitScan:
  plain_code(Char.to_u32(c), c, buf, acc)

def prefix_pair(paired: Bool, mode: ScanMode, c: Char, buf: String, acc: Strings) -> SplitScan:
  match paired:
    case True{}: keep(mode, c, buf, acc)
    case False{}: plain_char(c, buf, acc)

def colon_pair(paired: Bool, c: Char, buf: String, acc: Strings) -> SplitScan:
  match paired:
    case True{}: keep(SqlPlain{}, c, buf, acc)
    case False{}: SplitErr{"parameters are unsupported in migrations"}

def prefix_char(code: U32, +c: Char, buf: String, acc: Strings) -> SplitScan:
  match code:
    case 45: prefix_pair(Char.is_eq(c, '-'), SqlLine{}, c, buf, acc)
    case 47: prefix_pair(Char.is_eq(c, '*'), SqlBlock{}, c, buf, acc)
    case _: colon_pair(Char.is_eq(c, ':'), c, buf, acc)

def quoted_step(is_backslash: Bool, is_delim: Bool, delimiter: U32, c: Char, buf: String, acc: Strings) -> SplitScan:
  match is_backslash is_delim:
    case True{} _: SplitErr{"backslash escapes in migration literals are unsupported"}
    case False{} True{}: keep(QuoteEnd{delimiter}, c, buf, acc)
    case False{} False{}: keep(Quoted{delimiter}, c, buf, acc)

def quoted_char(+delimiter: U32, +c: Char, buf: String, acc: Strings) -> SplitScan:
  +code = Char.to_u32(c)
  quoted_step(U32.is_eq(delimiter, 39) && U32.is_eq(code, 92), U32.is_eq(code, delimiter), delimiter, c, buf, acc)

def quote_end(doubled: Bool, delimiter: U32, c: Char, buf: String, acc: Strings) -> SplitScan:
  match doubled:
    case True{}: keep(Quoted{delimiter}, c, buf, acc)
    case False{}: plain_char(c, buf, acc)

def line_code(code: U32, c: Char, buf: String, acc: Strings) -> SplitScan:
  match code:
    case 10: keep(SqlPlain{}, c, buf, acc)
    case 13: keep(SqlLineCR{}, c, buf, acc)
    case _: keep(SqlLine{}, c, buf, acc)

def line_cr(newline: Bool, c: Char, buf: String, acc: Strings) -> SplitScan:
  match newline:
    case True{}: keep(SqlPlain{}, c, buf, acc)
    case False{}: SplitErr{"use LF or CRLF to end a SQL line comment"}

def block_code(code: U32, c: Char, buf: String, acc: Strings) -> SplitScan:
  match code:
    case 42: keep(SqlBlockStar{}, c, buf, acc) # '*'
    case 47: keep(SqlBlockSlash{}, c, buf, acc) # '/'
    case _: keep(SqlBlock{}, c, buf, acc)

def block_slash(nested: Bool, +c: Char, buf: String, acc: Strings) -> SplitScan:
  match nested:
    case True{}: SplitErr{"nested block comments are unsupported"}
    case False{}: block_code(Char.to_u32(c), c, buf, acc)

def block_star(closed: Bool, +c: Char, buf: String, acc: Strings) -> SplitScan:
  match closed:
    case True{}: keep(SqlPlain{}, c, buf, acc)
    case False{}: block_code(Char.to_u32(c), c, buf, acc)

def split_step(mode: ScanMode, +c: Char, buf: String, acc: Strings) -> SplitScan:
  match mode:
    case SqlPlain{}: plain_char(c, buf, acc)
    case Prefix{code}: prefix_char(code, c, buf, acc)
    case Quoted{q}: quoted_char(q, c, buf, acc)
    case QuoteEnd{+q}: quote_end(U32.is_eq(Char.to_u32(c), q), q, c, buf, acc)
    case SqlLine{}: line_code(Char.to_u32(c), c, buf, acc)
    case SqlLineCR{}: line_cr(Char.is_eq(c, Chr{10}), c, buf, acc)
    case SqlBlock{}: block_code(Char.to_u32(c), c, buf, acc)
    case SqlBlockSlash{}: block_slash(Char.is_eq(c, '*'), c, buf, acc)
    case SqlBlockStar{}: block_star(Char.is_eq(c, '/'), c, buf, acc)

def end_state(mode: ScanMode) -> M.Checked(Unit):
  match mode:
    case Quoted{_}: Fail{"unterminated quoted token in migration"}
    case SqlBlock{}: Fail{"unterminated block comment in migration"}
    case SqlBlockSlash{}: Fail{"unterminated block comment in migration"}
    case SqlBlockStar{}: Fail{"unterminated block comment in migration"}
    case SqlLineCR{}: Fail{"use LF or CRLF to end a SQL line comment"}
    case Prefix{58}: Fail{"parameters are unsupported in migrations"}
    case _: Done{Unit{}}

def split_finish(mode: ScanMode, buf: String, acc: Strings) -> M.Checked(Strings):
  do M.Checked<Strings>:
    end_state(mode)
    stmts : Strings <- finish_stmt(buf, acc)
    return List.reverse(&2, String, stmts)

def split_chars(s: String, state: SplitScan) -> M.Checked(Strings):
  match s state:
    case _ SplitErr{msg}: Fail{msg}
    case SNil{} SplitScan{mode, buf, acc}: split_finish(mode, buf, acc)
    case SCon{Chr{0}, _} _: Fail{"NUL in migration"}
    case SCon{c, tail} SplitScan{mode, buf, acc}:
      split_chars(tail, split_step(mode, c, buf, acc))

def version(parsed: Maybe<&2, U32>) -> M.Checked(U32):
  match parsed:
    case None{}: Fail{"invalid migration version"}
    case Some{0}: Fail{"migration versions start at 1"}
    case Some{v}: Done{v}

def slug(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{+c, t}: (Char.is_alpha(c) || Char.is_digit(c) || Char.is_eq(c, '_') || Char.is_eq(c, '-')) && slug(t)

def numbered_parts(parts: Strings) -> M.Checked(U32):
  match parts:
    case prefix <> label <> tail:
      +descr = String.join(label <> tail, "_")
      +stem = String.reverse(String.drop(String.reverse(descr), 4n))
      do M.Checked<U32>:
        M.require(String.ends_with(descr, ".sql") && Bool.not(String.is_empty(stem)) && slug(stem), "expected VERSION_description.sql")
        version(U32.read(prefix))
    case _: Fail{"expected VERSION_description.sql"}

def parse(+name: String, +source: String) -> M.Checked(Migration):
  do M.Checked<Migration>:
    v : U32 <- numbered_parts(String.split(name, '_'))
    +stmts : Strings <- split_chars(M.strip_bom(source), SplitScan{SqlPlain{}, "", Nil{}})
    M.require(Bool.not(List.is_empty(&2, String, stmts)), "empty migration")
    return Migration{v, name, source, stmts}

def before(a: Migration, b: Migration) -> Bool:
  Migration{x, _, _, _} = a
  Migration{y, _, _, _} = b
  U32.is_le(x, y)

def unique(xs: History, previous: U32) -> M.Checked(Unit):
  match xs:
    case Nil{}: Done{Unit{}}
    case Migration{+v, name, _, _} <> rest:
      do M.Checked<Unit>:
        M.require(U32.is_gt(v, previous), "duplicate migration version in " ++ name)
        unique(rest, v)

def ordered(xs: History) -> M.Checked(History):
  +all = List.sort(~Migration, ~before, xs)
  do M.Checked<History>:
    unique(all, 0)
    return all

type DownMigration is Data:
  DownMigration{version: U32, name: String, down_name: String, statements: Strings}

def DownHistory() -> Data:
  List<&2, DownMigration>

def is_down_file(name: String) -> Bool:
  String.ends_with(name, ".down.sql")

def down_name(up_name: String) -> String:
  String.reverse(String.drop(String.reverse(up_name), 4n)) ++ ".down.sql"

def parse_down(+up_name: String, +source: String) -> M.Checked(DownMigration):
  do M.Checked<DownMigration>:
    v : U32 <- numbered_parts(String.split(up_name, '_'))
    +stmts : Strings <- split_chars(M.strip_bom(source), SplitScan{SqlPlain{}, "", Nil{}})
    M.require(Bool.not(List.is_empty(&2, String, stmts)), "empty down migration")
    return DownMigration{v, up_name, down_name(up_name), stmts}
