import Base
import ./model.bend as M
import ./lexer.bend as L
import ./schema.bend as S

def same_kind(a: M.SqlType, b: M.SqlType) -> Bool:
  M.same_kind(a, b)

# Accumulate uses in reverse in constant time. Finalization validates shared
# names once, tightens nullability, and restores first-use binding order.
def add_use(fs: M.Fields, name: String, kind: M.SqlType, nullable: Bool) -> M.Fields:
  M.Field{name, kind, nullable} <> fs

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

def literal(kind: M.SqlType, +value: String, negative: Bool) -> Bool:
  match kind:
    case M.SqlInt{}: L.integer_literal(value, negative)
    case M.SqlText{}: Bool.not(negative) && String.starts_with(value, "'")
    case M.SqlBool{}: Bool.not(negative) && (String.eq(value, "true") || String.eq(value, "false"))

def valid_param_use(ok: Bool, +param: String, kind: M.SqlType, null: Bool, params: M.Fields) -> M.Checked(M.Fields):
  match ok:
    case True{}: Done{add_use(params, param, kind, null)}
    case False{}: Fail{"invalid parameter name: " ++ param}

def valid_value(ok: Bool, name: String, params: M.Fields) -> M.Checked(M.Fields):
  match ok:
    case True{}: Done{params}
    case False{}: Fail{"expected a typed literal or :parameter for " ++ name}

def value_single(+raw: String, field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  match raw:
    case SCon{Chr{58}, +param}:
      M.Field{_, k, null} = field
      valid_param_use(L.identifier(param), param, k, null, params)
    case _:
      M.Field{n, k, nullable} = field
      null = String.eq(raw, "null")
      valid_value(Bool.pick(Bool, null, nullable, literal(k, raw, False{})), n, params)

def signed_value(raw: String, field: M.Field, negative: Bool, params: M.Fields) -> M.Checked(M.Fields):
  M.Field{n, kind, _} = field
  do M.Checked<M.Fields>:
    M.require(M.same_kind(kind, M.SqlInt{}) && L.integer_literal(raw, negative), "invalid signed integer for " ++ n)
    return params

def value_pair(sign: String, raw: String, field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  match sign:
    case "+": signed_value(raw, field, False{}, params)
    case "-": signed_value(raw, field, True{}, params)
    case _: Fail{"expected one literal or :parameter"}

def value(tokens: L.Tokens, field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  match tokens:
    case [raw]: value_single(raw, field, params)
    case [sign, raw]: value_pair(sign, raw, field, params)
    case _: Fail{"expected one literal or :parameter"}

# The predicate checker is a single pass over the token stream. Parentheses,
# NOT, AND and OR stay in the emitted SQL so the database applies SQL precedence.
# States distinguish BETWEEN's AND and IN's parentheses from boolean syntax.
type PredicateMode is Data:
  Term{}
  Operator{field: M.Field}
  NegatedOperator{field: M.Field}
  Operand{field: M.Field, next: PredicateMode}
  SignedOperand{field: M.Field, negative: Bool, next: PredicateMode}
  NullTest{negated: Bool}
  InOpen{field: M.Field}
  InMore{field: M.Field}
  BetweenAnd{field: M.Field}
  Complete{}
  LikeEnd{}
  EscapeValue{}

def compatible_columns(field: M.Field, other: M.Field) -> M.Checked(Unit):
  M.Field{_, kind, _} = field
  M.Field{_, rhs, _} = other
  M.require(M.same_kind(kind, rhs), "incompatible column types in WHERE")

def comparison_ident(is_ident: Bool, raw: String, field: M.Field, fs: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match is_ident:
    case True{}:
      do M.Checked<M.Fields>:
        other : M.Field <- S.lookup(fs, raw)
        compatible_columns(field, other)
        return params
    case False{}: value_single(raw, field, params)

def comparison_bool(field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  M.Field{n, k, _} = field
  valid_value(M.same_kind(k, M.SqlBool{}), n, params)

def comparison_text(field: M.Field, params: M.Fields) -> M.Checked(M.Fields):
  M.Field{n, k, _} = field
  valid_value(M.same_kind(k, M.SqlText{}), n, params)

def comparison_word(raw: String, field: M.Field, fs: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match raw:
    case "null": Fail{"compare NULL using IS [NOT] NULL"}
    case "true": comparison_bool(field, params)
    case "false": comparison_bool(field, params)
    case +other: comparison_ident(L.identifier(other), other, field, fs, params)

def comparison_value(raw: String, field: M.Field, fs: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match raw:
    case SCon{Chr{58}, +param}:
      M.Field{_, k, null} = field
      valid_param_use(L.identifier(param), param, k, null, params)
    case SCon{Chr{39}, _}: comparison_text(field, params)
    case other: comparison_word(other, field, fs, params)

def escape_character(raw: String) -> Bool:
  match raw:
    case "''''": True{}
    case SCon{Chr{39}, SCon{_, SCon{Chr{39}, SNil{}}}}: True{}
    case _: False{}

type PredicateState is Data:
  PredicateState{params: M.Fields, depth: Nat, mode: PredicateMode}
  PredicateErr{msg: String}

def term_lookup(found: M.Checked(M.Field), params: M.Fields, depth: Nat) -> PredicateState:
  match found:
    case Fail{msg}: PredicateErr{msg}
    case Done{field}: PredicateState{params, depth, Operator{field}}

def predicate_term(raw: String, fs: M.Fields, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case "(": PredicateState{params, 1n+depth, Term{}}
    case "not": PredicateState{params, depth, Term{}}
    case other: term_lookup(S.lookup(fs, other), params, depth)

def predicate_like_ok(ok: Bool, field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  match ok:
    case True{}: PredicateState{params, depth, Operand{field, LikeEnd{}}}
    case False{}: PredicateErr{"LIKE requires a TEXT column"}

def predicate_like(field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  M.Field{n, +k, null} = field
  predicate_like_ok(M.same_kind(k, M.SqlText{}), M.Field{n, k, null}, params, depth)

def predicate_negated(raw: String, field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case "in": PredicateState{params, depth, InOpen{field}}
    case "between":
      +f : M.Field = field
      PredicateState{params, depth, Operand{f, BetweenAnd{f}}}
    case "like": predicate_like(field, params, depth)
    case _: PredicateErr{"expected IN, BETWEEN, or LIKE after NOT"}

def op_code(code: U32, tail: String, field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  match code:
    case 61:
      match tail:
        case SNil{}: PredicateState{params, depth, Operand{field, Complete{}}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 60:
      match tail:
        case SNil{}: PredicateState{params, depth, Operand{field, Complete{}}}
        case "=": PredicateState{params, depth, Operand{field, Complete{}}}
        case ">": PredicateState{params, depth, Operand{field, Complete{}}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 62:
      match tail:
        case SNil{}: PredicateState{params, depth, Operand{field, Complete{}}}
        case "=": PredicateState{params, depth, Operand{field, Complete{}}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 33:
      match tail:
        case "=": PredicateState{params, depth, Operand{field, Complete{}}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 105:
      match tail:
        case "s": PredicateState{params, depth, NullTest{False{}}}
        case "n": PredicateState{params, depth, InOpen{field}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 110:
      match tail:
        case "ot": PredicateState{params, depth, NegatedOperator{field}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 98:
      match tail:
        case "etween":
          +f : M.Field = field
          PredicateState{params, depth, Operand{f, BetweenAnd{f}}}
        case _: PredicateErr{"unsupported WHERE operator"}
    case 108:
      match tail:
        case "ike": predicate_like(field, params, depth)
        case _: PredicateErr{"unsupported WHERE operator"}
    case _: PredicateErr{"unsupported WHERE operator"}

def predicate_operator(raw: String, field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case SCon{Chr{code}, tail}: op_code(code, tail, field, params, depth)
    case SNil{}: PredicateErr{"unsupported WHERE operator"}

def predicate_null_not(negated: Bool, params: M.Fields, depth: Nat) -> PredicateState:
  match negated:
    case False{}: PredicateState{params, depth, NullTest{True{}}}
    case True{}: PredicateErr{"expected NULL after IS NOT"}

def predicate_null(raw: String, negated: Bool, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case "null": PredicateState{params, depth, Complete{}}
    case "not": predicate_null_not(negated, params, depth)
    case _: PredicateErr{"expected [NOT] NULL after IS"}

def predicate_in(raw: String, field: M.Field, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case ",":
      +f : M.Field = field
      PredicateState{params, depth, Operand{f, InMore{f}}}
    case ")": PredicateState{params, depth, Complete{}}
    case _: PredicateErr{"expected comma or closing parenthesis in IN"}

def operand_bound(r: M.Checked(M.Fields), next: PredicateMode, depth: Nat) -> PredicateState:
  match r:
    case Fail{msg}: PredicateErr{msg}
    case Done{bound}: PredicateState{bound, depth, next}

def predicate_operand(raw: String, field: M.Field, next: PredicateMode, fs: M.Fields, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case SCon{Chr{58}, +param}:
      M.Field{_, k, null} = field
      operand_bound(valid_param_use(L.identifier(param), param, k, null, params), next, depth)
    case "+": PredicateState{params, depth, SignedOperand{field, False{}, next}}
    case "-": PredicateState{params, depth, SignedOperand{field, True{}, next}}
    case other: operand_bound(comparison_value(other, field, fs, params), next, depth)

def predicate_close(depth: Nat, params: M.Fields) -> PredicateState:
  match depth:
    case 0n: PredicateErr{"unexpected closing parenthesis in WHERE"}
    case 1n+n: PredicateState{params, n, Complete{}}

def predicate_boolean(raw: String, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case "and": PredicateState{params, depth, Term{}}
    case "or": PredicateState{params, depth, Term{}}
    case ")": predicate_close(depth, params)
    case _: PredicateErr{"expected AND, OR, or closing parenthesis in WHERE"}

def predicate_like_end(raw: String, params: M.Fields, depth: Nat) -> PredicateState:
  match raw:
    case "escape": PredicateState{params, depth, EscapeValue{}}
    case other: predicate_boolean(other, params, depth)

def predicate_expect(ok: Bool, msg: String, next: PredicateState) -> PredicateState:
  match ok:
    case True{}: next
    case False{}: PredicateErr{msg}

# Dispatch on the parser state before matching token text. A combined match on
# tokens, depth and recursive states creates an enormous pattern decision tree.
def predicate_step(mode: PredicateMode, raw: String, fs: M.Fields, params: M.Fields, depth: Nat) -> PredicateState:
  match mode:
    case Term{}: predicate_term(raw, fs, params, depth)
    case Operator{field}: predicate_operator(raw, field, params, depth)
    case NegatedOperator{field}: predicate_negated(raw, field, params, depth)
    case Operand{field, next}: predicate_operand(raw, field, next, fs, params, depth)
    case SignedOperand{M.Field{_, kind, _}, negative, next}:
      predicate_expect(M.same_kind(kind, M.SqlInt{}) && L.integer_literal(raw, negative),
        "expected signed integer literal in WHERE", PredicateState{params, depth, next})
    case NullTest{negated}: predicate_null(raw, negated, params, depth)
    case InOpen{+field}:
      predicate_expect(String.eq(raw, "("), "expected opening parenthesis after IN",
        PredicateState{params, depth, Operand{field, InMore{field}}})
    case InMore{field}: predicate_in(raw, field, params, depth)
    case BetweenAnd{field}:
      predicate_expect(String.eq(raw, "and"), "expected AND in BETWEEN",
        PredicateState{params, depth, Operand{field, Complete{}}})
    case Complete{}: predicate_boolean(raw, params, depth)
    case LikeEnd{}: predicate_like_end(raw, params, depth)
    case EscapeValue{}:
      predicate_expect(escape_character(raw), "ESCAPE requires a single-character string literal",
        PredicateState{params, depth, Complete{}})

def predicate_complete(mode: PredicateMode) -> Bool:
  match mode:
    case Complete{}: True{}
    case LikeEnd{}: True{}
    case _: False{}

def predicate_finish(state: PredicateState) -> M.Checked(M.Fields):
  match state:
    case PredicateErr{msg}: Fail{msg}
    case PredicateState{params, depth, mode}:
      do M.Checked<M.Fields>:
        M.require(Nat.is_eq(depth, 0n) && predicate_complete(mode), "incomplete WHERE expression or unmatched parenthesis")
        return params

def predicate_tokens(ts: L.Tokens, +fs: M.Fields, state: PredicateState) -> M.Checked(M.Fields):
  match ts:
    case Nil{}: predicate_finish(state)
    case raw <> rest:
      match state:
        case PredicateErr{msg}: Fail{msg}
        case PredicateState{params, depth, mode}:
          predicate_tokens(rest, fs, predicate_step(mode, raw, fs, params, depth))

def where_tail(ts: L.Tokens, fs: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match ts:
    case Nil{}: Done{params}
    case +keyword <> rest:
      do M.Checked<M.Fields>:
        M.require(String.eq(keyword, "where"), "unsupported query clause: " ++ keyword)
        predicate_tokens(rest, fs, PredicateState{params, 0n, Term{}})

# PostgreSQL otherwise infers the wire type of a repeated parameter from
# its first use, which may be an INT column even when another is BIGINT.
type DualSlot is Data:
  DualSlot{sqlite: String, pg: String}

type SqlPair is Data:
  SqlPair{sqlite: String, pg: String}

def make_dual_slot_num(kind: M.SqlType, +num: String) -> DualSlot:
  match kind:
    case M.SqlInt{}: DualSlot{SCon{'?', num}, SCon{'$', num ++ "::bigint"}}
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

def push_dual_slot_found(found: DualSlots & DualSlot, sq: String, pg: String) -> DualSlots & SqlPair:
  (slots, DualSlot{s_txt, p_txt}) = found
  (slots, SqlPair{M.push(s_txt, sq), M.push(p_txt, pg)})

def push_dual_token(token: String, slots: DualSlots, sq: String, pg: String) -> DualSlots & SqlPair:
  match token:
    case SCon{Chr{58}, name}:
      push_dual_slot_found(Map.get(DualSlot, DualSlot{"invalid_parameter", "invalid_parameter"}, slots, name), sq, pg)
    case +other: (slots, SqlPair{M.push(other, sq), M.push(other, pg)})

def sql_mapped_rest(ts: L.Tokens, state: DualSlots & SqlPair) -> DualSlots & SqlPair:
  match ts:
    case Nil{}: state
    case token <> rest:
      (slots, SqlPair{sq, pg}) = state
      sql_mapped_rest(rest, push_dual_token(token, slots, SCon{' ', sq}, SCon{' ', pg}))

def sql_mapped_first(ts: L.Tokens, slots: DualSlots, sq: String, pg: String) -> DualSlots & SqlPair:
  match ts:
    case Nil{}: (slots, SqlPair{sq, pg})
    case token <> rest: sql_mapped_rest(rest, push_dual_token(token, slots, sq, pg))

def push_pg_num(kind: M.SqlType, num: String, pg: String) -> String:
  match kind:
    case M.SqlInt{}: M.push("::bigint", M.push(num, SCon{'$', pg}))
    case _: M.push(num, SCon{'$', pg})

type LinearRender is Data:
  LinearRender{params: M.Fields, index: U32, sq: String, pg: String}

def push_linear_param(params: M.Fields, +index: U32, sq: String, pg: String) -> LinearRender:
  match params:
    case Nil{}: LinearRender{Nil{}, index, M.push("invalid_parameter", sq), M.push("invalid_parameter", pg)}
    case M.Field{_, kind, _} <> rest:
      +num = U32.show(index)
      LinearRender{rest, (index + 1 : U32), M.push(num, SCon{'?', sq}), push_pg_num(kind, num, pg)}

def push_linear_token(token: String, params: M.Fields, index: U32, sq: String, pg: String) -> LinearRender:
  match token:
    case SCon{Chr{58}, _}: push_linear_param(params, index, sq, pg)
    case +other: LinearRender{params, index, M.push(other, sq), M.push(other, pg)}

def sql_linear_rest(ts: L.Tokens, state: LinearRender) -> LinearRender:
  match ts:
    case Nil{}: state
    case token <> rest:
      LinearRender{params, index, sq, pg} = state
      sql_linear_rest(rest, push_linear_token(token, params, index, SCon{' ', sq}, SCon{' ', pg}))

def sql_linear_first(ts: L.Tokens, state: LinearRender) -> LinearRender:
  match ts:
    case Nil{}: state
    case token <> rest:
      LinearRender{params, index, sq, pg} = state
      sql_linear_rest(rest, push_linear_token(token, params, index, sq, pg))

def reverse_pair(pair: SqlPair) -> SqlPair:
  SqlPair{sq, pg} = pair
  SqlPair{String.reverse(sq), String.reverse(pg)}

def finish_mapped(state: DualSlots & SqlPair) -> SqlPair:
  (_, pair) = state
  reverse_pair(pair)

def finish_linear(state: LinearRender) -> SqlPair:
  LinearRender{_, _, sq, pg} = state
  SqlPair{String.reverse(sq), String.reverse(pg)}

def sql_both(ts: L.Tokens, params: M.Fields, repeated: Bool) -> SqlPair:
  match repeated:
    case False{}: finish_linear(sql_linear_first(ts, LinearRender{params, 1, "", ""}))
    case True{}: finish_mapped(sql_mapped_first(ts, index_dual_slots(params, 1, MTip{}), "", ""))

def pick_sql(pair: SqlPair, sqlite: Bool) -> String:
  SqlPair{sq, pg} = pair
  match sqlite:
    case True{}: sq
    case False{}: pg

def sql(ts: L.Tokens, params: M.Fields, sqlite: Bool) -> String:
  pick_sql(sql_both(ts, params, True{}), sqlite)
