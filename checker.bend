import Base
import ./model.bend as M
import ./lexer.bend as L
import ./schema.bend as S
import ./binding.bend as B
import ./scripts.bend as Scripts

def schema(sql: String) -> M.Checked(M.Schema):
  S.parse(sql)

def schema_from_migrations(history: Scripts.History) -> M.Checked(M.Schema):
  S.parse_migrations(history)

# ---- SQLite strict storage-class projection guards for all 10 SQL types ----

def sqlite_guard(+expr: String, kind: M.SqlType) -> String:
  match kind:
    case M.SqlText{}: expr
    case M.SqlDate{}: expr
    case M.SqlTimestamp{}: expr
    case M.SqlTimestamptz{}: expr
    case M.SqlJson{}: expr
    case M.SqlReal{}:
      "CASE typeof(" ++ expr ++ ") WHEN 'real' THEN CAST(" ++ expr ++ " AS TEXT) WHEN 'integer' THEN CAST(" ++ expr ++ " AS TEXT) WHEN 'null' THEN NULL ELSE X'' END"
    case M.SqlBlob{}:
      "CASE typeof(" ++ expr ++ ") WHEN 'blob' THEN '\\x' || lower(hex(" ++ expr ++ ")) WHEN 'null' THEN NULL ELSE X'' END"
    case M.SqlDecimal{}:
      "CASE typeof(" ++ expr ++ ") WHEN 'text' THEN " ++ expr ++ " WHEN 'integer' THEN CAST(" ++ expr ++ " AS TEXT) WHEN 'real' THEN CAST(" ++ expr ++ " AS TEXT) WHEN 'null' THEN NULL ELSE X'' END"
    case _:
      "CASE typeof(" ++ expr ++ ") WHEN 'integer' THEN CAST(" ++ expr ++ " AS TEXT) WHEN 'null' THEN NULL ELSE X'' END"

type DualToks is Data:
  DualToks{sq: L.Tokens, pg: L.Tokens}

# ---- CTE environment and table lookup ----

type CteTable is Data:
  CteTable{name: String, fields: M.Fields, computed: L.Tokens}

def CteEnv() -> Data:
  List<&2, CteTable>

def has_cte(ctes: CteEnv, +name: String) -> Bool:
  match ctes:
    case Nil{}: False{}
    case CteTable{n, _, _} <> rest: String.eq(n, name) || has_cte(rest, name)

def find_cte(ctes: CteEnv, +name: String) -> Maybe<&2, CteTable>:
  match ctes:
    case Nil{}: None{}
    case CteTable{+n, fs, comp} <> rest:
      Bool.pick(Maybe<&2, CteTable>, String.eq(n, name), Some{CteTable{n, fs, comp}}, find_cte(rest, name))

def lookup_relation_found(found: Maybe<&2, CteTable>, tables: M.Schema, name: String, alias: String) -> M.Checked(B.Source):
  match found:
    case Some{CteTable{_, fs, comp}}: Done{B.Source{alias, fs, comp}}
    case None{}:
      do M.Checked<B.Source>:
        fs : M.Fields <- S.find_table(tables, name)
        return B.Source{alias, fs, Nil{}}

def lookup_relation(tables: M.Schema, ctes: CteEnv, +name: String, alias: String) -> M.Checked(B.Source):
  lookup_relation_found(find_cte(ctes, name), tables, name, alias)

# ---- Projection representation and output uniqueness ----

type ProjItem is Data:
  ProjItem{field: M.Field, sq_expr: L.Tokens, pg_expr: L.Tokens, sort_sq: String, sort_pg: String,
    is_agg: Bool, is_subq: Bool, is_computed: Bool, col_ref: Maybe<&2, B.GroupRef>}

def ProjItems() -> Data:
  List<&2, ProjItem>

def proj_fields_go(items: ProjItems, acc: M.Fields) -> M.Fields:
  match items:
    case Nil{}: List.reverse(&2, M.Field, acc)
    case ProjItem{f, _, _, _, _, _, _, _, _} <> rest: proj_fields_go(rest, f <> acc)

def proj_fields(items: ProjItems) -> M.Fields:
  proj_fields_go(items, Nil{})

def field_names_go(fs: M.Fields, acc: L.Tokens) -> L.Tokens:
  match fs:
    case Nil{}: List.reverse(&2, String, acc)
    case M.Field{n, _, _} <> rest: field_names_go(rest, n <> acc)

def field_names(fs: M.Fields) -> L.Tokens:
  field_names_go(fs, Nil{})

def proj_computed_go(items: ProjItems, acc: L.Tokens) -> L.Tokens:
  match items:
    case Nil{}: List.reverse(&2, String, acc)
    case ProjItem{M.Field{name, _, _}, _, _, _, _, _, _, comp, _} <> rest:
      proj_computed_go(rest, S.cons_if(String, comp, name, acc))

def proj_computed(items: ProjItems) -> L.Tokens:
  proj_computed_go(items, Nil{})

def proj_has_agg(items: ProjItems) -> Bool:
  match items:
    case Nil{}: False{}
    case ProjItem{_, _, _, _, _, is_agg, _, _, _} <> rest: is_agg || proj_has_agg(rest)

def proj_has_subq(items: ProjItems) -> Bool:
  match items:
    case Nil{}: False{}
    case ProjItem{_, _, _, _, _, _, is_subq, _, _} <> rest: is_subq || proj_has_subq(rest)

type SortAlias is Data:
  SortAlias{sq: String, pg: String}

def SortAliases() -> Data:
  Map<&2, Maybe<&2, SortAlias>>

def index_output_step(found: SortAliases & Bool, +name: String, sa: SortAlias) -> M.Checked(SortAliases):
  (aliases, duplicate) = found
  do M.Checked<SortAliases>:
    M.require(Bool.not(duplicate), "duplicate output column: " ++ name)
    return Map.set(&2, Maybe<&2, SortAlias>, aliases, name, Some{sa})

def index_outputs_go(items: ProjItems, state: M.Checked(SortAliases)) -> M.Checked(SortAliases):
  match items state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{aliases}: Done{aliases}
    case ProjItem{M.Field{+name, _, _}, _, _, ssq, spg, _, _, _, _} <> rest Done{aliases}:
      index_outputs_go(rest, index_output_step(Map.has(&2, Maybe<&2, SortAlias>, aliases, name), name, SortAlias{ssq, spg}))

def index_outputs(items: ProjItems, allow_dups: Bool) -> M.Checked(SortAliases):
  match allow_dups:
    case True{}: Done{MTip{}}
    case False{}: index_outputs_go(items, Done{MTip{}})

def check_grouped_items(items: ProjItems, +groups: List<&2, B.GroupRef>) -> M.Checked(Unit):
  match items:
    case Nil{}: Done{Unit{}}
    case ProjItem{_, _, _, _, _, _, _, _, None{}} <> rest: check_grouped_items(rest, groups)
    case ProjItem{_, _, _, _, _, _, _, _, Some{B.GroupRef{q, +c}}} <> rest:
      do M.Checked<Unit>:
        M.require(B.in_group_refs(groups, q, c), "column must appear in GROUP BY or be used in an aggregate: " ++ c)
        check_grouped_items(rest, groups)

def maybe_check_grouped(is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(Unit):
  match is_agg:
    case False{}: Done{Unit{}}
    case True{}: check_grouped_items(items, groups)

# Format projections for direct top-level SQLite/PG or raw (CTE/subquery/UNION branch) SQL.
def append_comma_rev(rev: L.Tokens) -> L.Tokens:
  match rev:
    case Nil{}: Nil{}
    case last <> rev_rest: List.reverse(&2, String, (last ++ ",") <> rev_rest)

def append_comma_last(ts: L.Tokens, add_comma: Bool) -> L.Tokens:
  match add_comma:
    case False{}: ts
    case True{}: append_comma_rev(List.reverse(&2, String, ts))

def format_proj_sq_pick(guarded: Bool, kind: M.SqlType, sq_e: L.Tokens, qname: String, add_comma: Bool) -> L.Tokens:
  match guarded:
    case False{}:
      append_comma_last(List.append(&2, String, sq_e, ["AS", qname]), add_comma)
    case True{}:
      raw_expr = String.join(sq_e, " ")
      [sqlite_guard(raw_expr, kind) ++ " AS " ++ qname ++ Bool.pick(String, add_comma, ",", "")]

def format_proj_sq_item(item: ProjItem, guarded: Bool, add_comma: Bool) -> L.Tokens:
  ProjItem{M.Field{name, kind, _}, sq_e, _, _, _, _, _, _, _} = item
  format_proj_sq_pick(guarded, kind, sq_e, B.quote_ident(name), add_comma)

def format_proj_pg_item(item: ProjItem, add_comma: Bool) -> L.Tokens:
  ProjItem{M.Field{name, _, _}, _, pg_e, _, _, _, _, _, _} = item
  append_comma_last(List.append(&2, String, pg_e, ["AS", B.quote_ident(name)]), add_comma)

def format_proj_sq_go(items: ProjItems, +guarded: Bool, acc: L.Tokens) -> L.Tokens:
  match items:
    case Nil{}: acc
    case [last]: List.append(&2, String, acc, format_proj_sq_item(last, guarded, False{}))
    case h <> next <> t:
      format_proj_sq_go(next <> t, guarded, List.append(&2, String, acc, format_proj_sq_item(h, guarded, True{})))

def format_proj_pg_go(items: ProjItems, acc: L.Tokens) -> L.Tokens:
  match items:
    case Nil{}: acc
    case [last]: List.append(&2, String, acc, format_proj_pg_item(last, False{}))
    case h <> next <> t:
      format_proj_pg_go(next <> t, List.append(&2, String, acc, format_proj_pg_item(h, True{})))

def outer_guard_fields_go(fs: M.Fields, +prefix: String, acc: L.Tokens) -> L.Tokens:
  match fs:
    case Nil{}: acc
    case [M.Field{+name, kind, _}]:
      +qname = B.quote_ident(name)
      expr = prefix ++ "." ++ qname
      List.append(&2, String, acc, [sqlite_guard(expr, kind) ++ " AS " ++ qname])
    case M.Field{+name, kind, _} <> next <> t:
      +qname = B.quote_ident(name)
      expr = prefix ++ "." ++ qname
      outer_guard_fields_go(next <> t, prefix, List.append(&2, String, acc, [sqlite_guard(expr, kind) ++ " AS " ++ qname ++ ","]))

def wrap_outer_sqlite(fs: M.Fields, inner_sq: L.Tokens, +alias: String, tail_sq: L.Tokens) -> L.Tokens:
  guards = outer_guard_fields_go(fs, alias, Nil{})
  head : L.Tokens = "select" <> List.append(&2, String, guards, "from" <> "(" <> List.append(&2, String, inner_sq, [")", "as", alias]))
  List.append(&2, String, head, tail_sq)

# ---- Expanding * and alias.* in projections ----

def expand_source_fields(fs: M.Fields, +alias: String, +comp: L.Tokens, +qualify: Bool, acc: ProjItems) -> ProjItems:
  match fs:
    case Nil{}: acc
    case M.Field{+name, kind, null} <> rest:
      +qcol = B.quote_ident(alias) ++ "." ++ B.quote_ident(name)
      sq_tok = Bool.pick(String, qualify, qcol, name)
      pg_tok = Bool.pick(String, qualify, qcol, B.quote_ident(name))
      item : ProjItem = ProjItem{M.Field{name, kind, null}, [sq_tok], [pg_tok], qcol, qcol,
        False{}, False{}, S.contains(comp, name), Some{B.GroupRef{alias, name}}}
      expand_source_fields(rest, alias, comp, qualify, item <> acc)

def expand_all_sources(sources: B.Sources, +qualify: Bool, acc: ProjItems) -> ProjItems:
  match sources:
    case Nil{}: acc
    case B.Source{alias, fs, comp} <> rest:
      expand_all_sources(rest, qualify, expand_source_fields(fs, alias, comp, qualify, acc))

def proj_col_item(rc: B.ResolvedCol, out_name: String, qualify: Bool) -> ProjItem:
  B.ResolvedCol{+qual, +col, M.Field{_, kind, null}, comp, from_outer} = rc
  +qcol = B.quote_ident(qual) ++ "." ++ B.quote_ident(col)
  +use_q = qualify || from_outer
  sq_tok = Bool.pick(String, use_q, qcol, col)
  pg_tok = Bool.pick(String, use_q, qcol, B.quote_ident(col))
  ProjItem{M.Field{out_name, kind, null}, [sq_tok], [pg_tok], qcol, qcol,
    False{}, False{}, comp, Some{B.GroupRef{qual, col}}}

def proj_alias_tail(ts: L.Tokens, allow_unaliased: Bool, fallback: String) -> M.Checked(String):
  match ts:
    case [kw, +alias]:
      do M.Checked<String>:
        M.require(String.eq(kw, "as"), "expected AS alias after projected expression")
        S.valid_name(alias)
        return alias
    case Nil{}:
      match allow_unaliased:
        case True{}: Done{fallback}
        case False{}: Fail{"projected expression requires AS alias"}
    case _: Fail{"expected AS alias after projected expression"}

def proj_agg_finish(ag: B.AggResult, func: String, allow_unaliased: Bool) -> M.Checked(ProjItem):
  B.AggResult{kind, null, +sq_e, +pg_e, rest} = ag
  do M.Checked<ProjItem>:
    alias : String <- proj_alias_tail(rest, allow_unaliased, func)
    return ProjItem{M.Field{alias, kind, null}, [sq_e], [pg_e], sq_e, pg_e, True{}, False{}, True{}, None{}}

def proj_lit_item(kind: M.SqlType, +toks: L.Tokens, alias: String) -> ProjItem:
  +s = String.join(toks, " ")
  ProjItem{M.Field{alias, kind, False{}}, toks, toks, s, s, False{}, False{}, True{}, None{}}

def proj_lit_kind_pick(is_int: Bool, is_str: Bool, is_bool: Bool, +raw: String, alias: String) -> M.Checked(ProjItem):
  match is_int is_str is_bool:
    case True{} _ _: Done{proj_lit_item(M.SqlInt{}, [raw], alias)}
    case False{} True{} _: Done{proj_lit_item(M.SqlText{}, [raw], alias)}
    case False{} False{} True{}: Done{proj_lit_item(M.SqlBool{}, [raw], alias)}
    case False{} False{} False{}: Fail{"expected a column name, aggregate, or expression"}

def proj_lit_check(+raw: String, alias: String) -> M.Checked(ProjItem):
  proj_lit_kind_pick(L.integer_literal(raw, False{}), String.starts_with(raw, "'"),
    String.eq(raw, "true") || String.eq(raw, "false"), raw, alias)

def proj_lit_clean(ts: L.Tokens, allow_unaliased: Bool) -> M.Checked(ProjItem):
  match ts:
    case [raw]:
      match allow_unaliased:
        case True{}: proj_lit_check(raw, "_lit")
        case False{}: Fail{"projected literal requires AS alias"}
    case [raw, kw, +alias]:
      do M.Checked<ProjItem>:
        M.require(String.eq(kw, "as"), "expected a column name, aggregate, or expression")
        S.valid_name(alias)
        proj_lit_check(raw, alias)
    case [sign, +raw, kw, +alias]:
      do M.Checked<ProjItem>:
        M.require(String.eq(sign, "-") && String.eq(kw, "as"), "expected a column name, aggregate, or expression")
        S.valid_name(alias)
        M.require(L.integer_literal(raw, True{}), "expected a column name, aggregate, or expression")
        return proj_lit_item(M.SqlInt{}, ["-", raw], alias)
    case _: Fail{"expected a column name, aggregate, or expression"}

def proj_word_pair(is_as: Bool, +word: String, kw: String, +arg: String, scope: B.Scope, qualify: Bool) -> M.Checked(ProjItem):
  match is_as:
    case True{}:
      do M.Checked<ProjItem>:
        S.valid_name(arg)
        rc : B.ResolvedCol <- B.resolve_unqualified(scope, word)
        return proj_col_item(rc, arg, qualify)
    case False{}:
      do M.Checked<ProjItem>:
        M.require(String.eq(kw, "."), "expected a column name or column AS alias")
        rc : B.ResolvedCol <- B.resolve_qualified(scope, word, arg)
        return proj_col_item(rc, arg, qualify)

def proj_non_subq_word(is_agg: Bool, +word: String, rest: L.Tokens, scope: B.Scope, qualify: Bool, allow_unaliased: Bool) -> M.Checked(ProjItem):
  match is_agg:
    case True{}:
      match rest:
        case open <> after_open:
          do M.Checked<ProjItem>:
            M.require(String.eq(open, "("), "expected ( after aggregate function " ++ word)
            ag : B.AggResult <- B.parse_agg(word, after_open, scope, qualify)
            proj_agg_finish(ag, word, allow_unaliased)
        case Nil{}: Fail{"expected ( after aggregate function " ++ word}
    case False{}:
      match rest:
        case Nil{}:
          do M.Checked<ProjItem>:
            rc : B.ResolvedCol <- B.resolve_unqualified(scope, word)
            return proj_col_item(rc, word, qualify)
        case [+kw, arg]: proj_word_pair(String.eq(kw, "as"), word, kw, arg, scope, qualify)
        case [dot, col, kw, +alias]:
          do M.Checked<ProjItem>:
            M.require(String.eq(dot, ".") && String.eq(kw, "as"), "expected a column name or column AS alias")
            S.valid_name(alias)
            rc : B.ResolvedCol <- B.resolve_qualified(scope, word, col)
            return proj_col_item(rc, alias, qualify)
        case _: Fail{"expected a column name or column AS alias"}

def proj_non_subq_bool(is_bool: Bool, +word: String, rest: L.Tokens, scope: B.Scope, qualify: Bool, allow_unaliased: Bool) -> M.Checked(ProjItem):
  match is_bool:
    case True{}: proj_lit_clean(word <> rest, allow_unaliased)
    case False{}: proj_non_subq_word(B.is_agg_name(word), word, rest, scope, qualify, allow_unaliased)

def proj_non_subq_id(is_ident: Bool, +word: String, rest: L.Tokens, scope: B.Scope, qualify: Bool, allow_unaliased: Bool) -> M.Checked(ProjItem):
  match is_ident:
    case True{}: proj_non_subq_bool(String.eq(word, "true") || String.eq(word, "false"), word, rest, scope, qualify, allow_unaliased)
    case False{}: proj_lit_clean(word <> rest, allow_unaliased)

def proj_non_subq(ts: L.Tokens, scope: B.Scope, qualify: Bool, allow_unaliased: Bool) -> M.Checked(ProjItem):
  match ts:
    case +word <> rest: proj_non_subq_id(L.identifier(word), word, rest, scope, qualify, allow_unaliased)
    case Nil{}: Fail{"empty projection item"}

# ---- FROM and JOIN syntax parsing ----

type TableRefParsed is Data:
  TableRefParsed{table_name: String, alias: String, has_alias: Bool, rest: L.Tokens}

def is_clause_stop(+w: String) -> Bool:
  S.contains(["inner", "left", "right", "full", "cross", "join", "on", "where",
    "group", "having", "order", "limit", "union", "returning"], w)

def table_ref_alias(is_stop: Bool, +tbl: String, +tok: String, tail: L.Tokens) -> M.Checked(TableRefParsed):
  match is_stop:
    case True{}: Done{TableRefParsed{tbl, tbl, False{}, tok <> tail}}
    case False{}:
      do M.Checked<TableRefParsed>:
        S.valid_name(tok)
        return TableRefParsed{tbl, tok, True{}, tail}

def table_ref_after_as(is_as: Bool, +tbl: String, +tok: String, tail: L.Tokens) -> M.Checked(TableRefParsed):
  match is_as:
    case True{}:
      match tail:
        case +alias <> rest:
          do M.Checked<TableRefParsed>:
            S.valid_name(alias)
            return TableRefParsed{tbl, alias, True{}, rest}
        case Nil{}: Fail{"expected alias after AS"}
    case False{}: table_ref_alias(is_clause_stop(tok), tbl, tok, tail)

def parse_table_ref(ts: L.Tokens) -> M.Checked(TableRefParsed):
  match ts:
    case [+tbl]:
      do M.Checked<TableRefParsed>:
        S.valid_name(tbl)
        return TableRefParsed{tbl, tbl, False{}, Nil{}}
    case +tbl <> +next <> rest:
      do M.Checked<TableRefParsed>:
        S.valid_name(tbl)
        table_ref_after_as(String.eq(next, "as"), tbl, next, rest)
    case Nil{}: Fail{"expected table name in FROM/JOIN"}

type JoinParsed is Data:
  JoinParsed{is_left: Bool, table_name: String, alias: String, has_alias: Bool, on_node: B.PredNode}

type FromParsed is Data:
  FromParsed{base_table: String, base_alias: String, base_has_alias: Bool, joins: List<&2, JoinParsed>, tail: L.Tokens}

def join_split_seps() -> L.Tokens:
  ["inner", "left", "right", "full", "cross", "join", "where", "group", "having", "order", "limit"]

type JoinStep is Data:
  JoinStep{join: JoinParsed, rest: L.Tokens}

type JoinsList is Data:
  JoinsList{joins: List<&2, JoinParsed>, rest: L.Tokens}

def parse_join_on_split(sp: L.TopSplit, is_left: Bool, tbl: String, alias: String, has_alias: Bool) -> M.Checked(JoinStep):
  L.TopSplit{+on_toks, hit, after, found} = sp
  next_tail = Bool.pick(L.Tokens, found, hit <> after, Nil{})
  do M.Checked<JoinStep>:
    M.require(Bool.not(List.is_empty(&2, String, on_toks)), "expected ON condition after JOIN")
    node : B.PredNode <- B.parse_predicate(on_toks)
    return JoinStep{JoinParsed{is_left, tbl, alias, has_alias, node}, next_tail}

def parse_join_on(is_left: Bool, tr: TableRefParsed) -> M.Checked(JoinStep):
  TableRefParsed{tbl, alias, has_alias, rest} = tr
  match rest:
    case kw <> after_on:
      do M.Checked<JoinStep>:
        M.require(String.eq(kw, "on"), "expected ON condition after JOIN")
        sp : L.TopSplit <- L.split_at_top_any(after_on, join_split_seps)
        parse_join_on_split(sp, is_left, tbl, alias, has_alias)
    case Nil{}: Fail{"expected ON condition after JOIN"}

def parse_one_join(is_left: Bool, rest: L.Tokens) -> M.Checked(JoinStep):
  do M.Checked<JoinStep>:
    tr : TableRefParsed <- parse_table_ref(rest)
    parse_join_on(is_left, tr)

def parse_joins_step(res: M.Checked(JoinStep), acc: List<&2, JoinParsed>) -> M.Checked(JoinsList):
  match res:
    case Fail{msg}: Fail{msg}
    case Done{JoinStep{j, next_tail}}: Done{JoinsList{j <> acc, next_tail}}

def join_kw_tag(+w: String) -> U32:
  Bool.pick(U32, String.eq(w, "join"), 1,
    Bool.pick(U32, String.eq(w, "inner"), 2,
      Bool.pick(U32, String.eq(w, "left"), 3,
        Bool.pick(U32, String.eq(w, "right"), 4,
          Bool.pick(U32, String.eq(w, "full"), 5,
            Bool.pick(U32, String.eq(w, "cross"), 6, 0))))))

def parse_inner_rest(rest: L.Tokens) -> M.Checked(JoinStep):
  match rest:
    case kw <> tail:
      do M.Checked<JoinStep>:
        M.require(String.eq(kw, "join"), "expected JOIN after INNER")
        parse_one_join(False{}, tail)
    case Nil{}: Fail{"expected JOIN after INNER"}

def parse_left_after_outer(is_outer: Bool, w1: String, tail: L.Tokens) -> M.Checked(JoinStep):
  match is_outer:
    case True{}:
      match tail:
        case kw <> rest:
          do M.Checked<JoinStep>:
            M.require(String.eq(kw, "join"), "expected JOIN after LEFT OUTER")
            parse_one_join(True{}, rest)
        case Nil{}: Fail{"expected JOIN after LEFT OUTER"}
    case False{}:
      do M.Checked<JoinStep>:
        M.require(String.eq(w1, "join"), "expected [OUTER] JOIN after LEFT")
        parse_one_join(True{}, tail)

def parse_left_rest(rest: L.Tokens) -> M.Checked(JoinStep):
  match rest:
    case +w1 <> tail: parse_left_after_outer(String.eq(w1, "outer"), w1, tail)
    case Nil{}: Fail{"expected [OUTER] JOIN after LEFT"}

def parse_join_tag(tag: U32, rest: L.Tokens, acc: List<&2, JoinParsed>) -> M.Checked(JoinsList):
  match tag:
    case 1: parse_joins_step(parse_one_join(False{}, rest), acc)
    case 2: parse_joins_step(parse_inner_rest(rest), acc)
    case 3: parse_joins_step(parse_left_rest(rest), acc)
    case 4: Fail{"RIGHT JOIN is not supported; rewrite as LEFT JOIN"}
    case 5: Fail{"FULL JOIN is not supported"}
    case _: Fail{"CROSS JOIN is not supported; use INNER JOIN ... ON"}

type JoinsStepOut is Data:
  JoinsDone{res: JoinsList}
  JoinsMore{next: M.Checked(JoinsList)}

def parse_joins_dispatch(tag: U32, h: String, rest: L.Tokens, acc: List<&2, JoinParsed>) -> JoinsStepOut:
  match tag:
    case 0: JoinsDone{JoinsList{List.reverse(&2, JoinParsed, acc), h <> rest}}
    case other: JoinsMore{parse_join_tag(other, rest, acc)}

def parse_joins_go(fuel: Nat, cur: JoinsStepOut) -> M.Checked(JoinsList):
  match fuel cur:
    case _ JoinsDone{jl}: Done{jl}
    case _ JoinsMore{Fail{msg}}: Fail{msg}
    case _ JoinsMore{Done{JoinsList{acc, Nil{}}}}: Done{JoinsList{List.reverse(&2, JoinParsed, acc), Nil{}}}
    case 0n _: Fail{"too many JOIN clauses"}
    case 1n+f JoinsMore{Done{JoinsList{acc, +h <> rest}}}:
      parse_joins_go(f, parse_joins_dispatch(join_kw_tag(h), h, rest, acc))

def finish_from_parsed(tbl: String, alias: String, has_alias: Bool, jl: JoinsList) -> FromParsed:
  JoinsList{joins, tail} = jl
  FromParsed{tbl, alias, has_alias, joins, tail}

def parse_from_after_base(base: TableRefParsed) -> M.Checked(FromParsed):
  TableRefParsed{tbl, alias, has_alias, +after} = base
  do M.Checked<FromParsed>:
    jl : JoinsList <- parse_joins_go(1n+List.length(&2, String, after), JoinsMore{Done{JoinsList{Nil{}, after}}})
    return finish_from_parsed(tbl, alias, has_alias, jl)

def parse_from_clause(ts: L.Tokens) -> M.Checked(FromParsed):
  do M.Checked<FromParsed>:
    base : TableRefParsed <- parse_table_ref(ts)
    parse_from_after_base(base)

# ---- Splitting WHERE / GROUP BY / HAVING / ORDER BY / LIMIT at depth 0 ----

type SelectClauses is Data:
  SelectClauses{where_toks: L.Tokens, has_where: Bool,
    group_toks: L.Tokens, has_group: Bool,
    having_toks: L.Tokens, has_having: Bool,
    order_toks: L.Tokens, has_order: Bool,
    limit_toks: L.Tokens, has_limit: Bool}

type OrderLimitSplit is Data:
  OrderLimitSplit{order_toks: L.Tokens, has_order: Bool, limit_toks: L.Tokens, has_limit: Bool}

type HavingTailSplit is Data:
  HavingTailSplit{having_toks: L.Tokens, has_having: Bool, ol: OrderLimitSplit}

type GroupTailSplit is Data:
  GroupTailSplit{group_toks: L.Tokens, has_group: Bool, hol: HavingTailSplit}

def split_order_limit_pack(sp: L.Split) -> OrderLimitSplit:
  L.Split{ord, lim, has_lim} = sp
  OrderLimitSplit{ord, True{}, lim, has_lim}

def split_order_limit_tag(tag: U32, kw: String, rest: L.Tokens) -> M.Checked(OrderLimitSplit):
  match tag:
    case 1:
      do M.Checked<OrderLimitSplit>:
        sp : L.Split <- L.split_at_top(rest, "limit")
        return split_order_limit_pack(sp)
    case 2: Done{OrderLimitSplit{Nil{}, False{}, rest, True{}}}
    case _: Fail{"unsupported query clause: " ++ kw}

def split_order_limit(ts: L.Tokens) -> M.Checked(OrderLimitSplit):
  match ts:
    case Nil{}: Done{OrderLimitSplit{Nil{}, False{}, Nil{}, False{}}}
    case +kw <> rest:
      tag = Bool.pick(U32, String.eq(kw, "order"), 1, Bool.pick(U32, String.eq(kw, "limit"), 2, 0))
      split_order_limit_tag(tag, kw, rest)

def split_having_after(sp: L.TopSplit) -> M.Checked(HavingTailSplit):
  L.TopSplit{hav, hit, after, found} = sp
  next_t = Bool.pick(L.Tokens, found, hit <> after, Nil{})
  do M.Checked<HavingTailSplit>:
    ol : OrderLimitSplit <- split_order_limit(next_t)
    return HavingTailSplit{hav, True{}, ol}

def split_having_pick(is_hav: Bool, kw: String, rest: L.Tokens) -> M.Checked(HavingTailSplit):
  match is_hav:
    case True{}:
      do M.Checked<HavingTailSplit>:
        sp : L.TopSplit <- L.split_at_top_any(rest, ["order", "limit"])
        split_having_after(sp)
    case False{}:
      do M.Checked<HavingTailSplit>:
        ol : OrderLimitSplit <- split_order_limit(kw <> rest)
        return HavingTailSplit{Nil{}, False{}, ol}

def split_having_tail(ts: L.Tokens) -> M.Checked(HavingTailSplit):
  match ts:
    case Nil{}: Done{HavingTailSplit{Nil{}, False{}, OrderLimitSplit{Nil{}, False{}, Nil{}, False{}}}}
    case +kw <> rest: split_having_pick(String.eq(kw, "having"), kw, rest)

def split_group_after(sp: L.TopSplit) -> M.Checked(GroupTailSplit):
  L.TopSplit{grp, hit, after, found} = sp
  next_t = Bool.pick(L.Tokens, found, hit <> after, Nil{})
  do M.Checked<GroupTailSplit>:
    hol : HavingTailSplit <- split_having_tail(next_t)
    return GroupTailSplit{grp, True{}, hol}

def split_group_pick(is_grp: Bool, kw: String, rest: L.Tokens) -> M.Checked(GroupTailSplit):
  match is_grp:
    case True{}:
      do M.Checked<GroupTailSplit>:
        sp : L.TopSplit <- L.split_at_top_any(rest, ["having", "order", "limit"])
        split_group_after(sp)
    case False{}:
      do M.Checked<GroupTailSplit>:
        hol : HavingTailSplit <- split_having_tail(kw <> rest)
        return GroupTailSplit{Nil{}, False{}, hol}

def split_group_tail(ts: L.Tokens) -> M.Checked(GroupTailSplit):
  match ts:
    case Nil{}: Done{GroupTailSplit{Nil{}, False{}, HavingTailSplit{Nil{}, False{}, OrderLimitSplit{Nil{}, False{}, Nil{}, False{}}}}}
    case +kw <> rest: split_group_pick(String.eq(kw, "group"), kw, rest)

def pack_clauses(wt: L.Tokens, hw: Bool, ghol: GroupTailSplit) -> SelectClauses:
  GroupTailSplit{gt, hg, HavingTailSplit{ht, hh, OrderLimitSplit{ot, ho, lt, hl}}} = ghol
  SelectClauses{wt, hw, gt, hg, ht, hh, ot, ho, lt, hl}

def split_clauses_after_where(sp: L.TopSplit) -> M.Checked(SelectClauses):
  L.TopSplit{wt, hit, after, found} = sp
  next_t = Bool.pick(L.Tokens, found, hit <> after, Nil{})
  do M.Checked<SelectClauses>:
    ghol : GroupTailSplit <- split_group_tail(next_t)
    return pack_clauses(wt, True{}, ghol)

def split_clauses_pick(is_w: Bool, kw: String, rest: L.Tokens) -> M.Checked(SelectClauses):
  match is_w:
    case True{}:
      do M.Checked<SelectClauses>:
        sp : L.TopSplit <- L.split_at_top_any(rest, ["group", "having", "order", "limit"])
        split_clauses_after_where(sp)
    case False{}:
      do M.Checked<SelectClauses>:
        ghol : GroupTailSplit <- split_group_tail(kw <> rest)
        return pack_clauses(Nil{}, False{}, ghol)

def split_select_clauses(ts: L.Tokens) -> M.Checked(SelectClauses):
  match ts:
    case Nil{}: Done{SelectClauses{Nil{}, False{}, Nil{}, False{}, Nil{}, False{}, Nil{}, False{}, Nil{}, False{}}}
    case +kw <> rest: split_clauses_pick(String.eq(kw, "where"), kw, rest)

# ---- GROUP BY parsing ----

type GroupParsed is Data:
  GroupParsed{refs: List<&2, B.GroupRef>, sql: L.Tokens}

type GroupState is Data:
  GroupState{refs: List<&2, B.GroupRef>, sqls: L.Tokens}

def group_item_finish(rc: B.ResolvedCol, qualify: Bool, refs: List<&2, B.GroupRef>, sql_acc: L.Tokens) -> GroupState:
  B.ResolvedCol{+q, +c, _, _, _} = rc
  col_s = B.col_ref_sql(rc, qualify)
  GroupState{B.GroupRef{q, c} <> refs, col_s <> sql_acc}

def group_item(ts: L.Tokens, scope: B.Scope, qualify: Bool, refs: List<&2, B.GroupRef>, sql_acc: L.Tokens) -> M.Checked(GroupState):
  match ts:
    case [qual, dot, col]:
      do M.Checked<GroupState>:
        M.require(String.eq(dot, "."), "expected column reference in GROUP BY")
        rc : B.ResolvedCol <- B.resolve_qualified(scope, qual, col)
        return group_item_finish(rc, qualify, refs, sql_acc)
    case [col]:
      do M.Checked<GroupState>:
        rc : B.ResolvedCol <- B.resolve_unqualified(scope, col)
        return group_item_finish(rc, qualify, refs, sql_acc)
    case _: Fail{"expected column reference in GROUP BY"}

def group_items_go(groups: L.Groups, +scope: B.Scope, +qualify: Bool, state: M.Checked(GroupState)) -> M.Checked(GroupParsed):
  match groups state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{GroupState{refs, sqls}}:
      Done{GroupParsed{List.reverse(&2, B.GroupRef, refs), ["group", "by", String.join(List.reverse(&2, String, sqls), ", ")]}}
    case item <> rest Done{GroupState{refs, sqls}}:
      group_items_go(rest, scope, qualify, group_item(item, scope, qualify, refs, sqls))

def parse_group_by(ts: L.Tokens, has_group: Bool, scope: B.Scope, qualify: Bool) -> M.Checked(GroupParsed):
  match ts has_group:
    case _ False{}: Done{GroupParsed{Nil{}, Nil{}}}
    case kw <> +terms True{}:
      do M.Checked<GroupParsed>:
        M.require(String.eq(kw, "by"), "expected GROUP BY")
        M.require(Bool.not(List.is_empty(&2, String, terms)), "expected columns after GROUP BY")
        groups : L.Groups <- L.balanced_chunks(terms, ",")
        group_items_go(groups, scope, qualify, Done{GroupState{Nil{}, Nil{}}})
    case Nil{} True{}: Fail{"expected GROUP BY"}

# ---- ORDER BY checking ----

def order_nulls(ts: L.Tokens, direction: String, default_place: String) -> M.Checked(String):
  match ts:
    case Nil{}: Done{direction ++ " nulls " ++ default_place}
    case [kw, +place]:
      do M.Checked<String>:
        M.require(String.eq(kw, "nulls") && (String.eq(place, "first") || String.eq(place, "last")),
          "expected NULLS FIRST or NULLS LAST")
        return direction ++ " nulls " ++ place
    case _: Fail{"expected [ASC | DESC] [NULLS FIRST | LAST] in ORDER BY"}

def order_direction_tag(tag: U32, h: String, t: L.Tokens) -> M.Checked(String):
  match tag:
    case 1: order_nulls(t, "asc", "last")
    case 2: order_nulls(t, "desc", "first")
    case _: order_nulls(h <> t, "asc", "last")

def order_direction(ts: L.Tokens) -> M.Checked(String):
  match ts:
    case Nil{}: Done{"asc nulls last"}
    case +h <> t:
      tag = Bool.pick(U32, String.eq(h, "asc"), 1, Bool.pick(U32, String.eq(h, "desc"), 2, 0))
      order_direction_tag(tag, h, t)

def proj_has_col_ref(items: ProjItems, +q: String, +c: String) -> Bool:
  match items:
    case Nil{}: False{}
    case ProjItem{_, _, _, _, _, _, _, _, Some{B.GroupRef{rq, rc}}} <> rest:
      (String.eq(rq, q) && String.eq(rc, c)) || proj_has_col_ref(rest, q, c)
    case _ <> rest: proj_has_col_ref(rest, q, c)

type DualStr is Data:
  DualStr{sq: String, pg: String}

type OrderStepOut is Data:
  OrderStepOut{aliases: SortAliases, pair: DualStr}

def order_col_checked(rc: B.ResolvedCol, distinct: Bool, is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>, modifiers: L.Tokens) -> M.Checked(DualStr):
  B.ResolvedCol{+q, +c, _, _, _} = rc
  do M.Checked<DualStr>:
    M.require(Bool.not(is_agg) || B.in_group_refs(groups, q, c), "ORDER BY column must appear in GROUP BY or be an output alias: " ++ c)
    M.require(Bool.not(distinct) || proj_has_col_ref(items, q, c), "SELECT DISTINCT ORDER BY expressions must appear in select list: " ++ c)
    +dir : String <- order_direction(modifiers)
    +expr : String = B.quote_ident(q) ++ "." ++ B.quote_ident(c) ++ " " ++ dir
    return DualStr{expr, expr}

def order_alias_hit(found: SortAliases & Maybe<&2, SortAlias>, +name: String, modifiers: L.Tokens,
  scope: B.Scope, distinct: Bool, is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(OrderStepOut):
  (aliases, hit) = found
  match hit:
    case Some{SortAlias{ssq, spg}}:
      do M.Checked<OrderStepOut>:
        +dir : String <- order_direction(modifiers)
        return OrderStepOut{aliases, DualStr{ssq ++ " " ++ dir, spg ++ " " ++ dir}}
    case None{}:
      do M.Checked<OrderStepOut>:
        rc : B.ResolvedCol <- B.resolve_unqualified(scope, name)
        pair : DualStr <- order_col_checked(rc, distinct, is_agg, items, groups, modifiers)
        return OrderStepOut{aliases, pair}

def order_agg_finish(ag: B.AggResult) -> M.Checked(DualStr):
  B.AggResult{_, _, sq_e, pg_e, mods} = ag
  do M.Checked<DualStr>:
    +dir : String <- order_direction(mods)
    return DualStr{sq_e ++ " " ++ dir, pg_e ++ " " ++ dir}

def order_term_agg(is_agg_fn: Bool, func: String, after_open: L.Tokens, scope: B.Scope, qualify: Bool, is_agg: Bool) -> M.Checked(DualStr):
  match is_agg_fn:
    case False{}: Fail{"unsupported function in ORDER BY: " ++ func}
    case True{}:
      do M.Checked<DualStr>:
        M.require(is_agg, "aggregate in ORDER BY requires GROUP BY or aggregate projection")
        ag : B.AggResult <- B.parse_agg(func, after_open, scope, qualify)
        order_agg_finish(ag)

def order_term_dot(qual: String, rest: L.Tokens, aliases: SortAliases, scope: B.Scope, distinct: Bool, is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(OrderStepOut):
  match rest:
    case col <> modifiers:
      do M.Checked<OrderStepOut>:
        rc : B.ResolvedCol <- B.resolve_qualified(scope, qual, col)
        pair : DualStr <- order_col_checked(rc, distinct, is_agg, items, groups, modifiers)
        return OrderStepOut{aliases, pair}
    case Nil{}: Fail{"expected column name after dot in ORDER BY"}

def order_term_next(tag: U32, +name: String, tok: String, rest: L.Tokens, aliases: SortAliases, scope: B.Scope, qualify: Bool, distinct: Bool, is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(OrderStepOut):
  match tag:
    case 1:
      do M.Checked<OrderStepOut>:
        pair : DualStr <- order_term_agg(B.is_agg_name(name), name, rest, scope, qualify, is_agg)
        return OrderStepOut{aliases, pair}
    case 2: order_term_dot(name, rest, aliases, scope, distinct, is_agg, items, groups)
    case _: order_alias_hit(Map.get(Maybe<&2, SortAlias>, None{}, aliases, name), name, tok <> rest, scope, distinct, is_agg, items, groups)

def order_term_step(term: L.Tokens, aliases: SortAliases, scope: B.Scope, qualify: Bool, distinct: Bool, is_agg: Bool, items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(OrderStepOut):
  match term:
    case Nil{}: Fail{"empty ORDER BY term"}
    case [+name]: order_alias_hit(Map.get(Maybe<&2, SortAlias>, None{}, aliases, name), name, Nil{}, scope, distinct, is_agg, items, groups)
    case +name <> +tok <> rest:
      tag = Bool.pick(U32, String.eq(tok, "("), 1, Bool.pick(U32, String.eq(tok, "."), 2, 0))
      order_term_next(tag, name, tok, rest, aliases, scope, qualify, distinct, is_agg, items, groups)

type OrderAcc is Data:
  OrderAcc{aliases: SortAliases, sq_items: L.Tokens, pg_items: L.Tokens}

def order_acc_step(r: M.Checked(OrderStepOut), sq_acc: L.Tokens, pg_acc: L.Tokens) -> M.Checked(OrderAcc):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{OrderStepOut{aliases, DualStr{sq_s, pg_s}}}: Done{OrderAcc{aliases, sq_s <> sq_acc, pg_s <> pg_acc}}

def order_terms_go(terms: L.Groups, +scope: B.Scope, +qualify: Bool, +distinct: Bool, +is_agg: Bool, +items: ProjItems, +groups: List<&2, B.GroupRef>, state: M.Checked(OrderAcc)) -> M.Checked(DualToks):
  match terms state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{OrderAcc{_, sqs, pgs}}:
      Done{DualToks{["order", "by", String.join(List.reverse(&2, String, sqs), ", ")],
        ["order", "by", String.join(List.reverse(&2, String, pgs), ", ")]}}
    case term <> rest Done{OrderAcc{aliases, sqs, pgs}}:
      order_terms_go(rest, scope, qualify, distinct, is_agg, items, groups,
        order_acc_step(order_term_step(term, aliases, scope, qualify, distinct, is_agg, items, groups), sqs, pgs))

def make_maybe_aliases(items: ProjItems, acc: SortAliases) -> SortAliases:
  match items:
    case Nil{}: acc
    case ProjItem{M.Field{name, _, _}, _, _, ssq, spg, _, _, _, _} <> rest:
      make_maybe_aliases(rest, Map.set(&2, Maybe<&2, SortAlias>, acc, name, Some{SortAlias{ssq, spg}}))

def ordering(ts: L.Tokens, found: Bool, scope: B.Scope, qualify: Bool, distinct: Bool, is_agg: Bool, +items: ProjItems, groups: List<&2, B.GroupRef>) -> M.Checked(DualToks):
  match ts found:
    case _ False{}: Done{DualToks{Nil{}, Nil{}}}
    case kw <> +terms True{}:
      do M.Checked<DualToks>:
        M.require(String.eq(kw, "by"), "expected ORDER BY")
        M.require(Bool.not(List.is_empty(&2, String, terms)), "expected terms after ORDER BY")
        gs : L.Groups <- L.balanced_chunks(terms, ",")
        order_terms_go(gs, scope, qualify, distinct, is_agg, items, groups,
          Done{OrderAcc{make_maybe_aliases(items, MTip{}), Nil{}, Nil{}}})
    case Nil{} True{}: Fail{"expected ORDER BY"}

# Union outer ORDER BY resolves against branch-1 unified output columns.
def union_order_term(term: L.Tokens, fs: M.Fields) -> M.Checked(DualStr):
  match term:
    case +name <> modifiers:
      do M.Checked<DualStr>:
        _ : M.Field <- S.lookup(fs, name)
        +dir : String <- order_direction(modifiers)
        +qname : String = B.quote_ident(name)
        return DualStr{"_u." ++ qname ++ " " ++ dir, qname ++ " " ++ dir}
    case Nil{}: Fail{"empty ORDER BY term"}

def union_order_step(r: M.Checked(DualStr), sqs: L.Tokens, pgs: L.Tokens) -> M.Checked(DualToks):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{DualStr{sq_s, pg_s}}: Done{DualToks{sq_s <> sqs, pg_s <> pgs}}

def union_order_go(terms: L.Groups, +fs: M.Fields, state: M.Checked(DualToks)) -> M.Checked(DualToks):
  match terms state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{DualToks{sqs, pgs}}:
      Done{DualToks{["order", "by", String.join(List.reverse(&2, String, sqs), ", ")],
        ["order", "by", String.join(List.reverse(&2, String, pgs), ", ")]}}
    case term <> rest Done{DualToks{sqs, pgs}}:
      union_order_go(rest, fs, union_order_step(union_order_term(term, fs), sqs, pgs))

def union_ordering(ts: L.Tokens, found: Bool, fs: M.Fields) -> M.Checked(DualToks):
  match ts found:
    case _ False{}: Done{DualToks{Nil{}, Nil{}}}
    case kw <> +terms True{}:
      do M.Checked<DualToks>:
        M.require(String.eq(kw, "by"), "expected ORDER BY")
        M.require(Bool.not(List.is_empty(&2, String, terms)), "expected terms after ORDER BY")
        gs : L.Groups <- L.balanced_chunks(terms, ",")
        union_order_go(gs, fs, Done{DualToks{Nil{}, Nil{}}})
    case Nil{} True{}: Fail{"expected ORDER BY"}

# ---- Pagination (LIMIT / OFFSET) ----

def page_value(ts: L.Tokens) -> M.Checked(String):
  match ts:
    case [SCon{Chr{58}, +name}]:
      do M.Checked<String>:
        M.require(L.identifier(name), "invalid pagination parameter: " ++ name)
        return ":" ++ name
    case [sign, +n]:
      do M.Checked<String>:
        M.require(String.eq(sign, "+") && L.integer_literal(n, False{}), "expected nonnegative integer in LIMIT or OFFSET")
        return n
    case [+n]:
      do M.Checked<String>:
        M.require(L.integer_literal(n, False{}), "expected nonnegative integer in LIMIT or OFFSET")
        return n
    case _: Fail{"expected nonnegative integer in LIMIT or OFFSET"}

def page_bounds(split: L.Split) -> M.Checked(L.Tokens):
  match split:
    case L.Split{count, _, False{}}:
      do M.Checked<L.Tokens>:
        n : String <- page_value(count)
        return ["limit", n]
    case L.Split{count, offset, True{}}:
      do M.Checked<L.Tokens>:
        n : String <- page_value(count)
        m : String <- page_value(offset)
        return ["limit", n, "offset", m]

def pagination(ts: L.Tokens, found: Bool) -> M.Checked(L.Tokens):
  match found:
    case False{}: Done{Nil{}}
    case True{}: page_bounds(L.split_at(ts, "offset", Nil{}))

type Pagination is Data:
  Pagination{params: M.Fields, bounds: L.Tokens}

def page_bindings(ts: L.Tokens, params: M.Fields, bounds: L.Tokens) -> Pagination:
  match ts:
    case Nil{}: Pagination{params, bounds}
    case SCon{Chr{58}, +name} <> rest:
      page_bindings(rest, B.add_use(params, name, M.SqlInt{}, False{}), List.append(&2, String, bounds, [name]))
    case _ <> rest: page_bindings(rest, params, bounds)

# ---- UNION splitting and column unification ----

type UnionSplit is Data:
  UnionSplit{branches: List<&2, L.Tokens>, alls: List<&2, Bool>}

def split_union_go(fuel: Nat, sp: M.Checked(L.Split), branches: List<&2, L.Tokens>, alls: List<&2, Bool>) -> M.Checked(UnionSplit):
  match fuel sp:
    case _ Fail{msg}: Fail{msg}
    case 0n _: Fail{"too many UNION branches"}
    case 1n+f Done{L.Split{before, Nil{}, True{}}}:
      split_union_go(f, L.split_at_top(Nil{}, "union"), before <> branches, False{} <> alls)
    case 1n+f Done{L.Split{before, +h <> +tail, True{}}}:
      +is_all = String.eq(h, "all")
      next_ts = Bool.pick(L.Tokens, is_all, tail, h <> tail)
      split_union_go(f, L.split_at_top(next_ts, "union"), before <> branches, is_all <> alls)
    case _ Done{L.Split{before, _, False{}}}:
      Done{UnionSplit{List.reverse(&2, L.Tokens, before <> branches), List.reverse(&2, Bool, alls)}}

def split_unions(ts: L.Tokens) -> M.Checked(UnionSplit):
  split_union_go(64n, L.split_at_top(ts, "union"), Nil{}, Nil{})

def unify_columns_go(a: M.Fields, b: M.Fields, acc: M.Fields) -> M.Checked(M.Fields):
  match a b:
    case Nil{} Nil{}: Done{List.reverse(&2, M.Field, acc)}
    case M.Field{+n1, +k1, z1} <> ta M.Field{_, k2, z2} <> tb:
      do M.Checked<M.Fields>:
        M.require(M.same_kind(k1, k2), "incompatible column types in UNION for column " ++ n1)
        unify_columns_go(ta, tb, M.Field{n1, k1, z1 || z2} <> acc)
    case _ _: Fail{"UNION branches must have the same number of columns"}

def unify_maybe_cols(prev: Maybe<&2, M.Fields>, cols: M.Fields) -> M.Checked(M.Fields):
  match prev:
    case None{}: Done{cols}
    case Some{p}: unify_columns_go(p, cols, Nil{})

def rename_cte_fields(fs: M.Fields, names: L.Tokens, acc: M.Fields) -> M.Checked(M.Fields):
  match fs names:
    case Nil{} Nil{}: Done{List.reverse(&2, M.Field, acc)}
    case M.Field{_, k, z} <> tf n <> tn: rename_cte_fields(tf, tn, M.Field{n, k, z} <> acc)
    case _ _: Fail{"CTE column alias count does not match query columns"}

def rename_cte_computed(orig: M.Fields, renamed: L.Tokens, +comp: L.Tokens, acc: L.Tokens) -> L.Tokens:
  match orig renamed:
    case M.Field{old_n, _, _} <> tf new_n <> tn:
      rename_cte_computed(tf, tn, comp, S.cons_if(String, S.contains(comp, old_n), new_n, acc))
    case _ _: List.reverse(&2, String, acc)

def apply_cte_aliases(cols: M.Fields, col_aliases: Maybe<&2, L.Tokens>) -> M.Checked(M.Fields):
  match col_aliases:
    case None{}: Done{cols}
    case Some{ns}: rename_cte_fields(cols, ns, Nil{})

def apply_cte_comp(cols: M.Fields, comp: L.Tokens, col_aliases: Maybe<&2, L.Tokens>) -> L.Tokens:
  match col_aliases:
    case None{}: comp
    case Some{ns}: rename_cte_computed(cols, ns, comp, Nil{})

def wrap_paren(ts: L.Tokens) -> L.Tokens:
  "(" <> List.append(&2, String, ts, [")"])

def single_col(cols: M.Fields, ctx: String) -> M.Checked(M.Field):
  match cols:
    case [f]: Done{f}
    case _: Fail{ctx ++ " subquery must return exactly one column"}

def pred_escape_toks(esc: Maybe<&2, String>) -> L.Tokens:
  match esc:
    case None{}: Nil{}
    case Some{ch}: ["escape", ch]

type UnionTailSplit is Data:
  UnionTailSplit{branches: List<&2, L.Tokens>, order_toks: L.Tokens, has_order: Bool, limit_toks: L.Tokens, has_limit: Bool}

def split_union_last_pack(rev_init: List<&2, L.Tokens>, body: L.Tokens, ol: OrderLimitSplit) -> UnionTailSplit:
  OrderLimitSplit{ord, has_ord, lim, has_lim} = ol
  UnionTailSplit{List.reverse(&2, L.Tokens, body <> rev_init), ord, has_ord, lim, has_lim}

def split_union_last_finish(rev_init: List<&2, L.Tokens>, sp: L.TopSplit) -> M.Checked(UnionTailSplit):
  L.TopSplit{body, hit, after, found} = sp
  tail_toks = Bool.pick(L.Tokens, found, hit <> after, Nil{})
  do M.Checked<UnionTailSplit>:
    ol : OrderLimitSplit <- split_order_limit(tail_toks)
    return split_union_last_pack(rev_init, body, ol)

def split_union_outer_rev(rev: List<&2, L.Tokens>) -> M.Checked(UnionTailSplit):
  match rev:
    case Nil{}: Fail{"empty UNION"}
    case last <> rev_init:
      do M.Checked<UnionTailSplit>:
        sp : L.TopSplit <- L.split_at_top_any(last, ["order", "limit"])
        split_union_last_finish(rev_init, sp)

def split_union_outer(branches: List<&2, L.Tokens>) -> M.Checked(UnionTailSplit):
  split_union_outer_rev(List.reverse(&2, L.Tokens, branches))

type CteDefParsed is Data:
  CteDefParsed{name: String, col_aliases: Maybe<&2, L.Tokens>, body: L.Tokens, rest: L.Tokens}

def pack_cte_def(name: String, col_aliases: Maybe<&2, L.Tokens>, sp: L.Split) -> CteDefParsed:
  L.Split{body, after, _} = sp
  CteDefParsed{name, col_aliases, body, after}

def parse_cte_body(+name: String, col_aliases: Maybe<&2, L.Tokens>, rest: L.Tokens) -> M.Checked(CteDefParsed):
  match rest:
    case kw <> open <> after_open:
      do M.Checked<CteDefParsed>:
        M.require(String.eq(kw, "as") && String.eq(open, "("), "expected AS (SELECT ...) in CTE " ++ name)
        sp : L.Split <- L.take_paren(after_open)
        return pack_cte_def(name, col_aliases, sp)
    case _: Fail{"expected AS (SELECT ...) in CTE " ++ name}

def parse_cte_cols(name: String, sp: L.Split) -> M.Checked(CteDefParsed):
  L.Split{cols_t, after, _} = sp
  do M.Checked<CteDefParsed>:
    cols : L.Tokens <- S.column_names(cols_t)
    parse_cte_body(name, Some{cols}, after)

def parse_cte_after_name(is_open: Bool, name: String, tok: String, rest: L.Tokens) -> M.Checked(CteDefParsed):
  match is_open:
    case True{}:
      do M.Checked<CteDefParsed>:
        sp : L.Split <- L.take_paren(rest)
        parse_cte_cols(name, sp)
    case False{}: parse_cte_body(name, None{}, tok <> rest)

def parse_one_cte(ts: L.Tokens) -> M.Checked(CteDefParsed):
  match ts:
    case +name <> +tok <> rest:
      do M.Checked<CteDefParsed>:
        S.valid_name(name)
        parse_cte_after_name(String.eq(tok, "("), name, tok, rest)
    case _: Fail{"expected CTE name after WITH"}

def cte_sql_header(name: String, col_aliases: Maybe<&2, L.Tokens>, first: Bool) -> L.Tokens:
  match col_aliases:
    case None{}: List.append(&2, String, Bool.pick(L.Tokens, first, Nil{}, [","]), [name, "as", "("])
    case Some{cs}: List.append(&2, String, Bool.pick(L.Tokens, first, Nil{}, [","]), [name, "(", String.join(cs, ", "), ")", "as", "("])

def from_head_tokens(+tbl: String, alias: String, has_alias: Bool) -> L.Tokens:
  Bool.pick(L.Tokens, has_alias, ["from", tbl, "as", alias], ["from", tbl])

def join_head_tokens(is_left: Bool, +tbl: String, alias: String, has_alias: Bool) -> L.Tokens:
  kind_toks = Bool.pick(L.Tokens, is_left, ["left", "join"], ["inner", "join"])
  ref_toks = Bool.pick(L.Tokens, has_alias, [tbl, "as", alias, "on"], [tbl, "on"])
  List.append(&2, String, kind_toks, ref_toks)

type DistinctSplit is Data:
  DistinctSplit{distinct: Bool, rest: L.Tokens}

def select_after_kw(ts: L.Tokens) -> DistinctSplit:
  match ts:
    case +h <> +rest:
      Bool.pick(DistinctSplit, String.eq(h, "distinct"), DistinctSplit{True{}, rest},
        Bool.pick(DistinctSplit, String.eq(h, "all"), DistinctSplit{False{}, rest},
          DistinctSplit{False{}, h <> rest}))
    case Nil{}: DistinctSplit{False{}, Nil{}}

def select_distinct_split(ts: L.Tokens) -> M.Checked(DistinctSplit):
  match ts:
    case kw <> rest:
      do M.Checked<DistinctSplit>:
        M.require(String.eq(kw, "select"), "expected SELECT")
        return select_after_kw(rest)
    case Nil{}: Fail{"expected SELECT"}

def reject_distinct_on(ts: L.Tokens, distinct: Bool) -> M.Checked(Unit):
  match ts distinct:
    case +h <> _ True{}:
      do M.Checked<Unit>:
        M.require(Bool.not(String.eq(h, "on")), "SELECT DISTINCT ON is not supported")
        M.require(Bool.not(String.eq(h, "all")), "cannot combine DISTINCT and ALL")
    case _ _: Done{Unit{}}

def check_top_not_found(sp: L.TopSplit, msg: String) -> M.Checked(Unit):
  L.TopSplit{_, _, _, found} = sp
  M.require(Bool.not(found), msg)

def check_no_branch_order_limit(branches: List<&2, L.Tokens>) -> M.Checked(Unit):
  match branches:
    case Nil{}: Done{Unit{}}
    case b <> rest:
      do M.Checked<Unit>:
        sp : L.TopSplit <- L.split_at_top_any(b, ["order", "limit"])
        check_top_not_found(sp, "ORDER BY and LIMIT apply to the whole UNION, not individual branches")
        check_no_branch_order_limit(rest)

# ---- Defunctionalized CESK evaluator (flat, tail-recursive, zero nested closures) ----

type QueryOut is Data:
  QueryOut{columns: M.Fields, computed: L.Tokens, params: M.Fields, bounds: L.Tokens, sq: L.Tokens, pg: L.Tokens}

type CtesOut is Data:
  CtesOut{ctes: CteEnv, sq: L.Tokens, pg: L.Tokens, params: M.Fields, bounds: L.Tokens, rest: L.Tokens}

type PredEvalOut is Data:
  PredEvalOut{params: M.Fields, bounds: L.Tokens, sq: L.Tokens, pg: L.Tokens}

type AtomEvalOut is Data:
  AtomEvalOut{kind: M.SqlType, nullable: Bool, needs_cast: Bool, params: M.Fields, bounds: L.Tokens, sq: L.Tokens, pg: L.Tokens}

type ProjEvalOut is Data:
  ProjEvalOut{items: ProjItems, params: M.Fields, bounds: L.Tokens}

type JoinsEvalOut is Data:
  JoinsEvalOut{sources: B.Sources, sq: L.Tokens, pg: L.Tokens, params: M.Fields, bounds: L.Tokens}

type EvalRes is Data:
  RQuery{out: QueryOut}
  RCtes{out: CtesOut}
  RPred{out: PredEvalOut}
  RAtom{out: AtomEvalOut}
  RProj{out: ProjEvalOut}
  RJoins{out: JoinsEvalOut}

type EvalTask is Data:
  TQuery{ts: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool}
  TCtes{ts: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens, first: Bool}
  TUnion{branches: List<&2, L.Tokens>, alls: List<&2, Bool>, tables: M.Schema, ctes: CteEnv, outer: B.Sources,
    first_cols: Maybe<&2, M.Fields>, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens}
  TJoins{joins: List<&2, JoinParsed>, tables: M.Schema, ctes: CteEnv, outer: B.Sources,
    sources: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens}
  TProj{groups: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
    tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens}
  TPred{node: B.PredNode, cfg: B.PredConfig, params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv}
  TInItems{items: List<&2, B.PredAtom>, kind: M.SqlType, nullable: Bool, needs_cast: Bool, cfg: B.PredConfig,
    params: M.Fields, bounds: L.Tokens, sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool, tables: M.Schema, ctes: CteEnv}
  TLhsAtom{atom: B.PredAtom, cfg: B.PredConfig, params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv}
  TRhsAtom{atom: B.PredAtom, kind: M.SqlType, nullable: Bool, needs_cast: Bool, cfg: B.PredConfig,
    params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv}

type EvalCont is Data:
  CLhsSubq{params: M.Fields, bounds: L.Tokens}
  CRhsSubq{kind: M.SqlType, params: M.Fields, bounds: L.Tokens}
  CInItem{rest: List<&2, B.PredAtom>, kind: M.SqlType, nullable: Bool, needs_cast: Bool, cfg: B.PredConfig,
    sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool, tables: M.Schema, ctes: CteEnv}
  CNot{}
  CParen{}
  CAnd1{right: B.PredNode, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  CAnd2{lsq: L.Tokens, lpg: L.Tokens}
  COr1{right: B.PredNode, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  COr2{lsq: L.Tokens, lpg: L.Tokens}
  CExists{params: M.Fields, bounds: L.Tokens}
  CIsNull{negated: Bool}
  CCmp1{op: String, rhs: B.PredAtom, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  CCmp2{op: String, lsq: L.Tokens, lpg: L.Tokens}
  CLike1{negated: Bool, rhs: B.PredAtom, esc: Maybe<&2, String>, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  CLike2{negated: Bool, esc: Maybe<&2, String>, lsq: L.Tokens, lpg: L.Tokens}
  CBetween1{negated: Bool, lo: B.PredAtom, hi: B.PredAtom, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  CBetween2{negated: Bool, kind: M.SqlType, nullable: Bool, needs_cast: Bool, hi: B.PredAtom, cfg: B.PredConfig,
    lsq: L.Tokens, lpg: L.Tokens, tables: M.Schema, ctes: CteEnv}
  CBetween3{negated: Bool, lsq: L.Tokens, lpg: L.Tokens, lo_sq: L.Tokens, lo_pg: L.Tokens}
  CInList1{negated: Bool, items: List<&2, B.PredAtom>, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv}
  CInList2{negated: Bool, lsq: L.Tokens, lpg: L.Tokens}
  CInSubq1{negated: Bool, sub_ts: L.Tokens, new_outer: B.Sources, tables: M.Schema, ctes: CteEnv}
  CInSubq2{negated: Bool, kind: M.SqlType, p1: M.Fields, b1: L.Tokens, lsq: L.Tokens, lpg: L.Tokens}
  CJoinOn{is_left: Bool, tbl: String, alias: String, has_alias: Bool, raw_src: B.Source, rest: List<&2, JoinParsed>,
    tables: M.Schema, ctes: CteEnv, outer: B.Sources, sources: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens}
  CProjSubq{alias: String, rest: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
    tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens}
  CCteBody{name: String, col_aliases: Maybe<&2, L.Tokens>, rest: L.Tokens, tables: M.Schema, ctes: CteEnv,
    outer: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens, first: Bool}
  CUnionBranch{rest_b: List<&2, L.Tokens>, alls: List<&2, Bool>, tables: M.Schema, ctes: CteEnv, outer: B.Sources,
    first_cols: Maybe<&2, M.Fields>, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens}
  CQueryWith{tables: M.Schema, outer: B.Sources, is_top: Bool, allow_unaliased: Bool}
  CQueryWithDone{cte_sq: L.Tokens, cte_pg: L.Tokens, cte_ps: M.Fields, cte_bds: L.Tokens}
  CSelectAfterJoins{distinct: Bool, proj_toks: L.Tokens, tail_toks: L.Tokens, qualify: Bool,
    tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool}
  CSelectAfterProj{distinct: Bool, tail_toks: L.Tokens, scope: B.Scope, qualify: Bool,
    from_sq: L.Tokens, from_pg: L.Tokens, join_ps: M.Fields, join_bds: L.Tokens,
    tables: M.Schema, ctes: CteEnv, is_top: Bool, allow_unaliased: Bool}
  CSelectAfterWhere{distinct: Bool, items: ProjItems, cl: SelectClauses, scope: B.Scope, qualify: Bool,
    from_sq: L.Tokens, from_pg: L.Tokens, tables: M.Schema, ctes: CteEnv, is_top: Bool}
  CSelectAfterHaving{distinct: Bool, items: ProjItems, cl: SelectClauses, scope: B.Scope, qualify: Bool,
    from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
    group_refs: List<&2, B.GroupRef>, group_sql: L.Tokens, is_agg: Bool, is_top: Bool}
  CUnionFinish{o_toks: L.Tokens, has_o: Bool, l_toks: L.Tokens, has_l: Bool, is_top: Bool}

type StepAction is Data:
  ActDone{res: EvalRes}
  ActCall{task: EvalTask}
  ActPush{task: EvalTask, cont: EvalCont}

# ---- Pure assembly helpers for SELECT and UNION ----

def make_union_eval_res(is_top: Bool, +cols: M.Fields, +b_sq: L.Tokens, b_pg: L.Tokens,
  ord_sq: L.Tokens, ord_pg: L.Tokens, +page_toks: L.Tokens, params: M.Fields, bounds: L.Tokens) -> EvalRes:
  +pg_tail = List.append(&2, String, ord_pg, page_toks)
  sq_tail = List.append(&2, String, ord_sq, page_toks)
  pg_full = List.append(&2, String, b_pg, pg_tail)
  sq_full = Bool.pick(L.Tokens, is_top, wrap_outer_sqlite(cols, b_sq, "_u", sq_tail),
    List.append(&2, String, b_sq, pg_tail))
  RQuery{QueryOut{cols, field_names(cols), params, bounds, sq_full, pg_full}}

def make_select_eval_res(+is_top: Bool, distinct: Bool, +items: ProjItems,
  from_sq: L.Tokens, from_pg: L.Tokens,
  where_sq: L.Tokens, where_pg: L.Tokens,
  +group_sql: L.Tokens,
  having_sq: L.Tokens, having_pg: L.Tokens,
  ord_sq: L.Tokens, ord_pg: L.Tokens,
  +page_toks: L.Tokens,
  params: M.Fields, bounds: L.Tokens) -> EvalRes:
  +cols = proj_fields(items)
  comp = proj_computed(items)
  +head_toks = Bool.pick(L.Tokens, distinct, ["select", "distinct"], ["select"])
  pg_proj = format_proj_pg_go(items, Nil{})
  pg_body = List.append(&2, String, head_toks,
    List.append(&2, String, pg_proj,
      List.append(&2, String, from_pg,
        List.append(&2, String, where_pg,
          List.append(&2, String, group_sql,
            List.append(&2, String, having_pg,
              List.append(&2, String, ord_pg, page_toks)))))))
  +wrap_sq = is_top && proj_has_subq(items)
  sq_proj = format_proj_sq_go(items, is_top && Bool.not(wrap_sq), Nil{})
  +sq_body = List.append(&2, String, head_toks,
    List.append(&2, String, sq_proj,
      List.append(&2, String, from_sq,
        List.append(&2, String, where_sq,
          List.append(&2, String, group_sql,
            List.append(&2, String, having_sq,
              List.append(&2, String, ord_sq, page_toks)))))))
  sq_final = Bool.pick(L.Tokens, wrap_sq, wrap_outer_sqlite(cols, sq_body, "_q", Nil{}), sq_body)
  RQuery{QueryOut{cols, comp, params, bounds, sq_final, pg_body}}

# ---- Flat task step handlers (each 5-15 lines, ZERO lambdas) ----

def atom_checked_done(ac: B.AtomChecked, bounds: L.Tokens) -> StepAction:
  B.AtomChecked{kind, null, nc, sq_t, pg_t, p2} = ac
  ActDone{RAtom{AtomEvalOut{kind, null, nc, p2, bounds, sq_t, pg_t}}}

def step_lhs_atom(atom: B.PredAtom, cfg: B.PredConfig, params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match atom:
    case B.AtomSubq{sub_ts}:
      B.PredConfig{B.Scope{cur_srcs, cur_outer}, _, _, _, _} = cfg
      new_outer = List.append(&2, B.Source, cur_srcs, cur_outer)
      Done{ActPush{TQuery{sub_ts, tables, ctes, new_outer, False{}, True{}}, CLhsSubq{params, bounds}}}
    case other:
      do M.Checked<StepAction>:
        ac : B.AtomChecked <- B.check_lhs_non_subq(other, cfg, params)
        return atom_checked_done(ac, bounds)

def val_res_pred_done(vr: B.ValueResult, bounds: L.Tokens) -> StepAction:
  B.ValueResult{p2, sq_t, pg_t} = vr
  ActDone{RPred{PredEvalOut{p2, bounds, sq_t, pg_t}}}

def step_rhs_atom(atom: B.PredAtom, kind: M.SqlType, nullable: Bool, needs_cast: Bool, cfg: B.PredConfig, params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match atom:
    case B.AtomSubq{sub_ts}:
      B.PredConfig{B.Scope{cur_srcs, cur_outer}, _, _, _, _} = cfg
      new_outer = List.append(&2, B.Source, cur_srcs, cur_outer)
      Done{ActPush{TQuery{sub_ts, tables, ctes, new_outer, False{}, True{}}, CRhsSubq{kind, params, bounds}}}
    case other:
      do M.Checked<StepAction>:
        vr : B.ValueResult <- B.check_rhs_non_subq(other, kind, nullable, needs_cast, cfg, params)
        return val_res_pred_done(vr, bounds)

def step_in_items(items: List<&2, B.PredAtom>, +kind: M.SqlType, +nullable: Bool, +needs_cast: Bool, +cfg: B.PredConfig,
  params: M.Fields, bounds: L.Tokens, sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(StepAction):
  match items:
    case Nil{}: Done{ActDone{RPred{PredEvalOut{params, bounds, sq_acc, pg_acc}}}}
    case item <> rest:
      Done{ActPush{TRhsAtom{item, kind, nullable, needs_cast, cfg, params, bounds, tables, ctes},
        CInItem{rest, kind, nullable, needs_cast, cfg, sq_acc, pg_acc, first, tables, ctes}}}

def step_pred(node: B.PredNode, +cfg: B.PredConfig, params: M.Fields, bounds: L.Tokens, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(StepAction):
  match node:
    case B.PNot{inner}: Done{ActPush{TPred{inner, cfg, params, bounds, tables, ctes}, CNot{}}}
    case B.PParen{inner}: Done{ActPush{TPred{inner, cfg, params, bounds, tables, ctes}, CParen{}}}
    case B.PAnd{left, right}: Done{ActPush{TPred{left, cfg, params, bounds, tables, ctes}, CAnd1{right, cfg, tables, ctes}}}
    case B.POr{left, right}: Done{ActPush{TPred{left, cfg, params, bounds, tables, ctes}, COr1{right, cfg, tables, ctes}}}
    case B.PExists{sub_ts}:
      B.PredConfig{B.Scope{cur_srcs, cur_outer}, _, _, _, _} = cfg
      new_outer = List.append(&2, B.Source, cur_srcs, cur_outer)
      Done{ActPush{TQuery{sub_ts, tables, ctes, new_outer, False{}, True{}}, CExists{params, bounds}}}
    case B.PIsNull{lhs, negated}: Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CIsNull{negated}}}
    case B.PCmp{lhs, op, rhs}: Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CCmp1{op, rhs, cfg, tables, ctes}}}
    case B.PLike{lhs, negated, rhs, esc}: Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CLike1{negated, rhs, esc, cfg, tables, ctes}}}
    case B.PBetween{lhs, negated, lo, hi}: Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CBetween1{negated, lo, hi, cfg, tables, ctes}}}
    case B.PInList{lhs, negated, items}: Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CInList1{negated, items, cfg, tables, ctes}}}
    case B.PInSubq{lhs, negated, sub_ts}:
      B.PredConfig{B.Scope{cur_srcs, cur_outer}, _, _, _, _} = cfg
      new_outer = List.append(&2, B.Source, cur_srcs, cur_outer)
      Done{ActPush{TLhsAtom{lhs, cfg, params, bounds, tables, ctes}, CInSubq1{negated, sub_ts, new_outer, tables, ctes}}}

def step_joins(joins: List<&2, JoinParsed>, +tables: M.Schema, +ctes: CteEnv, +outer: B.Sources,
  +sources: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match joins:
    case Nil{}: Done{ActDone{RJoins{JoinsEvalOut{List.reverse(&2, B.Source, sources), sq_acc, pg_acc, params, bounds}}}}
    case JoinParsed{is_left, +tbl, +alias, has_alias, on_node} <> rest:
      do M.Checked<StepAction>:
        M.require(Bool.not(B.has_alias(sources, alias)), "duplicate table or alias in JOIN: " ++ alias)
        +raw_src : B.Source <- lookup_relation(tables, ctes, tbl, alias)
        on_cfg : B.PredConfig = B.PredConfig{B.Scope{raw_src <> sources, outer}, False{}, False{}, Nil{}, True{}}
        return ActPush{TPred{on_node, on_cfg, params, bounds, tables, ctes},
          CJoinOn{is_left, tbl, alias, has_alias, raw_src, rest, tables, ctes, outer, sources, sq_acc, pg_acc}}

def step_proj_qual_star(found: Maybe<&2, B.Source>, qual: String, rest: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match found:
    case None{}: Fail{"unknown table or alias: " ++ qual}
    case Some{B.Source{al, fs, comp}}:
      next_acc = expand_source_fields(fs, al, comp, True{}, items_acc)
      Done{ActCall{TProj{rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, next_acc, params, bounds}}}

def step_proj_subq_split(sp: L.Split, rest: L.Groups, +scope: B.Scope, qualify: Bool, star_seen: Bool, +allow_unaliased: Bool,
  +tables: M.Schema, +ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  L.Split{+inside, after, _} = sp
  B.Scope{cur_srcs, cur_outer} = scope
  new_outer = List.append(&2, B.Source, cur_srcs, cur_outer)
  do M.Checked<StepAction>:
    M.require(B.starts_subquery(inside), "expected scalar subquery in projection")
    alias : String <- proj_alias_tail(after, allow_unaliased, "_subq")
    return ActPush{TQuery{inside, tables, ctes, new_outer, False{}, True{}},
      CProjSubq{alias, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds}}

def step_proj_single(is_star: Bool, tok: String, rest: L.Groups, +scope: B.Scope, +qualify: Bool, star_seen: Bool, +allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match is_star:
    case True{}:
      B.Scope{srcs, _} = scope
      do M.Checked<StepAction>:
        M.require(Bool.not(star_seen), "duplicate * in projection")
        next_acc : ProjItems = expand_all_sources(srcs, qualify, items_acc)
        return ActCall{TProj{rest, scope, qualify, True{}, allow_unaliased, tables, ctes, next_acc, params, bounds}}
    case False{}:
      do M.Checked<StepAction>:
        item : ProjItem <- proj_non_subq([tok], scope, qualify, allow_unaliased)
        return ActCall{TProj{rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, item <> items_acc, params, bounds}}

def step_proj_three(is_qstar: Bool, +qual: String, dot: String, star: String, rest: L.Groups, +scope: B.Scope, +qualify: Bool, star_seen: Bool, +allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match is_qstar:
    case True{}:
      B.Scope{srcs, _} = scope
      step_proj_qual_star(B.find_source(srcs, qual), qual, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case False{}:
      do M.Checked<StepAction>:
        item : ProjItem <- proj_non_subq([qual, dot, star], scope, qualify, allow_unaliased)
        return ActCall{TProj{rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, item <> items_acc, params, bounds}}

def step_proj_cons(is_open: Bool, open: String, after_open: L.Tokens, rest: L.Groups, +scope: B.Scope, +qualify: Bool, star_seen: Bool, +allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match is_open:
    case True{}:
      do M.Checked<StepAction>:
        sp : L.Split <- L.take_paren(after_open)
        step_proj_subq_split(sp, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case False{}:
      do M.Checked<StepAction>:
        item : ProjItem <- proj_non_subq(open <> after_open, scope, qualify, allow_unaliased)
        return ActCall{TProj{rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, item <> items_acc, params, bounds}}

def step_proj_one(ts: L.Tokens, rest: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match ts:
    case Nil{}: Fail{"empty projection item"}
    case [+tok]: step_proj_single(String.eq(tok, "*"), tok, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case [qual, +dot, +star]: step_proj_three(String.eq(dot, ".") && String.eq(star, "*"), qual, dot, star, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case +open <> after_open: step_proj_cons(String.eq(open, "("), open, after_open, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)

def step_proj(groups: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match groups:
    case Nil{}: Done{ActDone{RProj{ProjEvalOut{List.reverse(&2, ProjItem, items_acc), params, bounds}}}}
    case ts <> rest: step_proj_one(ts, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)

def step_ctes_def(def_p: CteDefParsed, +tables: M.Schema, +ctes: CteEnv, +outer: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens, first: Bool) -> M.Checked(StepAction):
  CteDefParsed{+name, col_aliases, body, rest} = def_p
  do M.Checked<StepAction>:
    M.require(Bool.not(has_cte(ctes, name)), "duplicate CTE name: " ++ name)
    return ActPush{TQuery{body, tables, ctes, outer, False{}, False{}},
      CCteBody{name, col_aliases, rest, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first}}

def step_ctes(ts: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens, first: Bool) -> M.Checked(StepAction):
  do M.Checked<StepAction>:
    def_p : CteDefParsed <- parse_one_cte(ts)
    step_ctes_def(def_p, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first)

def step_union(branches: List<&2, L.Tokens>, alls: List<&2, Bool>, +tables: M.Schema, +ctes: CteEnv, +outer: B.Sources,
  first_cols: Maybe<&2, M.Fields>, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match branches:
    case Nil{}:
      match first_cols:
        case Some{cols}: Done{ActDone{RQuery{QueryOut{cols, Nil{}, params, bounds, sq_acc, pg_acc}}}}
        case None{}: Fail{"empty UNION"}
    case branch <> rest_b:
      Done{ActPush{TQuery{branch, tables, ctes, outer, False{}, False{}},
        CUnionBranch{rest_b, alls, tables, ctes, outer, first_cols, sq_acc, pg_acc, params, bounds}}}

def step_query_from_parsed(fp: FromParsed, distinct: Bool, proj_toks: L.Tokens, +tables: M.Schema, +ctes: CteEnv, +outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  FromParsed{+base_tbl, +base_alias, +base_has_alias, +joins, tail_toks} = fp
  do M.Checked<StepAction>:
    base_src : B.Source <- lookup_relation(tables, ctes, base_tbl, base_alias)
    +from_head : L.Tokens = from_head_tokens(base_tbl, base_alias, base_has_alias)
    qualify : Bool = base_has_alias || Bool.not(List.is_empty(&2, JoinParsed, joins))
    return ActPush{TJoins{joins, tables, ctes, outer, [base_src], from_head, from_head, Nil{}, Nil{}},
      CSelectAfterJoins{distinct, proj_toks, tail_toks, qualify, tables, ctes, outer, is_top, allow_unaliased}}

def step_query_from_split(fsp: L.Split, distinct: Bool, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  L.Split{+proj_toks, from_and_tail, has_from} = fsp
  do M.Checked<StepAction>:
    M.require(has_from && Bool.not(List.is_empty(&2, String, proj_toks)), "expected SELECT columns FROM table")
    fp : FromParsed <- parse_from_clause(from_and_tail)
    step_query_from_parsed(fp, distinct, proj_toks, tables, ctes, outer, is_top, allow_unaliased)

def step_query_single_dp(dp: DistinctSplit, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  DistinctSplit{+distinct, +after_sel} = dp
  do M.Checked<StepAction>:
    reject_distinct_on(after_sel, distinct)
    fsp : L.Split <- L.split_at_top(after_sel, "from")
    step_query_from_split(fsp, distinct, tables, ctes, outer, is_top, allow_unaliased)

def step_query_single(single: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  do M.Checked<StepAction>:
    dp : DistinctSplit <- select_distinct_split(single)
    step_query_single_dp(dp, tables, ctes, outer, is_top, allow_unaliased)

def step_query_union_tail(uts: UnionTailSplit, alls: List<&2, Bool>, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool) -> M.Checked(StepAction):
  UnionTailSplit{+clean_bs, o_toks, has_o, l_toks, has_l} = uts
  do M.Checked<StepAction>:
    check_no_branch_order_limit(clean_bs)
    return ActPush{TUnion{clean_bs, alls, tables, ctes, outer, None{}, Nil{}, Nil{}, Nil{}, Nil{}},
      CUnionFinish{o_toks, has_o, l_toks, has_l, is_top}}

def step_query_union_split(us: UnionSplit, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  UnionSplit{branches, alls} = us
  match branches:
    case Nil{}: Fail{"expected SELECT"}
    case [single]: step_query_single(single, tables, ctes, outer, is_top, allow_unaliased)
    case b1 <> b2 <> rest_bs:
      do M.Checked<StepAction>:
        uts : UnionTailSplit <- split_union_outer(b1 <> b2 <> rest_bs)
        step_query_union_tail(uts, alls, tables, ctes, outer, is_top)

def step_query_with_check(after_with: L.Tokens, +tables: M.Schema, ctes: CteEnv, +outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  match after_with:
    case +h <> rest:
      do M.Checked<StepAction>:
        M.require(Bool.not(String.eq(h, "recursive")), "recursive CTEs are not supported")
        return ActPush{TCtes{h <> rest, tables, ctes, outer, Nil{}, Nil{}, Nil{}, Nil{}, True{}},
          CQueryWith{tables, outer, is_top, allow_unaliased}}
    case Nil{}: Fail{"expected CTE name after WITH"}

def step_query_head(is_with: Bool, kw: String, rest: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  match is_with:
    case True{}: step_query_with_check(rest, tables, ctes, outer, is_top, allow_unaliased)
    case False{}:
      do M.Checked<StepAction>:
        us : UnionSplit <- split_unions(kw <> rest)
        step_query_union_split(us, tables, ctes, outer, is_top, allow_unaliased)

def step_query(ts: L.Tokens, tables: M.Schema, ctes: CteEnv, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  match ts:
    case Nil{}: Fail{"expected SELECT"}
    case +kw <> rest: step_query_head(String.eq(kw, "with"), kw, rest, tables, ctes, outer, is_top, allow_unaliased)

def step_task(task: EvalTask) -> M.Checked(StepAction):
  match task:
    case TLhsAtom{atom, cfg, params, bounds, tables, ctes}: step_lhs_atom(atom, cfg, params, bounds, tables, ctes)
    case TRhsAtom{atom, kind, nullable, needs_cast, cfg, params, bounds, tables, ctes}: step_rhs_atom(atom, kind, nullable, needs_cast, cfg, params, bounds, tables, ctes)
    case TInItems{items, kind, nullable, needs_cast, cfg, params, bounds, sq_acc, pg_acc, first, tables, ctes}: step_in_items(items, kind, nullable, needs_cast, cfg, params, bounds, sq_acc, pg_acc, first, tables, ctes)
    case TPred{node, cfg, params, bounds, tables, ctes}: step_pred(node, cfg, params, bounds, tables, ctes)
    case TJoins{joins, tables, ctes, outer, sources, sq_acc, pg_acc, params, bounds}: step_joins(joins, tables, ctes, outer, sources, sq_acc, pg_acc, params, bounds)
    case TProj{groups, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds}: step_proj(groups, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case TCtes{ts, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first}: step_ctes(ts, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first)
    case TUnion{branches, alls, tables, ctes, outer, first_cols, sq_acc, pg_acc, params, bounds}: step_union(branches, alls, tables, ctes, outer, first_cols, sq_acc, pg_acc, params, bounds)
    case TQuery{ts, tables, ctes, outer, is_top, allow_unaliased}: step_query(ts, tables, ctes, outer, is_top, allow_unaliased)

# ---- Flat continuation handlers (each 5-15 lines, ZERO lambdas) ----

def cont_lhs_subq_field(col_f: M.Field, ps: M.Fields, bds: L.Tokens, sq_t: L.Tokens, pg_t: L.Tokens, params: M.Fields, bounds: L.Tokens) -> StepAction:
  M.Field{_, kind, _} = col_f
  ActDone{RAtom{AtomEvalOut{kind, True{}, True{}, B.append_uses_rev(ps, params),
    List.append(&2, String, bounds, bds), wrap_paren(sq_t), wrap_paren(pg_t)}}}

def cont_lhs_subq(res: EvalRes, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        col_f : M.Field <- single_col(cols, "scalar")
        return cont_lhs_subq_field(col_f, ps, bds, sq_t, pg_t, params, bounds)
    case _: Fail{"internal evaluator mismatch (lhs subq)"}

def cont_rhs_subq_field(col_f: M.Field, kind: M.SqlType, ps: M.Fields, bds: L.Tokens, sq_t: L.Tokens, pg_t: L.Tokens, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  M.Field{_, rkind, _} = col_f
  do M.Checked<StepAction>:
    M.require(M.same_kind(kind, rkind), "incompatible scalar subquery type in predicate")
    return ActDone{RPred{PredEvalOut{B.append_uses_rev(ps, params),
      List.append(&2, String, bounds, bds), wrap_paren(sq_t), wrap_paren(pg_t)}}}

def cont_rhs_subq(res: EvalRes, kind: M.SqlType, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        col_f : M.Field <- single_col(cols, "scalar")
        cont_rhs_subq_field(col_f, kind, ps, bds, sq_t, pg_t, params, bounds)
    case _: Fail{"internal evaluator mismatch (rhs subq)"}

def cont_in_item(res: EvalRes, rest: List<&2, B.PredAtom>, kind: M.SqlType, nullable: Bool, needs_cast: Bool, cfg: B.PredConfig,
  sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, isq, ipg}}:
      +sep : L.Tokens = Bool.pick(L.Tokens, first, Nil{}, [","])
      Done{ActCall{TInItems{rest, kind, nullable, needs_cast, cfg, p2, b2,
        List.append(&2, String, sq_acc, List.append(&2, String, sep, isq)),
        List.append(&2, String, pg_acc, List.append(&2, String, sep, ipg)),
        False{}, tables, ctes}}}
    case _: Fail{"internal evaluator mismatch (in item)"}

def cont_not(res: EvalRes) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, sq_t, pg_t}}: Done{ActDone{RPred{PredEvalOut{p2, b2, "not" <> sq_t, "not" <> pg_t}}}}
    case _: Fail{"internal evaluator mismatch (not)"}

def cont_paren(res: EvalRes) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, sq_t, pg_t}}: Done{ActDone{RPred{PredEvalOut{p2, b2, wrap_paren(sq_t), wrap_paren(pg_t)}}}}
    case _: Fail{"internal evaluator mismatch (paren)"}

def cont_and1(res: EvalRes, right: B.PredNode, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p1, b1, lsq, lpg}}: Done{ActPush{TPred{right, cfg, p1, b1, tables, ctes}, CAnd2{lsq, lpg}}}
    case _: Fail{"internal evaluator mismatch (and1)"}

def cont_and2(res: EvalRes, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, rsq, rpg}}:
      Done{ActDone{RPred{PredEvalOut{p2, b2, List.append(&2, String, lsq, "and" <> rsq), List.append(&2, String, lpg, "and" <> rpg)}}}}
    case _: Fail{"internal evaluator mismatch (and2)"}

def cont_or1(res: EvalRes, right: B.PredNode, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p1, b1, lsq, lpg}}: Done{ActPush{TPred{right, cfg, p1, b1, tables, ctes}, COr2{lsq, lpg}}}
    case _: Fail{"internal evaluator mismatch (or1)"}

def cont_or2(res: EvalRes, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, rsq, rpg}}:
      Done{ActDone{RPred{PredEvalOut{p2, b2, List.append(&2, String, lsq, "or" <> rsq), List.append(&2, String, lpg, "or" <> rpg)}}}}
    case _: Fail{"internal evaluator mismatch (or2)"}

def cont_exists(res: EvalRes, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{_, _, ps, bds, sq_t, pg_t}}:
      Done{ActDone{RPred{PredEvalOut{B.append_uses_rev(ps, params), List.append(&2, String, bounds, bds),
        "exists" <> wrap_paren(sq_t), "exists" <> wrap_paren(pg_t)}}}}
    case _: Fail{"internal evaluator mismatch (exists)"}

def cont_is_null(res: EvalRes, negated: Bool) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{_, _, _, p1, b1, lsq, lpg}}:
      +op_t : L.Tokens = Bool.pick(L.Tokens, negated, ["is", "not", "null"], ["is", "null"])
      Done{ActDone{RPred{PredEvalOut{p1, b1, List.append(&2, String, lsq, op_t), List.append(&2, String, lpg, op_t)}}}}
    case _: Fail{"internal evaluator mismatch (is null)"}

def cont_cmp1(res: EvalRes, op: String, rhs: B.PredAtom, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{kind, null, nc, p1, b1, lsq, lpg}}:
      Done{ActPush{TRhsAtom{rhs, kind, null, nc, cfg, p1, b1, tables, ctes}, CCmp2{op, lsq, lpg}}}
    case _: Fail{"internal evaluator mismatch (cmp1)"}

def cont_cmp2(res: EvalRes, +op: String, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, rsq, rpg}}:
      Done{ActDone{RPred{PredEvalOut{p2, b2, List.append(&2, String, lsq, op <> rsq), List.append(&2, String, lpg, op <> rpg)}}}}
    case _: Fail{"internal evaluator mismatch (cmp2)"}

def cont_like1(res: EvalRes, negated: Bool, rhs: B.PredAtom, esc: Maybe<&2, String>, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{+kind, null, nc, p1, b1, lsq, lpg}}:
      do M.Checked<StepAction>:
        M.require(M.same_kind(kind, M.SqlText{}), "LIKE requires a TEXT column")
        return ActPush{TRhsAtom{rhs, kind, null, nc, cfg, p1, b1, tables, ctes}, CLike2{negated, esc, lsq, lpg}}
    case _: Fail{"internal evaluator mismatch (like1)"}

def cont_like2(res: EvalRes, negated: Bool, esc: Maybe<&2, String>, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, rsq, rpg}}:
      +op_t : L.Tokens = Bool.pick(L.Tokens, negated, ["not", "like"], ["like"])
      +esc_t : L.Tokens = pred_escape_toks(esc)
      Done{ActDone{RPred{PredEvalOut{p2, b2,
        List.append(&2, String, lsq, List.append(&2, String, op_t, List.append(&2, String, rsq, esc_t))),
        List.append(&2, String, lpg, List.append(&2, String, op_t, List.append(&2, String, rpg, esc_t)))}}}}
    case _: Fail{"internal evaluator mismatch (like2)"}

def cont_between1(res: EvalRes, negated: Bool, lo: B.PredAtom, hi: B.PredAtom, +cfg: B.PredConfig, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{+kind, +null, +nc, p1, b1, lsq, lpg}}:
      Done{ActPush{TRhsAtom{lo, kind, null, nc, cfg, p1, b1, tables, ctes},
        CBetween2{negated, kind, null, nc, hi, cfg, lsq, lpg, tables, ctes}}}
    case _: Fail{"internal evaluator mismatch (between1)"}

def cont_between2(res: EvalRes, negated: Bool, kind: M.SqlType, nullable: Bool, needs_cast: Bool, hi: B.PredAtom, cfg: B.PredConfig,
  lsq: L.Tokens, lpg: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, lo_sq, lo_pg}}:
      Done{ActPush{TRhsAtom{hi, kind, nullable, needs_cast, cfg, p2, b2, tables, ctes},
        CBetween3{negated, lsq, lpg, lo_sq, lo_pg}}}
    case _: Fail{"internal evaluator mismatch (between2)"}

def cont_between3(res: EvalRes, negated: Bool, lsq: L.Tokens, lpg: L.Tokens, lo_sq: L.Tokens, lo_pg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p3, b3, hi_sq, hi_pg}}:
      +op_t : L.Tokens = Bool.pick(L.Tokens, negated, ["not", "between"], ["between"])
      Done{ActDone{RPred{PredEvalOut{p3, b3,
        List.append(&2, String, lsq, List.append(&2, String, op_t, List.append(&2, String, lo_sq, "and" <> hi_sq))),
        List.append(&2, String, lpg, List.append(&2, String, op_t, List.append(&2, String, lo_pg, "and" <> hi_pg)))}}}}
    case _: Fail{"internal evaluator mismatch (between3)"}

def cont_in_list1(res: EvalRes, negated: Bool, items: List<&2, B.PredAtom>, cfg: B.PredConfig, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{kind, null, nc, p1, b1, lsq, lpg}}:
      Done{ActPush{TInItems{items, kind, null, nc, cfg, p1, b1, Nil{}, Nil{}, True{}, tables, ctes}, CInList2{negated, lsq, lpg}}}
    case _: Fail{"internal evaluator mismatch (in list 1)"}

def cont_in_list2(res: EvalRes, negated: Bool, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, msq, mpg}}:
      +op_t : L.Tokens = Bool.pick(L.Tokens, negated, ["not", "in"], ["in"])
      Done{ActDone{RPred{PredEvalOut{p2, b2,
        List.append(&2, String, lsq, List.append(&2, String, op_t, wrap_paren(msq))),
        List.append(&2, String, lpg, List.append(&2, String, op_t, wrap_paren(mpg)))}}}}
    case _: Fail{"internal evaluator mismatch (in list 2)"}

def cont_in_subq1(res: EvalRes, negated: Bool, sub_ts: L.Tokens, new_outer: B.Sources, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match res:
    case RAtom{AtomEvalOut{kind, _, _, p1, b1, lsq, lpg}}:
      Done{ActPush{TQuery{sub_ts, tables, ctes, new_outer, False{}, True{}}, CInSubq2{negated, kind, p1, b1, lsq, lpg}}}
    case _: Fail{"internal evaluator mismatch (in subq 1)"}

def cont_in_subq2_field(col_f: M.Field, negated: Bool, kind: M.SqlType, p1: M.Fields, b1: L.Tokens, lsq: L.Tokens, lpg: L.Tokens,
  ps: M.Fields, bds: L.Tokens, sq_t: L.Tokens, pg_t: L.Tokens) -> M.Checked(StepAction):
  M.Field{_, rkind, _} = col_f
  do M.Checked<StepAction>:
    M.require(M.same_kind(kind, rkind), "incompatible column types in IN subquery")
    +op_t : L.Tokens = Bool.pick(L.Tokens, negated, ["not", "in"], ["in"])
    return ActDone{RPred{PredEvalOut{B.append_uses_rev(ps, p1), List.append(&2, String, b1, bds),
      List.append(&2, String, lsq, List.append(&2, String, op_t, wrap_paren(sq_t))),
      List.append(&2, String, lpg, List.append(&2, String, op_t, wrap_paren(pg_t)))}}}

def cont_in_subq2(res: EvalRes, negated: Bool, kind: M.SqlType, p1: M.Fields, b1: L.Tokens, lsq: L.Tokens, lpg: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        col_f : M.Field <- single_col(cols, "IN")
        cont_in_subq2_field(col_f, negated, kind, p1, b1, lsq, lpg, ps, bds, sq_t, pg_t)
    case _: Fail{"internal evaluator mismatch (in subq 2)"}

def cont_join_on(res: EvalRes, +is_left: Bool, tbl: String, alias: String, has_alias: Bool, +raw_src: B.Source, rest: List<&2, JoinParsed>,
  tables: M.Schema, ctes: CteEnv, outer: B.Sources, sources: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{p2, b2, on_sq, on_pg}}:
      next_src : B.Source = Bool.pick(B.Source, is_left, B.promote_source_nullable(raw_src), raw_src)
      +jhead : L.Tokens = join_head_tokens(is_left, tbl, alias, has_alias)
      Done{ActCall{TJoins{rest, tables, ctes, outer, next_src <> sources,
        List.append(&2, String, sq_acc, List.append(&2, String, jhead, on_sq)),
        List.append(&2, String, pg_acc, List.append(&2, String, jhead, on_pg)), p2, b2}}}
    case _: Fail{"internal evaluator mismatch (join on)"}

def cont_proj_subq_field(col_f: M.Field, alias: String, rest: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens, ps: M.Fields, bds: L.Tokens, sq_t: L.Tokens, pg_t: L.Tokens) -> StepAction:
  M.Field{_, kind, _} = col_f
  +sq_p : L.Tokens = wrap_paren(sq_t)
  +pg_p : L.Tokens = wrap_paren(pg_t)
  item : ProjItem = ProjItem{M.Field{alias, kind, True{}}, sq_p, pg_p,
    String.join(sq_p, " "), String.join(pg_p, " "), False{}, True{}, True{}, None{}}
  ActCall{TProj{rest, scope, qualify, star_seen, allow_unaliased, tables, ctes,
    item <> items_acc, B.append_uses_rev(ps, params), List.append(&2, String, bounds, bds)}}

def cont_proj_subq(res: EvalRes, alias: String, rest: L.Groups, scope: B.Scope, qualify: Bool, star_seen: Bool, allow_unaliased: Bool,
  tables: M.Schema, ctes: CteEnv, items_acc: ProjItems, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        col_f : M.Field <- single_col(cols, "scalar")
        return cont_proj_subq_field(col_f, alias, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds, ps, bds, sq_t, pg_t)
    case _: Fail{"internal evaluator mismatch (proj subq)"}

def cont_cte_tail(is_comma: Bool, h: String, tail: L.Tokens, tables: M.Schema, next_ctes: CteEnv, outer: B.Sources,
  next_sq: L.Tokens, next_pg: L.Tokens, next_ps: M.Fields, next_bds: L.Tokens) -> StepAction:
  match is_comma:
    case True{}: ActCall{TCtes{tail, tables, next_ctes, outer, next_sq, next_pg, next_ps, next_bds, False{}}}
    case False{}: ActDone{RCtes{CtesOut{next_ctes, next_sq, next_pg, next_ps, next_bds, h <> tail}}}

def cont_cte_next(rest: L.Tokens, tables: M.Schema, next_ctes: CteEnv, outer: B.Sources,
  next_sq: L.Tokens, next_pg: L.Tokens, next_ps: M.Fields, next_bds: L.Tokens) -> StepAction:
  match rest:
    case +h <> tail: cont_cte_tail(String.eq(h, ","), h, tail, tables, next_ctes, outer, next_sq, next_pg, next_ps, next_bds)
    case Nil{}: ActDone{RCtes{CtesOut{next_ctes, next_sq, next_pg, next_ps, next_bds, Nil{}}}}

def cont_cte_body(res: EvalRes, +name: String, +col_aliases: Maybe<&2, L.Tokens>, rest: L.Tokens, tables: M.Schema, ctes: CteEnv,
  outer: B.Sources, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens, first: Bool) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{+cols, comp, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        final_cols : M.Fields <- apply_cte_aliases(cols, col_aliases)
        final_comp : L.Tokens = apply_cte_comp(cols, comp, col_aliases)
        +hdr : L.Tokens = cte_sql_header(name, col_aliases, first)
        next_sq : L.Tokens = List.append(&2, String, sq_acc, List.append(&2, String, hdr, List.append(&2, String, sq_t, [")"])))
        next_pg : L.Tokens = List.append(&2, String, pg_acc, List.append(&2, String, hdr, List.append(&2, String, pg_t, [")"])))
        return cont_cte_next(rest, tables, CteTable{name, final_cols, final_comp} <> ctes, outer,
          next_sq, next_pg, B.append_uses_rev(ps, params), List.append(&2, String, bounds, bds))
    case _: Fail{"internal evaluator mismatch (cte body)"}

def cont_union_next(alls: List<&2, Bool>, rest_b: List<&2, L.Tokens>, tables: M.Schema, ctes: CteEnv, outer: B.Sources,
  unified: M.Fields, sq_acc: L.Tokens, pg_acc: L.Tokens, sq_t: L.Tokens, pg_t: L.Tokens, ps_u: M.Fields, bds_u: L.Tokens) -> StepAction:
  match alls:
    case Nil{}:
      ActCall{TUnion{rest_b, Nil{}, tables, ctes, outer, Some{unified},
        List.append(&2, String, sq_acc, sq_t), List.append(&2, String, pg_acc, pg_t), ps_u, bds_u}}
    case is_all <> rest_a:
      +sep : L.Tokens = Bool.pick(L.Tokens, is_all, ["union", "all"], ["union"])
      ActCall{TUnion{rest_b, rest_a, tables, ctes, outer, Some{unified},
        List.append(&2, String, sq_acc, List.append(&2, String, sq_t, sep)),
        List.append(&2, String, pg_acc, List.append(&2, String, pg_t, sep)), ps_u, bds_u}}

def cont_union_branch(res: EvalRes, rest_b: List<&2, L.Tokens>, alls: List<&2, Bool>, tables: M.Schema, ctes: CteEnv, outer: B.Sources,
  first_cols: Maybe<&2, M.Fields>, sq_acc: L.Tokens, pg_acc: L.Tokens, params: M.Fields, bounds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}:
      do M.Checked<StepAction>:
        unified : M.Fields <- unify_maybe_cols(first_cols, cols)
        return cont_union_next(alls, rest_b, tables, ctes, outer, unified, sq_acc, pg_acc, sq_t, pg_t,
          B.append_uses_rev(ps, params), List.append(&2, String, bounds, bds))
    case _: Fail{"internal evaluator mismatch (union branch)"}

def cont_query_with(res: EvalRes, tables: M.Schema, outer: B.Sources, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  match res:
    case RCtes{CtesOut{ext_ctes, cte_sq, cte_pg, cte_ps, cte_bds, main_toks}}:
      Done{ActPush{TQuery{main_toks, tables, ext_ctes, outer, is_top, allow_unaliased},
        CQueryWithDone{cte_sq, cte_pg, cte_ps, cte_bds}}}
    case _: Fail{"internal evaluator mismatch (query with)"}

def cont_query_with_done(res: EvalRes, cte_sq: L.Tokens, cte_pg: L.Tokens, cte_ps: M.Fields, cte_bds: L.Tokens) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{cols, comp, m_ps, m_bds, m_sq, m_pg}}:
      Done{ActDone{RQuery{QueryOut{cols, comp, B.append_uses_rev(m_ps, cte_ps),
        List.append(&2, String, cte_bds, m_bds),
        "with" <> List.append(&2, String, cte_sq, m_sq),
        "with" <> List.append(&2, String, cte_pg, m_pg)}}}}
    case _: Fail{"internal evaluator mismatch (query with done)"}

def cont_select_after_joins(res: EvalRes, distinct: Bool, proj_toks: L.Tokens, tail_toks: L.Tokens, +qualify: Bool,
  +tables: M.Schema, +ctes: CteEnv, outer: B.Sources, is_top: Bool, +allow_unaliased: Bool) -> M.Checked(StepAction):
  match res:
    case RJoins{JoinsEvalOut{sources, from_sq, from_pg, join_ps, join_bds}}:
      +scope : B.Scope = B.Scope{sources, outer}
      do M.Checked<StepAction>:
        proj_groups : L.Groups <- L.balanced_chunks(proj_toks, ",")
        return ActPush{TProj{proj_groups, scope, qualify, False{}, allow_unaliased, tables, ctes, Nil{}, Nil{}, Nil{}},
          CSelectAfterProj{distinct, tail_toks, scope, qualify, from_sq, from_pg, join_ps, join_bds, tables, ctes, is_top, allow_unaliased}}
    case _: Fail{"internal evaluator mismatch (select joins)"}

def finish_select_emit(is_top: Bool, distinct: Bool, items: ProjItems,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  group_sql: L.Tokens, having_sq: L.Tokens, having_pg: L.Tokens,
  ord_sq: L.Tokens, ord_pg: L.Tokens, page_toks: L.Tokens, pg: Pagination) -> StepAction:
  Pagination{ps4, bds4} = pg
  ActDone{make_select_eval_res(is_top, distinct, items, from_sq, from_pg, where_sq, where_pg,
    group_sql, having_sq, having_pg, ord_sq, ord_pg, page_toks, ps4, bds4)}

def finish_select_pack(is_top: Bool, distinct: Bool, items: ProjItems,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  group_sql: L.Tokens, having_sq: L.Tokens, having_pg: L.Tokens,
  ord: DualToks, +page_toks: L.Tokens, ps3: M.Fields, bds3: L.Tokens) -> StepAction:
  DualToks{ord_sq, ord_pg} = ord
  finish_select_emit(is_top, distinct, items, from_sq, from_pg, where_sq, where_pg,
    group_sql, having_sq, having_pg, ord_sq, ord_pg, page_toks, page_bindings(page_toks, ps3, bds3))

def finish_select(+distinct: Bool, +items: ProjItems, cl: SelectClauses, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  group_refs: List<&2, B.GroupRef>, group_sql: L.Tokens, is_agg: Bool, is_top: Bool,
  having_sq: L.Tokens, having_pg: L.Tokens, ps3: M.Fields, bds3: L.Tokens) -> M.Checked(StepAction):
  SelectClauses{_, _, _, _, _, _, o_toks, has_o, l_toks, has_l} = cl
  do M.Checked<StepAction>:
    ord : DualToks <- ordering(o_toks, has_o, scope, qualify, distinct, is_agg, items, group_refs)
    page_toks : L.Tokens <- pagination(l_toks, has_l)
    return finish_select_pack(is_top, distinct, items, from_sq, from_pg, where_sq, where_pg,
      group_sql, having_sq, having_pg, ord, page_toks, ps3, bds3)

def cont_select_having_opt(has_h: Bool, h_toks: L.Tokens, distinct: Bool, items: ProjItems, cl: SelectClauses, +scope: B.Scope, +qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  +group_refs: List<&2, B.GroupRef>, group_sql: L.Tokens, is_agg: Bool, is_top: Bool,
  ps2: M.Fields, bds2: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(StepAction):
  match has_h:
    case False{}:
      finish_select(distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg,
        group_refs, group_sql, is_agg, is_top, Nil{}, Nil{}, ps2, bds2)
    case True{}:
      do M.Checked<StepAction>:
        hnode : B.PredNode <- B.parse_predicate(h_toks)
        return ActPush{TPred{hnode, B.PredConfig{scope, True{}, True{}, group_refs, qualify}, ps2, bds2, tables, ctes},
          CSelectAfterHaving{distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg, group_refs, group_sql, is_agg, is_top}}

def cont_select_group_done(gp: GroupParsed, distinct: Bool, +items: ProjItems, +cl: SelectClauses, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  ps2: M.Fields, bds2: L.Tokens, tables: M.Schema, ctes: CteEnv, is_top: Bool) -> M.Checked(StepAction):
  GroupParsed{+group_refs, group_sql} = gp
  SelectClauses{_, _, _, has_g, h_toks, +has_h, _, _, _, _} = cl
  +is_agg : Bool = has_g || proj_has_agg(items) || has_h
  do M.Checked<StepAction>:
    maybe_check_grouped(is_agg, items, group_refs)
    cont_select_having_opt(has_h, h_toks, distinct, items, cl, scope, qualify,
      from_sq, from_pg, where_sq, where_pg, group_refs, group_sql, is_agg, is_top, ps2, bds2, tables, ctes)

def cont_select_run_group(distinct: Bool, items: ProjItems, +cl: SelectClauses, +scope: B.Scope, +qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  ps2: M.Fields, bds2: L.Tokens, tables: M.Schema, ctes: CteEnv, is_top: Bool) -> M.Checked(StepAction):
  SelectClauses{_, _, g_toks, has_g, _, _, _, _, _, _} = cl
  do M.Checked<StepAction>:
    gp : GroupParsed <- parse_group_by(g_toks, has_g, scope, qualify)
    cont_select_group_done(gp, distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg, ps2, bds2, tables, ctes, is_top)

def cont_select_where_opt(has_w: Bool, w_toks: L.Tokens, distinct: Bool, items: ProjItems, cl: SelectClauses, +scope: B.Scope, +qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, ps1: M.Fields, bds1: L.Tokens, +tables: M.Schema, +ctes: CteEnv, is_top: Bool) -> M.Checked(StepAction):
  match has_w:
    case False{}:
      cont_select_run_group(distinct, items, cl, scope, qualify, from_sq, from_pg, Nil{}, Nil{}, ps1, bds1, tables, ctes, is_top)
    case True{}:
      do M.Checked<StepAction>:
        wnode : B.PredNode <- B.parse_predicate(w_toks)
        return ActPush{TPred{wnode, B.PredConfig{scope, False{}, False{}, Nil{}, qualify}, ps1, bds1, tables, ctes},
          CSelectAfterWhere{distinct, items, cl, scope, qualify, from_sq, from_pg, tables, ctes, is_top}}

def cont_select_proj_clauses(+cl: SelectClauses, distinct: Bool, items: ProjItems, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, ps1: M.Fields, bds1: L.Tokens, tables: M.Schema, ctes: CteEnv, is_top: Bool) -> M.Checked(StepAction):
  SelectClauses{w_toks, has_w, _, _, _, _, _, _, _, _} = cl
  cont_select_where_opt(has_w, w_toks, distinct, items, cl, scope, qualify, from_sq, from_pg, ps1, bds1, tables, ctes, is_top)

def cont_select_after_proj(res: EvalRes, distinct: Bool, tail_toks: L.Tokens, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, join_ps: M.Fields, join_bds: L.Tokens,
  tables: M.Schema, ctes: CteEnv, is_top: Bool, allow_unaliased: Bool) -> M.Checked(StepAction):
  match res:
    case RProj{ProjEvalOut{+items, proj_ps, proj_bds}}:
      do M.Checked<StepAction>:
        _ : SortAliases <- index_outputs(items, allow_unaliased)
        cl : SelectClauses <- split_select_clauses(tail_toks)
        cont_select_proj_clauses(cl, distinct, items, scope, qualify, from_sq, from_pg,
          B.append_uses_rev(join_ps, proj_ps), List.append(&2, String, proj_bds, join_bds), tables, ctes, is_top)
    case _: Fail{"internal evaluator mismatch (select proj)"}

def cont_select_after_where(res: EvalRes, distinct: Bool, items: ProjItems, cl: SelectClauses, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, tables: M.Schema, ctes: CteEnv, is_top: Bool) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{wp, wb, wsq, wpg}}:
      cont_select_run_group(distinct, items, cl, scope, qualify, from_sq, from_pg, "where" <> wsq, "where" <> wpg, wp, wb, tables, ctes, is_top)
    case _: Fail{"internal evaluator mismatch (select where)"}

def cont_select_after_having(res: EvalRes, distinct: Bool, items: ProjItems, cl: SelectClauses, scope: B.Scope, qualify: Bool,
  from_sq: L.Tokens, from_pg: L.Tokens, where_sq: L.Tokens, where_pg: L.Tokens,
  group_refs: List<&2, B.GroupRef>, group_sql: L.Tokens, is_agg: Bool, is_top: Bool) -> M.Checked(StepAction):
  match res:
    case RPred{PredEvalOut{hp, hb, hsq, hpg}}:
      finish_select(distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg,
        group_refs, group_sql, is_agg, is_top, "having" <> hsq, "having" <> hpg, hp, hb)
    case _: Fail{"internal evaluator mismatch (select having)"}

def finish_union_emit(is_top: Bool, cols: M.Fields, b_sq: L.Tokens, b_pg: L.Tokens,
  ord_sq: L.Tokens, ord_pg: L.Tokens, page_toks: L.Tokens, pg: Pagination) -> StepAction:
  Pagination{ps2, bds2} = pg
  ActDone{make_union_eval_res(is_top, cols, b_sq, b_pg, ord_sq, ord_pg, page_toks, ps2, bds2)}

def finish_union_pack(is_top: Bool, cols: M.Fields, b_sq: L.Tokens, b_pg: L.Tokens,
  ord: DualToks, +page_toks: L.Tokens, u_ps: M.Fields, u_bds: L.Tokens) -> StepAction:
  DualToks{ord_sq, ord_pg} = ord
  finish_union_emit(is_top, cols, b_sq, b_pg, ord_sq, ord_pg, page_toks, page_bindings(page_toks, u_ps, u_bds))

def cont_union_finish(res: EvalRes, o_toks: L.Tokens, has_o: Bool, l_toks: L.Tokens, has_l: Bool, is_top: Bool) -> M.Checked(StepAction):
  match res:
    case RQuery{QueryOut{+cols, _, u_ps, u_bds, b_sq, b_pg}}:
      do M.Checked<StepAction>:
        ord : DualToks <- union_ordering(o_toks, has_o, cols)
        page_toks : L.Tokens <- pagination(l_toks, has_l)
        return finish_union_pack(is_top, cols, b_sq, b_pg, ord, page_toks, u_ps, u_bds)
    case _: Fail{"internal evaluator mismatch (union finish)"}

def step_cont(cont: EvalCont, res: EvalRes) -> M.Checked(StepAction):
  match cont:
    case CLhsSubq{params, bounds}: cont_lhs_subq(res, params, bounds)
    case CRhsSubq{kind, params, bounds}: cont_rhs_subq(res, kind, params, bounds)
    case CInItem{rest, kind, nullable, needs_cast, cfg, sq_acc, pg_acc, first, tables, ctes}:
      cont_in_item(res, rest, kind, nullable, needs_cast, cfg, sq_acc, pg_acc, first, tables, ctes)
    case CNot{}: cont_not(res)
    case CParen{}: cont_paren(res)
    case CAnd1{right, cfg, tables, ctes}: cont_and1(res, right, cfg, tables, ctes)
    case CAnd2{lsq, lpg}: cont_and2(res, lsq, lpg)
    case COr1{right, cfg, tables, ctes}: cont_or1(res, right, cfg, tables, ctes)
    case COr2{lsq, lpg}: cont_or2(res, lsq, lpg)
    case CExists{params, bounds}: cont_exists(res, params, bounds)
    case CIsNull{negated}: cont_is_null(res, negated)
    case CCmp1{op, rhs, cfg, tables, ctes}: cont_cmp1(res, op, rhs, cfg, tables, ctes)
    case CCmp2{op, lsq, lpg}: cont_cmp2(res, op, lsq, lpg)
    case CLike1{negated, rhs, esc, cfg, tables, ctes}: cont_like1(res, negated, rhs, esc, cfg, tables, ctes)
    case CLike2{negated, esc, lsq, lpg}: cont_like2(res, negated, esc, lsq, lpg)
    case CBetween1{negated, lo, hi, cfg, tables, ctes}: cont_between1(res, negated, lo, hi, cfg, tables, ctes)
    case CBetween2{negated, kind, nullable, needs_cast, hi, cfg, lsq, lpg, tables, ctes}:
      cont_between2(res, negated, kind, nullable, needs_cast, hi, cfg, lsq, lpg, tables, ctes)
    case CBetween3{negated, lsq, lpg, lo_sq, lo_pg}: cont_between3(res, negated, lsq, lpg, lo_sq, lo_pg)
    case CInList1{negated, items, cfg, tables, ctes}: cont_in_list1(res, negated, items, cfg, tables, ctes)
    case CInList2{negated, lsq, lpg}: cont_in_list2(res, negated, lsq, lpg)
    case CInSubq1{negated, sub_ts, new_outer, tables, ctes}: cont_in_subq1(res, negated, sub_ts, new_outer, tables, ctes)
    case CInSubq2{negated, kind, p1, b1, lsq, lpg}: cont_in_subq2(res, negated, kind, p1, b1, lsq, lpg)
    case CJoinOn{is_left, tbl, alias, has_alias, raw_src, rest, tables, ctes, outer, sources, sq_acc, pg_acc}:
      cont_join_on(res, is_left, tbl, alias, has_alias, raw_src, rest, tables, ctes, outer, sources, sq_acc, pg_acc)
    case CProjSubq{alias, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds}:
      cont_proj_subq(res, alias, rest, scope, qualify, star_seen, allow_unaliased, tables, ctes, items_acc, params, bounds)
    case CCteBody{name, col_aliases, rest, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first}:
      cont_cte_body(res, name, col_aliases, rest, tables, ctes, outer, sq_acc, pg_acc, params, bounds, first)
    case CUnionBranch{rest_b, alls, tables, ctes, outer, first_cols, sq_acc, pg_acc, params, bounds}:
      cont_union_branch(res, rest_b, alls, tables, ctes, outer, first_cols, sq_acc, pg_acc, params, bounds)
    case CQueryWith{tables, outer, is_top, allow_unaliased}: cont_query_with(res, tables, outer, is_top, allow_unaliased)
    case CQueryWithDone{cte_sq, cte_pg, cte_ps, cte_bds}: cont_query_with_done(res, cte_sq, cte_pg, cte_ps, cte_bds)
    case CSelectAfterJoins{distinct, proj_toks, tail_toks, qualify, tables, ctes, outer, is_top, allow_unaliased}:
      cont_select_after_joins(res, distinct, proj_toks, tail_toks, qualify, tables, ctes, outer, is_top, allow_unaliased)
    case CSelectAfterProj{distinct, tail_toks, scope, qualify, from_sq, from_pg, join_ps, join_bds, tables, ctes, is_top, allow_unaliased}:
      cont_select_after_proj(res, distinct, tail_toks, scope, qualify, from_sq, from_pg, join_ps, join_bds, tables, ctes, is_top, allow_unaliased)
    case CSelectAfterWhere{distinct, items, cl, scope, qualify, from_sq, from_pg, tables, ctes, is_top}:
      cont_select_after_where(res, distinct, items, cl, scope, qualify, from_sq, from_pg, tables, ctes, is_top)
    case CSelectAfterHaving{distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg, group_refs, group_sql, is_agg, is_top}:
      cont_select_after_having(res, distinct, items, cl, scope, qualify, from_sq, from_pg, where_sq, where_pg, group_refs, group_sql, is_agg, is_top)
    case CUnionFinish{o_toks, has_o, l_toks, has_l, is_top}: cont_union_finish(res, o_toks, has_o, l_toks, has_l, is_top)

# 8-line tail-recursive evaluator loop!
def eval_go(fuel: Nat, state: M.Checked(StepAction), stack: List<&2, EvalCont>) -> M.Checked(EvalRes):
  match fuel state:
    case _ Fail{msg}: Fail{msg}
    case 0n _: Fail{"SQL query nesting depth limit exceeded"}
    case 1n+f Done{ActCall{task}}: eval_go(f, step_task(task), stack)
    case 1n+f Done{ActPush{task, cont}}: eval_go(f, step_task(task), cont <> stack)
    case 1n+f Done{ActDone{res}}:
      match stack:
        case Nil{}: Done{res}
        case cont <> rest: eval_go(f, step_cont(cont, res), rest)

def eval(fuel: Nat, task: EvalTask) -> M.Checked(EvalRes):
  eval_go(fuel, Done{ActCall{task}}, Nil{})

# ---- Write statements: INSERT (+ ON CONFLICT upsert), UPDATE, DELETE, RETURNING ----

def eval_fuel(ts: L.Tokens) -> Nat:
  Nat.add(Nat.mul(List.length(&2, String, ts), 16n), 256n)

def returning_checked(r: EvalRes) -> M.Checked(ProjItems):
  match r:
    case RProj{ProjEvalOut{+items, _, _}}:
      do M.Checked<ProjItems>:
        M.require(Bool.not(proj_has_agg(items)) && Bool.not(proj_has_subq(items)), "RETURNING only supports table columns")
        _ : SortAliases <- index_outputs(items, False{})
        return items
    case _: Fail{"internal evaluator mismatch (returning)"}

def check_returning(+ret_toks: L.Tokens, found: Bool, tbl: String, fs: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(ProjItems):
  match found:
    case False{}: Done{Nil{}}
    case True{}:
      do M.Checked<ProjItems>:
        gs : L.Groups <- L.balanced_chunks(ret_toks, ",")
        r : EvalRes <- eval(eval_fuel(ret_toks), TProj{gs, B.single_scope(tbl, fs), False{}, False{}, False{}, tables, ctes, Nil{}, Nil{}, Nil{}})
        returning_checked(r)

type Plan is Data:
  Plan{sq_tokens: L.Tokens, pg_tokens: L.Tokens, columns: M.Fields, params: M.Fields, bounds: L.Tokens}

def finish_write_items(items: ProjItems, sq_core: L.Tokens, pg_core: L.Tokens, params: M.Fields, bounds: L.Tokens) -> Plan:
  match items:
    case Nil{}: Plan{sq_core, pg_core, Nil{}, params, bounds}
    case h <> t:
      +full : ProjItems = h <> t
      sq_r = format_proj_sq_go(full, True{}, Nil{})
      pg_r = format_proj_pg_go(full, Nil{})
      Plan{List.append(&2, String, sq_core, "returning" <> sq_r),
        List.append(&2, String, pg_core, "returning" <> pg_r),
        proj_fields(full), params, bounds}

def finish_write(sq_core: L.Tokens, pg_core: L.Tokens, ret_toks: L.Tokens, has_ret: Bool,
  tbl: String, fs: M.Fields, params: M.Fields, bounds: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  do M.Checked<Plan>:
    items : ProjItems <- check_returning(ret_toks, has_ret, tbl, fs, tables, ctes)
    return finish_write_items(items, sq_core, pg_core, params, bounds)

# Expression checker for UPDATE SET and ON CONFLICT DO UPDATE SET.
type SetExprOut is Data:
  SetExprOut{nullable: Bool, params: M.Fields, sq: L.Tokens, pg: L.Tokens}

def set_col_checked(+rc: B.ResolvedCol, target_kind: M.SqlType, params: M.Fields, qualify: Bool) -> M.Checked(SetExprOut):
  B.ResolvedCol{_, _, M.Field{_, rkind, rnull}, _, _} = rc
  do M.Checked<SetExprOut>:
    M.require(M.same_kind(target_kind, rkind), "incompatible column type in SET expression")
    +sql : String = B.col_ref_sql(rc, qualify)
    return SetExprOut{rnull, params, [sql], [sql]}

def set_val_result(vr: B.ValueResult, nullable: Bool) -> SetExprOut:
  B.ValueResult{p2, sq, pg} = vr
  SetExprOut{nullable, p2, sq, pg}

def set_word_ident(is_col: Bool, +other: String, target: M.Field, scope: B.Scope, params: M.Fields) -> M.Checked(SetExprOut):
  match is_col:
    case True{}:
      M.Field{_, tkind, _} = target
      do M.Checked<SetExprOut>:
        rc : B.ResolvedCol <- B.resolve_unqualified(scope, other)
        set_col_checked(rc, tkind, params, True{})
    case False{}:
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual([other], target, params)
        return set_val_result(vr, False{})

def set_word_tag(+w: String) -> U32:
  Bool.pick(U32, String.eq(w, "null"), 1,
    Bool.pick(U32, String.eq(w, "true"), 2,
      Bool.pick(U32, String.eq(w, "false"), 3, 0)))

def set_word_dispatch(tag: U32, word: String, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match tag:
    case 1: Done{SetExprOut{True{}, params, ["null"], ["null"]}}
    case 2:
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual(["true"], target, params)
        return set_val_result(vr, False{})
    case 3:
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual(["false"], target, params)
        return set_val_result(vr, False{})
    case _:
      +w : String = word
      set_word_ident(allow_cols && L.identifier(w), w, target, scope, params)

def set_word_atom(word: String, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match word:
    case SCon{Chr{58}, rest}:
      M.Field{tname, tkind, +tnull} = target
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual([SCon{Chr{58}, rest}], M.Field{tname, tkind, tnull}, params)
        return set_val_result(vr, tnull)
    case +other: set_word_dispatch(set_word_tag(other), other, target, scope, allow_cols, params)

def set_atom_three(is_dot: Bool, qual: String, dot: String, col: String, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match is_dot:
    case True{}:
      M.Field{_, tkind, _} = target
      do M.Checked<SetExprOut>:
        M.require(allow_cols, "qualified column reference not allowed here")
        rc : B.ResolvedCol <- B.resolve_qualified(scope, qual, col)
        set_col_checked(rc, tkind, params, True{})
    case False{}:
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual([qual, dot, col], target, params)
        return set_val_result(vr, False{})

def set_atom_simple(ts: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match ts:
    case [+qual, +dot, col]: set_atom_three(String.eq(dot, ".") && L.identifier(qual), qual, dot, col, target, scope, allow_cols, params)
    case [word]: set_word_atom(word, target, scope, allow_cols, params)
    case other:
      do M.Checked<SetExprOut>:
        vr : B.ValueResult <- B.value_dual(other, target, params)
        return set_val_result(vr, False{})

def set_coalesce_step(res: M.Checked(SetExprOut), all_null: Bool, sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool) -> M.Checked(SetExprOut):
  match res:
    case Fail{msg}: Fail{msg}
    case Done{SetExprOut{anull, p2, asq, apg}}:
      +sep : L.Tokens = Bool.pick(L.Tokens, first, Nil{}, [","])
      Done{SetExprOut{all_null && anull, p2,
        List.append(&2, String, sq_acc, List.append(&2, String, sep, asq)),
        List.append(&2, String, pg_acc, List.append(&2, String, sep, apg))}}

def set_coalesce_go(args: L.Groups, +tname: String, +tkind: M.SqlType, +scope: B.Scope, +allow_cols: Bool, state: M.Checked(SetExprOut), first: Bool) -> M.Checked(SetExprOut):
  match args state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{SetExprOut{all_null, params, sq_acc, pg_acc}}:
      Done{SetExprOut{all_null, params, "coalesce" <> wrap_paren(sq_acc), "coalesce" <> wrap_paren(pg_acc)}}
    case arg <> rest Done{SetExprOut{all_null, params, sq_acc, pg_acc}}:
      next = set_coalesce_step(set_atom_simple(arg, M.Field{tname, tkind, True{}}, scope, allow_cols, params), all_null, sq_acc, pg_acc, first)
      set_coalesce_go(rest, tname, tkind, scope, allow_cols, next, False{})

def is_whole_numeric(sp: L.Split) -> Bool:
  match sp:
    case L.Split{_, Nil{}, True{}}: True{}
    case _: False{}

def set_binop_finish(r1: SetExprOut, r2: SetExprOut, +op: String) -> SetExprOut:
  SetExprOut{n1, _, sq1, pg1} = r1
  SetExprOut{n2, p2, sq2, pg2} = r2
  SetExprOut{n1 || n2, p2, List.append(&2, String, sq1, op <> sq2), List.append(&2, String, pg1, op <> pg2)}

def set_binop_rhs(r1: SetExprOut, +op: String, rhs: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool) -> M.Checked(SetExprOut):
  SetExprOut{n1, p1, sq1, pg1} = r1
  do M.Checked<SetExprOut>:
    r2 : SetExprOut <- set_atom_simple(rhs, target, scope, allow_cols, p1)
    return set_binop_finish(SetExprOut{n1, Nil{}, sq1, pg1}, r2, op)

def set_expr_binop_do(use_binop: Bool, lhs: L.Tokens, op: String, rhs: L.Tokens, ts: L.Tokens, +target: M.Field, +scope: B.Scope, +allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match use_binop:
    case False{}: set_atom_simple(ts, target, scope, allow_cols, params)
    case True{}:
      M.Field{_, tkind, _} = target
      do M.Checked<SetExprOut>:
        M.require(M.is_numeric_kind(tkind), "arithmetic in SET requires a numeric column")
        r1 : SetExprOut <- set_atom_simple(lhs, target, scope, allow_cols, params)
        set_binop_rhs(r1, op, rhs, target, scope, allow_cols)

def set_expr_binop_split(sp: L.TopSplit, ts: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  L.TopSplit{+lhs, op, rhs, found} = sp
  set_expr_binop_do(found && Bool.not(List.is_empty(&2, String, lhs)), lhs, op, rhs, ts, target, scope, allow_cols, params)

def set_expr_binop_pick(is_num: Bool, +ts: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match is_num:
    case True{}: set_atom_simple(ts, target, scope, allow_cols, params)
    case False{}:
      do M.Checked<SetExprOut>:
        sp : L.TopSplit <- L.split_at_top_any(ts, ["+", "-"])
        set_expr_binop_split(sp, ts, target, scope, allow_cols, params)

def set_expr_binop(+ts: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  set_expr_binop_pick(is_whole_numeric(B.take_numeric_prefix(ts)), ts, target, scope, allow_cols, params)

def check_set_coalesce(sp: L.Split, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  L.Split{+inside, after, _} = sp
  M.Field{tname, tkind, _} = target
  do M.Checked<SetExprOut>:
    M.require(List.is_empty(&2, String, after) && Bool.not(List.is_empty(&2, String, inside)), "invalid COALESCE expression")
    args : L.Groups <- L.balanced_chunks(inside, ",")
    set_coalesce_go(args, tname, tkind, scope, allow_cols, Done{SetExprOut{True{}, params, Nil{}, Nil{}}}, True{})

def check_set_raw_pick(is_coal: Bool, w1: String, w2: String, after_open: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match is_coal:
    case True{}:
      do M.Checked<SetExprOut>:
        sp : L.Split <- L.take_paren(after_open)
        check_set_coalesce(sp, target, scope, allow_cols, params)
    case False{}: set_expr_binop(w1 <> w2 <> after_open, target, scope, allow_cols, params)

def check_set_raw(ts: L.Tokens, target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(SetExprOut):
  match ts:
    case +w1 <> +w2 <> after_open: check_set_raw_pick(String.eq(w1, "coalesce") && String.eq(w2, "("), w1, w2, after_open, target, scope, allow_cols, params)
    case other: set_expr_binop(other, target, scope, allow_cols, params)

def check_set_finish(res: SetExprOut, tname: String, tnull: Bool) -> M.Checked(B.ValueResult):
  SetExprOut{rnull, p2, sq, pg} = res
  do M.Checked<B.ValueResult>:
    M.require(tnull || Bool.not(rnull), "NULL expression not allowed for non-null column " ++ tname)
    return B.ValueResult{p2, sq, pg}

def check_set_expr(ts: L.Tokens, +target: M.Field, scope: B.Scope, allow_cols: Bool, params: M.Fields) -> M.Checked(B.ValueResult):
  M.Field{tname, _, tnull} = target
  do M.Checked<B.ValueResult>:
    res : SetExprOut <- check_set_raw(ts, target, scope, allow_cols, params)
    check_set_finish(res, tname, tnull)

type AssignAcc is Data:
  AssignAcc{seen: M.Fields, params: M.Fields, sq: L.Tokens, pg: L.Tokens}

def assign_pack(field: M.Field, name: String, vr: B.ValueResult, seen: M.Fields, sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool) -> AssignAcc:
  B.ValueResult{p2, esq, epg} = vr
  +sep : L.Tokens = Bool.pick(L.Tokens, first, Nil{}, [","])
  +lhs_t : L.Tokens = [name, "="]
  AssignAcc{field <> seen, p2,
    List.append(&2, String, sq_acc, List.append(&2, String, sep, List.append(&2, String, lhs_t, esq))),
    List.append(&2, String, pg_acc, List.append(&2, String, sep, List.append(&2, String, lhs_t, epg)))}

def assign_one(tokens: L.Tokens, fs: M.Fields, scope: B.Scope, allow_cols: Bool, acc: AssignAcc, first: Bool) -> M.Checked(AssignAcc):
  match tokens:
    case +name <> eq <> rest:
      AssignAcc{+seen, params, sq_acc, pg_acc} = acc
      do M.Checked<AssignAcc>:
        M.require(String.eq(eq, "="), "expected column = value in SET")
        M.require(Bool.not(S.has_field(seen, name)), "duplicate assignment: " ++ name)
        +field : M.Field <- S.lookup(fs, name)
        vr : B.ValueResult <- check_set_expr(rest, field, scope, allow_cols, params)
        return assign_pack(field, name, vr, seen, sq_acc, pg_acc, first)
    case _: Fail{"expected column = value in SET"}

def assignments_go(parts: L.Groups, +fs: M.Fields, +scope: B.Scope, +allow_cols: Bool, state: M.Checked(AssignAcc), first: Bool) -> M.Checked(AssignAcc):
  match parts state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{acc}: Done{acc}
    case Nil{} <> _ _: Fail{"empty SET assignment"}
    case item <> t Done{acc}:
      assignments_go(t, fs, scope, allow_cols, assign_one(item, fs, scope, allow_cols, acc, first), False{})

# ---- INSERT + ON CONFLICT / Upsert ----

def required_present(fs: M.Fields, +seen: M.Fields, +defaults: L.Tokens) -> M.Checked(Unit):
  match fs:
    case Nil{}: Done{Unit{}}
    case M.Field{+name, _, null} <> t:
      do M.Checked<Unit>:
        M.require(null || S.has_field(seen, name) || List.contains(~String, ~String.eq, defaults, name), "missing required INSERT column: " ++ name)
        required_present(t, seen, defaults)

def insert_columns(cols: L.Groups, +fs: M.Fields, +seen: M.Fields) -> M.Checked(M.Fields):
  match cols:
    case Nil{}: Done{List.reverse(&2, M.Field, seen)}
    case [+name] <> rest:
      do M.Checked<M.Fields>:
        M.require(Bool.not(S.has_field(seen, name)), "duplicate INSERT column: " ++ name)
        f : M.Field <- S.lookup(fs, name)
        insert_columns(rest, fs, f <> seen)
    case _: Fail{"expected named INSERT columns"}

def insert_row_step(vr: M.Checked(B.ValueResult), sq_acc: L.Tokens, pg_acc: L.Tokens, first: Bool) -> M.Checked(B.ValueResult):
  match vr:
    case Fail{msg}: Fail{msg}
    case Done{B.ValueResult{p2, vsq, vpg}}:
      +sep : L.Tokens = Bool.pick(L.Tokens, first, Nil{}, [","])
      Done{B.ValueResult{p2,
        List.append(&2, String, sq_acc, List.append(&2, String, sep, vsq)),
        List.append(&2, String, pg_acc, List.append(&2, String, sep, vpg))}}

def insert_row_vals(cols: M.Fields, vals: L.Groups, state: M.Checked(B.ValueResult), first: Bool) -> M.Checked(B.ValueResult):
  match cols vals state:
    case _ _ Fail{msg}: Fail{msg}
    case Nil{} Nil{} Done{B.ValueResult{params, sq_acc, pg_acc}}:
      Done{B.ValueResult{params, wrap_paren(sq_acc), wrap_paren(pg_acc)}}
    case f <> ct value <> vt Done{B.ValueResult{params, sq_acc, pg_acc}}:
      insert_row_vals(ct, vt, insert_row_step(B.value_dual(value, f, params), sq_acc, pg_acc, first), False{})
    case _ _ _: Fail{"INSERT needs one value for each named column"}

def strip_closing(ts: L.Tokens, acc: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case Nil{}: Fail{"expected closing ) in VALUES"}
    case [last]:
      do M.Checked<L.Tokens>:
        M.require(String.eq(last, ")"), "expected closing ) in VALUES")
        return List.reverse(&2, String, acc)
    case h <> t: strip_closing(t, h <> acc)

def insert_one_row(row: L.Tokens, cols: M.Fields, params: M.Fields) -> M.Checked(B.ValueResult):
  match row:
    case open <> body:
      do M.Checked<B.ValueResult>:
        M.require(String.eq(open, "("), "expected parenthesized VALUES row")
        inner : L.Tokens <- strip_closing(body, Nil{})
        insert_row_vals(cols, L.chunks(inner, ","), Done{B.ValueResult{params, Nil{}, Nil{}}}, True{})
    case Nil{}: Fail{"expected parenthesized VALUES row"}

def insert_rows_go(rows: L.Groups, +cols: M.Fields, state: M.Checked(B.ValueResult), first: Bool) -> M.Checked(B.ValueResult):
  match rows state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{res}: Done{res}
    case row <> rest Done{B.ValueResult{params, sq_acc, pg_acc}}:
      insert_rows_go(rest, cols, insert_row_step(insert_one_row(row, cols, params), sq_acc, pg_acc, first), False{})

def join_col_list(fs: M.Fields, first: Bool, acc: L.Tokens) -> L.Tokens:
  match fs:
    case Nil{}: wrap_paren(acc)
    case M.Field{name, _, _} <> rest:
      sep = Bool.pick(L.Tokens, first, Nil{}, [","])
      join_col_list(rest, False{}, List.append(&2, String, acc, List.append(&2, String, sep, [name])))

def insert_values_pack(fields: M.Fields, vr: B.ValueResult) -> B.ValueResult:
  B.ValueResult{ps, vsq, vpg} = vr
  +col_toks : L.Tokens = join_col_list(fields, True{}, Nil{})
  B.ValueResult{ps,
    List.append(&2, String, col_toks, "values" <> vsq),
    List.append(&2, String, col_toks, "values" <> vpg)}

def insert_after_cols(sp: L.Split, +fs: M.Fields, defaults: L.Tokens) -> M.Checked(B.ValueResult):
  L.Split{cols_t, after_cols, _} = sp
  match after_cols:
    case kw <> val_toks:
      do M.Checked<B.ValueResult>:
        M.require(String.eq(kw, "values"), "expected INSERT INTO table (columns) VALUES (values)")
        +fields : M.Fields <- insert_columns(L.chunks(cols_t, ","), fs, Nil{})
        required_present(fs, fields, defaults)
        rows : L.Groups <- L.balanced_chunks(val_toks, ",")
        vr : B.ValueResult <- insert_rows_go(rows, fields, Done{B.ValueResult{Nil{}, Nil{}, Nil{}}}, True{})
        return insert_values_pack(fields, vr)
    case Nil{}: Fail{"expected INSERT INTO table (columns) VALUES (values)"}

def insert_body(ts: L.Tokens, +fs: M.Fields, defaults: L.Tokens) -> M.Checked(B.ValueResult):
  match ts:
    case [kw1, kw2]:
      do M.Checked<B.ValueResult>:
        M.require(String.eq(kw1, "default") && String.eq(kw2, "values"), "expected INSERT column list or DEFAULT VALUES")
        required_present(fs, Nil{}, defaults)
        return B.ValueResult{Nil{}, ["default", "values"], ["default", "values"]}
    case open <> rest:
      do M.Checked<B.ValueResult>:
        M.require(String.eq(open, "("), "expected INSERT column list or DEFAULT VALUES")
        sp : L.Split <- L.take_paren(rest)
        insert_after_cols(sp, fs, defaults)
    case Nil{}: Fail{"expected INSERT column list or DEFAULT VALUES"}

def check_conflict_target(cols_t: L.Tokens, tbl_name: String, fs: M.Fields, keys: L.Groups) -> M.Checked(L.Tokens):
  do M.Checked<L.Tokens>:
    +cols : L.Tokens <- S.column_names(cols_t)
    S.known_columns(cols, fs)
    M.require(S.contains_key(keys, cols), "ON CONFLICT target must match a PRIMARY KEY or UNIQUE key of " ++ tbl_name)
    return cols

def join_commas_tokens(xs: L.Tokens, first: Bool, acc: L.Tokens) -> L.Tokens:
  match xs:
    case Nil{}: acc
    case h <> t:
      sep = Bool.pick(L.Tokens, first, Nil{}, [","])
      join_commas_tokens(t, False{}, List.append(&2, String, acc, List.append(&2, String, sep, [h])))

def eval_where_res(r: EvalRes) -> M.Checked(PredEvalOut):
  match r:
    case RPred{PredEvalOut{wp, wb, wsq, wpg}}: Done{PredEvalOut{wp, wb, "where" <> wsq, "where" <> wpg}}
    case _: Fail{"internal evaluator mismatch (where)"}

def check_opt_where(where_t: L.Tokens, has_w: Bool, scope: B.Scope, qualify: Bool,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match has_w:
    case False{}: Done{PredEvalOut{params, Nil{}, Nil{}, Nil{}}}
    case True{}:
      +wt : L.Tokens = where_t
      do M.Checked<PredEvalOut>:
        wnode : B.PredNode <- B.parse_predicate(wt)
        rw : EvalRes <- eval(eval_fuel(wt), TPred{wnode, B.PredConfig{scope, False{}, False{}, Nil{}, qualify}, params, Nil{}, tables, ctes})
        eval_where_res(rw)

def conflict_update_pack(+hdr: L.Tokens, set_sq: L.Tokens, set_pg: L.Tokens, wres: PredEvalOut) -> PredEvalOut:
  PredEvalOut{p3, b3, wsq, wpg} = wres
  +mid : L.Tokens = ["do", "update", "set"]
  PredEvalOut{p3, b3,
    List.append(&2, String, hdr, List.append(&2, String, mid, List.append(&2, String, set_sq, wsq))),
    List.append(&2, String, hdr, List.append(&2, String, mid, List.append(&2, String, set_pg, wpg)))}

def conflict_update_where(acc: AssignAcc, hdr: L.Tokens, where_t: L.Tokens, has_w: Bool, upd_scope: B.Scope, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  AssignAcc{_, p2, set_sq, set_pg} = acc
  do M.Checked<PredEvalOut>:
    wres : PredEvalOut <- check_opt_where(where_t, has_w, upd_scope, True{}, p2, tables, ctes)
    return conflict_update_pack(hdr, set_sq, set_pg, wres)

def conflict_update_split(wsp: L.Split, hdr: L.Tokens, tbl_name: String, +fs: M.Fields, params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  L.Split{sets_t, where_t, has_w} = wsp
  +upd_scope : B.Scope = B.Scope{[B.Source{tbl_name, fs, Nil{}}], [B.Source{"excluded", fs, Nil{}}]}
  do M.Checked<PredEvalOut>:
    parts : L.Groups <- L.balanced_chunks(sets_t, ",")
    acc : AssignAcc <- assignments_go(parts, fs, upd_scope, True{}, Done{AssignAcc{Nil{}, params, Nil{}, Nil{}}}, True{})
    conflict_update_where(acc, hdr, where_t, has_w, upd_scope, tables, ctes)

def check_conflict_do_body(rest: L.Tokens, +hdr: L.Tokens, tbl_name: String, fs: M.Fields,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match rest:
    case [kw]:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(kw, "nothing"), "expected DO NOTHING or DO UPDATE SET after ON CONFLICT (columns)")
        return PredEvalOut{params, Nil{}, List.append(&2, String, hdr, ["do", "nothing"]), List.append(&2, String, hdr, ["do", "nothing"])}
    case kw1 <> kw2 <> set_and_where:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(kw1, "update") && String.eq(kw2, "set"), "expected DO NOTHING or DO UPDATE SET after ON CONFLICT (columns)")
        wsp : L.Split <- L.split_at_top(set_and_where, "where")
        conflict_update_split(wsp, hdr, tbl_name, fs, params, tables, ctes)
    case _: Fail{"expected DO NOTHING or DO UPDATE SET after ON CONFLICT (columns)"}

def check_conflict_action(after_cols: L.Tokens, hdr: L.Tokens, tbl_name: String, fs: M.Fields,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match after_cols:
    case kw <> rest:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(kw, "do"), "expected DO NOTHING or DO UPDATE SET after ON CONFLICT (columns)")
        check_conflict_do_body(rest, hdr, tbl_name, fs, params, tables, ctes)
    case Nil{}: Fail{"expected DO NOTHING or DO UPDATE SET after ON CONFLICT (columns)"}

def check_conflict_target_split(sp: L.Split, +tbl_name: String, +fs: M.Fields, keys: L.Groups,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  L.Split{cols_t, after_cols, _} = sp
  do M.Checked<PredEvalOut>:
    target_cols : L.Tokens <- check_conflict_target(cols_t, tbl_name, fs, keys)
    hdr : L.Tokens = List.append(&2, String, ["on", "conflict"], wrap_paren(join_commas_tokens(target_cols, True{}, Nil{})))
    check_conflict_action(after_cols, hdr, tbl_name, fs, params, tables, ctes)

def check_conflict_body(ts: L.Tokens, tbl_name: String, fs: M.Fields, keys: L.Groups,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match ts:
    case [kw1, kw2]:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(kw1, "do") && String.eq(kw2, "nothing"), "expected ON CONFLICT DO NOTHING or ON CONFLICT (columns)")
        return PredEvalOut{params, Nil{}, ["on", "conflict", "do", "nothing"], ["on", "conflict", "do", "nothing"]}
    case open <> rest:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(open, "("), "expected ON CONFLICT (columns) or ON CONFLICT DO NOTHING")
        sp : L.Split <- L.take_paren(rest)
        check_conflict_target_split(sp, tbl_name, fs, keys, params, tables, ctes)
    case Nil{}: Fail{"expected ON CONFLICT clause"}

def check_on_conflict(ts: L.Tokens, tbl_name: String, fs: M.Fields, keys: L.Groups,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match ts:
    case kw <> rest:
      do M.Checked<PredEvalOut>:
        M.require(String.eq(kw, "conflict"), "expected ON CONFLICT clause")
        check_conflict_body(rest, tbl_name, fs, keys, params, tables, ctes)
    case Nil{}: Fail{"expected ON CONFLICT clause"}

def check_opt_conflict(has_on: Bool, on_part: L.Tokens, tbl_name: String, fs: M.Fields, keys: L.Groups,
  params: M.Fields, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match has_on:
    case False{}: Done{PredEvalOut{params, Nil{}, Nil{}, Nil{}}}
    case True{}: check_on_conflict(on_part, tbl_name, fs, keys, params, tables, ctes)

def write_insert_done(+tbl_name: String, fs: M.Fields, ins_sq: L.Tokens, ins_pg: L.Tokens, cres: PredEvalOut,
  ret_toks: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  PredEvalOut{p2, b2, csq, cpg} = cres
  +prefix : L.Tokens = ["insert", "into", tbl_name]
  sq_core : L.Tokens = List.append(&2, String, prefix, List.append(&2, String, ins_sq, csq))
  pg_core : L.Tokens = List.append(&2, String, prefix, List.append(&2, String, ins_pg, cpg))
  finish_write(sq_core, pg_core, ret_toks, has_ret, tbl_name, fs, p2, b2, tables, ctes)

def write_insert_body_done(vr: B.ValueResult, +tbl_name: String, +fs: M.Fields, keys: L.Groups, on_part: L.Tokens, has_on: Bool,
  ret_toks: L.Tokens, has_ret: Bool, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(Plan):
  B.ValueResult{p1, ins_sq, ins_pg} = vr
  do M.Checked<Plan>:
    cres : PredEvalOut <- check_opt_conflict(has_on, on_part, tbl_name, fs, keys, p1, tables, ctes)
    write_insert_done(tbl_name, fs, ins_sq, ins_pg, cres, ret_toks, has_ret, tables, ctes)

def write_insert_split(osp: L.Split, tbl_name: String, +fs: M.Fields, defaults: L.Tokens, keys: L.Groups,
  ret_toks: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  L.Split{ins_part, on_part, has_on} = osp
  do M.Checked<Plan>:
    vr : B.ValueResult <- insert_body(ins_part, fs, defaults)
    write_insert_body_done(vr, tbl_name, fs, keys, on_part, has_on, ret_toks, has_ret, tables, ctes)

def write_insert_table(tbl: M.Table, tbl_name: String, tail: L.Tokens, ret_toks: L.Tokens, has_ret: Bool,
  tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  M.Table{_, fs, defaults, keys} = tbl
  do M.Checked<Plan>:
    osp : L.Split <- L.split_at_top(tail, "on")
    write_insert_split(osp, tbl_name, fs, defaults, keys, ret_toks, has_ret, tables, ctes)

def write_insert(rest: L.Tokens, ret_toks: L.Tokens, has_ret: Bool, +tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  match rest:
    case into <> +tbl_name <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(into, "into"), "expected INSERT INTO")
        tbl : M.Table <- S.table(tables, tbl_name)
        write_insert_table(tbl, tbl_name, tail, ret_toks, has_ret, tables, ctes)
    case _: Fail{"expected INSERT INTO table"}

def write_update_done(+tbl_name: String, fs: M.Fields, set_sq: L.Tokens, set_pg: L.Tokens, wres: PredEvalOut,
  ret_toks: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  PredEvalOut{p2, b2, wsq, wpg} = wres
  +prefix : L.Tokens = ["update", tbl_name, "set"]
  sq_core : L.Tokens = List.append(&2, String, prefix, List.append(&2, String, set_sq, wsq))
  pg_core : L.Tokens = List.append(&2, String, prefix, List.append(&2, String, set_pg, wpg))
  finish_write(sq_core, pg_core, ret_toks, has_ret, tbl_name, fs, p2, b2, tables, ctes)

def write_update_where(acc: AssignAcc, tbl_name: String, fs: M.Fields, scope: B.Scope, where_t: L.Tokens, has_w: Bool,
  ret_toks: L.Tokens, has_ret: Bool, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(Plan):
  AssignAcc{_, p1, set_sq, set_pg} = acc
  do M.Checked<Plan>:
    wres : PredEvalOut <- check_opt_where(where_t, has_w, scope, False{}, p1, tables, ctes)
    write_update_done(tbl_name, fs, set_sq, set_pg, wres, ret_toks, has_ret, tables, ctes)

def write_update_split(wsp: L.Split, +tbl_name: String, +fs: M.Fields, ret_toks: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  L.Split{sets_t, where_t, has_w} = wsp
  +scope : B.Scope = B.single_scope(tbl_name, fs)
  do M.Checked<Plan>:
    parts : L.Groups <- L.balanced_chunks(sets_t, ",")
    acc : AssignAcc <- assignments_go(parts, fs, scope, True{}, Done{AssignAcc{Nil{}, Nil{}, Nil{}, Nil{}}}, True{})
    write_update_where(acc, tbl_name, fs, scope, where_t, has_w, ret_toks, has_ret, tables, ctes)

def write_update(rest: L.Tokens, ret_toks: L.Tokens, has_ret: Bool, +tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  match rest:
    case +tbl_name <> keyword <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(keyword, "set"), "expected SET after UPDATE table")
        fs : M.Fields <- S.find_table(tables, tbl_name)
        wsp : L.Split <- L.split_at_top(tail, "where")
        write_update_split(wsp, tbl_name, fs, ret_toks, has_ret, tables, ctes)
    case _: Fail{"expected UPDATE table SET"}

def delete_where_pick(is_w: Bool, kw: String, where_t: L.Tokens, scope: B.Scope, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match is_w:
    case True{}: check_opt_where(where_t, True{}, scope, False{}, Nil{}, tables, ctes)
    case False{}: Fail{"unsupported query clause: " ++ kw}

def delete_where(tail: L.Tokens, scope: B.Scope, tables: M.Schema, ctes: CteEnv) -> M.Checked(PredEvalOut):
  match tail:
    case Nil{}: Done{PredEvalOut{Nil{}, Nil{}, Nil{}, Nil{}}}
    case +kw <> where_t: delete_where_pick(String.eq(kw, "where"), kw, where_t, scope, tables, ctes)

def write_delete_done(+tbl_name: String, fs: M.Fields, wres: PredEvalOut, ret_toks: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  PredEvalOut{p2, b2, wsq, wpg} = wres
  +prefix : L.Tokens = ["delete", "from", tbl_name]
  finish_write(List.append(&2, String, prefix, wsq), List.append(&2, String, prefix, wpg),
    ret_toks, has_ret, tbl_name, fs, p2, b2, tables, ctes)

def write_delete(rest: L.Tokens, ret_toks: L.Tokens, has_ret: Bool, +tables: M.Schema, +ctes: CteEnv) -> M.Checked(Plan):
  match rest:
    case keyword <> +tbl_name <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(keyword, "from"), "expected DELETE FROM")
        +fs : M.Fields <- S.find_table(tables, tbl_name)
        wres : PredEvalOut <- delete_where(tail, B.single_scope(tbl_name, fs), tables, ctes)
        write_delete_done(tbl_name, fs, wres, ret_toks, has_ret, tables, ctes)
    case _: Fail{"expected DELETE FROM table"}

def write_kw_tag(+kw: String) -> U32:
  Bool.pick(U32, String.eq(kw, "insert"), 1,
    Bool.pick(U32, String.eq(kw, "update"), 2,
      Bool.pick(U32, String.eq(kw, "delete"), 3, 0)))

def plan_write_tag(tag: U32, rest: L.Tokens, ret_t: L.Tokens, has_ret: Bool, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  match tag:
    case 1: write_insert(rest, ret_t, has_ret, tables, ctes)
    case 2: write_update(rest, ret_t, has_ret, tables, ctes)
    case 3: write_delete(rest, ret_t, has_ret, tables, ctes)
    case _: Fail{"expected SELECT, INSERT, UPDATE, or DELETE"}

def plan_write_split(sp: L.Split, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  L.Split{core, ret_t, has_ret} = sp
  match core:
    case kw <> rest: plan_write_tag(write_kw_tag(kw), rest, ret_t, has_ret, tables, ctes)
    case Nil{}: Fail{"expected SELECT, INSERT, UPDATE, or DELETE"}

def plan_write(ts: L.Tokens, tables: M.Schema, ctes: CteEnv) -> M.Checked(Plan):
  do M.Checked<Plan>:
    sp : L.Split <- L.split_at_top(ts, "returning")
    plan_write_split(sp, tables, ctes)

def query_res_to_plan(r: EvalRes) -> M.Checked(Plan):
  match r:
    case RQuery{QueryOut{cols, _, ps, bds, sq_t, pg_t}}: Done{Plan{sq_t, pg_t, cols, ps, bds}}
    case _: Fail{"internal evaluator mismatch (plan query)"}

def prepend_with_plan(cte_sq: L.Tokens, cte_pg: L.Tokens, cte_ps: M.Fields, cte_bds: L.Tokens, p: Plan) -> Plan:
  Plan{msq, mpg, cols, m_ps, m_bds} = p
  Plan{"with" <> List.append(&2, String, cte_sq, msq),
    "with" <> List.append(&2, String, cte_pg, mpg),
    cols, B.append_uses_rev(m_ps, cte_ps), List.append(&2, String, cte_bds, m_bds)}

def plan_with_main_pick(is_sel: Bool, ext_ctes: CteEnv, cte_sq: L.Tokens, cte_pg: L.Tokens, cte_ps: M.Fields, cte_bds: L.Tokens,
  +main_toks: L.Tokens, tables: M.Schema) -> M.Checked(Plan):
  match is_sel:
    case True{}:
      do M.Checked<Plan>:
        r : EvalRes <- eval(eval_fuel(main_toks), TQuery{main_toks, tables, ext_ctes, Nil{}, True{}, False{}})
        p : Plan <- query_res_to_plan(r)
        return prepend_with_plan(cte_sq, cte_pg, cte_ps, cte_bds, p)
    case False{}:
      do M.Checked<Plan>:
        p : Plan <- plan_write(main_toks, tables, ext_ctes)
        return prepend_with_plan(cte_sq, cte_pg, cte_ps, cte_bds, p)

def plan_with_res(rc: EvalRes, tables: M.Schema) -> M.Checked(Plan):
  match rc:
    case RCtes{CtesOut{ext_ctes, cte_sq, cte_pg, cte_ps, cte_bds, main_toks}}:
      match main_toks:
        case +h <> rest: plan_with_main_pick(String.eq(h, "select"), ext_ctes, cte_sq, cte_pg, cte_ps, cte_bds, h <> rest, tables)
        case Nil{}: Fail{"expected query after WITH"}
    case _: Fail{"internal evaluator mismatch (plan with)"}

def plan_with_check(after_with: L.Tokens, +tables: M.Schema) -> M.Checked(Plan):
  match after_with:
    case +h <> rest:
      +toks : L.Tokens = h <> rest
      do M.Checked<Plan>:
        M.require(Bool.not(String.eq(h, "recursive")), "recursive CTEs are not supported")
        rc : EvalRes <- eval(eval_fuel(toks), TCtes{toks, tables, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, Nil{}, True{}})
        plan_with_res(rc, tables)
    case Nil{}: Fail{"expected CTE name after WITH"}

def plan_head_tag(tag: U32, kw: String, rest: L.Tokens, tables: M.Schema) -> M.Checked(Plan):
  match tag:
    case 1: plan_with_check(rest, tables)
    case 2:
      +all_toks : L.Tokens = kw <> rest
      do M.Checked<Plan>:
        r : EvalRes <- eval(eval_fuel(all_toks), TQuery{all_toks, tables, Nil{}, Nil{}, True{}, False{}})
        query_res_to_plan(r)
    case _: plan_write(kw <> rest, tables, Nil{})

def plan(ts: L.Tokens, tables: M.Schema) -> M.Checked(Plan):
  match ts:
    case Nil{}: Fail{"expected SELECT, INSERT, UPDATE, or DELETE"}
    case +kw <> rest:
      tag = Bool.pick(U32, String.eq(kw, "with"), 1, Bool.pick(U32, String.eq(kw, "select"), 2, 0))
      plan_head_tag(tag, kw, rest, tables)

def no_semicolons(ts: L.Tokens, acc: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case Nil{}: Done{acc}
    case +h <> t:
      do M.Checked<L.Tokens>:
        M.require(Bool.not(String.eq(h, ";")), "expected exactly one SQL query")
        no_semicolons(t, h <> acc)

def single_statement_rev(rev: L.Tokens) -> M.Checked(L.Tokens):
  match rev:
    case +h <> +t:
      no_semicolons(Bool.pick(L.Tokens, String.eq(h, ";"), t, h <> t), Nil{})
    case Nil{}: Done{Nil{}}

def finalize_plan_done(sq: L.Tokens, pg: L.Tokens, cols: M.Fields, bounds: L.Tokens, final: B.FinalParams) -> Plan:
  B.FinalParams{params, _} = final
  Plan{sq, pg, cols, params, bounds}

def finalize_plan(p: Plan) -> M.Checked(Plan):
  Plan{sq, pg, cols, uses, bounds} = p
  do M.Checked<Plan>:
    final : B.FinalParams <- B.finalize_plan_params(uses)
    return finalize_plan_done(sq, pg, cols, bounds, final)

def analyze(tables: M.Schema, +name: String, sql: String) -> M.Checked(Plan):
  do M.Checked<Plan>:
    M.require(L.identifier(name), "invalid query name: " ++ name)
    tokens_rev : L.Tokens <- L.tokenize_rev(sql)
    ts : L.Tokens <- single_statement_rev(tokens_rev)
    raw : Plan <- plan(ts, tables)
    finalize_plan(raw)

def checked_from_pair(name: String, params: M.Fields, cols: M.Fields, bounds: L.Tokens, pair: B.SqlPair) -> M.Query:
  B.SqlPair{sq, pg} = pair
  M.Query{name, sq, pg, params, cols, bounds}

def checked(name: String, p: Plan) -> M.Query:
  Plan{sq, pg, cols, +params, bounds} = p
  checked_from_pair(name, params, cols, bounds, B.render_dual(sq, pg, params))

def query(tables: M.Schema, +name: String, sql: String) -> M.Checked(M.Query):
  do M.Checked<M.Query>:
    compiled : Plan <- analyze(tables, name, sql)
    return checked(name, compiled)
