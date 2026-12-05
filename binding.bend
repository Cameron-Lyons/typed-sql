import Base
import ./model.bend as M
import ./lexer.bend as L
import ./schema.bend as S
import ./decode.bend as D

def same_kind(a: M.SqlType, b: M.SqlType) -> Bool:
  M.same_kind(a, b)

# Accumulate uses in reverse in constant time. Finalization validates shared
# names once, tightens nullability, and restores first-use binding order.
def add_use(fs: M.Fields, name: String, kind: M.SqlType, nullable: Bool) -> M.Fields:
  M.Field{name, kind, nullable} <> fs

def append_uses_rev(added_rev: M.Fields, dst_rev: M.Fields) -> M.Fields:
  List.append(&2, M.Field, added_rev, dst_rev)

def ParameterIndex() -> Data:
  Map<&2, Maybe<&2, M.Field>>

type Parameters is Data:
  Parameters{index: ParameterIndex, fields: M.Fields, repeated: Bool, tightened: Bool}
  ParametersErr{msg: String}

type FinalParams is Data:
  FinalParams{fields: M.Fields, repeated: Bool}

def merge_tighten(tighten: Bool, index: ParameterIndex, +name: String, kind: M.SqlType, fields: M.Fields, tightened: Bool) -> Parameters:
  match tighten:
    case True{}: Parameters{Map.set(&2, Maybe<&2, M.Field>, index, name, Some{M.Field{name, kind, False{}}}), fields, True{}, True{}}
    case False{}: Parameters{index, fields, True{}, tightened}

def merge_same(ok: Bool, index: ParameterIndex, +name: String, kind: M.SqlType, old_null: Bool, nullable: Bool, fields: M.Fields, tightened: Bool) -> Parameters:
  match ok:
    case False{}: ParametersErr{"incompatible uses of parameter :" ++ name}
    case True{}: merge_tighten(old_null && Bool.not(nullable), index, name, kind, fields, tightened)

def merge_parameter(found: ParameterIndex & Maybe<&2, M.Field>, +name: String, +kind: M.SqlType, +nullable: Bool, fields: M.Fields, repeated: Bool, tightened: Bool) -> Parameters:
  (index, previous) = found
  match previous:
    case None{}:
      +entry : M.Field = M.Field{name, kind, nullable}
      Parameters{Map.set(&2, Maybe<&2, M.Field>, index, name, Some{entry}), entry <> fields, repeated, tightened}
    case Some{M.Field{_, old_kind, old_null}}:
      merge_same(M.same_kind(old_kind, kind), index, name, kind, old_null, nullable, fields, tightened)

def add_parameter(state: Parameters, field: M.Field) -> Parameters:
  match state:
    case ParametersErr{msg}: ParametersErr{msg}
    case Parameters{index, fields, repeated, tightened}:
      M.Field{+name, kind, nullable} = field
      merge_parameter(Map.get(Maybe<&2, M.Field>, None{}, index, name), name, kind, nullable, fields, repeated, tightened)

def collect_parameters(uses: M.Fields, state: Parameters) -> Parameters:
  match uses:
    case Nil{}: state
    case f <> rest: collect_parameters(rest, add_parameter(state, f))

type Resolved is Data:
  Resolved{index: ParameterIndex, fields: M.Fields}
  ResolvedErr{msg: String}

def resolve_parameter(found: ParameterIndex & Maybe<&2, M.Field>, acc: M.Fields) -> Resolved:
  (index, entry) = found
  match entry:
    case Some{f}: Resolved{index, f <> acc}
    case None{}: ResolvedErr{"missing inferred parameter"}

# Fields are stored in reverse first-use order, so prepending into acc restores
# first-use order in one pass when any repeated parameter tightened nullability.
def parameter_fields(fields: M.Fields, state: Resolved, repeated: Bool) -> M.Checked(FinalParams):
  match fields:
    case Nil{}:
      match state:
        case ResolvedErr{msg}: Fail{msg}
        case Resolved{_, acc}: Done{FinalParams{acc, repeated}}
    case M.Field{name, _, _} <> rest:
      match state:
        case ResolvedErr{msg}: Fail{msg}
        case Resolved{index, acc}:
          parameter_fields(rest, resolve_parameter(Map.get(Maybe<&2, M.Field>, None{}, index, name), acc), repeated)

def finish_parameters(state: Parameters) -> M.Checked(FinalParams):
  match state:
    case ParametersErr{msg}: Fail{msg}
    case Parameters{index, fields, repeated, tightened}:
      match tightened:
        case False{}: Done{FinalParams{List.reverse(&2, M.Field, fields), repeated}}
        case True{}: parameter_fields(fields, Resolved{index, Nil{}}, repeated)

def finalize_plan_params(uses: M.Fields) -> M.Checked(FinalParams):
  finish_parameters(collect_parameters(List.reverse(&2, M.Field, uses), Parameters{MTip{}, Nil{}, False{}, False{}}))

def unpack_final_fields(r: M.Checked(FinalParams)) -> M.Checked(M.Fields):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{FinalParams{fs, _}}: Done{fs}

def finalize_parameters(uses: M.Fields) -> M.Checked(M.Fields):
  unpack_final_fields(finalize_plan_params(uses))

# ---- Table / CTE / JOIN scopes and column resolution ----

type Source is Data:
  Source{alias: String, fields: M.Fields, computed: L.Tokens}

def Sources() -> Data:
  List<&2, Source>

type Scope is Data:
  Scope{sources: Sources, outer: Sources}

type ResolvedCol is Data:
  ResolvedCol{qualifier: String, column: String, field: M.Field, computed: Bool, from_outer: Bool}

def single_scope(table_name: String, fields: M.Fields) -> Scope:
  Scope{[Source{table_name, fields, Nil{}}], Nil{}}

def make_nullable_fields(fs: M.Fields) -> M.Fields:
  match fs:
    case Nil{}: Nil{}
    case M.Field{n, k, _} <> rest: M.Field{n, k, True{}} <> make_nullable_fields(rest)

def promote_source_nullable(src: Source) -> Source:
  Source{alias, fs, comp} = src
  Source{alias, make_nullable_fields(fs), comp}

def has_alias(sources: Sources, +alias: String) -> Bool:
  match sources:
    case Nil{}: False{}
    case Source{a, _, _} <> rest: String.eq(a, alias) || has_alias(rest, alias)

def find_source(sources: Sources, +alias: String) -> Maybe<&2, Source>:
  match sources:
    case Nil{}: None{}
    case Source{+a, fs, comp} <> rest:
      Bool.pick(Maybe<&2, Source>, String.eq(a, alias), Some{Source{a, fs, comp}}, find_source(rest, alias))

def resolve_in_source(src: Source, +col: String, from_outer: Bool) -> M.Checked(ResolvedCol):
  Source{+alias, fs, comp} = src
  do M.Checked<ResolvedCol>:
    f : M.Field <- S.lookup(fs, col)
    return ResolvedCol{alias, col, f, S.contains(comp, col), from_outer}

def resolve_qual_outer_pick(found: Maybe<&2, Source>, qual: String, col: String) -> M.Checked(ResolvedCol):
  match found:
    case Some{src}: resolve_in_source(src, col, True{})
    case None{}: Fail{"unknown table or alias: " ++ qual}

def resolve_qual_outer(outer: Sources, +qual: String, col: String) -> M.Checked(ResolvedCol):
  resolve_qual_outer_pick(find_source(outer, qual), qual, col)

def resolve_qual_pick(found: Maybe<&2, Source>, outer: Sources, qual: String, col: String) -> M.Checked(ResolvedCol):
  match found:
    case Some{src}: resolve_in_source(src, col, False{})
    case None{}: resolve_qual_outer(outer, qual, col)

def resolve_qualified(scope: Scope, +qual: String, col: String) -> M.Checked(ResolvedCol):
  Scope{sources, outer} = scope
  resolve_qual_pick(find_source(sources, qual), outer, qual, col)

type LookupMatch is Data:
  NoMatch{}
  OneMatch{col: ResolvedCol}
  Ambiguous{}

def add_unqual_match(cur: LookupMatch, hit: ResolvedCol) -> LookupMatch:
  match cur:
    case NoMatch{}: OneMatch{hit}
    case OneMatch{_}: Ambiguous{}
    case Ambiguous{}: Ambiguous{}

def scan_field_in(fs: M.Fields, +col: String) -> Maybe<&2, M.Field>:
  match fs:
    case Nil{}: None{}
    case M.Field{+n, k, z} <> rest:
      Bool.pick(Maybe<&2, M.Field>, String.eq(n, col), Some{M.Field{n, k, z}}, scan_field_in(rest, col))

def scan_source_match(cur: LookupMatch, found: Maybe<&2, M.Field>, alias: String, col: String, comp: Bool, from_outer: Bool) -> LookupMatch:
  match found:
    case None{}: cur
    case Some{f}: add_unqual_match(cur, ResolvedCol{alias, col, f, comp, from_outer})

def scan_sources(sources: Sources, +col: String, +from_outer: Bool, acc: LookupMatch) -> LookupMatch:
  match sources:
    case Nil{}: acc
    case Source{alias, fs, comp} <> rest:
      next = scan_source_match(acc, scan_field_in(fs, col), alias, col, S.contains(comp, col), from_outer)
      scan_sources(rest, col, from_outer, next)

def finish_unqual_outer(m: LookupMatch, col: String) -> M.Checked(ResolvedCol):
  match m:
    case OneMatch{rc}: Done{rc}
    case Ambiguous{}: Fail{"ambiguous column: " ++ col}
    case NoMatch{}: Fail{"unknown column: " ++ col}

def finish_unqual_inner(m: LookupMatch, outer: Sources, +col: String) -> M.Checked(ResolvedCol):
  match m:
    case OneMatch{rc}: Done{rc}
    case Ambiguous{}: Fail{"ambiguous column: " ++ col}
    case NoMatch{}: finish_unqual_outer(scan_sources(outer, col, True{}, NoMatch{}), col)

def resolve_unqualified(scope: Scope, +col: String) -> M.Checked(ResolvedCol):
  Scope{sources, outer} = scope
  finish_unqual_inner(scan_sources(sources, col, False{}, NoMatch{}), outer, col)

def quote_ident(name: String) -> String:
  "\"" ++ name ++ "\""

def col_ref_sql(rc: ResolvedCol, qualify: Bool) -> String:
  ResolvedCol{qual, +col, _, _, from_outer} = rc
  Bool.pick(String, qualify || from_outer, quote_ident(qual) ++ "." ++ quote_ident(col), col)

# ---- Typed SQL value and literal checking for all 10 SQL types ----

type DualTokens is Data:
  DualTokens{sq: L.Tokens, pg: L.Tokens}

type ValueResult is Data:
  ValueResult{params: M.Fields, sq: L.Tokens, pg: L.Tokens}

def valid_param_use(ok: Bool, +param: String, kind: M.SqlType, null: Bool, params: M.Fields) -> M.Checked(M.Fields):
  match ok:
    case True{}: Done{add_use(params, param, kind, null)}
    case False{}: Fail{"invalid parameter name: " ++ param}

def checked_ok(-A: Data, r: D.Checked(A)) -> Bool:
  match r:
    case Done{_}: True{}
    case Fail{_}: False{}

def str_checked_ok(-A: Data, parse: String -> D.Checked(A), raw: Maybe<&2, String>) -> Bool:
  match raw:
    case Some{s}: checked_ok(A, parse(s))
    case None{}: False{}

def numeric_ok_dual(m: Maybe<&2, String>, is_real: Bool, name: String) -> M.Checked(DualTokens):
  match m is_real:
    case Some{+s} True{}:
      do M.Checked<DualTokens>:
        M.require(checked_ok(D.F64, D.read_real(s)), "invalid floating-point literal for " ++ name)
        return DualTokens{[s], [s]}
    case Some{+s} False{}:
      do M.Checked<DualTokens>:
        M.require(checked_ok(D.Decimal, D.read_decimal(s)), "invalid decimal literal for " ++ name)
        return DualTokens{[s], [s]}
    case None{} _: Fail{"expected a numeric literal or :parameter for " ++ name}

def blob_lit_dual(m: Maybe<&2, String>, name: String) -> M.Checked(DualTokens):
  match m:
    case Some{+hex}: Done{DualTokens{["x'" ++ hex ++ "'"], ["decode('" ++ hex ++ "', 'hex')"]}}
    case None{}: Fail{"expected a BLOB hex literal (X'...') or :parameter for " ++ name}

def int_lit_dual(tokens: L.Tokens, name: String) -> M.Checked(DualTokens):
  match tokens:
    case [+raw]:
      do M.Checked<DualTokens>:
        M.require(L.integer_literal(raw, False{}), "expected a typed literal or :parameter for " ++ name)
        return DualTokens{[raw], [raw]}
    case ["+", +raw]:
      do M.Checked<DualTokens>:
        M.require(L.integer_literal(raw, False{}), "invalid signed integer for " ++ name)
        return DualTokens{["+", raw], ["+", raw]}
    case ["-", +raw]:
      do M.Checked<DualTokens>:
        M.require(L.integer_literal(raw, True{}), "invalid signed integer for " ++ name)
        return DualTokens{["-", raw], ["-", raw]}
    case _: Fail{"expected a typed literal or :parameter for " ++ name}

def text_lit_dual(tokens: L.Tokens, name: String) -> M.Checked(DualTokens):
  match tokens:
    case [+raw]:
      do M.Checked<DualTokens>:
        M.require(String.starts_with(raw, "'"), "expected a typed literal or :parameter for " ++ name)
        return DualTokens{[raw], [raw]}
    case _: Fail{"expected a typed literal or :parameter for " ++ name}

def bool_lit_dual(tokens: L.Tokens, name: String) -> M.Checked(DualTokens):
  match tokens:
    case [+raw]:
      do M.Checked<DualTokens>:
        M.require(String.eq(raw, "true") || String.eq(raw, "false"), "expected a typed literal or :parameter for " ++ name)
        return DualTokens{[raw], [raw]}
    case _: Fail{"expected a typed literal or :parameter for " ++ name}

def checked_str_lit_dual(-A: Data, parse: String -> D.Checked(A), tokens: L.Tokens, label: String, name: String) -> M.Checked(DualTokens):
  match tokens:
    case [+raw]:
      do M.Checked<DualTokens>:
        M.require(str_checked_ok(A, parse, L.unquote_string(raw)), "expected a valid " ++ label ++ " literal or :parameter for " ++ name)
        return DualTokens{[raw], [raw]}
    case _: Fail{"expected a valid " ++ label ++ " literal or :parameter for " ++ name}

def decimal_lit_single(+raw: String, is_str: Bool, name: String) -> M.Checked(DualTokens):
  match is_str:
    case True{}: checked_str_lit_dual(D.Decimal, D.read_decimal, [raw], "NUMERIC/DECIMAL", name)
    case False{}: numeric_ok_dual(L.numeric_text([raw]), False{}, name)

def decimal_lit_check(tokens: L.Tokens, name: String) -> M.Checked(DualTokens):
  match tokens:
    case [+raw]: decimal_lit_single(raw, String.starts_with(raw, "'"), name)
    case other: numeric_ok_dual(L.numeric_text(other), False{}, name)

def literal_dual(kind: M.SqlType, tokens: L.Tokens, name: String) -> M.Checked(DualTokens):
  match kind:
    case M.SqlInt{}: int_lit_dual(tokens, name)
    case M.SqlText{}: text_lit_dual(tokens, name)
    case M.SqlBool{}: bool_lit_dual(tokens, name)
    case M.SqlReal{}: numeric_ok_dual(L.numeric_text(tokens), True{}, name)
    case M.SqlBlob{}: blob_lit_dual(L.hex_blob_literal(tokens), name)
    case M.SqlDate{}: checked_str_lit_dual(D.Date, D.read_date, tokens, "DATE", name)
    case M.SqlTimestamp{}: checked_str_lit_dual(D.Timestamp, D.read_timestamp, tokens, "TIMESTAMP", name)
    case M.SqlTimestamptz{}: checked_str_lit_dual(D.Timestamptz, D.read_timestamptz, tokens, "TIMESTAMPTZ", name)
    case M.SqlDecimal{}: decimal_lit_check(tokens, name)
    case M.SqlJson{}: checked_str_lit_dual(D.Json, D.read_json, tokens, "JSON", name)

def value_dual_from_dt(dt: DualTokens, params: M.Fields) -> ValueResult:
  DualTokens{sq, pg} = dt
  ValueResult{params, sq, pg}

def value_dual_lit(tokens: L.Tokens, field: M.Field, params: M.Fields) -> M.Checked(ValueResult):
  M.Field{name, kind, _} = field
  do M.Checked<ValueResult>:
    dt : DualTokens <- literal_dual(kind, tokens, name)
    return value_dual_from_dt(dt, params)

def value_dual_null(nullable: Bool, name: String, params: M.Fields) -> M.Checked(ValueResult):
  do M.Checked<ValueResult>:
    M.require(nullable, "NULL is not allowed for non-null column " ++ name)
    return ValueResult{params, ["null"], ["null"]}

def value_dual_single(+raw: String, field: M.Field, params: M.Fields) -> M.Checked(ValueResult):
  match raw:
    case SCon{Chr{58}, +param}:
      M.Field{_, k, null} = field
      do M.Checked<ValueResult>:
        next : M.Fields <- valid_param_use(L.identifier(param), param, k, null, params)
        +tok : String = ":" ++ param
        return ValueResult{next, [tok], [tok]}
    case "null":
      M.Field{name, _, nullable} = field
      value_dual_null(nullable, name, params)
    case other: value_dual_lit([other], field, params)

def value_dual(tokens: L.Tokens, field: M.Field, params: M.Fields) -> M.Checked(ValueResult):
  match tokens:
    case [raw]: value_dual_single(raw, field, params)
    case h <> t: value_dual_lit(h <> t, field, params)
    case Nil{}: Fail{"expected one literal or :parameter"}

def unpack_val_params(r: M.Checked(ValueResult)) -> M.Checked(M.Fields):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{ValueResult{ps, _, _}}: Done{ps}

def value(tokens: L.Tokens, field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  unpack_val_params(value_dual(tokens, field, params))

# ---- Aggregate expression checking (COUNT, SUM, MIN, MAX, AVG) ----

def is_agg_name(+word: String) -> Bool:
  String.eq(word, "count") || String.eq(word, "sum") || String.eq(word, "avg") ||
    String.eq(word, "min") || String.eq(word, "max")

type AggResult is Data:
  AggResult{kind: M.SqlType, nullable: Bool, sqlite_expr: String, pg_expr: String, rest: L.Tokens}

def parse_col_ref(ts: L.Tokens, scope: Scope) -> M.Checked(ResolvedCol):
  match ts:
    case [qual, ".", col]: resolve_qualified(scope, qual, col)
    case [col]: resolve_unqualified(scope, col)
    case _: Fail{"expected column name in aggregate"}

def agg_sum_pg(kind: M.SqlType, +inner: String) -> String:
  match kind:
    case M.SqlInt{}: "CAST(" ++ inner ++ " AS BIGINT)"
    case M.SqlReal{}: "CAST(" ++ inner ++ " AS DOUBLE PRECISION)"
    case _: inner

def agg_col_dispatch(func: String, +kind: M.SqlType, +expr: String, rest: L.Tokens) -> M.Checked(AggResult):
  match func:
    case "count": Done{AggResult{M.SqlInt{}, False{}, expr, expr, rest}}
    case "sum":
      do M.Checked<AggResult>:
        M.require(M.is_numeric_kind(kind), "SUM requires a numeric column (INT, REAL, or NUMERIC)")
        return AggResult{kind, True{}, expr, agg_sum_pg(kind, expr), rest}
    case "avg":
      do M.Checked<AggResult>:
        M.require(M.is_numeric_kind(kind), "AVG requires a numeric column (INT, REAL, or NUMERIC)")
        return AggResult{M.SqlReal{}, True{}, expr, "CAST(" ++ expr ++ " AS DOUBLE PRECISION)", rest}
    case "min":
      do M.Checked<AggResult>:
        M.require(M.is_ordered_kind(kind), "MIN does not support BOOLEAN or JSON columns")
        return AggResult{kind, True{}, expr, expr, rest}
    case "max":
      do M.Checked<AggResult>:
        M.require(M.is_ordered_kind(kind), "MAX does not support BOOLEAN or JSON columns")
        return AggResult{kind, True{}, expr, expr, rest}
    case _: Fail{"unsupported aggregate function: " ++ func}

def agg_col_build(+func: String, distinct: Bool, +rc: ResolvedCol, qualify: Bool, rest: L.Tokens) -> M.Checked(AggResult):
  ResolvedCol{_, _, M.Field{_, kind, _}, _, _} = rc
  +col_sql = col_ref_sql(rc, qualify)
  arg_sql = Bool.pick(String, distinct, "distinct " ++ col_sql, col_sql)
  agg_col_dispatch(func, kind, func ++ "(" ++ arg_sql ++ ")", rest)

def agg_inside(+func: String, inside: L.Tokens, scope: Scope, qualify: Bool, rest: L.Tokens) -> M.Checked(AggResult):
  match inside:
    case ["*"]:
      do M.Checked<AggResult>:
        M.require(String.eq(func, "count"), "only COUNT accepts *")
        return AggResult{M.SqlInt{}, False{}, "count(*)", "count(*)", rest}
    case "distinct" <> arg:
      do M.Checked<AggResult>:
        M.require(String.eq(func, "count") || String.eq(func, "sum") || String.eq(func, "avg"), "DISTINCT is not supported in " ++ func)
        rc : ResolvedCol <- parse_col_ref(arg, scope)
        agg_col_build(func, True{}, rc, qualify, rest)
    case arg:
      do M.Checked<AggResult>:
        rc : ResolvedCol <- parse_col_ref(arg, scope)
        agg_col_build(func, False{}, rc, qualify, rest)

def agg_split(func: String, sp: L.Split, scope: Scope, qualify: Bool) -> M.Checked(AggResult):
  L.Split{inside, after, _} = sp
  agg_inside(func, inside, scope, qualify, after)

def parse_agg(func: String, after_open: L.Tokens, scope: Scope, qualify: Bool) -> M.Checked(AggResult):
  do M.Checked<AggResult>:
    sp : L.Split <- L.take_paren(after_open)
    agg_split(func, sp, scope, qualify)

# ---- Pure SQL predicate AST parser (syntax only; typechecked in checker.bend) ----

type PredAtom is Data:
  AtomSubq{tokens: L.Tokens}
  AtomAgg{func: String, inside: L.Tokens}
  AtomQualCol{qual: String, col: String}
  AtomIdent{name: String}
  AtomParam{name: String}
  AtomNull{}
  AtomBool{val: Bool}
  AtomStr{raw: String}
  AtomBlob{lit: String}
  AtomNum{tokens: L.Tokens}

type PredNode is Data:
  PNot{inner: PredNode}
  PAnd{left: PredNode, right: PredNode}
  POr{left: PredNode, right: PredNode}
  PParen{inner: PredNode}
  PExists{tokens: L.Tokens}
  PCmp{lhs: PredAtom, op: String, rhs: PredAtom}
  PIsNull{lhs: PredAtom, negated: Bool}
  PLike{lhs: PredAtom, negated: Bool, rhs: PredAtom, escape: Maybe<&2, String>}
  PBetween{lhs: PredAtom, negated: Bool, lo: PredAtom, hi: PredAtom}
  PInList{lhs: PredAtom, negated: Bool, items: List<&2, PredAtom>}
  PInSubq{lhs: PredAtom, negated: Bool, tokens: L.Tokens}

type AtomParsed is Data:
  AtomParsed{atom: PredAtom, rest: L.Tokens}

type NodeParsed is Data:
  NodeParsed{node: PredNode, rest: L.Tokens}

def starts_subquery(ts: L.Tokens) -> Bool:
  match ts:
    case "select" <> _: True{}
    case "with" <> _: True{}
    case _: False{}

def starts_digit(s: String) -> Bool:
  match s:
    case SCon{c, _}: Char.is_digit(c)
    case SNil{}: False{}

def take_exp_tail(+head: L.Tokens, prev: String, ts: L.Tokens) -> L.Split:
  match ts:
    case +sign <> +exp <> +rest:
      take = L.ends_with_e(prev) && L.is_exp_sign(sign) && L.digits(exp)
      Bool.pick(L.Split, take,
        L.Split{List.append(&2, String, head, [sign, exp]), rest, True{}},
        L.Split{head, sign <> exp <> rest, True{}})
    case other: L.Split{head, other, True{}}

def take_dot_tail(+num: String, ts: L.Tokens) -> L.Split:
  match ts:
    case "." <> +frac <> +rest:
      Bool.pick(L.Split, starts_digit(frac),
        take_exp_tail([num, ".", frac], frac, rest),
        L.Split{[num, "."], frac <> rest, True{}})
    case "." <> Nil{}: L.Split{[num, "."], Nil{}, True{}}
    case other: take_exp_tail([num], num, other)

def take_unsigned_num(ts: L.Tokens) -> L.Split:
  match ts:
    case "." <> +frac <> +rest:
      Bool.pick(L.Split, starts_digit(frac),
        take_exp_tail([".", frac], frac, rest),
        L.Split{Nil{}, "." <> frac <> rest, False{}})
    case +num <> +rest:
      Bool.pick(L.Split, starts_digit(num),
        take_dot_tail(num, rest),
        L.Split{Nil{}, num <> rest, False{}})
    case Nil{}: L.Split{Nil{}, Nil{}, False{}}

def prepend_num_sign(sign: String, sp: L.Split) -> L.Split:
  L.Split{toks, rest, +ok} = sp
  L.Split{Bool.pick(L.Tokens, ok, sign <> toks, Nil{}), rest, ok}

def take_numeric_prefix(ts: L.Tokens) -> L.Split:
  match ts:
    case "+" <> rest: prepend_num_sign("+", take_unsigned_num(rest))
    case "-" <> rest: prepend_num_sign("-", take_unsigned_num(rest))
    case other: take_unsigned_num(other)

def num_atom_split(sp: L.Split) -> M.Checked(AtomParsed):
  match sp:
    case L.Split{toks, rest, True{}}: Done{AtomParsed{AtomNum{toks}, rest}}
    case L.Split{_, _, False{}}: Fail{"expected operand in predicate"}

def agg_atom_split(func: String, sp: L.Split) -> AtomParsed:
  L.Split{inside, after, _} = sp
  AtomParsed{AtomAgg{func, inside}, after}

def parse_ident_atom_call(is_agg: Bool, word: String, after_open: L.Tokens) -> M.Checked(AtomParsed):
  match is_agg:
    case True{}:
      do M.Checked<AtomParsed>:
        sp : L.Split <- L.take_paren(after_open)
        return agg_atom_split(word, sp)
    case False{}: Fail{"unsupported function in predicate: " ++ word}

def parse_ident_atom(+word: String, rest: L.Tokens) -> M.Checked(AtomParsed):
  match rest:
    case "(" <> after_open: parse_ident_atom_call(is_agg_name(word), word, after_open)
    case "." <> col <> tail: Done{AtomParsed{AtomQualCol{word, col}, tail}}
    case other: Done{AtomParsed{AtomIdent{word}, other}}

def parse_x_atom(+lit: String, is_str: Bool, tail: L.Tokens) -> M.Checked(AtomParsed):
  match is_str:
    case True{}: Done{AtomParsed{AtomBlob{lit}, tail}}
    case False{}: parse_ident_atom("x", lit <> tail)

def parse_word_id(is_id: Bool, word: String, rest: L.Tokens) -> M.Checked(AtomParsed):
  match is_id:
    case True{}: parse_ident_atom(word, rest)
    case False{}: num_atom_split(take_numeric_prefix(word <> rest))

def parse_word_atom(+word: String, rest: L.Tokens) -> M.Checked(AtomParsed):
  match word:
    case "null": Done{AtomParsed{AtomNull{}, rest}}
    case "true": Done{AtomParsed{AtomBool{True{}}, rest}}
    case "false": Done{AtomParsed{AtomBool{False{}}, rest}}
    case "x":
      match rest:
        case +lit <> tail: parse_x_atom(lit, String.starts_with(lit, "'"), tail)
        case Nil{}: Done{AtomParsed{AtomIdent{"x"}, Nil{}}}
    case +other: parse_word_id(L.identifier(other), other, rest)

def parse_subq_atom_split(sp: L.Split) -> M.Checked(AtomParsed):
  L.Split{+inside, after, _} = sp
  do M.Checked<AtomParsed>:
    M.require(starts_subquery(inside), "expected scalar subquery")
    return AtomParsed{AtomSubq{inside}, after}

def parse_atom(ts: L.Tokens) -> M.Checked(AtomParsed):
  match ts:
    case SCon{Chr{58}, param} <> rest: Done{AtomParsed{AtomParam{param}, rest}}
    case "(" <> rest:
      do M.Checked<AtomParsed>:
        sp : L.Split <- L.take_paren(rest)
        parse_subq_atom_split(sp)
    case SCon{Chr{39}, body} <> rest: Done{AtomParsed{AtomStr{SCon{Chr{39}, body}}, rest}}
    case "+" <> rest: num_atom_split(take_numeric_prefix("+" <> rest))
    case "-" <> rest: num_atom_split(take_numeric_prefix("-" <> rest))
    case word <> rest: parse_word_atom(word, rest)
    case Nil{}: Fail{"incomplete predicate expression"}

def parse_lhs_atom(ts: L.Tokens) -> M.Checked(AtomParsed):
  match ts:
    case "(" <> rest:
      do M.Checked<AtomParsed>:
        sp : L.Split <- L.take_paren(rest)
        parse_subq_atom_split(sp)
    case +word <> rest:
      do M.Checked<AtomParsed>:
        M.require(L.identifier(word) && Bool.not(S.reserved(word)), "expected column, aggregate, or subquery in predicate, got " ++ word)
        parse_ident_atom(word, rest)
    case Nil{}: Fail{"incomplete predicate expression"}

def escape_character(raw: String) -> Bool:
  match raw:
    case "''''": True{}
    case SCon{Chr{39}, SCon{_, SCon{Chr{39}, SNil{}}}}: True{}
    case _: False{}

def parse_like_escape(lhs: PredAtom, negated: Bool, rhs_parsed: AtomParsed) -> M.Checked(NodeParsed):
  AtomParsed{rhs, rest} = rhs_parsed
  match rest:
    case "escape" <> +ch <> tail:
      do M.Checked<NodeParsed>:
        M.require(escape_character(ch), "ESCAPE requires a single-character string literal")
        return NodeParsed{PLike{lhs, negated, rhs, Some{ch}}, tail}
    case "escape" <> Nil{}: Fail{"ESCAPE requires a single-character string literal"}
    case other: Done{NodeParsed{PLike{lhs, negated, rhs, None{}}, other}}

def parse_like_op(lhs: PredAtom, negated: Bool, rest: L.Tokens) -> M.Checked(NodeParsed):
  do M.Checked<NodeParsed>:
    r : AtomParsed <- parse_atom(rest)
    parse_like_escape(lhs, negated, r)

def parse_between_done(lhs: PredAtom, negated: Bool, lo: PredAtom, hi_p: AtomParsed) -> NodeParsed:
  AtomParsed{hi, tail} = hi_p
  NodeParsed{PBetween{lhs, negated, lo, hi}, tail}

def parse_between_hi(lhs: PredAtom, negated: Bool, lo: PredAtom, after_and: L.Tokens) -> M.Checked(NodeParsed):
  do M.Checked<NodeParsed>:
    hi_p : AtomParsed <- parse_atom(after_and)
    return parse_between_done(lhs, negated, lo, hi_p)

def parse_between_after_lo(lhs: PredAtom, negated: Bool, lo_p: AtomParsed) -> M.Checked(NodeParsed):
  AtomParsed{lo, rest} = lo_p
  do M.Checked<NodeParsed>:
    after_and : L.Tokens <- S.expected_token(rest, "and")
    parse_between_hi(lhs, negated, lo, after_and)

def parse_between_op(lhs: PredAtom, negated: Bool, rest: L.Tokens) -> M.Checked(NodeParsed):
  do M.Checked<NodeParsed>:
    lo_p : AtomParsed <- parse_atom(rest)
    parse_between_after_lo(lhs, negated, lo_p)

def parse_in_item_done(ap: AtomParsed) -> M.Checked(PredAtom):
  AtomParsed{atom, rem} = ap
  do M.Checked<PredAtom>:
    M.require(List.is_empty(&2, String, rem), "unexpected tokens in IN list item")
    return atom

def parse_in_item(+item: L.Tokens) -> M.Checked(PredAtom):
  do M.Checked<PredAtom>:
    M.require(Bool.not(List.is_empty(&2, String, item)), "empty item in IN list")
    ap : AtomParsed <- parse_atom(item)
    parse_in_item_done(ap)

def parse_in_items_step(r: M.Checked(PredAtom), acc: List<&2, PredAtom>) -> M.Checked(List<&2, PredAtom>):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{a}: Done{a <> acc}

def parse_in_items_go(groups: L.Groups, state: M.Checked(List<&2, PredAtom>)) -> M.Checked(List<&2, PredAtom>):
  match groups state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{acc}: Done{List.reverse(&2, PredAtom, acc)}
    case g <> rest Done{acc}: parse_in_items_go(rest, parse_in_items_step(parse_in_item(g), acc))

def parse_in_body(is_subq: Bool, lhs: PredAtom, negated: Bool, +inside: L.Tokens, after: L.Tokens) -> M.Checked(NodeParsed):
  match is_subq:
    case True{}: Done{NodeParsed{PInSubq{lhs, negated, inside}, after}}
    case False{}:
      do M.Checked<NodeParsed>:
        M.require(Bool.not(List.is_empty(&2, String, inside)), "IN list cannot be empty")
        groups : L.Groups <- L.balanced_chunks(inside, ",")
        items : List<&2, PredAtom> <- parse_in_items_go(groups, Done{Nil{}})
        return NodeParsed{PInList{lhs, negated, items}, after}

def parse_in_split(lhs: PredAtom, negated: Bool, sp: L.Split) -> M.Checked(NodeParsed):
  L.Split{+inside, after, _} = sp
  parse_in_body(starts_subquery(inside), lhs, negated, inside, after)

def parse_in_op(lhs: PredAtom, negated: Bool, rest: L.Tokens) -> M.Checked(NodeParsed):
  match rest:
    case "(" <> tail:
      do M.Checked<NodeParsed>:
        sp : L.Split <- L.take_paren(tail)
        parse_in_split(lhs, negated, sp)
    case _: Fail{"expected opening parenthesis after IN"}

def parse_cmp_finish(lhs: PredAtom, op: String, rhs_p: AtomParsed) -> NodeParsed:
  AtomParsed{rhs, tail} = rhs_p
  NodeParsed{PCmp{lhs, op, rhs}, tail}

def parse_cmp_op(lhs: PredAtom, op: String, rest: L.Tokens) -> M.Checked(NodeParsed):
  do M.Checked<NodeParsed>:
    r : AtomParsed <- parse_atom(rest)
    return parse_cmp_finish(lhs, op, r)

def parse_is_null_op(lhs: PredAtom, rest: L.Tokens) -> M.Checked(NodeParsed):
  match rest:
    case "null" <> tail: Done{NodeParsed{PIsNull{lhs, False{}}, tail}}
    case "not" <> "null" <> tail: Done{NodeParsed{PIsNull{lhs, True{}}, tail}}
    case _: Fail{"expected [NOT] NULL after IS"}

def parse_not_op(lhs: PredAtom, rest: L.Tokens) -> M.Checked(NodeParsed):
  match rest:
    case "in" <> tail: parse_in_op(lhs, True{}, tail)
    case "between" <> tail: parse_between_op(lhs, True{}, tail)
    case "like" <> tail: parse_like_op(lhs, True{}, tail)
    case _: Fail{"expected IN, BETWEEN, or LIKE after NOT"}

def is_cmp_op(+op: String) -> Bool:
  String.eq(op, "=") || String.eq(op, "!=") || String.eq(op, "<>") ||
    String.eq(op, "<") || String.eq(op, "<=") || String.eq(op, ">") || String.eq(op, ">=")

def cmp_op_tag(+op: String) -> U32:
  Bool.pick(U32, is_cmp_op(op), 0,
    Bool.pick(U32, String.eq(op, "is"), 1,
      Bool.pick(U32, String.eq(op, "in"), 2,
        Bool.pick(U32, String.eq(op, "between"), 3,
          Bool.pick(U32, String.eq(op, "like"), 4,
            Bool.pick(U32, String.eq(op, "not"), 5, 6))))))

def parse_cmp_tag(tag: U32, op: String, lhs: PredAtom, rest: L.Tokens) -> M.Checked(NodeParsed):
  match tag:
    case 0: parse_cmp_op(lhs, op, rest)
    case 1: parse_is_null_op(lhs, rest)
    case 2: parse_in_op(lhs, False{}, rest)
    case 3: parse_between_op(lhs, False{}, rest)
    case 4: parse_like_op(lhs, False{}, rest)
    case 5: parse_not_op(lhs, rest)
    case _: Fail{"unsupported WHERE operator"}

def parse_cmp_after(ap: AtomParsed) -> M.Checked(NodeParsed):
  AtomParsed{lhs, rest} = ap
  match rest:
    case +op <> tail: parse_cmp_tag(cmp_op_tag(op), op, lhs, tail)
    case Nil{}: Fail{"expected comparison operator in predicate"}

def parse_cmp_node(ts: L.Tokens) -> M.Checked(NodeParsed):
  do M.Checked<NodeParsed>:
    ap : AtomParsed <- parse_lhs_atom(ts)
    parse_cmp_after(ap)

def parse_exists_split(sp: L.Split) -> M.Checked(NodeParsed):
  L.Split{+inside, after, _} = sp
  do M.Checked<NodeParsed>:
    M.require(starts_subquery(inside), "expected SELECT subquery in EXISTS")
    return NodeParsed{PExists{inside}, after}

def parse_exists_node(ts: L.Tokens) -> M.Checked(NodeParsed):
  match ts:
    case "(" <> tail:
      do M.Checked<NodeParsed>:
        sp : L.Split <- L.take_paren(tail)
        parse_exists_split(sp)
    case _: Fail{"expected (SELECT ...) after EXISTS"}

def wrap_not_node(r: M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{NodeParsed{n, rest}}: Done{NodeParsed{PNot{n}, rest}}

def wrap_paren_node(r: M.Checked(NodeParsed), after: L.Tokens) -> M.Checked(NodeParsed):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{NodeParsed{n, rem}}:
      do M.Checked<NodeParsed>:
        M.require(List.is_empty(&2, String, rem), "unexpected tokens inside parenthesized predicate")
        return NodeParsed{PParen{n}, after}

def join_or_node(left: PredNode, r: M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{NodeParsed{right, rest}}: Done{NodeParsed{POr{left, right}, rest}}

def join_and_node(left: PredNode, r: M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{NodeParsed{right, rest}}: Done{NodeParsed{PAnd{left, right}, rest}}

type PredKind is Data:
  POrMode{}
  PAndMode{}
  PAtomMode{}

def or_tail(np: NodeParsed, cont: L.Tokens -> M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  NodeParsed{lhs, rest} = np
  match rest:
    case "or" <> tail: join_or_node(lhs, cont(tail))
    case other: Done{NodeParsed{lhs, other}}

def and_tail(np: NodeParsed, cont: L.Tokens -> M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  NodeParsed{lhs, rest} = np
  match rest:
    case "and" <> tail: join_and_node(lhs, cont(tail))
    case other: Done{NodeParsed{lhs, other}}

def paren_node_pick(is_subq: Bool, tail: L.Tokens, +inside: L.Tokens, after: L.Tokens, inner: L.Tokens -> M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  match is_subq:
    case True{}: parse_cmp_node("(" <> tail)
    case False{}:
      do M.Checked<NodeParsed>:
        M.require(Bool.not(List.is_empty(&2, String, inside)), "empty parentheses in WHERE")
        wrap_paren_node(inner(inside), after)

def paren_node_split(sp: L.Split, tail: L.Tokens, inner: L.Tokens -> M.Checked(NodeParsed)) -> M.Checked(NodeParsed):
  L.Split{+inside, after, _} = sp
  paren_node_pick(starts_subquery(inside), tail, inside, after, inner)

def parse_node_go(fuel: Nat, mode: PredKind, ts: L.Tokens) -> M.Checked(NodeParsed):
  match fuel mode:
    case 0n _: Fail{"predicate expression too deeply nested"}
    case Succ{+f} POrMode{}:
      do M.Checked<NodeParsed>:
        lhs : NodeParsed <- parse_node_go(f, PAndMode{}, ts)
        or_tail(lhs, tail => parse_node_go(f, POrMode{}, tail))
    case Succ{+f} PAndMode{}:
      do M.Checked<NodeParsed>:
        lhs : NodeParsed <- parse_node_go(f, PAtomMode{}, ts)
        and_tail(lhs, tail => parse_node_go(f, PAndMode{}, tail))
    case Succ{+f} PAtomMode{}:
      match ts:
        case "not" <> tail: wrap_not_node(parse_node_go(f, PAtomMode{}, tail))
        case "exists" <> tail: parse_exists_node(tail)
        case "(" <> +tail:
          do M.Checked<NodeParsed>:
            sp : L.Split <- L.take_paren(tail)
            paren_node_split(sp, tail, ins => parse_node_go(f, POrMode{}, ins))
        case other: parse_cmp_node(other)

def pred_fuel(ts: L.Tokens) -> Nat:
  Nat.add(Nat.mul(List.length(&2, String, ts), 4n), 4n)

def finish_pred_node(np: NodeParsed) -> M.Checked(PredNode):
  NodeParsed{node, rem} = np
  do M.Checked<PredNode>:
    M.require(List.is_empty(&2, String, rem), "unexpected tokens in predicate")
    return node

def parse_predicate(+ts: L.Tokens) -> M.Checked(PredNode):
  do M.Checked<PredNode>:
    np : NodeParsed <- parse_node_go(pred_fuel(ts), POrMode{}, ts)
    finish_pred_node(np)

# ---- Non-subquery atom typechecking helpers shared with checker.bend ----

type GroupRef is Data:
  GroupRef{qualifier: String, column: String}

type PredConfig is Data:
  PredConfig{scope: Scope, allow_aggs: Bool, has_group: Bool, groups: List<&2, GroupRef>, qualify: Bool}

type AtomChecked is Data:
  AtomChecked{kind: M.SqlType, nullable: Bool, needs_cast: Bool, sq: L.Tokens, pg: L.Tokens, params: M.Fields}

def in_group_refs(gs: List<&2, GroupRef>, +qual: String, +col: String) -> Bool:
  match gs:
    case Nil{}: False{}
    case GroupRef{q, c} <> rest: (String.eq(q, qual) && String.eq(c, col)) || in_group_refs(rest, qual, col)

def check_grouped_col(rc: ResolvedCol, cfg: PredConfig) -> M.Checked(Unit):
  ResolvedCol{qual, +col, _, _, from_outer} = rc
  PredConfig{_, _, has_group, groups, _} = cfg
  M.require(Bool.not(has_group) || from_outer || in_group_refs(groups, qual, col),
    "column must appear in GROUP BY or be used in an aggregate: " ++ col)

def check_col_atom(+rc: ResolvedCol, +cfg: PredConfig, params: M.Fields) -> M.Checked(AtomChecked):
  ResolvedCol{_, _, M.Field{_, kind, nullable}, computed, _} = rc
  PredConfig{_, _, _, _, qualify} = cfg
  do M.Checked<AtomChecked>:
    check_grouped_col(rc, cfg)
    +sql : String = col_ref_sql(rc, qualify)
    return AtomChecked{kind, nullable, computed, [sql], [sql], params}

def agg_to_checked(ag: AggResult, params: M.Fields) -> AtomChecked:
  AggResult{kind, nullable, sq_e, pg_e, _} = ag
  AtomChecked{kind, nullable, True{}, [sq_e], [pg_e], params}

def check_agg_atom(allow: Bool, func: String, inside: L.Tokens, scope: Scope, qualify: Bool, params: M.Fields) -> M.Checked(AtomChecked):
  match allow:
    case False{}: Fail{"aggregate functions are not allowed here; use HAVING"}
    case True{}:
      do M.Checked<AtomChecked>:
        ag : AggResult <- agg_inside(func, inside, scope, qualify, Nil{})
        return agg_to_checked(ag, params)

def check_lhs_non_subq(atom: PredAtom, +cfg: PredConfig, params: M.Fields) -> M.Checked(AtomChecked):
  match atom:
    case AtomAgg{func, inside}:
      PredConfig{scope, allow_aggs, _, _, qualify} = cfg
      check_agg_atom(allow_aggs, func, inside, scope, qualify, params)
    case AtomQualCol{qual, col}:
      PredConfig{scope, _, _, _, _} = cfg
      do M.Checked<AtomChecked>:
        rc : ResolvedCol <- resolve_qualified(scope, qual, col)
        check_col_atom(rc, cfg, params)
    case AtomIdent{name}:
      PredConfig{scope, _, _, _, _} = cfg
      do M.Checked<AtomChecked>:
        rc : ResolvedCol <- resolve_unqualified(scope, name)
        check_col_atom(rc, cfg, params)
    case _: Fail{"expected column, aggregate, or scalar subquery on left side of predicate"}

def sqlite_param_tok(needs_cast: Bool, +kind: M.SqlType, +param: String) -> String:
  is_int_or_bool = M.same_kind(kind, M.SqlInt{}) || M.same_kind(kind, M.SqlBool{})
  Bool.pick(String, needs_cast && is_int_or_bool, ":cast_int:" ++ param, ":" ++ param)

def rhs_col_compatible(+rc: ResolvedCol, lhs_kind: M.SqlType, +cfg: PredConfig, params: M.Fields) -> M.Checked(ValueResult):
  ResolvedCol{_, _, M.Field{_, rkind, _}, _, _} = rc
  PredConfig{_, _, _, _, qualify} = cfg
  do M.Checked<ValueResult>:
    M.require(M.same_kind(lhs_kind, rkind), "incompatible column types in predicate")
    check_grouped_col(rc, cfg)
    +sql : String = col_ref_sql(rc, qualify)
    return ValueResult{params, [sql], [sql]}

def rhs_agg_compatible(ag: AggResult, lhs_kind: M.SqlType, params: M.Fields) -> M.Checked(ValueResult):
  AggResult{rkind, _, sq_e, pg_e, _} = ag
  do M.Checked<ValueResult>:
    M.require(M.same_kind(lhs_kind, rkind), "incompatible aggregate type in predicate")
    return ValueResult{params, [sq_e], [pg_e]}

def rhs_agg_allowed(allow: Bool, func: String, inside: L.Tokens, lhs_kind: M.SqlType, scope: Scope, qualify: Bool, params: M.Fields) -> M.Checked(ValueResult):
  match allow:
    case False{}: Fail{"aggregate functions are not allowed here; use HAVING"}
    case True{}:
      do M.Checked<ValueResult>:
        ag : AggResult <- agg_inside(func, inside, scope, qualify, Nil{})
        rhs_agg_compatible(ag, lhs_kind, params)

def check_rhs_non_subq(atom: PredAtom, +lhs_kind: M.SqlType, lhs_null: Bool, needs_cast: Bool, +cfg: PredConfig, params: M.Fields) -> M.Checked(ValueResult):
  match atom:
    case AtomNull{}: Fail{"compare NULL using IS [NOT] NULL"}
    case AtomParam{+param}:
      do M.Checked<ValueResult>:
        next : M.Fields <- valid_param_use(L.identifier(param), param, lhs_kind, lhs_null, params)
        return ValueResult{next, [sqlite_param_tok(needs_cast, lhs_kind, param)], [":" ++ param]}
    case AtomBool{True{}}: value_dual_lit(["true"], M.Field{"predicate", lhs_kind, lhs_null}, params)
    case AtomBool{False{}}: value_dual_lit(["false"], M.Field{"predicate", lhs_kind, lhs_null}, params)
    case AtomStr{raw}: value_dual_lit([raw], M.Field{"predicate", lhs_kind, lhs_null}, params)
    case AtomBlob{lit}: value_dual_lit(["x", lit], M.Field{"predicate", lhs_kind, lhs_null}, params)
    case AtomNum{toks}: value_dual_lit(toks, M.Field{"predicate", lhs_kind, lhs_null}, params)
    case AtomQualCol{qual, col}:
      PredConfig{scope, _, _, _, _} = cfg
      do M.Checked<ValueResult>:
        rc : ResolvedCol <- resolve_qualified(scope, qual, col)
        rhs_col_compatible(rc, lhs_kind, cfg, params)
    case AtomIdent{name}:
      PredConfig{scope, _, _, _, _} = cfg
      do M.Checked<ValueResult>:
        rc : ResolvedCol <- resolve_unqualified(scope, name)
        rhs_col_compatible(rc, lhs_kind, cfg, params)
    case AtomAgg{func, inside}:
      PredConfig{scope, allow_aggs, _, _, qualify} = cfg
      rhs_agg_allowed(allow_aggs, func, inside, lhs_kind, scope, qualify, params)
    case AtomSubq{_}: Fail{"subqueries are not supported in this context"}

# ---- Dual SQLite + PostgreSQL parameter slot substitution ----

type DualSlot is Data:
  DualSlot{sqlite: String, pg: String}

type SqlPair is Data:
  SqlPair{sqlite: String, pg: String}

def make_dual_slot_num(kind: M.SqlType, +num: String) -> DualSlot:
  match kind:
    case M.SqlInt{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::bigint"}}
    case M.SqlReal{}: DualSlot{"CAST(?" ++ num ++ " AS REAL)", SCon{'$', num ++ "::double precision"}}
    case M.SqlBlob{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::bytea"}}
    case M.SqlDate{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::date"}}
    case M.SqlTimestamp{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::timestamp"}}
    case M.SqlTimestamptz{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::timestamptz"}}
    case M.SqlDecimal{}: DualSlot{"CAST(?" ++ num ++ " AS NUMERIC)", SCon{'$', num ++ "::numeric"}}
    case _: DualSlot{SCon{'?', num}, SCon{'$', num}}

def make_dual_slot(index: U32, kind: M.SqlType) -> DualSlot:
  make_dual_slot_num(kind, U32.show(index))

def DualSlots() -> Data:
  Map<&2, DualSlot>

def index_dual_slots(fs: M.Fields, +index: U32, slots: DualSlots) -> DualSlots:
  match fs:
    case Nil{}: slots
    case M.Field{name, kind, _} <> rest:
      index_dual_slots(rest, (index + 1 : U32), Map.set(&2, DualSlot, slots, name, make_dual_slot(index, kind)))

def push_sq_slot_found(found: DualSlots & DualSlot, cast_int: Bool, acc: String) -> DualSlots & String:
  (slots, DualSlot{+s_txt, _}) = found
  text = Bool.pick(String, cast_int, "CAST(" ++ s_txt ++ " AS INTEGER)", s_txt)
  (slots, M.push(text, acc))

def push_sq_token(token: String, slots: DualSlots, acc: String) -> DualSlots & String:
  match token:
    case SCon{Chr{58}, SCon{'c', SCon{'a', SCon{'s', SCon{'t', SCon{'_', SCon{'i', SCon{'n', SCon{'t', SCon{Chr{58}, name}}}}}}}}}}:
      push_sq_slot_found(Map.get(DualSlot, DualSlot{"invalid_parameter", "invalid_parameter"}, slots, name), True{}, acc)
    case SCon{Chr{58}, name}:
      push_sq_slot_found(Map.get(DualSlot, DualSlot{"invalid_parameter", "invalid_parameter"}, slots, name), False{}, acc)
    case other: (slots, M.push(other, acc))

def render_sq_rest(ts: L.Tokens, state: DualSlots & String) -> DualSlots & String:
  match ts:
    case Nil{}: state
    case token <> rest:
      (slots, acc) = state
      render_sq_rest(rest, push_sq_token(token, slots, SCon{' ', acc}))

def render_sq_first(ts: L.Tokens, slots: DualSlots) -> DualSlots & String:
  match ts:
    case Nil{}: (slots, "")
    case token <> rest: render_sq_rest(rest, push_sq_token(token, slots, ""))

def push_pg_slot_found(found: DualSlots & DualSlot, acc: String) -> DualSlots & String:
  (slots, DualSlot{_, p_txt}) = found
  (slots, M.push(p_txt, acc))

def push_pg_token(token: String, slots: DualSlots, acc: String) -> DualSlots & String:
  match token:
    case SCon{Chr{58}, name}:
      push_pg_slot_found(Map.get(DualSlot, DualSlot{"invalid_parameter", "invalid_parameter"}, slots, name), acc)
    case other: (slots, M.push(other, acc))

def render_pg_rest(ts: L.Tokens, state: DualSlots & String) -> DualSlots & String:
  match ts:
    case Nil{}: state
    case token <> rest:
      (slots, acc) = state
      render_pg_rest(rest, push_pg_token(token, slots, SCon{' ', acc}))

def render_pg_first(ts: L.Tokens, slots: DualSlots) -> DualSlots & String:
  match ts:
    case Nil{}: (slots, "")
    case token <> rest: render_pg_rest(rest, push_pg_token(token, slots, ""))

def finish_pg_pair(sq_rev: String, pg_res: DualSlots & String) -> SqlPair:
  (_, pg_rev) = pg_res
  SqlPair{String.reverse(sq_rev), String.reverse(pg_rev)}

def finish_render_pair(sq_res: DualSlots & String, pg_ts: L.Tokens) -> SqlPair:
  (slots, sq_rev) = sq_res
  finish_pg_pair(sq_rev, render_pg_first(pg_ts, slots))

def render_dual(sq_ts: L.Tokens, pg_ts: L.Tokens, params: M.Fields) -> SqlPair:
  finish_render_pair(render_sq_first(sq_ts, index_dual_slots(params, 1, MTip{})), pg_ts)

def sql_both(+ts: L.Tokens, params: M.Fields, repeated: Bool) -> SqlPair:
  render_dual(ts, ts, params)

def pick_sql(pair: SqlPair, sqlite: Bool) -> String:
  SqlPair{sq, pg} = pair
  match sqlite:
    case True{}: sq
    case False{}: pg

def sql(ts: L.Tokens, params: M.Fields, sqlite: Bool) -> String:
  pick_sql(sql_both(ts, params, True{}), sqlite)
