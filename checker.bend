import Base
import ./model.bend as M
import ./lexer.bend as L
import ./schema.bend as S
import ./binding.bend as B

def schema(sql: String) -> M.Checked(M.Schema):
  S.parse(sql)

type Projected is Data:
  Projected{source: String, output: M.Field}

def Projection() -> Data:
  List<&2, Projected>

def projected(field: M.Field, alias: String) -> Projected:
  M.Field{name, k, null} = field
  Projected{name, M.Field{alias, k, null}}

def project_all_go(fs: M.Fields, acc: Projection) -> Projection:
  match fs:
    case Nil{}: List.reverse(&2, Projected, acc)
    case M.Field{+name, k, null} <> t:
      project_all_go(t, Projected{name, M.Field{name, k, null}} <> acc)

def project_all(fs: M.Fields) -> Projection:
  project_all_go(fs, Nil{})

def project_one(tokens: L.Tokens, fs: M.Fields) -> M.Checked(Projected):
  match tokens:
    case +name <> Nil{}:
      do M.Checked<Projected>:
        field : M.Field <- S.lookup(fs, name)
        return projected(field, name)
    case name <> "as" <> +alias <> Nil{}:
      do M.Checked<Projected>:
        S.valid_name(alias)
        field : M.Field <- S.lookup(fs, name)
        return projected(field, alias)
    case _: Fail{"expected a column name or column AS alias"}

def names_go(p: Projection, acc: M.Fields) -> M.Fields:
  match p:
    case Nil{}: List.reverse(&2, M.Field, acc)
    case Projected{_, f} <> t: names_go(t, f <> acc)

def names(p: Projection) -> M.Fields:
  names_go(p, Nil{})

def project_groups(xs: L.Groups, +fs: M.Fields, star_seen: Bool) -> M.Checked(Projection):
  match xs:
    case Nil{}: Done{Nil{}}
    case ["*"] <> t:
      do M.Checked<Projection>:
        M.require(Bool.not(star_seen), "duplicate * in projection")
        rest : Projection <- project_groups(t, fs, True{})
        return List.append(&2, Projected, project_all(fs), rest)
    case ts <> t:
      do M.Checked<Projection>:
        col : Projected <- project_one(ts, fs)
        tail : Projection <- project_groups(t, fs, star_seen)
        return col <> tail

def Aliases() -> Data:
  Map<&2, String>

def index_output_step(found: Aliases & Bool, +name: String, source: String) -> M.Checked(Aliases):
  (aliases, duplicate) = found
  do M.Checked<Aliases>:
    M.require(Bool.not(duplicate), "duplicate output column: " ++ name)
    return Map.set(&2, String, aliases, name, source)

def index_outputs_go(p: Projection, state: M.Checked(Aliases)) -> M.Checked(Aliases):
  match p state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{aliases}: Done{aliases}
    case Projected{source, M.Field{+name, _, _}} <> t Done{aliases}:
      index_outputs_go(t, index_output_step(Map.has(&2, String, aliases, name), name, source))

type Columns is Data:
  Columns{projection: Projection, aliases: Aliases}

def project(ts: L.Tokens, fs: M.Fields) -> M.Checked(Columns):
  match ts:
    case "*" <> Nil{}: Done{Columns{project_all(fs), MTip{}}}
    case _:
      do M.Checked<Columns>:
        +p : Projection <- project_groups(L.chunks(ts, ","), fs, False{})
        aliases : Aliases <- index_outputs_go(p, Done{MTip{}})
        return Columns{p, aliases}

def push_sql_name(name: String, acc: String) -> String:
  SCon{'"', M.push(name, SCon{'"', acc})}

def push_projected_sqlite(+source: String, kind: M.SqlType, acc: String) -> String:
  match kind:
    case M.SqlText{}: M.push(source, acc)
    case _:
      a1 = M.push("CASE typeof(", acc)
      a2 = M.push(source, a1)
      a3 = M.push(") WHEN 'integer' THEN CAST(", a2)
      a4 = M.push(source, a3)
      M.push(" AS TEXT) WHEN 'null' THEN NULL ELSE X'' END", a4)

def push_projection_both(p: Projection, sq: String, pg: String) -> B.SqlPair:
  match p:
    case Nil{}: B.SqlPair{sq, pg}
    case Projected{+source, M.Field{+name, kind, _}} <> Nil{}:
      sq1 = push_sql_name(name, M.push(" AS ", push_projected_sqlite(source, kind, sq)))
      pg1 = push_sql_name(name, M.push(" AS ", push_sql_name(source, pg)))
      B.SqlPair{sq1, pg1}
    case Projected{+source, M.Field{+name, kind, _}} <> next <> t:
      sq1 = M.push(", ", push_sql_name(name, M.push(" AS ", push_projected_sqlite(source, kind, sq))))
      pg1 = M.push(", ", push_sql_name(name, M.push(" AS ", push_sql_name(source, pg))))
      push_projection_both(next <> t, sq1, pg1)

def push_returning(returning: Bool, acc: String) -> String:
  match returning:
    case True{}: M.push(" returning ", acc)
    case False{}: SCon{' ', acc}

type Plan is Data:
  Plan{head: L.Tokens, projection: Projection, tail: L.Tokens, params: M.Fields, bounds: L.Tokens, repeated: Bool, returning: Bool}

def finish_tail_mapped(slots: B.DualSlots, tail: L.Tokens, cols_sql: B.SqlPair) -> B.SqlPair:
  B.finish_mapped(B.sql_mapped_rest(tail, (slots, cols_sql)))

def finish_projected_mapped(state: B.DualSlots & B.SqlPair, cols: Projection, tail: L.Tokens, +returning: Bool) -> B.SqlPair:
  (slots, B.SqlPair{hsq, hpg}) = state
  finish_tail_mapped(slots, tail, push_projection_both(cols, push_returning(returning, hsq), push_returning(returning, hpg)))

def finish_tail_linear(rem: M.Fields, idx: U32, tail: L.Tokens, cols_sql: B.SqlPair) -> B.SqlPair:
  B.SqlPair{csq, cpg} = cols_sql
  B.finish_linear(B.sql_linear_rest(tail, B.LinearRender{rem, idx, csq, cpg}))

def finish_projected_linear(state: B.LinearRender, cols: Projection, tail: L.Tokens, +returning: Bool) -> B.SqlPair:
  B.LinearRender{rem, idx, hsq, hpg} = state
  finish_tail_linear(rem, idx, tail, push_projection_both(cols, push_returning(returning, hsq), push_returning(returning, hpg)))

def statement_projected(head: L.Tokens, cols: Projection, tail: L.Tokens, params: M.Fields, repeated: Bool, returning: Bool) -> B.SqlPair:
  match repeated:
    case False{}: finish_projected_linear(B.sql_linear_first(head, B.LinearRender{params, 1, "", ""}), cols, tail, returning)
    case True{}: finish_projected_mapped(B.sql_mapped_first(head, B.index_dual_slots(params, 1, MTip{}), "", ""), cols, tail, returning)

def statement_both(head: L.Tokens, projection: Projection, tail: L.Tokens, params: M.Fields, repeated: Bool, returning: Bool) -> B.SqlPair:
  match projection:
    case Nil{}: B.sql_both(head, params, repeated)
    case h <> t: statement_projected(head, h <> t, tail, params, repeated, returning)

def make_query(name: String, params: M.Fields, projection: Projection, bounds: L.Tokens, pair: B.SqlPair) -> M.Query:
  B.SqlPair{sqlite, pg} = pair
  M.Query{name, sqlite, pg, params, names(projection), bounds}

def checked(name: String, plan: Plan) -> M.Query:
  Plan{head, +projection, tail, +params, bounds, repeated, returning} = plan
  make_query(name, params, projection, bounds, statement_both(head, projection, tail, params, repeated, returning))

def order_nulls(ts: L.Tokens, direction: String, default_place: String) -> M.Checked(String):
  match ts:
    case Nil{}: Done{direction ++ " nulls " ++ default_place}
    case ["nulls", +place]:
      do M.Checked<String>:
        M.require(String.eq(place, "first") || String.eq(place, "last"), "expected NULLS FIRST or NULLS LAST")
        return direction ++ " nulls " ++ place
    case _: Fail{"expected [ASC | DESC] [NULLS FIRST | LAST] in ORDER BY"}

def order_direction(ts: L.Tokens) -> M.Checked(String):
  match ts:
    case "asc" <> t: order_nulls(t, "asc", "last")
    case "desc" <> t: order_nulls(t, "desc", "first")
    case _: order_nulls(ts, "asc", "last")

def order_source(alias: String, +name: String, fs: M.Fields) -> M.Checked(String):
  match alias:
    case SNil{}:
      do M.Checked<String>:
        f : M.Field <- S.lookup(fs, name)
        return name
    case _: Done{alias}

type OrderState is Data:
  OrderState{aliases: Aliases, items: L.Tokens}

def order_term_step(found: Aliases & String, name: String, modifiers: L.Tokens,
  table: String, fs: M.Fields, acc: L.Tokens) -> M.Checked(OrderState):
  (aliases, alias) = found
  do M.Checked<OrderState>:
    source : String <- order_source(alias, name, fs)
    direction : String <- order_direction(modifiers)
    item : String = "\"" ++ table ++ "\".\"" ++ source ++ "\" " ++ direction
    return OrderState{aliases, item <> acc}

# ORDER BY names prefer output aliases. Qualify the original column so SQLite
# orders its stored value even when a projected integer is returned as text.
def order_terms_go(xs: L.Groups, +table: String, +fs: M.Fields, state: M.Checked(OrderState)) -> M.Checked(L.Tokens):
  match xs state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{OrderState{_, acc}}: Done{List.reverse(&2, String, acc)}
    case (+name <> modifiers) <> t Done{OrderState{aliases, acc}}:
      order_terms_go(t, table, fs,
        order_term_step(Map.get(String, "", aliases, name), name, modifiers, table, fs, acc))
    case _ _: Fail{"empty ORDER BY term"}

def source_fields_go(cols: Projection, acc: M.Fields) -> M.Fields:
  match cols:
    case Nil{}: List.reverse(&2, M.Field, acc)
    case Projected{source, M.Field{_, kind, null}} <> rest:
      source_fields_go(rest, M.Field{source, kind, null} <> acc)

def order_fields_for(distinct: Bool, cols: Projection, fs: M.Fields) -> M.Fields:
  match distinct:
    case True{}: source_fields_go(cols, Nil{})
    case False{}: fs

def ordering(ts: L.Tokens, found: Bool, table: String, distinct: Bool, cols: Projection, fs: M.Fields, aliases: Aliases) -> M.Checked(L.Tokens):
  match ts found:
    case _ False{}: Done{Nil{}}
    case "by" <> terms True{}:
      # PostgreSQL requires DISTINCT ordering to name a projected expression.
      order_fs = order_fields_for(distinct, cols, fs)
      do M.Checked<L.Tokens>:
        items : L.Tokens <- order_terms_go(L.chunks(terms, ","), table, order_fs, Done{OrderState{aliases, Nil{}}})
        return ["order", "by", String.join(items, ", ")]
    case _ _: Fail{"expected ORDER BY"}

def page_value(ts: L.Tokens) -> M.Checked(String):
  match ts:
    case SCon{Chr{58}, +name} <> Nil{}:
      do M.Checked<String>:
        M.require(L.identifier(name), "invalid pagination parameter: " ++ name)
        return ":" ++ name
    case "+" <> +n <> Nil{}:
      do M.Checked<String>:
        M.require(L.integer_literal(n, False{}), "expected nonnegative integer in LIMIT or OFFSET")
        return n
    case +n <> Nil{}:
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
    case Nil{}: Pagination{params, List.reverse(&2, String, bounds)}
    case SCon{Chr{58}, +name} <> rest:
      page_bindings(rest, B.add_use(params, name, M.SqlInt{}, False{}), name <> bounds)
    case _ <> rest: page_bindings(rest, params, bounds)

def append_if_nonempty(prefix: L.Tokens, suffix: L.Tokens) -> L.Tokens:
  match suffix:
    case Nil{}: prefix
    case h <> t: List.append(&2, String, prefix, h <> t)

def select_plan(cols: Projection, table: String, tail: L.Tokens, bound: Pagination, distinct: Bool) -> Plan:
  Pagination{params, bounds} = bound
  head = Bool.pick(L.Tokens, distinct, ["select", "distinct"], ["select"])
  Plan{head, cols, "from" <> table <> tail, params, bounds, False{}, False{}}

type SelectTail is Data:
  SelectTail{conditions: L.Tokens, sort: L.Tokens, has_sort: Bool, limit: L.Tokens, has_limit: Bool}

def make_order_tail(conditions: L.Tokens, split: L.Split) -> SelectTail:
  L.Split{sort, limit, has_limit} = split
  SelectTail{conditions, sort, True{}, limit, has_limit}

def split_order_tail(conditions: L.Tokens, after_order: L.Tokens) -> SelectTail:
  make_order_tail(conditions, L.split_at(after_order, "limit", Nil{}))

# Split WHERE, ORDER BY, and LIMIT in one pass over the WHERE token stream.
def split_select_tail(ts: L.Tokens, acc: L.Tokens) -> SelectTail:
  match ts:
    case Nil{}: SelectTail{List.reverse(&2, String, acc), Nil{}, False{}, Nil{}, False{}}
    case "limit" <> after_limit:
      SelectTail{List.reverse(&2, String, acc), Nil{}, False{}, after_limit, True{}}
    case "order" <> after_order:
      split_order_tail(List.reverse(&2, String, acc), after_order)
    case h <> t: split_select_tail(t, h <> acc)

def select_tail(tail_parts: SelectTail, columns: Columns, +table: String, +fs: M.Fields, +distinct: Bool) -> M.Checked(Plan):
  SelectTail{+conditions, sort, has_sort, limit, has_limit} = tail_parts
  Columns{+cols, aliases} = columns
  do M.Checked<Plan>:
    +page : L.Tokens <- pagination(limit, has_limit)
    filters : M.Fields <- B.where_tail(conditions, fs, Nil{})
    ordered : L.Tokens <- ordering(sort, has_sort, table, distinct, cols, fs, aliases)
    bound : Pagination = page_bindings(page, filters, Nil{})
    tail : L.Tokens = append_if_nonempty(conditions, append_if_nonempty(ordered, page))
    return select_plan(cols, table, tail, bound, distinct)

def select_parts(split: L.Split, tables: M.Schema, distinct: Bool) -> M.Checked(Plan):
  match split:
    case L.Split{projections, +table <> rest, True{}}:
      do M.Checked<Plan>:
        +fs : M.Fields <- S.find_table(tables, table)
        cols : Columns <- project(projections, fs)
        select_tail(split_select_tail(rest, Nil{}), cols, table, fs, distinct)
    case _: Fail{"expected SELECT columns FROM table"}

def returning_plan(core: L.Tokens, columns: Columns, params: M.Fields) -> Plan:
  Columns{cols, _} = columns
  Plan{core, cols, Nil{}, params, Nil{}, False{}, True{}}

def wrote(core: L.Tokens, returning: L.Tokens, found: Bool, fs: M.Fields, params: M.Fields) -> M.Checked(Plan):
  match found:
    case False{}: Done{Plan{core, Nil{}, Nil{}, params, Nil{}, False{}, False{}}}
    case True{}:
      do M.Checked<Plan>:
        cols : Columns <- project(returning, fs)
        return returning_plan(core, cols, params)

type AssignState is Data:
  AssignState{seen: M.Fields, params: M.Fields}

def assigned(tokens: L.Tokens, fs: M.Fields, +seen: M.Fields, params: M.Fields) -> M.Checked(AssignState):
  match tokens:
    case +name <> "=" <> rest:
      do M.Checked<AssignState>:
        M.require(Bool.not(S.has_field(seen, name)), "duplicate assignment: " ++ name)
        +field : M.Field <- S.lookup(fs, name)
        next : M.Fields <- B.value(rest, field, params)
        return AssignState{field <> seen, next}
    case _: Fail{"expected column = value in UPDATE"}

def assignments_go(parts: L.Groups, +fs: M.Fields, state: M.Checked(AssignState)) -> M.Checked(M.Fields):
  match parts state:
    case _ Fail{msg}: Fail{msg}
    case Nil{} Done{AssignState{_, params}}: Done{params}
    case Nil{} <> _ _: Fail{"empty UPDATE assignment"}
    case item <> t Done{AssignState{seen, params}}:
      assignments_go(t, fs, assigned(item, fs, seen, params))

def update_where(found: Bool, rest: L.Tokens, fs: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match found:
    case False{}: Done{params}
    case True{}: B.where_tail("where" <> rest, fs, params)

def update_parts(split: L.Split, +fs: M.Fields) -> M.Checked(M.Fields):
  match split:
    case L.Split{sets, rest, found}:
      do M.Checked<M.Fields>:
        params : M.Fields <- assignments_go(L.chunks(sets, ","), fs, Done{AssignState{Nil{}, Nil{}}})
        update_where(found, rest, fs, params)

def required_present(fs: M.Fields, +seen: M.Fields, +defaults: L.Tokens) -> M.Checked(Unit):
  match fs:
    case Nil{}: Done{Unit{}}
    case M.Field{+name, _, null} <> t:
      do M.Checked<Unit>:
        M.require(null || S.has_field(seen, name) || List.contains(~String, ~String.eq, defaults, name), "missing required INSERT column: " ++ name)
        required_present(t, seen, defaults)

# Resolve and validate the column list once, even for a large VALUES batch.
def insert_columns(cols: L.Groups, +fs: M.Fields, +seen: M.Fields) -> M.Checked(M.Fields):
  match cols:
    case Nil{}: Done{List.reverse(&2, M.Field, seen)}
    case [+name] <> rest:
      do M.Checked<M.Fields>:
        M.require(Bool.not(S.has_field(seen, name)), "duplicate INSERT column: " ++ name)
        f : M.Field <- S.lookup(fs, name)
        insert_columns(rest, fs, f <> seen)
    case _: Fail{"expected named INSERT columns"}

def inserted(cols: M.Fields, vals: L.Groups, params: M.Fields) -> M.Checked(M.Fields):
  match cols vals:
    case Nil{} Nil{}: Done{params}
    case f <> ct value <> vt:
      do M.Checked<M.Fields>:
        next : M.Fields <- B.value(value, f, params)
        inserted(ct, vt, next)
    case _ _: Fail{"INSERT needs one value for each named column"}

def strip_closing(ts: L.Tokens, acc: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case Nil{}: Fail{"expected closing ) in VALUES"}
    case ")" <> Nil{}: Done{List.reverse(&2, String, acc)}
    case h <> t: strip_closing(t, h <> acc)

def insert_rows(rows: L.Groups, +cols: M.Fields, params: M.Fields) -> M.Checked(M.Fields):
  match rows:
    case Nil{}: Done{params}
    case ("(" <> body) <> rest:
      do M.Checked<M.Fields>:
        inner : L.Tokens <- strip_closing(body, Nil{})
        next : M.Fields <- inserted(cols, L.chunks(inner, ","), params)
        insert_rows(rest, cols, next)
    case _: Fail{"expected parenthesized VALUES row"}

def insert_parts(split: L.Split, +fs: M.Fields, defaults: L.Tokens) -> M.Checked(M.Fields):
  match split:
    case L.Split{cols, "values" <> rest, True{}}:
      do M.Checked<M.Fields>:
        +fields : M.Fields <- insert_columns(L.chunks(cols, ","), fs, Nil{})
        required_present(fs, fields, defaults)
        rows : L.Groups <- L.balanced_chunks(rest, ",")
        insert_rows(rows, fields, Nil{})
    case _: Fail{"expected INSERT INTO table (columns) VALUES (values)"}

def insert_tail(ts: L.Tokens, +fs: M.Fields, defaults: L.Tokens) -> M.Checked(M.Fields):
  match ts:
    case "(" <> rest: insert_parts(L.split_at(rest, ")", Nil{}), fs, defaults)
    case [first, second]:
      do M.Checked<M.Fields>:
        M.require(String.eq(first, "default") && String.eq(second, "values"), "expected DEFAULT VALUES")
        required_present(fs, Nil{}, defaults)
        return Nil{}
    case _: Fail{"expected INSERT column list or DEFAULT VALUES"}

def write_insert_table(core: L.Tokens, tail: L.Tokens, returning: L.Tokens, found: Bool, tbl: M.Table) -> M.Checked(Plan):
  M.Table{_, +fs, defaults, _} = tbl
  do M.Checked<Plan>:
    params : M.Fields <- insert_tail(tail, fs, defaults)
    wrote(core, returning, found, fs, params)

def write_insert(core: L.Tokens, rest: L.Tokens, returning: L.Tokens, found: Bool, tables: M.Schema) -> M.Checked(Plan):
  match rest:
    case into <> table <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(into, "into"), "expected INSERT INTO")
        tbl : M.Table <- S.table(tables, table)
        write_insert_table(core, tail, returning, found, tbl)
    case _: Fail{"expected INSERT INTO table"}

def write_update(core: L.Tokens, rest: L.Tokens, returning: L.Tokens, found: Bool, tables: M.Schema) -> M.Checked(Plan):
  match rest:
    case table <> keyword <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(keyword, "set"), "expected SET after UPDATE table")
        +fs : M.Fields <- S.find_table(tables, table)
        params : M.Fields <- update_parts(L.split_at(tail, "where", Nil{}), fs)
        wrote(core, returning, found, fs, params)
    case _: Fail{"expected UPDATE table SET"}

def write_delete(core: L.Tokens, rest: L.Tokens, returning: L.Tokens, found: Bool, tables: M.Schema) -> M.Checked(Plan):
  match rest:
    case keyword <> table <> tail:
      do M.Checked<Plan>:
        M.require(String.eq(keyword, "from"), "expected DELETE FROM")
        +fs : M.Fields <- S.find_table(tables, table)
        params : M.Fields <- B.where_tail(tail, fs, Nil{})
        wrote(core, returning, found, fs, params)
    case _: Fail{"expected DELETE FROM table"}

def write_parts(+core: L.Tokens, returning: L.Tokens, found: Bool, tables: M.Schema) -> M.Checked(Plan):
  match core:
    case "insert" <> rest: write_insert(core, rest, returning, found, tables)
    case "update" <> rest: write_update(core, rest, returning, found, tables)
    case "delete" <> rest: write_delete(core, rest, returning, found, tables)
    case _: Fail{"expected SELECT, INSERT, UPDATE, or DELETE"}

def writes(split: L.Split, tables: M.Schema) -> M.Checked(Plan):
  L.Split{core, cols, found} = split
  write_parts(core, cols, found, tables)

def select_tokens(ts: L.Tokens, tables: M.Schema) -> M.Checked(Plan):
  match ts:
    case "distinct" <> rest: select_parts(L.split_at(rest, "from", Nil{}), tables, True{})
    case "all" <> rest: select_parts(L.split_at(rest, "from", Nil{}), tables, False{})
    case h <> t: select_parts(L.split_at(h <> t, "from", Nil{}), tables, False{})
    case Nil{}: Fail{"expected SELECT columns FROM table"}

def plan(ts: L.Tokens, tables: M.Schema) -> M.Checked(Plan):
  match ts:
    case "select" <> rest: select_tokens(rest, tables)
    case h <> t: writes(L.split_at(h <> t, "returning", Nil{}), tables)
    case Nil{}: Fail{"expected SELECT, INSERT, UPDATE, or DELETE"}

def no_semicolons(ts: L.Tokens, acc: L.Tokens) -> M.Checked(L.Tokens):
  match ts:
    case Nil{}: Done{acc}
    case ";" <> _: Fail{"expected exactly one SQL query"}
    case h <> t: no_semicolons(t, h <> acc)

def single_statement_rev(rev: L.Tokens) -> M.Checked(L.Tokens):
  match rev:
    case ";" <> t: no_semicolons(t, Nil{})
    case ts: no_semicolons(ts, Nil{})

def finish_final_plan(head: L.Tokens, projection: Projection, tail: L.Tokens, bounds: L.Tokens, returning: Bool, final: B.FinalParams) -> Plan:
  B.FinalParams{params, repeated} = final
  Plan{head, projection, tail, params, bounds, repeated, returning}

def finalize_plan(plan: Plan) -> M.Checked(Plan):
  Plan{head, projection, tail, uses, bounds, _, returning} = plan
  do M.Checked<Plan>:
    final : B.FinalParams <- B.finalize_plan_params(uses)
    return finish_final_plan(head, projection, tail, bounds, returning, final)

def analyze(tables: M.Schema, +name: String, sql: String) -> M.Checked(Plan):
  do M.Checked<Plan>:
    M.require(L.identifier(name), "invalid query name: " ++ name)
    tokens_rev : L.Tokens <- L.tokenize_rev(sql)
    ts : L.Tokens <- single_statement_rev(tokens_rev)
    raw : Plan <- plan(ts, tables)
    finalize_plan(raw)

def query(tables: M.Schema, +name: String, sql: String) -> M.Checked(M.Query):
  do M.Checked<M.Query>:
    compiled : Plan <- analyze(tables, name, sql)
    return checked(name, compiled)
