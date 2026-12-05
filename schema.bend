import Base
import ./model.bend as M
import ./lexer.bend as L
import ./decode.bend as D
import ./scripts.bend as Scripts

def require(ok: Bool, msg: String) -> M.Checked(Unit):
  M.require(ok, msg)

def same_kind(a: M.SqlType, b: M.SqlType) -> Bool:
  M.same_kind(a, b)

def contains(xs: L.Tokens, name: String) -> Bool:
  List.contains(~String, ~String.eq, xs, name)

# A conservative set of SQL words for portable unquoted identifiers.
# Bucketed by first character to avoid scanning all 190 words per identifier.
def reserved_a_f(code: U32, s: String) -> Bool:
  match code:
    case 97:
      contains(["abort","action","add","after","all","alter","always","analyse","analyze","and","any","array","as","asc","asymmetric","attach","authorization","autoincrement"], s)
    case 98:
      contains(["before","begin","between","bigint","binary","bool","boolean","both","by"], s)
    case 99:
      contains(["cascade","case","cast","check","collate","collation","column","commit","concurrently","conflict","constraint","create","cross","current","current_catalog","current_date","current_role","current_schema","current_time","current_timestamp","current_user"], s)
    case 100:
      contains(["database","default","deferrable","deferred","delete","desc","detach","distinct","do","drop"], s)
    case 101:
      contains(["each","else","end","escape","except","exclude","exclusive","exists","explain"], s)
    case 102:
      contains(["fail","false","fetch","filter","first","following","for","foreign","freeze","from","full"], s)
    case _: False{}

def reserved_g_m(code: U32, s: String) -> Bool:
  match code:
    case 103:
      contains(["generated","glob","grant","group","groups"], s)
    case 104:
      contains(["having"], s)
    case 105:
      contains(["if","ignore","ilike","immediate","in","index","indexed","initially","inner","insert","instead","int","integer","intersect","into","is","isnull"], s)
    case 106:
      contains(["join"], s)
    case 107:
      contains(["key"], s)
    case 108:
      contains(["last","lateral","leading","left","like","limit","localtime","localtimestamp"], s)
    case 109:
      contains(["match","materialized"], s)
    case _: False{}

def reserved_n_s(code: U32, s: String) -> Bool:
  match code:
    case 110:
      contains(["natural","no","not","nothing","notnull","null","nulls"], s)
    case 111:
      contains(["of","offset","on","only","or","order","others","outer","over","overlaps"], s)
    case 112:
      contains(["partition","placing","plan","pragma","preceding","primary"], s)
    case 113:
      contains(["query"], s)
    case 114:
      contains(["raise","range","recursive","references","regexp","reindex","release","rename","replace","restrict","returning","right","rollback","row","rows"], s)
    case 115:
      contains(["savepoint","select","session_user","set","similar","some","symmetric","system_user"], s)
    case _: False{}

def reserved_t_w(code: U32, s: String) -> Bool:
  match code:
    case 116:
      contains(["table","table_sample","tablesample","temp","temporary","text","then","ties","to","trailing","transaction","trigger","true"], s)
    case 117:
      contains(["unbounded","union","unique","update","user","using"], s)
    case 118:
      contains(["vacuum","values","variadic","verbose","view","virtual"], s)
    case 119:
      contains(["when","where","window","with","without"], s)
    case _: False{}

def reserved_hi(low: Bool, code: U32, s: String) -> Bool:
  match low:
    case True{}: reserved_n_s(code, s)
    case False{}: reserved_t_w(code, s)

def reserved_lo(low: Bool, code: U32, s: String) -> Bool:
  match low:
    case True{}: reserved_a_f(code, s)
    case False{}: reserved_g_m(code, s)

def reserved_dispatch(first_half: Bool, +code: U32, s: String) -> Bool:
  match first_half:
    case True{}: reserved_lo(U32.is_le(code, 102), code, s)
    case False{}: reserved_hi(U32.is_le(code, 115), code, s)

def reserved(s: String) -> Bool:
  match s:
    case SNil{}: False{}
    case SCon{Chr{+code}, rest}: reserved_dispatch(U32.is_le(code, 109), code, SCon{Chr{code}, rest})

def valid_name(+name: String) -> M.Checked(Unit):
  require(L.identifier(name) && Bool.not(reserved(name)), "expected an unquoted SQL identifier, got " ++ name)

def has_field(fs: M.Fields, +name: String) -> Bool:
  match fs:
    case Nil{}: False{}
    case M.Field{n, _, _} <> t: String.eq(name, n) || has_field(t, name)

def lookup_hit(hit: Bool, n: String, kind: M.SqlType, nullable: Bool) -> Maybe<&2, M.Field>:
  match hit:
    case True{}: Some{M.Field{n, kind, nullable}}
    case False{}: None{}

def lookup_go(fs: M.Fields, +name: String, found: Maybe<&2, M.Field>) -> M.Checked(M.Field):
  match fs found:
    case _ Some{f}: Done{f}
    case Nil{} None{}: Fail{"unknown column: " ++ name}
    case M.Field{+n, kind, nullable} <> t None{}:
      lookup_go(t, name, lookup_hit(String.eq(n, name), n, kind, nullable))

def lookup(fs: M.Fields, name: String) -> M.Checked(M.Field):
  lookup_go(fs, name, None{})

def find_table_hit(hit: Bool, fs: M.Fields) -> Maybe<&2, M.Fields>:
  match hit:
    case True{}: Some{fs}
    case False{}: None{}

def find_table_go(tables: M.Schema, +name: String, found: Maybe<&2, M.Fields>) -> M.Checked(M.Fields):
  match tables found:
    case _ Some{fs}: Done{fs}
    case Nil{} None{}: Fail{"unknown table: " ++ name}
    case M.Table{n, fs, _, _} <> t None{}:
      find_table_go(t, name, find_table_hit(String.eq(n, name), fs))

def find_table(tables: M.Schema, name: String) -> M.Checked(M.Fields):
  find_table_go(tables, name, None{})

def kind(+s: String) -> M.Checked(M.SqlType):
  Bool.pick(M.Checked(M.SqlType), String.eq(s, "text"), Done{M.SqlText{}},
    Bool.pick(M.Checked(M.SqlType), String.eq(s, "integer") || String.eq(s, "int") || String.eq(s, "bigint"), Done{M.SqlInt{}},
      Bool.pick(M.Checked(M.SqlType), String.eq(s, "bool") || String.eq(s, "boolean"), Done{M.SqlBool{}},
        Bool.pick(M.Checked(M.SqlType), String.eq(s, "real") || String.eq(s, "double"), Done{M.SqlReal{}},
          Bool.pick(M.Checked(M.SqlType), String.eq(s, "blob") || String.eq(s, "bytea"), Done{M.SqlBlob{}},
            Bool.pick(M.Checked(M.SqlType), String.eq(s, "date"), Done{M.SqlDate{}},
              Bool.pick(M.Checked(M.SqlType), String.eq(s, "timestamp"), Done{M.SqlTimestamp{}},
                Bool.pick(M.Checked(M.SqlType), String.eq(s, "timestamptz"), Done{M.SqlTimestamptz{}},
                  Bool.pick(M.Checked(M.SqlType), String.eq(s, "numeric") || String.eq(s, "decimal"), Done{M.SqlDecimal{}},
                    Bool.pick(M.Checked(M.SqlType), String.eq(s, "json") || String.eq(s, "jsonb"), Done{M.SqlJson{}},
                      Fail{"unsupported SQL type: " ++ s}))))))))))

type TypeResult is Data:
  TypeResult{ty: String, kind: M.SqlType, rest: L.Tokens}

def valid_precision(p: Maybe<&2, U32>) -> Bool:
  match p:
    case Some{+n}: U32.is_gt(n, 0) && U32.is_le(n, 1000)
    case None{}: False{}

def valid_prec_scale(p: Maybe<&2, U32>, s: Maybe<&2, U32>) -> Bool:
  match p s:
    case Some{+pv} Some{+sv}: U32.is_gt(pv, 0) && U32.is_le(pv, 1000) && U32.is_le(sv, pv)
    case _ _: False{}

def parse_decimal_args(args: L.Tokens, ty: String, rest: L.Tokens) -> M.Checked(TypeResult):
  match args:
    case [p]:
      do M.Checked<TypeResult>:
        require(valid_precision(U32.read(p)), "invalid NUMERIC/DECIMAL precision")
        return TypeResult{ty, M.SqlDecimal{}, rest}
    case [p, ",", s]:
      do M.Checked<TypeResult>:
        require(valid_prec_scale(U32.read(p), U32.read(s)), "invalid NUMERIC/DECIMAL precision and scale")
        return TypeResult{ty, M.SqlDecimal{}, rest}
    case _: Fail{"expected NUMERIC(precision[, scale])"}

def parse_decimal_split(sp: L.Split, ty: String) -> M.Checked(TypeResult):
  L.Split{inside, after, _} = sp
  parse_decimal_args(inside, ty, after)

def parse_decimal_opt(ty: String, ts: L.Tokens) -> M.Checked(TypeResult):
  match ts:
    case "(" <> rest:
      do M.Checked<TypeResult>:
        sp : L.Split <- L.take_paren(rest)
        parse_decimal_split(sp, ty)
    case other: Done{TypeResult{ty, M.SqlDecimal{}, other}}

def parse_timestamp_mod(ts: L.Tokens) -> M.Checked(TypeResult):
  match ts:
    case +a <> +b <> +c <> +rest:
      +tz : Bool = String.eq(b, "time") && String.eq(c, "zone")
      Bool.pick(M.Checked(TypeResult), String.eq(a, "with") && tz,
        Done{TypeResult{"timestamptz", M.SqlTimestamptz{}, rest}},
        Bool.pick(M.Checked(TypeResult), String.eq(a, "without") && tz,
          Done{TypeResult{"timestamp", M.SqlTimestamp{}, rest}},
          Done{TypeResult{"timestamp", M.SqlTimestamp{}, a <> b <> c <> rest}}))
    case other: Done{TypeResult{"timestamp", M.SqlTimestamp{}, other}}

def parse_double_mod(ts: L.Tokens) -> M.Checked(TypeResult):
  match ts:
    case +w <> +rest:
      Bool.pick(M.Checked(TypeResult), String.eq(w, "precision"),
        Done{TypeResult{"double", M.SqlReal{}, rest}},
        Done{TypeResult{"double", M.SqlReal{}, w <> rest}})
    case Nil{}: Done{TypeResult{"double", M.SqlReal{}, Nil{}}}

def parse_type_tag(tag: U32, ty: String, rest: L.Tokens) -> M.Checked(TypeResult):
  match tag:
    case 0: parse_double_mod(rest)
    case 1: parse_timestamp_mod(rest)
    case 2: parse_decimal_opt(ty, rest)
    case _:
      do M.Checked<TypeResult>:
        +t : String = ty
        k : M.SqlType <- kind(t)
        return TypeResult{t, k, rest}

def parse_type_word(+ty: String, rest: L.Tokens) -> M.Checked(TypeResult):
  tag = Bool.pick(U32, String.eq(ty, "double"), 0,
    Bool.pick(U32, String.eq(ty, "timestamp"), 1,
      Bool.pick(U32, String.eq(ty, "numeric") || String.eq(ty, "decimal"), 2, 3)))
  parse_type_tag(tag, ty, rest)

def parse_type(ts: L.Tokens) -> M.Checked(TypeResult):
  match ts:
    case ty <> rest: parse_type_word(ty, rest)
    case Nil{}: Fail{"expected column type"}

def table_hit(hit: Bool, n: String, fs: M.Fields, defaults: L.Tokens, keys: List<&2, L.Tokens>) -> Maybe<&2, M.Table>:
  match hit:
    case True{}: Some{M.Table{n, fs, defaults, keys}}
    case False{}: None{}

def table_go(tables: M.Schema, +name: String, found: Maybe<&2, M.Table>) -> M.Checked(M.Table):
  match tables found:
    case _ Some{found_table}: Done{found_table}
    case Nil{} None{}: Fail{"unknown table: " ++ name}
    case M.Table{+n, fs, defaults, keys} <> t None{}:
      table_go(t, name, table_hit(String.eq(n, name), n, fs, defaults, keys))

def table(tables: M.Schema, name: String) -> M.Checked(M.Table):
  table_go(tables, name, None{})

def defaults_of(t: M.Table) -> L.Tokens:
  M.Table{_, _, defaults, _} = t
  defaults

def default_columns(tables: M.Schema, name: String) -> M.Checked(L.Tokens):
  do M.Checked<L.Tokens>:
    result : M.Table <- table(tables, name)
    return defaults_of(result)

def add_name(+name: String, +seen: L.Tokens) -> M.Checked(L.Tokens):
  do M.Checked<L.Tokens>:
    valid_name(name)
    require(Bool.not(contains(seen, name)), "duplicate constraint name: " ++ name)
    return name <> seen

def add_names(xs: L.Tokens, seen: L.Tokens) -> M.Checked(L.Tokens):
  match xs:
    case Nil{}: Done{seen}
    case name <> rest:
      do M.Checked<L.Tokens>:
        next : L.Tokens <- add_name(name, seen)
        add_names(rest, next)

def names_parts(xs: L.Groups, +seen: L.Tokens) -> M.Checked(L.Tokens):
  match xs:
    case Nil{}: Done{List.reverse(&2, String, seen)}
    case [+name] <> rest:
      do M.Checked<L.Tokens>:
        valid_name(name)
        require(Bool.not(contains(seen, name)), "duplicate key column: " ++ name)
        names_parts(rest, name <> seen)
    case _: Fail{"expected a nonempty list of column names"}

def column_names(ts: L.Tokens) -> M.Checked(L.Tokens):
  names_parts(L.chunks(ts, ","), Nil{})

def parenthesized(reversed: L.Tokens) -> M.Checked(L.Tokens):
  match reversed:
    case ")" <> t: Done{List.reverse(&2, String, t)}
    case _: Fail{"expected closing parenthesis"}

type Foreign is Data:
  Foreign{local: L.Tokens, target: String, remote: L.Tokens}

def Foreigns() -> Data:
  List<&2, Foreign>

def action_tail(ts: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case "cascade" <> t: Done{t}
    case "restrict" <> t: Done{t}
    case "no" <> "action" <> t: Done{t}
    case "set" <> "null" <> t: Done{t}
    case "set" <> "default" <> t: Done{t}
    case _: Fail{"expected a foreign key action"}

def reference_actions(fuel: Nat, ts: L.Tokens, +seen: L.Tokens) -> M.Checked(L.Tokens):
  match fuel ts:
    case 1n+n "on" <> +event <> rest:
      do M.Checked<L.Tokens>:
        require(String.eq(event, "delete") || String.eq(event, "update"), "expected ON DELETE or ON UPDATE")
        require(Bool.not(contains(seen, event)), "duplicate foreign key action")
        tail : L.Tokens <- action_tail(rest)
        reference_actions(n, tail, event <> seen)
    case _ "on" <> _: Fail{"incomplete foreign key action"}
    case _ _: Done{ts}

type ReferenceResult is Data:
  ReferenceResult{ref: Foreign, tail: L.Tokens}

def reference_parts(split: L.Split, local: L.Tokens, +target: String) -> M.Checked(ReferenceResult):
  match split:
    case L.Split{cols, +tail, True{}}:
      do M.Checked<ReferenceResult>:
        valid_name(target)
        remote : L.Tokens <- column_names(cols)
        rest : L.Tokens <- reference_actions(List.length(&2, String, tail), tail, Nil{})
        return ReferenceResult{Foreign{local, target, remote}, rest}
    case _: Fail{"expected closing parenthesis in REFERENCES"}

def reference(ts: L.Tokens, local: L.Tokens) -> M.Checked(ReferenceResult):
  match ts:
    case target <> "(" <> rest: reference_parts(L.split_at(rest, ")", Nil{}), local, target)
    case _: Fail{"expected REFERENCES table (columns)"}

type Options is Data:
  Options{primary: Bool, non_null: Bool, explicit_null: Bool, unique: Bool,
    default_value: Maybe<&2, L.Tokens>, refs: Foreigns, names: L.Tokens}

def with_default(value: L.Tokens, opts: Options) -> M.Checked(Options):
  match opts:
    case Options{pk, nn, nul, uq, None{}, refs, names}:
      Done{Options{pk, nn, nul, uq, Some{value}, refs, names}}
    case _: Fail{"duplicate DEFAULT"}

type OptionsResult is Data:
  OptionsResult{opts: Options, tail: L.Tokens}

def with_reference(r: ReferenceResult, opts: Options) -> M.Checked(OptionsResult):
  ReferenceResult{ref, rest} = r
  Options{pk, nn, nul, uq, defval, +refs, names} = opts
  do M.Checked<OptionsResult>:
    require(List.is_empty(&2, Foreign, refs), "duplicate column REFERENCES")
    return OptionsResult{Options{pk, nn, nul, uq, defval, ref <> refs, names}, rest}

def starts_digit(s: String) -> Bool:
  match s:
    case SCon{c, _}: Char.is_digit(c)
    case SNil{}: False{}

def default_exp_tail(+head: L.Tokens, prev: String, ts: L.Tokens) -> L.Split:
  match ts:
    case +sign <> +exp <> +rest:
      take = L.ends_with_e(prev) && L.is_exp_sign(sign) && L.digits(exp)
      Bool.pick(L.Split, take,
        L.Split{List.append(&2, String, head, [sign, exp]), rest, True{}},
        L.Split{head, sign <> exp <> rest, True{}})
    case other: L.Split{head, other, True{}}

def default_dot_tail(+num: String, ts: L.Tokens) -> L.Split:
  match ts:
    case "." <> +frac <> +rest:
      take = starts_digit(frac)
      Bool.pick(L.Split, take,
        default_exp_tail([num, ".", frac], frac, rest),
        L.Split{[num, "."], frac <> rest, True{}})
    case "." <> Nil{}: L.Split{[num, "."], Nil{}, True{}}
    case other: default_exp_tail([num], num, other)

def default_unsigned(ts: L.Tokens) -> M.Checked(L.Split):
  match ts:
    case "x" <> +lit <> +rest:
      Bool.pick(M.Checked(L.Split), String.starts_with(lit, "'"),
        Done{L.Split{["x", lit], rest, True{}}},
        Done{L.Split{["x"], lit <> rest, True{}}})
    case "." <> +frac <> rest:
      Bool.pick(M.Checked(L.Split), starts_digit(frac),
        Done{default_exp_tail([".", frac], frac, rest)},
        Fail{"expected DEFAULT literal"})
    case +value <> +rest:
      Bool.pick(M.Checked(L.Split), starts_digit(value),
        Done{default_dot_tail(value, rest)},
        Done{L.Split{[value], rest, True{}}})
    case Nil{}: Fail{"expected DEFAULT literal"}

def prepend_split_sign(sign: String, parsed: L.Split) -> L.Split:
  L.Split{val, rest, ok} = parsed
  L.Split{sign <> val, rest, ok}

def default_atom(ts: L.Tokens) -> M.Checked(L.Split):
  match ts:
    case "+" <> rest:
      do M.Checked<L.Split>:
        parsed : L.Split <- default_unsigned(rest)
        return prepend_split_sign("+", parsed)
    case "-" <> rest:
      do M.Checked<L.Split>:
        parsed : L.Split <- default_unsigned(rest)
        return prepend_split_sign("-", parsed)
    case other: default_unsigned(other)

def default_tokens(ts: L.Tokens) -> M.Checked(L.Split):
  match ts:
    case "(" <> rest: L.take_paren(rest)
    case _: default_atom(ts)

def default_step(parsed: L.Split, opts: Options) -> M.Checked(OptionsResult):
  L.Split{value, rest, _} = parsed
  do M.Checked<OptionsResult>:
    next : Options <- with_default(value, opts)
    return OptionsResult{next, rest}

# Parse one constraint before iterating. Keeping token dispatch separate from
# the Options record avoids expanding a cross product of nested match patterns.
def expected_token(ts: L.Tokens, +expected: String) -> M.Checked(L.Tokens):
  match ts:
    case h <> rest:
      do M.Checked<L.Tokens>:
        require(String.eq(h, expected), "expected " ++ expected)
        return rest
    case Nil{}: Fail{"expected " ++ expected}

def named_option(ts: L.Tokens, opts: Options) -> M.Checked(OptionsResult):
  match ts:
    case name <> +next <> t:
      Options{pk, nn, nul, uq, defval, refs, names} = opts
      do M.Checked<OptionsResult>:
        require(contains(["primary", "unique", "not", "null", "references"], next), "expected a named column constraint")
        named : L.Tokens <- add_name(name, names)
        return OptionsResult{Options{pk, nn, nul, uq, defval, refs, named}, next <> t}
    case _: Fail{"expected a named column constraint"}

def constraint_kind(+word: String) -> U32:
  Bool.pick(U32, String.eq(word, "primary"), 0,
    Bool.pick(U32, String.eq(word, "not"), 1,
      Bool.pick(U32, String.eq(word, "null"), 2,
        Bool.pick(U32, String.eq(word, "unique"), 3,
          Bool.pick(U32, String.eq(word, "default"), 4,
            Bool.pick(U32, String.eq(word, "references"), 5,
              Bool.pick(U32, String.eq(word, "constraint"), 6, 7)))))))

def constraint_tag(tag: U32, word: String, ts: L.Tokens, column: String, opts: Options) -> M.Checked(OptionsResult):
  match tag:
    case 0:
      Options{+pk, nn, +nul, uq, defval, refs, names} = opts
      do M.Checked<OptionsResult>:
        t : L.Tokens <- expected_token(ts, "key")
        require(Bool.not(pk || nul), "conflicting PRIMARY KEY")
        return OptionsResult{Options{True{}, nn, nul, uq, defval, refs, names}, t}
    case 1:
      Options{pk, +nn, +nul, uq, defval, refs, names} = opts
      do M.Checked<OptionsResult>:
        t : L.Tokens <- expected_token(ts, "null")
        require(Bool.not(nn || nul), "conflicting NOT NULL")
        return OptionsResult{Options{pk, True{}, nul, uq, defval, refs, names}, t}
    case 2:
      Options{+pk, +nn, +nul, uq, defval, refs, names} = opts
      do M.Checked<OptionsResult>:
        require(Bool.not(pk || nn || nul), "conflicting NULL")
        return OptionsResult{Options{pk, nn, True{}, uq, defval, refs, names}, ts}
    case 3:
      Options{pk, nn, nul, +uq, defval, refs, names} = opts
      do M.Checked<OptionsResult>:
        require(Bool.not(uq), "duplicate UNIQUE")
        return OptionsResult{Options{pk, nn, nul, True{}, defval, refs, names}, ts}
    case 4:
      do M.Checked<OptionsResult>:
        parsed : L.Split <- default_tokens(ts)
        default_step(parsed, opts)
    case 5:
      do M.Checked<OptionsResult>:
        parsed : ReferenceResult <- reference(ts, [column])
        with_reference(parsed, opts)
    case 6: named_option(ts, opts)
    case _: Fail{"unsupported column constraint: " ++ word}

def constraint_keyword(+word: String, ts: L.Tokens, column: String, opts: Options) -> M.Checked(OptionsResult):
  constraint_tag(constraint_kind(word), word, ts, column, opts)

def constraint_step(ts: L.Tokens, column: String, opts: Options) -> M.Checked(OptionsResult):
  match ts:
    case word <> rest: constraint_keyword(word, rest, column, opts)
    case Nil{}: Fail{"expected column constraint"}

# A sub-parser returns the unconsumed suffix; fuel bounds the iteration.
def constraints_go(fuel: Nat, +column: String, state: M.Checked(OptionsResult)) -> M.Checked(Options):
  match fuel state:
    case _ Fail{msg}: Fail{msg}
    case _ Done{OptionsResult{opts, Nil{}}}: Done{opts}
    case 0n _: Fail{"incomplete column constraint"}
    case 1n+n Done{OptionsResult{opts, h <> t}}:
      constraints_go(n, column, constraint_step(h <> t, column, opts))

def constraints(fuel: Nat, ts: L.Tokens, column: String, opts: Options) -> M.Checked(Options):
  constraints_go(fuel, column, Done{OptionsResult{opts, ts}})

def checked_ok(-A: Data, r: D.Checked(A)) -> Bool:
  match r:
    case Done{_}: True{}
    case Fail{_}: False{}

def maybe_some(-A: Data, m: Maybe<&2, A>) -> Bool:
  match m:
    case Some{_}: True{}
    case None{}: False{}

def numeric_default_ok(m: Maybe<&2, String>, is_real: Bool) -> Bool:
  match m is_real:
    case Some{s} True{}: checked_ok(D.F64, D.read_real(s))
    case Some{s} False{}: checked_ok(D.Decimal, D.read_decimal(s))
    case None{} _: False{}

def str_checked_ok(-A: Data, parse: String -> D.Checked(A), raw: Maybe<&2, String>) -> Bool:
  match raw:
    case Some{s}: checked_ok(A, parse(s))
    case None{}: False{}

def decimal_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [+s]:
      Bool.pick(Bool, String.starts_with(s, "'"),
        str_checked_ok(D.Decimal, D.read_decimal, L.unquote_string(s)),
        numeric_default_ok(L.numeric_text([s]), False{}))
    case other: numeric_default_ok(L.numeric_text(other), False{})

def int_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [s]: L.integer_literal(s, False{})
    case ["+", s]: L.integer_literal(s, False{})
    case ["-", s]: L.integer_literal(s, True{})
    case _: False{}

def text_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [s]: String.starts_with(s, "'")
    case _: False{}

def bool_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [+s]: String.eq(s, "true") || String.eq(s, "false")
    case _: False{}

def date_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [+s]: String.eq(s, "current_date") || str_checked_ok(D.Date, D.read_date, L.unquote_string(s))
    case _: False{}

def ts_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [+s]: String.eq(s, "current_timestamp") || str_checked_ok(D.Timestamp, D.read_timestamp, L.unquote_string(s))
    case _: False{}

def tstz_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [+s]: String.eq(s, "current_timestamp") || str_checked_ok(D.Timestamptz, D.read_timestamptz, L.unquote_string(s))
    case _: False{}

def json_default_tokens(value: L.Tokens) -> Bool:
  match value:
    case [s]: str_checked_ok(D.Json, D.read_json, L.unquote_string(s))
    case _: False{}

def default_literal_kind(value: L.Tokens, kind: M.SqlType) -> Bool:
  match kind:
    case M.SqlInt{}: int_default_tokens(value)
    case M.SqlText{}: text_default_tokens(value)
    case M.SqlBool{}: bool_default_tokens(value)
    case M.SqlReal{}: numeric_default_ok(L.numeric_text(value), True{})
    case M.SqlBlob{}: maybe_some(String, L.hex_blob_literal(value))
    case M.SqlDate{}: date_default_tokens(value)
    case M.SqlTimestamp{}: ts_default_tokens(value)
    case M.SqlTimestamptz{}: tstz_default_tokens(value)
    case M.SqlDecimal{}: decimal_default_tokens(value)
    case M.SqlJson{}: json_default_tokens(value)

def default_literal(value: L.Tokens, kind: M.SqlType, nullable: Bool) -> Bool:
  match value:
    case [+s]:
      Bool.pick(Bool, String.eq(s, "null"), nullable, default_literal_kind([s], kind))
    case other: default_literal_kind(other, kind)

# PostgreSQL narrows INT and INTEGER defaults at CREATE TABLE time.
def integer32_literal(+raw: String, negative: Bool) -> Bool:
  +s = L.significant(raw)
  +len = String.length(s)
  limit = Bool.pick(String, negative, "2147483648", "2147483647")
  Bool.not(String.is_empty(raw)) && L.digits(s) && (Nat.is_lt(len, 10n) || (Nat.is_eq(len, 10n) && String.is_le(s, limit)))

def integer32_default(value: L.Tokens) -> Bool:
  match value:
    case [+s]: String.eq(s, "null") || integer32_literal(s, False{})
    case ["+", s]: integer32_literal(s, False{})
    case ["-", s]: integer32_literal(s, True{})
    case _: False{}

def default_ok(value: Maybe<&2, L.Tokens>, kind: M.SqlType, nullable: Bool, +ty: String) -> M.Checked(Bool):
  match value:
    case None{}: Done{False{}}
    case Some{+literal}:
      do M.Checked<Bool>:
        require(default_literal(literal, kind, nullable), "DEFAULT must be a compatible literal (NULL requires a nullable column)")
        require(Bool.not(String.eq(ty, "int") || String.eq(ty, "integer")) || integer32_default(literal), "INT and INTEGER defaults must fit signed 32-bit; use BIGINT")
        return True{}

def null_default(value: Maybe<&2, L.Tokens>) -> Bool:
  match value:
    case Some{[s]}: String.eq(s, "null")
    case _: False{}

def cons_if(-A: Data, cond: Bool, head: A, tail: List<&2, A>) -> List<&2, A>:
  match cond:
    case True{}: head <> tail
    case False{}: tail

def set_if(-A: Data, cond: Bool, value: A, current: A) -> A:
  match cond:
    case True{}: value
    case False{}: current

type Build is Data:
  Build{fields: M.Fields, integers: L.Tokens, explicit_nulls: L.Tokens,
    defaults: L.Tokens, keys: L.Groups, primary: L.Tokens, refs: Foreigns, names: L.Tokens,
    null_defaults: L.Tokens}

def is_pg_system_col(name: String) -> Bool:
  contains(["ctid", "xmin", "xmax", "cmin", "cmax", "tableoid"], name)

def add_column(+name: String, +ty: String, +kind: M.SqlType, opts: Options, build: Build) -> M.Checked(Build):
  Options{+pk, +nn, nul, uq, +value, refs, names} = opts
  Build{+fs, integers, nulls, defaults, keys, +primary, old_refs, old_names, null_defaults} = build
  do M.Checked<Build>:
    valid_name(name)
    require(Bool.not(is_pg_system_col(name)), "PostgreSQL system column: " ++ name)
    require(Bool.not(has_field(fs, name)), "duplicate column: " ++ name)
    require(Bool.not(pk) || List.is_empty(&2, String, primary), "multiple PRIMARY KEY constraints")
    has_default : Bool <- default_ok(value, kind, Bool.not(pk || nn), ty)
    constraint_names : L.Tokens <- add_names(names, old_names)
    return Build{M.Field{name, kind, Bool.not(nn)} <> fs,
      cons_if(String, String.eq(ty, "integer"), name, integers),
      cons_if(String, nul, name, nulls),
      cons_if(String, has_default, name, defaults),
      cons_if(L.Tokens, uq, [name], keys),
      set_if(L.Tokens, pk, [name], primary), List.append(&2, Foreign, refs, old_refs), constraint_names,
      cons_if(String, null_default(value), name, null_defaults)}

def with_key(+cols: L.Tokens, +pk: Bool, build: Build) -> M.Checked(Build):
  Build{fs, integers, nulls, defaults, keys, +primary, refs, names, null_defaults} = build
  do M.Checked<Build>:
    require(Bool.not(pk) || List.is_empty(&2, String, primary), "multiple PRIMARY KEY constraints")
    return Build{fs, integers, nulls, defaults, cons_if(L.Tokens, Bool.not(pk), cols, keys),
      set_if(L.Tokens, pk, cols, primary), refs, names, null_defaults}

def add_foreign(parsed: ReferenceResult, build: Build) -> M.Checked(Build):
  ReferenceResult{ref, rest} = parsed
  Build{fs, integers, nulls, defaults, keys, primary, refs, names, null_defaults} = build
  do M.Checked<Build>:
    require(List.is_empty(&2, String, rest), "unsupported FOREIGN KEY clause")
    return Build{fs, integers, nulls, defaults, keys, primary, ref <> refs, names, null_defaults}

def table_foreign(split: L.Split, build: Build) -> M.Checked(Build):
  match split:
    case L.Split{local, "references" <> tail, True{}}:
      do M.Checked<Build>:
        cols : L.Tokens <- column_names(local)
        parsed : ReferenceResult <- reference(tail, cols)
        add_foreign(parsed, build)
    case _: Fail{"expected FOREIGN KEY (columns) REFERENCES table (columns)"}

def table_constraint(ts: L.Tokens, build: Build) -> M.Checked(Build):
  match ts:
    case "primary" <> "key" <> "(" <> rest:
      do M.Checked<Build>:
        body : L.Tokens <- parenthesized(List.reverse(&2, String, rest))
        cols : L.Tokens <- column_names(body)
        with_key(cols, True{}, build)
    case "unique" <> "(" <> rest:
      do M.Checked<Build>:
        body : L.Tokens <- parenthesized(List.reverse(&2, String, rest))
        cols : L.Tokens <- column_names(body)
        with_key(cols, False{}, build)
    case "foreign" <> "key" <> "(" <> rest:
      table_foreign(L.split_at(rest, ")", Nil{}), build)
    case _: Fail{"expected PRIMARY KEY, UNIQUE, or FOREIGN KEY table constraint"}

def named_constraint(name: String, ts: L.Tokens, build: Build) -> M.Checked(Build):
  Build{fs, integers, nulls, defaults, keys, primary, refs, names, null_defaults} = build
  do M.Checked<Build>:
    next : L.Tokens <- add_name(name, names)
    table_constraint(ts, Build{fs, integers, nulls, defaults, keys, primary, refs, next, null_defaults})

type ColumnResult is Data:
  ColumnResult{build: Build, closed: Bool}

def named_table(ts: L.Tokens, build: Build) -> M.Checked(Build):
  match ts:
    case name <> rest: named_constraint(name, rest, build)
    case Nil{}: Fail{"expected named table constraint"}

def column_definition_typed(parsed: TypeResult, +name: String, build: Build) -> M.Checked(Build):
  TypeResult{ty, k, +rest} = parsed
  do M.Checked<Build>:
    opts : Options <- constraints(List.length(&2, String, rest), rest, name, Options{False{}, False{}, False{}, False{}, None{}, Nil{}, Nil{}})
    add_column(name, ty, k, opts, build)

def column_definition(ts: L.Tokens, +name: String, build: Build, closed: Bool) -> M.Checked(Build):
  do M.Checked<Build>:
    require(Bool.not(closed), "put column definitions before table constraints")
    parsed : TypeResult <- parse_type(ts)
    column_definition_typed(parsed, name, build)

def column_tag(tag: U32, name: String, rest: L.Tokens, build: Build, closed: Bool) -> M.Checked(ColumnResult):
  match tag:
    case 0:
      do M.Checked<ColumnResult>:
        next : Build <- named_table(rest, build)
        return ColumnResult{next, True{}}
    case 1:
      do M.Checked<ColumnResult>:
        next : Build <- table_constraint(name <> rest, build)
        return ColumnResult{next, True{}}
    case _:
      do M.Checked<ColumnResult>:
        next : Build <- column_definition(rest, name, build, closed)
        return ColumnResult{next, False{}}

def column_item(ts: L.Tokens, build: Build, closed: Bool) -> M.Checked(ColumnResult):
  match ts:
    case +name <> rest:
      tag = Bool.pick(U32, String.eq(name, "constraint"), 0,
        Bool.pick(U32, contains(["primary", "unique", "foreign"], name), 1, 2))
      column_tag(tag, name, rest, build, closed)
    case Nil{}: Fail{"expected column or table constraint"}

def columns_go(groups: L.Groups, state: M.Checked(ColumnResult)) -> M.Checked(Build):
  match groups state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{ColumnResult{build, _}}: Done{build}
    case ts <> t Done{ColumnResult{build, closed}}:
      columns_go(t, column_item(ts, build, closed))

def columns(groups: L.Groups, build: Build, closed: Bool) -> M.Checked(Build):
  columns_go(groups, Done{ColumnResult{build, closed}})

def known_columns(xs: L.Tokens, +fields: M.Fields) -> M.Checked(Unit):
  match xs:
    case Nil{}: Done{Unit{}}
    case name <> rest:
      do M.Checked<Unit>:
        field : M.Field <- lookup(fields, name)
        known_columns(rest, fields)

def known_keys(xs: L.Groups, +fields: M.Fields) -> M.Checked(Unit):
  match xs:
    case Nil{}: Done{Unit{}}
    case cols <> rest:
      do M.Checked<Unit>:
        known_columns(cols, fields)
        known_keys(rest, fields)

def primary_field(field: M.Field, single_integer: Bool, explicit_null: Bool) -> M.Checked(Unit):
  M.Field{name, _, nullable} = field
  require(Bool.not(explicit_null) && (Bool.not(nullable) || single_integer),
    "use explicit NOT NULL for PRIMARY KEY column " ++ name ++ " on SQLite")

def primary_columns(xs: L.Tokens, +fields: M.Fields, +integers: L.Tokens, +nulls: L.Tokens, +single: Bool) -> M.Checked(Unit):
  match xs:
    case Nil{}: Done{Unit{}}
    case +name <> rest:
      do M.Checked<Unit>:
        field : M.Field <- lookup(fields, name)
        primary_field(field, single && contains(integers, name), contains(nulls, name))
        primary_columns(rest, fields, integers, nulls, single)

def nonnull_keys(fs: M.Fields, +primary: L.Tokens) -> M.Fields:
  match fs:
    case Nil{}: Nil{}
    case M.Field{+name, kind, nullable} <> rest:
      M.Field{name, kind, nullable && Bool.not(contains(primary, name))} <> nonnull_keys(rest, primary)

type References is Data:
  References{source: String, refs: Foreigns}

def RefGroups() -> Data:
  List<&2, References>

type IndexInfo is Data:
  IndexInfo{name: String, table: String, cols: L.Tokens, unique: Bool}

def Indexes() -> Data:
  List<&2, IndexInfo>

type Catalog is Data:
  Catalog{tables: M.Schema, refs: RefGroups, names: Set, indexes: Indexes}

def primary_defaults(primary: L.Tokens, +null_defaults: L.Tokens) -> M.Checked(Unit):
  match primary:
    case Nil{}: Done{Unit{}}
    case +name <> rest:
      do M.Checked<Unit>:
        require(Bool.not(contains(null_defaults, name)), "PRIMARY KEY column cannot DEFAULT NULL: " ++ name)
        primary_defaults(rest, null_defaults)

def is_single(xs: L.Tokens) -> Bool:
  match xs:
    case [_]: True{}
    case _: False{}

def finish_table(+name: String, build: Build, catalog: Catalog) -> M.Checked(Catalog):
  Build{+fields, integers, nulls, defaults, +keys, +primary, refs, _, null_defaults} = build
  Catalog{tables, groups, names, indexes} = catalog
  do M.Checked<Catalog>:
    require(Bool.not(List.is_empty(&2, M.Field, fields)), "a table needs at least one column")
    known_keys(keys, fields)
    primary_columns(primary, fields, integers, nulls, is_single(primary))
    primary_defaults(primary, null_defaults)
    all_keys : L.Groups = cons_if(L.Tokens, Bool.not(List.is_empty(&2, String, primary)), primary, keys)
    return Catalog{M.Table{name, nonnull_keys(List.reverse(&2, M.Field, fields), primary), List.reverse(&2, String, defaults), all_keys} <> tables,
      References{name, refs} <> groups, names, indexes}

def reserve_relation_checked(+name: String, found: Set & Bool) -> M.Checked(Set):
  (next_names, exists) = found
  do M.Checked<Set>:
    valid_name(name)
    require(Bool.not(String.starts_with(name, "sqlite_")), "SQLite internal relation name: " ++ name)
    require(Bool.not(exists), "duplicate table or index: " ++ name)
    return Set.add(next_names, name)

def reserve_relation(+name: String, names: Set) -> M.Checked(Set):
  reserve_relation_checked(name, Set.has(names, name))

# Named primary/unique constraints create PostgreSQL indexes in the relation
# namespace. Other constraint names remain local to their table.
def constraint_relation(name: String, kind: String, names: Set) -> M.Checked(Set):
  match kind:
    case "primary": reserve_relation(name, names)
    case "unique": reserve_relation(name, names)
    case _: Done{names}

def constraint_relations(ts: L.Tokens, names: Set) -> M.Checked(Set):
  match ts:
    case Nil{}: Done{names}
    case "constraint" <> name <> kind <> rest:
      do M.Checked<Set>:
        next : Set <- constraint_relation(name, kind, names)
        constraint_relations(rest, next)
    case _ <> rest: constraint_relations(rest, names)

def create_table(+name: String, rest: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    with_table : Set <- reserve_relation(name, names)
    +body : L.Tokens <- parenthesized(List.reverse(&2, String, rest))
    groups : L.Groups <- L.balanced_chunks(body, ",")
    build : Build <- columns(groups, Build{Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}}, False{})
    relations : Set <- constraint_relations(body, with_table)
    finish_table(name, build, Catalog{tables, refs, relations, indexes})

def valid_index_dir(ts: L.Tokens) -> Bool:
  match ts:
    case Nil{}: True{}
    case ["asc"]: True{}
    case ["desc"]: True{}
    case _: False{}

def index_columns(xs: L.Groups, +fields: M.Fields, +seen: L.Tokens) -> M.Checked(L.Tokens):
  match xs:
    case Nil{}: Done{List.reverse(&2, String, seen)}
    case (+name <> +rest) <> tail:
      do M.Checked<L.Tokens>:
        require(valid_index_dir(rest), "expected column [ASC | DESC] in index")
        require(Bool.not(contains(seen, name)), "duplicate index column: " ++ name)
        field : M.Field <- lookup(fields, name)
        index_columns(tail, fields, name <> seen)
    case _: Fail{"expected a nonempty list of index columns"}

def add_unique_key(tables: M.Schema, +target: String, +cols: L.Tokens) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+name, fs, defaults, keys} <> tail:
      next = cons_if(L.Tokens, String.eq(name, target), cols, keys)
      M.Table{name, fs, defaults, next} <> add_unique_key(tail, target, cols)

def index_tables(unique: Bool, tables: M.Schema, target: String, cols: L.Tokens) -> M.Schema:
  match unique:
    case True{}: add_unique_key(tables, target, cols)
    case False{}: tables

def create_index(ts: L.Tokens, +unique: Bool, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case +name <> "on" <> +target <> "(" <> rest:
      Catalog{+tables, refs, names, indexes} = catalog
      do M.Checked<Catalog>:
        next_names : Set <- reserve_relation(name, names)
        +fields : M.Fields <- find_table(tables, target)
        body : L.Tokens <- parenthesized(List.reverse(&2, String, rest))
        groups : L.Groups <- L.balanced_chunks(body, ",")
        +cols : L.Tokens <- index_columns(groups, fields, Nil{})
        return Catalog{index_tables(unique, tables, target, cols), refs, next_names, IndexInfo{name, target, cols, unique} <> indexes}
    case _: Fail{"expected CREATE [UNIQUE] INDEX name ON table (columns)"}

def optional_exists(ts: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case "if" <> rest:
      do M.Checked<L.Tokens>:
        tail : L.Tokens <- expected_token(rest, "not")
        expected_token(tail, "exists")
    case _: Done{ts}

def table_tokens(ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case name <> "(" <> rest: create_table(name, rest, catalog)
    case _: Fail{"expected table name (columns)"}

def create_kind(ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case "table" <> rest:
      do M.Checked<Catalog>:
        tail : L.Tokens <- optional_exists(rest)
        table_tokens(tail, catalog)
    case "index" <> rest:
      do M.Checked<Catalog>:
        tail : L.Tokens <- optional_exists(rest)
        create_index(tail, False{}, catalog)
    case "unique" <> rest:
      do M.Checked<Catalog>:
        index : L.Tokens <- expected_token(rest, "index")
        tail : L.Tokens <- optional_exists(index)
        create_index(tail, True{}, catalog)
    case _: Fail{"expected CREATE TABLE or CREATE [UNIQUE] INDEX"}

def create(ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  do M.Checked<Catalog>:
    rest : L.Tokens <- expected_token(ts, "create")
    create_kind(rest, catalog)

# ---- ALTER TABLE schema evolution ----

def replace_str(xs: L.Tokens, +old: String, +new: String) -> L.Tokens:
  match xs:
    case Nil{}: Nil{}
    case +h <> t: Bool.pick(String, String.eq(h, old), new, h) <> replace_str(t, old, new)

def replace_str_groups(gs: L.Groups, +old: String, +new: String) -> L.Groups:
  match gs:
    case Nil{}: Nil{}
    case g <> rest: replace_str(g, old, new) <> replace_str_groups(rest, old, new)

def remove_str(xs: L.Tokens, +target: String) -> L.Tokens:
  match xs:
    case Nil{}: Nil{}
    case +h <> t: cons_if(String, Bool.not(String.eq(h, target)), h, remove_str(t, target))

def drop_keys_with(gs: L.Groups, +col: String) -> L.Groups:
  match gs:
    case Nil{}: Nil{}
    case +g <> rest: cons_if(L.Tokens, Bool.not(contains(g, col)), g, drop_keys_with(rest, col))

def rename_fields(fs: M.Fields, +old: String, +new: String) -> M.Fields:
  match fs:
    case Nil{}: Nil{}
    case M.Field{+n, k, z} <> rest:
      M.Field{Bool.pick(String, String.eq(n, old), new, n), k, z} <> rename_fields(rest, old, new)

def drop_field(fs: M.Fields, +col: String) -> M.Fields:
  match fs:
    case Nil{}: Nil{}
    case M.Field{+n, k, z} <> rest:
      cons_if(M.Field, Bool.not(String.eq(n, col)), M.Field{n, k, z}, drop_field(rest, col))

def rename_foreigns_local(fs: Foreigns, +old: String, +new: String) -> Foreigns:
  match fs:
    case Nil{}: Nil{}
    case Foreign{local, target, remote} <> rest:
      Foreign{replace_str(local, old, new), target, remote} <> rename_foreigns_local(rest, old, new)

def rename_foreigns_remote(fs: Foreigns, +tbl: String, +old: String, +new: String) -> Foreigns:
  match fs:
    case Nil{}: Nil{}
    case Foreign{local, +target, +remote} <> rest:
      next_remote = Bool.pick(L.Tokens, String.eq(target, tbl), replace_str(remote, old, new), remote)
      Foreign{local, target, next_remote} <> rename_foreigns_remote(rest, tbl, old, new)

def rename_refs_col(groups: RefGroups, +tbl: String, +old: String, +new: String) -> RefGroups:
  match groups:
    case Nil{}: Nil{}
    case References{+src, +fs} <> rest:
      fs1 = Bool.pick(Foreigns, String.eq(src, tbl), rename_foreigns_local(fs, old, new), fs)
      fs2 = rename_foreigns_remote(fs1, tbl, old, new)
      References{src, fs2} <> rename_refs_col(rest, tbl, old, new)

def rename_foreigns_table(fs: Foreigns, +old: String, +new: String) -> Foreigns:
  match fs:
    case Nil{}: Nil{}
    case Foreign{local, +target, remote} <> rest:
      Foreign{local, Bool.pick(String, String.eq(target, old), new, target), remote} <> rename_foreigns_table(rest, old, new)

def rename_refs_table(groups: RefGroups, +old: String, +new: String) -> RefGroups:
  match groups:
    case Nil{}: Nil{}
    case References{+src, fs} <> rest:
      References{Bool.pick(String, String.eq(src, old), new, src), rename_foreigns_table(fs, old, new)}
        <> rename_refs_table(rest, old, new)

def foreigns_ref_col(fs: Foreigns, +tbl: String, +col: String) -> Bool:
  match fs:
    case Nil{}: False{}
    case Foreign{_, target, remote} <> rest:
      (String.eq(target, tbl) && contains(remote, col)) || foreigns_ref_col(rest, tbl, col)

def refs_use_col(groups: RefGroups, +tbl: String, +col: String) -> Bool:
  match groups:
    case Nil{}: False{}
    case References{_, fs} <> rest: foreigns_ref_col(fs, tbl, col) || refs_use_col(rest, tbl, col)

def foreigns_ref_table(fs: Foreigns, +tbl: String) -> Bool:
  match fs:
    case Nil{}: False{}
    case Foreign{_, target, _} <> rest: String.eq(target, tbl) || foreigns_ref_table(rest, tbl)

def refs_use_table(groups: RefGroups, +tbl: String) -> Bool:
  match groups:
    case Nil{}: False{}
    case References{+src, fs} <> rest:
      (Bool.not(String.eq(src, tbl)) && foreigns_ref_table(fs, tbl)) || refs_use_table(rest, tbl)

def drop_local_foreigns(fs: Foreigns, +col: String) -> Foreigns:
  match fs:
    case Nil{}: Nil{}
    case Foreign{+local, target, remote} <> rest:
      cons_if(Foreign, Bool.not(contains(local, col)), Foreign{local, target, remote}, drop_local_foreigns(rest, col))

def drop_refs_col(groups: RefGroups, +tbl: String, +col: String) -> RefGroups:
  match groups:
    case Nil{}: Nil{}
    case References{+src, +fs} <> rest:
      next = Bool.pick(Foreigns, String.eq(src, tbl), drop_local_foreigns(fs, col), fs)
      References{src, next} <> drop_refs_col(rest, tbl, col)

def append_refs_go(groups: RefGroups, +tbl: String, +added: Foreigns, found: Bool) -> RefGroups:
  match groups found:
    case Nil{} True{}: Nil{}
    case Nil{} False{}: [References{tbl, added}]
    case References{+src, +fs} <> rest seen:
      +hit = String.eq(src, tbl)
      next_fs = Bool.pick(Foreigns, hit, List.append(&2, Foreign, added, fs), fs)
      References{src, next_fs} <> append_refs_go(rest, tbl, added, seen || hit)

def append_refs(groups: RefGroups, tbl: String, added: Foreigns) -> RefGroups:
  append_refs_go(groups, tbl, added, False{})

def rename_indexes_col(idxs: Indexes, +tbl: String, +old: String, +new: String) -> Indexes:
  match idxs:
    case Nil{}: Nil{}
    case IndexInfo{name, +t, +cols, uq} <> rest:
      next_cols = Bool.pick(L.Tokens, String.eq(t, tbl), replace_str(cols, old, new), cols)
      IndexInfo{name, t, next_cols, uq} <> rename_indexes_col(rest, tbl, old, new)

def rename_indexes_table(idxs: Indexes, +old: String, +new: String) -> Indexes:
  match idxs:
    case Nil{}: Nil{}
    case IndexInfo{name, +t, cols, uq} <> rest:
      IndexInfo{name, Bool.pick(String, String.eq(t, old), new, t), cols, uq} <> rename_indexes_table(rest, old, new)

def drop_indexes_col(idxs: Indexes, +tbl: String, +col: String) -> Indexes:
  match idxs:
    case Nil{}: Nil{}
    case IndexInfo{name, +t, +cols, uq} <> rest:
      keep = Bool.not(String.eq(t, tbl) && contains(cols, col))
      cons_if(IndexInfo, keep, IndexInfo{name, t, cols, uq}, drop_indexes_col(rest, tbl, col))

def update_table_add(tables: M.Schema, +tbl: String, +field: M.Field, +has_def: Bool, +col: String, +uq: Bool) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, +fs, +defs, +keys} <> rest:
      +hit = String.eq(n, tbl)
      next = Bool.pick(M.Table, hit,
        M.Table{n, List.append(&2, M.Field, fs, [field]),
          cons_if(String, has_def, col, defs),
          cons_if(L.Tokens, uq, [col], keys)},
        M.Table{n, fs, defs, keys})
      next <> update_table_add(rest, tbl, field, has_def, col, uq)

def alter_add_opts(+tbl: String, +col: String, +ty: String, +k: M.SqlType, tail: L.Tokens, opts: Options, catalog: Catalog) -> M.Checked(Catalog):
  Options{pk, +nn, _, +uq, +defval, +col_refs, _} = opts
  Catalog{tables, +refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    require(Bool.not(pk), "cannot add PRIMARY KEY column in ALTER TABLE")
    has_def : Bool <- default_ok(defval, k, Bool.not(nn), ty)
    next_names : Set <- constraint_relations(tail, names)
    next_tables : M.Schema = update_table_add(tables, tbl, M.Field{col, k, Bool.not(nn)}, has_def, col, uq)
    next_refs : RefGroups = Bool.pick(RefGroups, List.is_empty(&2, Foreign, col_refs), refs, append_refs(refs, tbl, col_refs))
    return Catalog{next_tables, next_refs, next_names, indexes}

def alter_add_typed(+tbl: String, +col: String, parsed: TypeResult, catalog: Catalog) -> M.Checked(Catalog):
  TypeResult{ty, k, +tail} = parsed
  do M.Checked<Catalog>:
    opts : Options <- constraints(List.length(&2, String, tail), tail, col, Options{False{}, False{}, False{}, False{}, None{}, Nil{}, Nil{}})
    alter_add_opts(tbl, col, ty, k, tail, opts, catalog)

def alter_add_found(tbl_val: M.Table, +tbl: String, +col: String, rest: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  M.Table{_, fs, _, _} = tbl_val
  do M.Checked<Catalog>:
    valid_name(col)
    require(Bool.not(is_pg_system_col(col)), "PostgreSQL system column: " ++ col)
    require(Bool.not(has_field(fs, col)), "duplicate column: " ++ col)
    parsed : TypeResult <- parse_type(rest)
    alter_add_typed(tbl, col, parsed, catalog)

def alter_add_column(+tbl: String, +col: String, rest: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{+tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    found : M.Table <- table(tables, tbl)
    alter_add_found(found, tbl, col, rest, Catalog{tables, refs, names, indexes})

def update_table_drop_col(tables: M.Schema, +tbl: String, +col: String) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, +fs, +defs, +keys} <> rest:
      next = Bool.pick(M.Table, String.eq(n, tbl),
        M.Table{n, drop_field(fs, col), remove_str(defs, col), drop_keys_with(keys, col)},
        M.Table{n, fs, defs, keys})
      next <> update_table_drop_col(rest, tbl, col)

def alter_drop_found(tbl_val: M.Table, +tbl: String, +col: String, catalog: Catalog) -> M.Checked(Catalog):
  M.Table{_, +fs, _, _} = tbl_val
  Catalog{tables, +refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    _ : M.Field <- lookup(fs, col)
    require(Nat.is_gt(List.length(&2, M.Field, fs), 1n), "cannot drop the only column of table " ++ tbl)
    require(Bool.not(refs_use_col(refs, tbl, col)), "cannot drop column referenced by foreign key: " ++ col)
    return Catalog{update_table_drop_col(tables, tbl, col), drop_refs_col(refs, tbl, col), names, drop_indexes_col(indexes, tbl, col)}

def alter_drop_column(+tbl: String, +col: String, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{+tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    found : M.Table <- table(tables, tbl)
    alter_drop_found(found, tbl, col, Catalog{tables, refs, names, indexes})

def update_table_rename_col(tables: M.Schema, +tbl: String, +old: String, +new: String) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, +fs, +defs, +keys} <> rest:
      next = Bool.pick(M.Table, String.eq(n, tbl),
        M.Table{n, rename_fields(fs, old, new), replace_str(defs, old, new), replace_str_groups(keys, old, new)},
        M.Table{n, fs, defs, keys})
      next <> update_table_rename_col(rest, tbl, old, new)

def alter_rename_col_found(tbl_val: M.Table, +tbl: String, +old: String, +new: String, catalog: Catalog) -> M.Checked(Catalog):
  M.Table{_, +fs, _, _} = tbl_val
  Catalog{tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    _ : M.Field <- lookup(fs, old)
    valid_name(new)
    require(Bool.not(is_pg_system_col(new)), "PostgreSQL system column: " ++ new)
    require(Bool.not(has_field(fs, new)), "duplicate column: " ++ new)
    return Catalog{update_table_rename_col(tables, tbl, old, new), rename_refs_col(refs, tbl, old, new), names, rename_indexes_col(indexes, tbl, old, new)}

def alter_rename_column(+tbl: String, +old: String, +new: String, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{+tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    found : M.Table <- table(tables, tbl)
    alter_rename_col_found(found, tbl, old, new, Catalog{tables, refs, names, indexes})

def update_table_rename(tables: M.Schema, +old: String, +new: String) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, fs, defs, keys} <> rest:
      M.Table{Bool.pick(String, String.eq(n, old), new, n), fs, defs, keys} <> update_table_rename(rest, old, new)

def alter_rename_table(+old: String, +new: String, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{+tables, refs, names, indexes} = catalog
  do M.Checked<Catalog>:
    _ : M.Table <- table(tables, old)
    with_new : Set <- reserve_relation(new, names)
    return Catalog{update_table_rename(tables, old, new), rename_refs_table(refs, old, new), Set.del(with_new, old), rename_indexes_table(indexes, old, new)}

def alter_add_opt_col(skip: Bool, tbl: String, first: String, rest: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match skip:
    case True{}:
      match rest:
        case col <> tail: alter_add_column(tbl, col, tail, catalog)
        case Nil{}: Fail{"expected column definition after ALTER TABLE ADD COLUMN"}
    case False{}: alter_add_column(tbl, first, rest, catalog)

def alter_add_rest(tbl: String, ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case +first <> rest: alter_add_opt_col(String.eq(first, "column"), tbl, first, rest, catalog)
    case Nil{}: Fail{"expected column definition after ALTER TABLE ADD"}

def alter_drop_rest(tbl: String, ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case [kw, col]:
      do M.Checked<Catalog>:
        require(String.eq(kw, "column"), "expected ALTER TABLE table DROP [COLUMN] column")
        alter_drop_column(tbl, col, catalog)
    case [col]: alter_drop_column(tbl, col, catalog)
    case _: Fail{"expected ALTER TABLE table DROP [COLUMN] column"}

def alter_rename_rest(tbl: String, ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case [kw, new_name]:
      do M.Checked<Catalog>:
        require(String.eq(kw, "to"), "expected ALTER TABLE table RENAME TO new_name")
        alter_rename_table(tbl, new_name, catalog)
    case [old, kw, new_name]:
      do M.Checked<Catalog>:
        require(String.eq(kw, "to"), "expected ALTER TABLE table RENAME [COLUMN] old TO new")
        alter_rename_column(tbl, old, new_name, catalog)
    case [kw1, old, kw2, new_name]:
      do M.Checked<Catalog>:
        require(String.eq(kw1, "column") && String.eq(kw2, "to"), "expected ALTER TABLE table RENAME COLUMN old TO new")
        alter_rename_column(tbl, old, new_name, catalog)
    case _: Fail{"expected ALTER TABLE table RENAME [COLUMN] old TO new or RENAME TO new_name"}

def alter_action_tag(tag: U32, tbl: String, rest: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match tag:
    case 0: alter_add_rest(tbl, rest, catalog)
    case 1: alter_drop_rest(tbl, rest, catalog)
    case 2: alter_rename_rest(tbl, rest, catalog)
    case _: Fail{"expected ADD, DROP, or RENAME in ALTER TABLE"}

def alter_action(tbl: String, ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case +act <> rest:
      tag = Bool.pick(U32, String.eq(act, "add"), 0,
        Bool.pick(U32, String.eq(act, "drop"), 1,
          Bool.pick(U32, String.eq(act, "rename"), 2, 3)))
      alter_action_tag(tag, tbl, rest, catalog)
    case Nil{}: Fail{"expected ADD, DROP, or RENAME in ALTER TABLE"}

def alter(ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case kw1 <> kw2 <> tbl <> rest:
      do M.Checked<Catalog>:
        require(String.eq(kw1, "alter") && String.eq(kw2, "table"), "expected ALTER TABLE table action")
        alter_action(tbl, rest, catalog)
    case _: Fail{"expected ALTER TABLE table action"}

# ---- DROP TABLE / DROP INDEX (migration replay) ----

def has_table(tables: M.Schema, +name: String) -> Bool:
  match tables:
    case Nil{}: False{}
    case M.Table{n, _, _, _} <> rest: String.eq(n, name) || has_table(rest, name)

def remove_table(tables: M.Schema, +name: String) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, fs, defs, keys} <> rest:
      cons_if(M.Table, Bool.not(String.eq(n, name)), M.Table{n, fs, defs, keys}, remove_table(rest, name))

def remove_table_refs(groups: RefGroups, +name: String) -> RefGroups:
  match groups:
    case Nil{}: Nil{}
    case References{+src, fs} <> rest:
      cons_if(References, Bool.not(String.eq(src, name)), References{src, fs}, remove_table_refs(rest, name))

def remove_table_index_names(idxs: Indexes, +tbl: String, +names: Set) -> Set:
  match idxs:
    case Nil{}: names
    case IndexInfo{idx_name, t, _, _} <> rest:
      next = Bool.pick(Set, String.eq(t, tbl), Set.del(names, idx_name), names)
      remove_table_index_names(rest, tbl, next)

def remove_table_indexes(idxs: Indexes, +tbl: String) -> Indexes:
  match idxs:
    case Nil{}: Nil{}
    case IndexInfo{idx_name, +t, cols, uq} <> rest:
      cons_if(IndexInfo, Bool.not(String.eq(t, tbl)), IndexInfo{idx_name, t, cols, uq}, remove_table_indexes(rest, tbl))

def drop_table_present(exists: Bool, if_exists: Bool, +name: String, catalog: Catalog) -> M.Checked(Catalog):
  match exists if_exists:
    case False{} True{}: Done{catalog}
    case False{} False{}: Fail{"unknown table: " ++ name}
    case True{} _:
      Catalog{tables, +refs, names, +indexes} = catalog
      do M.Checked<Catalog>:
        require(Bool.not(refs_use_table(refs, name)), "cannot drop table referenced by foreign key: " ++ name)
        n1 : Set = remove_table_index_names(indexes, name, Set.del(names, name))
        return Catalog{remove_table(tables, name), remove_table_refs(refs, name), n1, remove_table_indexes(indexes, name)}

def drop_table(+name: String, if_exists: Bool, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{+tables, refs, names, indexes} = catalog
  drop_table_present(has_table(tables, name), if_exists, name, Catalog{tables, refs, names, indexes})

def same_columns(a: L.Tokens, +b: L.Tokens) -> Bool:
  match a:
    case Nil{}: True{}
    case h <> t: contains(b, h) && same_columns(t, b)

def eq_key_cols(+a: L.Tokens, +b: L.Tokens) -> Bool:
  Nat.is_eq(List.length(&2, String, a), List.length(&2, String, b)) && same_columns(a, b)

def remove_one_key_go(keys: L.Groups, +cols: L.Tokens, dropped: Bool) -> L.Groups:
  match keys dropped:
    case Nil{} _: Nil{}
    case k <> rest True{}: k <> rest
    case +k <> rest False{}:
      +hit = eq_key_cols(k, cols)
      cons_if(L.Tokens, Bool.not(hit), k, remove_one_key_go(rest, cols, hit))

def remove_one_key(keys: L.Groups, cols: L.Tokens) -> L.Groups:
  remove_one_key_go(keys, cols, False{})

def remove_table_unique_key(tables: M.Schema, +tbl: String, +cols: L.Tokens) -> M.Schema:
  match tables:
    case Nil{}: Nil{}
    case M.Table{+n, fs, defs, +keys} <> rest:
      next_keys = Bool.pick(L.Groups, String.eq(n, tbl), remove_one_key(keys, cols), keys)
      M.Table{n, fs, defs, next_keys} <> remove_table_unique_key(rest, tbl, cols)

def find_index(idxs: Indexes, +name: String) -> Maybe<&2, IndexInfo>:
  match idxs:
    case Nil{}: None{}
    case IndexInfo{+n, t, cols, uq} <> rest:
      Bool.pick(Maybe<&2, IndexInfo>, String.eq(n, name), Some{IndexInfo{n, t, cols, uq}}, find_index(rest, name))

def remove_index(idxs: Indexes, +name: String) -> Indexes:
  match idxs:
    case Nil{}: Nil{}
    case IndexInfo{+n, t, cols, uq} <> rest:
      cons_if(IndexInfo, Bool.not(String.eq(n, name)), IndexInfo{n, t, cols, uq}, remove_index(rest, name))

def drop_index_found(found: Maybe<&2, IndexInfo>, if_exists: Bool, name: String, catalog: Catalog) -> M.Checked(Catalog):
  match found if_exists:
    case None{} True{}: Done{catalog}
    case None{} False{}: Fail{"unknown index: " ++ name}
    case Some{IndexInfo{+idx_name, tbl, cols, uq}} _:
      Catalog{+tables, refs, names, indexes} = catalog
      next_tables = Bool.pick(M.Schema, uq, remove_table_unique_key(tables, tbl, cols), tables)
      Done{Catalog{next_tables, refs, Set.del(names, idx_name), remove_index(indexes, idx_name)}}

def drop_index(+name: String, if_exists: Bool, catalog: Catalog) -> M.Checked(Catalog):
  Catalog{tables, refs, names, +indexes} = catalog
  drop_index_found(find_index(indexes, name), if_exists, name, Catalog{tables, refs, names, indexes})

def drop_target(tag: U32, name: String, if_exists: Bool, catalog: Catalog) -> M.Checked(Catalog):
  match tag:
    case 0: drop_table(name, if_exists, catalog)
    case 1: drop_index(name, if_exists, catalog)
    case _: Fail{"expected DROP TABLE [IF EXISTS] name or DROP INDEX [IF EXISTS] name"}

def drop_stmt(ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match ts:
    case [kw, +kind_w, name]:
      do M.Checked<Catalog>:
        require(String.eq(kw, "drop"), "expected DROP TABLE or DROP INDEX")
        tag : U32 = Bool.pick(U32, String.eq(kind_w, "table"), 0, Bool.pick(U32, String.eq(kind_w, "index"), 1, 2))
        drop_target(tag, name, False{}, catalog)
    case [kw, +kind_w, kw1, kw2, name]:
      do M.Checked<Catalog>:
        require(String.eq(kw, "drop") && String.eq(kw1, "if") && String.eq(kw2, "exists"),
          "expected DROP TABLE [IF EXISTS] name or DROP INDEX [IF EXISTS] name")
        tag : U32 = Bool.pick(U32, String.eq(kind_w, "table"), 0, Bool.pick(U32, String.eq(kind_w, "index"), 1, 2))
        drop_target(tag, name, True{}, catalog)
    case _: Fail{"expected DROP TABLE [IF EXISTS] name or DROP INDEX [IF EXISTS] name"}

def stmt_tag(+word: String) -> U32:
  Bool.pick(U32, String.eq(word, "create"), 0,
    Bool.pick(U32, String.eq(word, "alter"), 1,
      Bool.pick(U32, String.eq(word, "drop"), 2,
        Bool.pick(U32, String.eq(word, "insert") || String.eq(word, "update") || String.eq(word, "delete"), 3, 4))))

def apply_schema_tag(tag: U32, migration_mode: Bool, ts: L.Tokens, catalog: Catalog) -> M.Checked(Catalog):
  match tag migration_mode:
    case 0 _: create(ts, catalog)
    case 1 _: alter(ts, catalog)
    case 2 True{}: drop_stmt(ts, catalog)
    case 3 True{}: Done{catalog}
    case _ False{}: Fail{"expected CREATE TABLE, CREATE [UNIQUE] INDEX, or ALTER TABLE"}
    case _ True{}: Fail{"unsupported statement in migration schema replay"}

def apply_schema_stmt(ts: L.Tokens, catalog: Catalog, migration_mode: Bool) -> M.Checked(Catalog):
  match ts:
    case Nil{}: Done{catalog}
    case +head <> rest: apply_schema_tag(stmt_tag(head), migration_mode, head <> rest, catalog)

def tables_mode(stmts: L.Groups, acc: Catalog, +migration_mode: Bool) -> M.Checked(Catalog):
  match stmts:
    case Nil{}: Done{acc}
    case Nil{} <> t: tables_mode(t, acc, migration_mode)
    case ts <> t:
      do M.Checked<Catalog>:
        next : Catalog <- apply_schema_stmt(ts, acc, migration_mode)
        tables_mode(t, next, migration_mode)

def contains_key_go(keys: L.Groups, +cols: L.Tokens, +n: Nat) -> Bool:
  match keys:
    case Nil{}: False{}
    case +key <> rest:
      (Nat.is_eq(List.length(&2, String, key), n) && same_columns(key, cols)) || contains_key_go(rest, cols, n)

def contains_key(keys: L.Groups, +cols: L.Tokens) -> Bool:
  contains_key_go(keys, cols, List.length(&2, String, cols))

def compatible_fields(a: M.Field, b: M.Field) -> M.Checked(Unit):
  M.Field{an, ak, _} = a
  M.Field{bn, bk, _} = b
  require(same_kind(ak, bk), "incompatible FOREIGN KEY columns: " ++ an ++ " and " ++ bn)

def reference_columns(local: L.Tokens, remote: L.Tokens, +source: M.Fields, +target: M.Fields) -> M.Checked(Unit):
  match local remote:
    case Nil{} Nil{}: Done{Unit{}}
    case a <> aa b <> bb:
      do M.Checked<Unit>:
        from : M.Field <- lookup(source, a)
        to : M.Field <- lookup(target, b)
        compatible_fields(from, to)
        reference_columns(aa, bb, source, target)
    case _ _: Fail{"FOREIGN KEY column counts do not match"}

def reference_target(+remote: L.Tokens, local: L.Tokens, source: M.Fields, target: M.Table) -> M.Checked(Unit):
  M.Table{name, fields, _, keys} = target
  do M.Checked<Unit>:
    require(contains_key(keys, remote), "REFERENCES must name a PRIMARY KEY or UNIQUE key of " ++ name)
    reference_columns(local, remote, source, fields)

def validate_foreigns(refs: Foreigns, +source: M.Fields, +schema: M.Schema) -> M.Checked(Unit):
  match refs:
    case Nil{}: Done{Unit{}}
    case Foreign{local, target, remote} <> rest:
      do M.Checked<Unit>:
        parent : M.Table <- table(schema, target)
        reference_target(remote, local, source, parent)
        validate_foreigns(rest, source, schema)

def validate_refs(groups: RefGroups, +schema: M.Schema) -> M.Checked(Unit):
  match groups:
    case Nil{}: Done{Unit{}}
    case References{_, Nil{}} <> rest: validate_refs(rest, schema)
    case References{name, refs} <> rest:
      do M.Checked<Unit>:
        source : M.Fields <- find_table(schema, name)
        validate_foreigns(refs, source, schema)
        validate_refs(rest, schema)

def finish(catalog: Catalog) -> M.Checked(M.Schema):
  Catalog{+schema, refs, _, _} = catalog
  do M.Checked<M.Schema>:
    validate_refs(refs, schema)
    return List.reverse(&2, M.Table, schema)

def parse(sql: String) -> M.Checked(M.Schema):
  do M.Checked<M.Schema>:
    ts : L.Tokens <- L.tokenize(sql)
    stmts : L.Groups <- L.balanced_chunks(ts, ";")
    result : Catalog <- tables_mode(stmts, Catalog{Nil{}, Nil{}, MTip{}, Nil{}}, False{})
    finish(result)

def annotate_err(-A: Data, label: String, r: M.Checked(A)) -> M.Checked(A):
  match r:
    case Done{x}: Done{x}
    case Fail{msg}: Fail{label ++ ": " ++ msg}

def replay_statements(stmts: Scripts.Strings, catalog: Catalog) -> M.Checked(Catalog):
  match stmts:
    case Nil{}: Done{catalog}
    case sql <> rest:
      do M.Checked<Catalog>:
        ts : L.Tokens <- L.tokenize(sql)
        next : Catalog <- apply_schema_stmt(ts, catalog, True{})
        replay_statements(rest, next)

def replay_history(history: Scripts.History, catalog: Catalog) -> M.Checked(Catalog):
  match history:
    case Nil{}: Done{catalog}
    case Scripts.Migration{_, +name, _, stmts} <> rest:
      do M.Checked<Catalog>:
        next : Catalog <- annotate_err(Catalog, name, replay_statements(stmts, catalog))
        replay_history(rest, next)

def parse_migrations(history: Scripts.History) -> M.Checked(M.Schema):
  do M.Checked<M.Schema>:
    result : Catalog <- replay_history(history, Catalog{Nil{}, Nil{}, MTip{}, Nil{}})
    finish(result)
