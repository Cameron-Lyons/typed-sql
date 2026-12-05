# Generate fixtures first; run from the repository root.
# No arguments: SQLite. PORT USER DATABASE: PostgreSQL session-local tables.
import Base
import bend-kit-int@0.2.0.0/int.bend as Int
import ../decode.bend as D
import ../rows.bend as RowData
import ../files.bend as F
import ../migrations.bend as Mig
import ../runtime.bend as R
import ../scripts.bend as S
import ./fixtures/generated.bend as Q

def integer(n: U32) -> D.I64:
  Int.I64.from_u32(n)

# Read integer test inputs at runtime: Bend 2.0.40's native compiler cannot
# specialize several 64-bit Word constants in the same call (arity > 247).
def numbers(args: List<&2, String>) -> D.Checked(List<&2, D.I64>):
  match args:
    case Nil{}: Done{Nil{}}
    case text <> rest:
      do Result<&2, &2, String, List<&2, D.I64>>:
        value : D.I64 <- D.read_int(text)
        tail : List<&2, D.I64> <- numbers(rest)
        return value <> tail

def number(values: List<&2, D.I64>, index: Nat) -> D.I64:
  match values index:
    case value <> _ 0n: value
    case _ <> rest 1n+tail: number(rest, tail)
    case Nil{} _: integer(0)

def equal_int(value: D.I64, expected: U32) -> Bool:
  String.eq(D.write_int(value), U32.show(expected))

def ensure(ok: Bool, message: String) -> R.Action(Unit):
  R.Action.checked(Unit, Bool.pick(D.Checked(Unit), ok, Done{Unit{}}, Fail{message}))

def category(rows: List<&2, Q.Row_add_category>) -> Bool:
  match rows:
    case [Q.Row_add_category{id, label}]: equal_int(id, 1) && String.eq(label, "general")
    case _: False{}

def batch_row(row: Q.Row_add_batch, expected_id: U32, expected_title: String) -> Bool:
  match row:
    case Q.Row_add_batch{id, small, category, title, None{}, True{}, stock}:
      equal_int(id, expected_id) && equal_int(small, 7) && equal_int(category, 1) &&
        String.eq(title, expected_title) && equal_int(stock, 0)
    case _: False{}

def batch_has(rows: List<&2, Q.Row_add_batch>, +id: U32, +title: String) -> Bool:
  match rows:
    case Nil{}: False{}
    case row <> rest: batch_row(row, id, title) || batch_has(rest, id, title)

def batch(+rows: List<&2, Q.Row_add_batch>) -> Bool:
  Nat.is_eq(List.length(&2, Q.Row_add_batch, rows), 3n) &&
    batch_has(rows, 10, "Alpha10") && batch_has(rows, 2, "Alpha2") && batch_has(rows, 2147483648, "AlphaWide")

def defaults(rows: List<&2, Q.Row_add_default>) -> Bool:
  match rows:
    case [Q.Row_add_default{id, small, category, title, None{}, True{}, stock}]:
      equal_int(id, 3) && equal_int(small, 8) && equal_int(category, 1) &&
        String.eq(title, "untitled") && equal_int(stock, 0)
    case _: False{}

def distinct(rows: List<&2, Q.Row_distinct_stock>) -> Bool:
  match rows:
    case [Q.Row_distinct_stock{a, True{}}, Q.Row_distinct_stock{b, True{}}, Q.Row_distinct_stock{c, True{}}]:
      equal_int(a, 10) && equal_int(b, 2) && equal_int(c, 0)
    case _: False{}

def page(rows: List<&2, Q.Row_page_items>) -> Bool:
  match rows:
    case [Q.Row_page_items{a, title_a, None{}, True{}}, Q.Row_page_items{b, title_b, None{}, True{}}]:
      equal_int(a, 3) && String.eq(title_a, "untitled") && equal_int(b, 10) && String.eq(title_b, "Alpha10")
    case _: False{}

def matching(rows: List<&2, Q.Row_matching_items>) -> Bool:
  match rows:
    case [Q.Row_matching_items{a, title_a}, Q.Row_matching_items{b, title_b}]:
      equal_int(a, 10) && String.eq(title_a, "Alpha10") && equal_int(b, 2) && String.eq(title_b, "Alpha2")
    case _: False{}

def mixed(rows: List<&2, Q.Row_mixed_width>) -> Bool:
  match rows:
    case [Q.Row_mixed_width{id, small}]: equal_int(id, 2147483648) && equal_int(small, 7)
    case _: False{}

def updated(rows: List<&2, Q.Row_update_note>) -> Bool:
  match rows:
    case [Q.Row_update_note{id, Some{note}}]: equal_int(id, 2) && String.is_empty(note)
    case _: False{}

def found_empty(rows: List<&2, Q.Row_find_note>) -> Bool:
  match rows:
    case [Q.Row_find_note{id, Some{note}}]: equal_int(id, 2) && String.is_empty(note)
    case _: False{}

def removed(rows: List<&2, Q.Row_remove_outside>) -> Bool:
  match rows:
    case [Q.Row_remove_outside{id}]: equal_int(id, 2147483648)
    case _: False{}

def notes_first_ok(rows: List<&2, Q.Row_notes_nulls_first>) -> Bool:
  match rows:
    case [Q.Row_notes_nulls_first{a, None{}},
          Q.Row_notes_nulls_first{b, Some{empty}},
          Q.Row_notes_nulls_first{c, Some{alpha}},
          Q.Row_notes_nulls_first{d, Some{zeta}}]:
      equal_int(a, 3) && equal_int(b, 2) && String.is_empty(empty) &&
        equal_int(c, 10) && String.eq(alpha, "alpha") &&
        equal_int(d, 2147483648) && String.eq(zeta, "zeta")
    case _: False{}

def notes_last_ok(rows: List<&2, Q.Row_notes_nulls_last>) -> Bool:
  match rows:
    case [Q.Row_notes_nulls_last{a, Some{zeta}},
          Q.Row_notes_nulls_last{b, Some{alpha}},
          Q.Row_notes_nulls_last{c, Some{empty}},
          Q.Row_notes_nulls_last{d, None{}}]:
      equal_int(a, 2147483648) && String.eq(zeta, "zeta") &&
        equal_int(b, 10) && String.eq(alpha, "alpha") &&
        equal_int(c, 2) && String.is_empty(empty) &&
        equal_int(d, 3)
    case _: False{}

def escaped_exact_ok(rows: List<&2, Q.Row_find_escaped_note>) -> Bool:
  match rows:
    case [Q.Row_find_escaped_note{id, Some{note}}]:
      equal_int(id, 10) && String.eq(note, "item_100%~end")
    case _: False{}

def escaped_wild_ok(rows: List<&2, Q.Row_find_escaped_note>) -> Bool:
  match rows:
    case [Q.Row_find_escaped_note{a, Some{na}}, Q.Row_find_escaped_note{b, Some{nb}}]:
      equal_int(a, 10) && String.eq(na, "item_100%~end") &&
        equal_int(b, 2147483648) && String.eq(nb, "itemX100YY~end")
    case _: False{}

# A rejected dynamic bound is checked before SQL and leaves a usable session.
def pagination_error(expected: Bool, db: R.Db, message: String) -> R.Outcome<Unit>:
  match expected:
    case True{}: R.Good{db, Unit{}}
    case False{}: R.Bad{db, "wrong pagination failure: " ++ message}

def rejected_page(result: R.Outcome<List<&2, Q.Row_page_items>>) -> R.Outcome<Unit>:
  match result:
    case R.Bad{db, +message}: pagination_error(String.contains(message, "nonnegative"), db, message)
    case R.Good{db, _}: R.Bad{db, "accepted a negative pagination parameter"}
    case R.Disconnected{why}: R.Disconnected{why}

# Stage calls with several I64 arguments outside Action lambdas. This keeps
# Bend's native closure specialization from expanding their Word(64n) inputs.
def page_bound(values: List<&2, D.I64>, count: D.I64, offset: D.I64, db: R.Db) -> IO(R.Outcome<List<&2, Q.Row_page_items>>):
  match values:
    case [zero, _, _, _, _, _, _, excluded, _, maximum, _]:
      Q.q_page_items(db, zero, maximum, "Alpha%", excluded, count, offset)
    case _: IO.pure(R.Outcome<List<&2, Q.Row_page_items>>, R.Bad{db, "invalid numeric fixtures"})

def negative_page(values: List<&2, D.I64>, count: D.I64, offset: D.I64, db: R.Db) -> IO(R.Outcome<Unit>):
  do IO<R.Outcome<Unit>>:
    result : R.Outcome<List<&2, Q.Row_page_items>> <- page_bound(values, count, offset, db)
    return rejected_page(result)

def add_batch(values: List<&2, D.I64>, db: R.Db) -> IO(R.Outcome<List<&2, Q.Row_add_batch>>):
  match values:
    case [_, _, second, _, small, _, first, _, third, _, _]:
      Q.q_add_batch(db, first, small, "Alpha10", None{}, second, "Alpha2", third, "AlphaWide")
    case _: IO.pure(R.Outcome<List<&2, Q.Row_add_batch>>, R.Bad{db, "invalid numeric fixtures"})

def seed(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    categories : List<&2, Q.Row_add_category> <- Q.q_add_category
    ensure(category(categories), "DEFAULT VALUES and category decoding")
    items : List<&2, Q.Row_add_batch> <- add_batch(values)
    ensure(batch(items), "multi-row insert, default values, NULL and repeated bindings")
    added : List<&2, Q.Row_add_default> <- db => Q.q_add_default(db, number(values, 3n), number(values, 5n))
    ensure(defaults(added), "omitted defaulted columns")
    _ : List<&2, Q.Row_update_stock> <- db => Q.q_update_stock(db, number(values, 2n), number(values, 6n))
    _ : List<&2, Q.Row_update_stock> <- db => Q.q_update_stock(db, number(values, 6n), number(values, 2n))
    _ : List<&2, Q.Row_update_stock> <- db => Q.q_update_stock(db, number(values, 2n), number(values, 8n))
    return Unit{}

def ordering(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    stocks : List<&2, Q.Row_distinct_stock> <- Q.q_distinct_stock
    ensure(distinct(stocks), "DISTINCT must remove duplicates and preserve numeric ordering")
    paged : List<&2, Q.Row_page_items> <- db => page_bound(values, number(values, 2n), number(values, 1n), db)
    ensure(page(paged), "boolean precedence, BETWEEN, LIKE, numeric ORDER BY, LIMIT/OFFSET")
    negative_page(values, number(values, 10n), number(values, 0n))
    negative_page(values, number(values, 1n), number(values, 10n))
    zero : List<&2, Q.Row_page_items> <- db => page_bound(values, number(values, 0n), number(values, 0n), db)
    ensure(List.is_empty(&2, Q.Row_page_items, zero), "LIMIT zero")

def filtering(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    selected : List<&2, Q.Row_matching_items> <- db => Q.q_matching_items(db, number(values, 2n), number(values, 6n), "Alpha%")
    ensure(matching(selected), "NOT with parenthesized IN and LIKE predicates")
    wide : List<&2, Q.Row_mixed_width> <- db => Q.q_mixed_width(db, number(values, 8n))
    ensure(mixed(wide), "one binding shared by INTEGER and BIGINT predicates")

def nulls_and_escape(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    _ : List<&2, Q.Row_update_note> <- db => Q.q_update_note(db, Some{"alpha"}, number(values, 6n))
    _ : List<&2, Q.Row_update_note> <- db => Q.q_update_note(db, Some{"zeta"}, number(values, 8n))
    first : List<&2, Q.Row_notes_nulls_first> <- Q.q_notes_nulls_first
    ensure(notes_first_ok(first), "ORDER BY ASC NULLS FIRST with NULL and non-NULL rows")
    last : List<&2, Q.Row_notes_nulls_last> <- Q.q_notes_nulls_last
    ensure(notes_last_ok(last), "ORDER BY DESC NULLS LAST with NULL and non-NULL rows")
    _ : List<&2, Q.Row_update_note> <- db => Q.q_update_note(db, Some{"item_100%~end"}, number(values, 6n))
    _ : List<&2, Q.Row_update_note> <- db => Q.q_update_note(db, Some{"itemX100YY~end"}, number(values, 8n))
    exact : List<&2, Q.Row_find_escaped_note> <- db => Q.q_find_escaped_note(db, Some{"item~_100~%~~end"})
    ensure(escaped_exact_ok(exact), "LIKE ESCAPE must match literal _, %, and ~ only")
    prefix : List<&2, Q.Row_find_escaped_note> <- db => Q.q_find_escaped_note(db, Some{"item~_100~%~~%"})
    ensure(escaped_exact_ok(prefix), "LIKE ESCAPE with escaped wildcards and trailing wildcard")
    wild : List<&2, Q.Row_find_escaped_note> <- db => Q.q_find_escaped_note(db, Some{"item_100%~~end"})
    ensure(escaped_wild_ok(wild), "LIKE ESCAPE must preserve unescaped _ and % wildcards")

def mutations(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    changed : List<&2, Q.Row_update_note> <- db => Q.q_update_note(db, Some{""}, number(values, 2n))
    ensure(updated(changed), "UPDATE RETURNING and repeated parameter")
    empty : List<&2, Q.Row_find_note> <- db => Q.q_find_note(db, Some{""})
    ensure(found_empty(empty), "empty string differs from SQL NULL")
    nulls : List<&2, Q.Row_find_note> <- db => Q.q_find_note(db, None{})
    ensure(List.is_empty(&2, Q.Row_find_note, nulls), "nullable parameter preserves SQL NULL comparison semantics")
    nulls_and_escape(values)
    gone : List<&2, Q.Row_remove_outside> <- db => Q.q_remove_outside(db, number(values, 0n), number(values, 7n))
    ensure(removed(gone), "DELETE NOT BETWEEN RETURNING")

def unwrap_real(r: D.Checked(D.F64)) -> D.F64:
  match r:
    case Done{x}: x
    case Fail{_}: D.real_from_u32(0)

def real_str_eq(v: D.F64, want: String) -> Bool:
  String.eq(D.write_real(v), want)

def blob_hex_eq(v: D.Blob, want: String) -> Bool:
  String.eq(D.write_blob(v), want)

def metric_row_1_ok(rows: List<&2, Q.Row_upsert_metric>) -> Bool:
  match rows:
    case [Q.Row_upsert_metric{id, Some{iid}, score, Some{payload}, RowData.Date{d}, RowData.Timestamp{ts}, Some{RowData.Timestamptz{+tz}}, RowData.Decimal{+amt}, RowData.Json{meta}}]:
      equal_int(id, 1) && equal_int(iid, 2) && real_str_eq(score, "1.5") &&
        blob_hex_eq(payload, "\\x0001ff") && String.eq(d, "2026-05-10") &&
        String.eq(ts, "2026-05-10 14:30:05") &&
        (String.contains(tz, "2026-05-10") || String.contains(tz, "2026-05-11")) &&
        (String.eq(amt, "12.34") || String.eq(amt, "12.3400")) && String.eq(meta, "{\"v\":1}")
    case _: False{}

def metric_row_1_updated_ok(rows: List<&2, Q.Row_upsert_metric>) -> Bool:
  match rows:
    case [Q.Row_upsert_metric{id, Some{iid}, score, Some{payload}, RowData.Date{d}, _, _, RowData.Decimal{+amt}, RowData.Json{meta}}]:
      equal_int(id, 1) && equal_int(iid, 2) && real_str_eq(score, "3.5") &&
        blob_hex_eq(payload, "\\x0001ff") && String.eq(d, "2026-05-10") &&
        (String.eq(amt, "99.5") || String.eq(amt, "99.5000")) && String.eq(meta, "{\"v\":2}")
    case _: False{}

def metric_row_2_ok(rows: List<&2, Q.Row_upsert_metric>) -> Bool:
  match rows:
    case [Q.Row_upsert_metric{id, Some{iid}, score, Some{payload}, RowData.Date{d}, _, None{}, RowData.Decimal{+amt}, RowData.Json{meta}}]:
      equal_int(id, 2) && equal_int(iid, 10) && real_str_eq(score, "0.5") &&
        blob_hex_eq(payload, "\\x") && String.eq(d, "2026-05-11") &&
        (String.eq(amt, "1.25") || String.eq(amt, "1.2500")) && String.eq(meta, "[]")
    case _: False{}

def join_r1(r: Q.Row_join_items_metrics) -> Bool:
  match r:
    case Q.Row_join_items_metrics{id1, t1, c1, Some{s1}, Some{RowData.Date{d1}}, Some{RowData.Json{m1}}}:
      equal_int(id1, 2) && String.eq(t1, "Alpha2") && String.eq(c1, "general") &&
        real_str_eq(s1, "3.5") && String.eq(d1, "2026-05-10") && String.eq(m1, "{\"v\":2}")
    case _: False{}

def join_r2(r: Q.Row_join_items_metrics) -> Bool:
  match r:
    case Q.Row_join_items_metrics{id2, t2, c2, None{}, None{}, None{}}:
      equal_int(id2, 3) && String.eq(t2, "untitled") && String.eq(c2, "general")
    case _: False{}

def join_r3(r: Q.Row_join_items_metrics) -> Bool:
  match r:
    case Q.Row_join_items_metrics{id3, t3, c3, Some{s3}, Some{RowData.Date{d3}}, Some{RowData.Json{m3}}}:
      equal_int(id3, 10) && String.eq(t3, "Alpha10") && String.eq(c3, "general") &&
        real_str_eq(s3, "0.5") && String.eq(d3, "2026-05-11") && String.eq(m3, "[]")
    case _: False{}

def join_r4(r: Q.Row_join_items_metrics) -> Bool:
  match r:
    case Q.Row_join_items_metrics{id4, t4, c4, None{}, None{}, None{}}:
      equal_int(id4, 2147483648) && String.eq(t4, "AlphaWide") && String.eq(c4, "general")
    case _: False{}

def join_ok(rows: List<&2, Q.Row_join_items_metrics>) -> Bool:
  match rows:
    case [r1, r2, r3, r4]: join_r1(r1) && join_r2(r2) && join_r3(r3) && join_r4(r4)
    case _: False{}

def opt_int_eq(m: Maybe<&2, D.I64>, expected: U32) -> Bool:
  match m:
    case Some{v}: equal_int(v, expected)
    case None{}: False{}

def opt_real_eq(m: Maybe<&2, D.F64>, want: String) -> Bool:
  match m:
    case Some{v}: real_str_eq(v, want)
    case None{}: False{}

def group_counts_ok(cat: D.I64, cnt: D.I64, dcnt: D.I64) -> Bool:
  equal_int(cat, 1) && equal_int(cnt, 4) && equal_int(dcnt, 3)

def group_bounds_ok(tot: Maybe<&2, D.I64>, avg: Maybe<&2, D.F64>, lo: Maybe<&2, D.I64>, hi: Maybe<&2, D.I64>) -> Bool:
  opt_int_eq(tot, 14) && opt_real_eq(avg, "3.5") && opt_int_eq(lo, 0) && opt_int_eq(hi, 10)

def group_row_ok(r: Q.Row_group_item_stats) -> Bool:
  match r:
    case Q.Row_group_item_stats{cat, cnt, dcnt, tot, avg, lo, hi}:
      group_counts_ok(cat, cnt, dcnt) && group_bounds_ok(tot, avg, lo, hi)

def group_ok(rows: List<&2, Q.Row_group_item_stats>) -> Bool:
  match rows:
    case [r]: group_row_ok(r)
    case _: False{}

def union_ok(rows: List<&2, Q.Row_union_labels>) -> Bool:
  match rows:
    case [
      Q.Row_union_labels{a, na},
      Q.Row_union_labels{b, nb},
      Q.Row_union_labels{c, nc}
    ]:
      equal_int(a, 2147483648) && String.eq(na, "AlphaWide") &&
        equal_int(b, 10) && String.eq(nb, "Alpha10") &&
        equal_int(c, 3) && String.eq(nc, "untitled")
    case _: False{}

def cte_ok(rows: List<&2, Q.Row_cte_top_metrics>) -> Bool:
  match rows:
    case [Q.Row_cte_top_metrics{mid, title, score}]:
      equal_int(mid, 1) && String.eq(title, "Alpha2") && real_str_eq(score, "3.5")
    case _: False{}

def subq_in_ok(rows: List<&2, Q.Row_subquery_items>) -> Bool:
  match rows:
    case [
      Q.Row_subquery_items{a, ta, Some{ca}},
      Q.Row_subquery_items{b, tb, Some{cb}}
    ]:
      equal_int(a, 2) && String.eq(ta, "Alpha2") && equal_int(ca, 1) &&
        equal_int(b, 10) && String.eq(tb, "Alpha10") && equal_int(cb, 1)
    case _: False{}

def subq_not_in_ok(rows: List<&2, Q.Row_subquery_without_metrics>) -> Bool:
  match rows:
    case [
      Q.Row_subquery_without_metrics{a, ta},
      Q.Row_subquery_without_metrics{b, tb}
    ]:
      equal_int(a, 3) && String.eq(ta, "untitled") &&
        equal_int(b, 2147483648) && String.eq(tb, "AlphaWide")
    case _: False{}

def call_upsert_1(+values: List<&2, D.I64>, db: R.Db) -> IO(R.Outcome<List<&2, Q.Row_upsert_metric>>):
  Q.q_upsert_metric(db, number(values, 1n), Some{number(values, 2n)},
    unwrap_real(D.read_real("1.5")), Some{RowData.Blob{[0, 1, 255]}},
    RowData.Date{"2026-05-10"}, RowData.Timestamp{"2026-05-10 14:30:05"},
    Some{RowData.Timestamptz{"2026-05-10T14:30:05Z"}},
    RowData.Decimal{"12.34"}, RowData.Json{"{\"v\":1}"})

def call_upsert_1_again(+values: List<&2, D.I64>, db: R.Db) -> IO(R.Outcome<List<&2, Q.Row_upsert_metric>>):
  Q.q_upsert_metric(db, number(values, 1n), Some{number(values, 2n)},
    unwrap_real(D.read_real("2.0")), None{},
    RowData.Date{"2026-05-10"}, RowData.Timestamp{"2026-05-10 14:30:05"},
    None{}, RowData.Decimal{"99.5"}, RowData.Json{"{\"v\":2}"})

def call_upsert_2(+values: List<&2, D.I64>, db: R.Db) -> IO(R.Outcome<List<&2, Q.Row_upsert_metric>>):
  Q.q_upsert_metric(db, number(values, 2n), Some{number(values, 6n)},
    unwrap_real(D.read_real("0.5")), Some{RowData.Blob{Nil{}}},
    RowData.Date{"2026-05-11"}, RowData.Timestamp{"2026-05-11 08:00:00"},
    None{}, RowData.Decimal{"1.25"}, RowData.Json{"[]"})

def wave1_writes(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    ignored : List<&2, Q.Row_insert_category_ignore> <- db => Q.q_insert_category_ignore(db, number(values, 1n), "duplicate")
    ensure(List.is_empty(&2, Q.Row_insert_category_ignore, ignored), "ON CONFLICT DO NOTHING must skip existing row")
    m1 : List<&2, Q.Row_upsert_metric> <- db => call_upsert_1(values, db)
    ensure(metric_row_1_ok(m1), "all new column types INSERT RETURNING")
    m1u : List<&2, Q.Row_upsert_metric> <- db => call_upsert_1_again(values, db)
    ensure(metric_row_1_updated_ok(m1u), "ON CONFLICT DO UPDATE with excluded.*, COALESCE, and arithmetic")
    m2 : List<&2, Q.Row_upsert_metric> <- db => call_upsert_2(values, db)
    ensure(metric_row_2_ok(m2), "empty BLOB and NULL TIMESTAMPTZ roundtrip")

def wave1_reads_a(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    joined : List<&2, Q.Row_join_items_metrics> <- Q.q_join_items_metrics
    ensure(join_ok(joined), "chained INNER + LEFT JOIN with automatic NULL promotion")
    grouped : List<&2, Q.Row_group_item_stats> <- db => Q.q_group_item_stats(db, number(values, 3n))
    ensure(group_ok(grouped), "GROUP BY, HAVING, COUNT/COUNT DISTINCT/SUM/AVG/MIN/MAX")
    grouped_none : List<&2, Q.Row_group_item_stats> <- db => Q.q_group_item_stats(db, number(values, 4n))
    ensure(List.is_empty(&2, Q.Row_group_item_stats, grouped_none), "HAVING must filter out non-matching groups")

def wave1_reads_b(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    unioned : List<&2, Q.Row_union_labels> <- db => Q.q_union_labels(db, number(values, 3n))
    ensure(union_ok(unioned), "UNION ALL with outer numeric ORDER BY and LIMIT")
    ctes : List<&2, Q.Row_cte_top_metrics> <- db => Q.q_cte_top_metrics(db, unwrap_real(D.read_real("1.0")))
    ensure(cte_ok(ctes), "WITH CTE with column aliases and INNER JOIN")
    subq_in : List<&2, Q.Row_subquery_items> <- Q.q_subquery_items
    ensure(subq_in_ok(subq_in), "IN, correlated EXISTS, and correlated scalar subquery projection")
    subq_out : List<&2, Q.Row_subquery_without_metrics> <- Q.q_subquery_without_metrics
    ensure(subq_not_in_ok(subq_out), "NOT IN, correlated NOT EXISTS, and scalar subquery in WHERE")

def wave1_features(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    wave1_writes(values)
    wave1_reads_a(values)
    wave1_reads_b(values)

def is_failed_unit(r: Result<&2, &2, String, Unit>) -> Bool:
  match r:
    case Fail{_}: True{}
    case Done{_}: False{}

def single_count_eq(rows: R.Rows, expected: String) -> Bool:
  match rows:
    case [[Some{c}]]: String.eq(c, expected)
    case _: False{}

def wave2_checks(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    # Repeated calls to generated typed queries exercise Postgres prepared-statement reuse.
    joined2 : List<&2, Q.Row_join_items_metrics> <- Q.q_join_items_metrics
    ensure(join_ok(joined2), "repeated generated query call must return identical joined rows")
    grouped2 : List<&2, Q.Row_group_item_stats> <- db => Q.q_group_item_stats(db, number(values, 3n))
    ensure(group_ok(grouped2), "repeated parameterized generated query call must return identical aggregates")
    # Savepoint inner rollback must leave outer transaction intact on both SQLite and Postgres.
    sp_res : Result<&2, &2, String, Unit> <- R.try_savepoint(Unit, "sp_integration", do R.Action<Unit>:
      R.command("INSERT INTO integration_categories (id, label) VALUES (999, 'rolled_back')")
      R.Action.fail(Unit, "abort inner savepoint"))
    ensure(is_failed_unit(sp_res), "expected savepoint to roll back inner failure")
    cats_check : R.Rows <- R.query(
      "SELECT CAST(COUNT(*) AS TEXT) FROM integration_categories WHERE id = 999",
      "SELECT CAST(COUNT(*) AS TEXT) FROM integration_categories WHERE id = 999",
      Nil{}, 1)
    ensure(single_count_eq(cats_check, "0"), "savepoint rollback must undo inner insert")

def queries(+values: List<&2, D.I64>) -> R.Action(Unit):
  do R.Action<Unit>:
    seed(values)
    ordering(values)
    filtering(values)
    wave1_features(values)
    wave2_checks(values)
    mutations(values)

def finished(result: R.Outcome<Unit>) -> IO(Unit):
  match result:
    case R.Good{db, _}:
      do IO<Unit>:
        R.close(db)
        IO.print("generated integration tests passed")
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def migrated(result: R.Outcome<U32>, values: List<&2, D.I64>) -> IO(Unit):
  match result:
    case R.Good{db, _}:
      do IO<Unit>:
        result : R.Outcome<Unit> <- R.transaction(Unit, queries(values), db)
        finished(result)
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def exercise(db: R.Db) -> IO(Unit):
  do IO<Unit>:
    raw : String <- F.read("tests/fixtures/numbers.txt")
    +values : List<&2, D.I64> <- F.checked(List<&2, D.I64>, "numeric fixtures", numbers(String.split(String.trim(raw), Chr{10})))
    F.checked(Unit, "numeric fixtures", S.require(Nat.is_eq(List.length(&2, D.I64, values), 11n), "expected eleven numeric fixtures"))
    source : String <- F.read("tests/fixtures/schema.sql")
    migration : S.Migration <- F.checked(S.Migration, "fixture schema", S.parse("001_fixture.sql", source))
    result : R.Outcome<U32> <- Mig.apply([migration], db)
    migrated(result, values)

def scoped(result: R.Outcome<R.Rows>) -> IO(Unit):
  match result:
    case R.Good{db, _}: exercise(db)
    case R.Bad{db, why}:
      do IO<Unit>:
        R.close(db)
        IO.die(Unit, 1, why)
    case R.Disconnected{why}: IO.die(Unit, 1, why)

def scope(db: R.Db) -> IO(Unit):
  match db:
    case R.SQLite{id, sp}: exercise(R.SQLite{id, sp})
    case R.Postgres{conn, cache, sp}:
      do IO<Unit>:
        result : R.Outcome<R.Rows> <- R.run(R.Postgres{conn, cache, sp}, "", "SET search_path TO pg_temp", Nil{}, 0)
        scoped(result)

def connected(result: Result<&1, &1, String, R.Db>) -> IO(Unit):
  match result:
    case Done{db}: scope(db)
    case Fail{why}: IO.die(Unit, 1, why)

def env_value(r: Result<&1, &1, U32 & String, String>, fallback: String) -> String:
  match r:
    case Done{s}: s
    case Fail{_}: fallback

def env(key: String, fallback: String) -> IO(String):
  do IO<String>:
    r : Result<&1, &1, U32 & String, String> <- IO.get_env(key)
    return env_value(r, fallback)

def pg_tls_mode(mode: String) -> IO(Bool):
  match mode:
    case "verify-full": IO.pure(Bool, True{})
    case "disable": IO.pure(Bool, False{})
    case _: IO.die(Bool, 1, "PGSSLMODE: expected verify-full or disable")

def run(args: List<String>) -> IO(Unit):
  match args:
    case [_]:
      do IO<Unit>:
        result : Result<&1, &1, String, R.Db> <- R.open_sqlite(":memory:")
        connected(result)
    case [_, port, user, database]:
      do IO<Unit>:
        host : String <- env("PGHOST", "127.0.0.1")
        password : String <- env("PGPASSWORD", "")
        mode : String <- env("PGSSLMODE", "disable")
        tls : Bool <- pg_tls_mode(mode)
        result : Result<&1, &1, String, R.Db> <- R.open_postgres_config(R.PgConfig{host,
          Maybe.default(&2, U32, U32.read(port), 5432), tls, user, password, database, 10000})
        connected(result)
    case _: IO.die(Unit, 1, "usage: integration [LOCAL_PG_PORT USER DATABASE]")

def main() -> IO(Unit):
  do IO<Unit>:
    args : List<String> <- IO.args()
    run(args)
