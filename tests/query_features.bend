import Base
import ../checker.bend as C
import ../model.bend as M
import ../binding.bend as B

def ensure(ok: Bool, label: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, label)

def unwrap(-A: Data, r: M.Checked(A)) -> IO(A):
  match r:
    case Fail{msg}: IO.die(A, 1, msg)
    case Done{x}: IO.pure(A, x)

def accept_queries(xs: List<&2, String>, +schema: M.Schema) -> IO(Unit):
  match xs:
    case Nil{}: IO.pure(Unit, Unit{})
    case source <> rest:
      do IO<Unit>:
        query : M.Query <- unwrap(M.Query, C.query(schema, "accepted", source))
        accept_queries(rest, schema)

def reject(r: M.Checked(M.Query), source: String) -> IO(Unit):
  match r:
    case Fail{_}: IO.pure(Unit, Unit{})
    case Done{_}: IO.die(Unit, 1, "unexpectedly accepted: " ++ source)

def reject_queries(xs: List<&2, String>, +schema: M.Schema) -> IO(Unit):
  match xs:
    case Nil{}: IO.pure(Unit, Unit{})
    case +source <> rest:
      do IO<Unit>:
        reject(C.query(schema, "rejected", source), source)
        reject_queries(rest, schema)

def fields_equal(a: M.Fields, b: M.Fields) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case M.Field{an, ak, az} <> at M.Field{bn, bk, bz} <> bt:
      String.eq(an, bn) && B.same_kind(ak, bk) && Bool.not(Bool.xor(az, bz)) && fields_equal(at, bt)
    case _ _: False{}

def names_equal(a: List<&2, String>, b: List<&2, String>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case an <> at bn <> bt: String.eq(an, bn) && names_equal(at, bt)
    case _ _: False{}

def bound_query(q: M.Query) -> IO(Unit):
  M.Query{_, +sqlite, pg, params, columns, bounds} = q
  do IO<Unit>:
    ensure(fields_equal(params, [M.Field{"lo", M.SqlInt{}, False{}}, M.Field{"hi", M.SqlInt{}, False{}}, M.Field{"pattern", M.SqlText{}, True{}}, M.Field{"skip", M.SqlInt{}, False{}}]), "wrong predicate or pagination parameters")
    ensure(fields_equal(columns, [M.Field{"number", M.SqlInt{}, False{}}]), "wrong bounded result fields")
    ensure(names_equal(bounds, ["hi", "skip"]), "wrong bound validation metadata")
    ensure(String.starts_with(sqlite, "select distinct "), "DISTINCT was dropped")
    ensure(String.contains(sqlite, "where not ( id between ?1 and ?2 or memo like ?3 escape '~' ) and id in ( ?1 , ?2 , + 3 )"), "SQLite predicate structure changed")
    ensure(String.ends_with(sqlite, "order by \"items\".\"id\" asc nulls last limit ?2 offset ?4"), "SQLite pagination bindings")
    ensure(String.ends_with(pg, "order by \"items\".\"id\" asc nulls last limit $2::bigint offset $4::bigint"), "PostgreSQL pagination bindings")

def inserted_query(q: M.Query) -> IO(Unit):
  M.Query{_, +sqlite, pg, params, columns, bounds} = q
  do IO<Unit>:
    ensure(fields_equal(params, [M.Field{"first", M.SqlInt{}, False{}}, M.Field{"memo", M.SqlText{}, True{}}, M.Field{"second", M.SqlInt{}, False{}}]), "wrong multi-row INSERT parameters")
    ensure(fields_equal(columns, [M.Field{"id", M.SqlInt{}, False{}}]), "wrong multi-row INSERT result fields")
    ensure(List.is_empty(&2, String, bounds), "unexpected INSERT bounds")
    ensure(String.contains(sqlite, "values ( ?1 , ?2 , true ) , ( ?3 , ?2 , false ) returning"), "SQLite multi-row bindings")
    ensure(String.contains(pg, "values ( $1::bigint , $2 , true ) , ( $3::bigint , $2 , false ) returning"), "PostgreSQL multi-row bindings")

def check_columns(q: M.Query, expected: M.Fields, label: String) -> IO(Unit):
  M.Query{_, _, _, _, columns, _} = q
  ensure(fields_equal(columns, expected), label)

def check_params(q: M.Query, expected: M.Fields, label: String) -> IO(Unit):
  M.Query{_, _, _, params, _, _} = q
  ensure(fields_equal(params, expected), label)

def main() -> IO(Unit):
  do IO<Unit>:
    +s : M.Schema = [
      M.Table{"items", [
        M.Field{"id", M.SqlInt{}, False{}},
        M.Field{"memo", M.SqlText{}, True{}},
        M.Field{"active", M.SqlBool{}, False{}},
        M.Field{"score", M.SqlReal{}, False{}},
        M.Field{"price", M.SqlDecimal{}, False{}},
        M.Field{"created_on", M.SqlDate{}, False{}},
        M.Field{"payload", M.SqlJson{}, True{}},
        M.Field{"raw", M.SqlBlob{}, True{}}
      ], ["score", "price", "created_on"], [["id"]]},
      M.Table{"notes", [
        M.Field{"item_id", M.SqlInt{}, False{}},
        M.Field{"memo", M.SqlText{}, False{}},
        M.Field{"active", M.SqlBool{}, True{}}
      ], ["item_id", "memo", "active"], [["item_id"]]},
      M.Table{"tags", [
        M.Field{"id", M.SqlInt{}, False{}},
        M.Field{"item_id", M.SqlInt{}, False{}},
        M.Field{"label", M.SqlText{}, False{}}
      ], Nil{}, [["id"], ["item_id", "label"]]}
    ]
    bounded : M.Query <- unwrap(M.Query, C.query(s, "bounded", "SELECT DISTINCT id AS number FROM items WHERE NOT (id BETWEEN :lo AND :hi OR memo LIKE :pattern ESCAPE '~') AND id IN (:lo, :hi, +3) ORDER BY number LIMIT :hi OFFSET :skip"))
    bound_query(bounded)
    inserted : M.Query <- unwrap(M.Query, C.query(s, "batch", "INSERT INTO items (id, memo, active) VALUES (:first, :memo, TRUE), (:second, :memo, FALSE) RETURNING id"))
    inserted_query(inserted)
    # LEFT JOIN promotes right-side NOT NULL columns (notes.memo) to nullable!
    lj : M.Query <- unwrap(M.Query, C.query(s, "lj",
      "SELECT i.id, n.memo AS note_memo, t.label FROM items AS i LEFT JOIN notes n ON n.item_id = i.id LEFT OUTER JOIN tags AS t ON t.item_id = i.id WHERE i.active = TRUE ORDER BY i.id"))
    check_columns(lj, [
      M.Field{"id", M.SqlInt{}, False{}},
      M.Field{"note_memo", M.SqlText{}, True{}},
      M.Field{"label", M.SqlText{}, True{}}
    ], "LEFT JOIN must promote right-side columns to nullable")
    # INNER JOIN keeps NOT NULL columns non-null!
    ij : M.Query <- unwrap(M.Query, C.query(s, "ij",
      "SELECT i.id, n.memo AS note_memo FROM items i INNER JOIN notes n ON n.item_id = i.id"))
    check_columns(ij, [
      M.Field{"id", M.SqlInt{}, False{}},
      M.Field{"note_memo", M.SqlText{}, False{}}
    ], "INNER JOIN preserves non-null columns")
    # Aggregates + GROUP BY + HAVING exact types & nullability
    +agg : M.Query <- unwrap(M.Query, C.query(s, "agg",
      "SELECT active, COUNT(*) AS total, COUNT(DISTINCT memo) AS uniq_memo, SUM(id) AS sum_id, AVG(score) AS avg_score, MIN(price) AS min_price, MAX(created_on) AS max_day FROM items GROUP BY active HAVING COUNT(*) >= :min_cnt AND AVG(score) > :min_avg ORDER BY total DESC"))
    check_columns(agg, [
      M.Field{"active", M.SqlBool{}, False{}},
      M.Field{"total", M.SqlInt{}, False{}},
      M.Field{"uniq_memo", M.SqlInt{}, False{}},
      M.Field{"sum_id", M.SqlInt{}, True{}},
      M.Field{"avg_score", M.SqlReal{}, True{}},
      M.Field{"min_price", M.SqlDecimal{}, True{}},
      M.Field{"max_day", M.SqlDate{}, True{}}
    ], "aggregate column types and nullability")
    check_params(agg, [
      M.Field{"min_cnt", M.SqlInt{}, False{}},
      M.Field{"min_avg", M.SqlReal{}, True{}}
    ], "HAVING aggregate parameter types")
    # UNION unifies nullability (items.memo nullable + notes.memo non-null -> nullable!)
    un : M.Query <- unwrap(M.Query, C.query(s, "un",
      "SELECT id, memo FROM items UNION ALL SELECT item_id, memo FROM notes ORDER BY id DESC LIMIT :n"))
    check_columns(un, [
      M.Field{"id", M.SqlInt{}, False{}},
      M.Field{"memo", M.SqlText{}, True{}}
    ], "UNION nullability unification")
    # CTE + correlated scalar subquery projection (always nullable)
    cte_q : M.Query <- unwrap(M.Query, C.query(s, "cte_q",
      "WITH active_items (aid, ascore) AS (SELECT id, score FROM items WHERE active = TRUE) SELECT a.aid, (SELECT COUNT(*) FROM tags t WHERE t.item_id = a.aid) AS tag_count FROM active_items a ORDER BY a.aid"))
    check_columns(cte_q, [
      M.Field{"aid", M.SqlInt{}, False{}},
      M.Field{"tag_count", M.SqlInt{}, True{}}
    ], "CTE + scalar subquery projection types")
    # ON CONFLICT DO UPDATE with excluded.* + RETURNING
    ups : M.Query <- unwrap(M.Query, C.query(s, "ups",
      "INSERT INTO items (id, memo, active, score) VALUES (:id, :memo, :active, :score) ON CONFLICT (id) DO UPDATE SET memo = COALESCE(excluded.memo, memo), score = items.score + excluded.score WHERE items.active = TRUE RETURNING id, memo, score"))
    check_columns(ups, [
      M.Field{"id", M.SqlInt{}, False{}},
      M.Field{"memo", M.SqlText{}, True{}},
      M.Field{"score", M.SqlReal{}, False{}}
    ], "ON CONFLICT DO UPDATE RETURNING types")
    accept_queries([
      "SELECT ALL * FROM items WHERE ((id = 1)) OR NOT NOT (memo IS NULL AND active = TRUE)",
      "SELECT * FROM items WHERE id NOT IN (1, 2, -3) AND id NOT BETWEEN -9 AND +9",
      "SELECT * FROM items WHERE memo NOT LIKE 'x%' ESCAPE '~'",
      "SELECT * FROM items WHERE memo LIKE 'x%' ESCAPE '''' AND id = id",
      "SELECT * FROM items WHERE memo LIKE memo OR memo IS NOT NULL",
      "SELECT * FROM items WHERE memo BETWEEN 'a' AND 'z' AND active IN (TRUE, FALSE)",
      "SELECT * FROM items WHERE id = id AND memo = memo AND active = active",
      "SELECT DISTINCT id, memo AS note FROM items ORDER BY id DESC, note LIMIT :count",
      "SELECT DISTINCT * FROM items ORDER BY active LIMIT 0 OFFSET :skip",
      "SELECT id FROM items WHERE id = :same LIMIT :same OFFSET :same",
      "UPDATE items SET active = :enabled WHERE (id IN (:a, :b) OR id >= :a) AND NOT memo IS NULL RETURNING id",
      "DELETE FROM items WHERE id BETWEEN :lo AND :hi OR (active = FALSE AND memo NOT LIKE :pattern)",
      "INSERT INTO notes (active) VALUES (TRUE), (FALSE), (NULL) RETURNING memo",
      "INSERT INTO notes DEFAULT VALUES RETURNING *",
      # Wave 1 new SQL features:
      "SELECT * FROM items WHERE id IN (SELECT id FROM items)",
      "SELECT * FROM items WHERE id NOT IN (SELECT item_id FROM tags WHERE label = :lbl)",
      "SELECT i.id FROM items i WHERE EXISTS (SELECT 1 FROM tags t WHERE t.item_id = i.id)",
      "SELECT i.id FROM items i WHERE NOT EXISTS (SELECT 1 FROM notes n WHERE n.item_id = i.id)",
      "SELECT id FROM items WHERE score >= (SELECT AVG(score) FROM items)",
      "SELECT i.*, t.label FROM items i INNER JOIN tags t ON t.item_id = i.id",
      "SELECT COUNT(*) AS n FROM items",
      "SELECT active, SUM(score) AS total FROM items GROUP BY active HAVING SUM(score) > 1.5",
      "SELECT id FROM items UNION SELECT item_id FROM notes ORDER BY id ASC LIMIT 5",
      "WITH a AS (SELECT id FROM items WHERE active = TRUE), b AS (SELECT t.item_id FROM tags t INNER JOIN a ON a.id = t.item_id) SELECT item_id FROM b",
      "WITH gone AS (SELECT item_id FROM notes WHERE active = FALSE) DELETE FROM items WHERE id IN (SELECT item_id FROM gone)",
      "INSERT INTO items (id, memo, active) VALUES (:id, :memo, TRUE) ON CONFLICT DO NOTHING",
      "INSERT INTO items (id, memo, active) VALUES (:id, :memo, TRUE) ON CONFLICT (id) DO NOTHING RETURNING id",
      "INSERT INTO tags (id, item_id, label) VALUES (:id, :iid, :lbl) ON CONFLICT (item_id, label) DO UPDATE SET id = excluded.id",
      "UPDATE items SET score = score + 1.5, price = '12.34', raw = X'deadbeef', payload = '{\"k\":1}' WHERE created_on >= '2026-01-01'"
    ], s)
    reject_queries([
      "SELECT * FROM items WHERE ()", "SELECT * FROM items WHERE (id = 1",
      "SELECT * FROM items WHERE id = 1)", "SELECT * FROM items WHERE id = 1 OR",
      "SELECT * FROM items WHERE AND id = 1", "SELECT * FROM items WHERE NOT",
      "SELECT * FROM items WHERE id = 1 NOT", "SELECT * FROM items WHERE (NOT)",
      "SELECT * FROM items WHERE id IN ()", "SELECT * FROM items WHERE id IN (1,)",
      "SELECT * FROM items WHERE id IN (,1)", "SELECT * FROM items WHERE id IN (1 2)",
      "SELECT * FROM items WHERE id IN ((1))", "SELECT * FROM items WHERE id IN (1, 'text')",
      "SELECT * FROM items WHERE id IN (NULL)",
      "SELECT * FROM items WHERE id BETWEEN 1 OR 2", "SELECT * FROM items WHERE id BETWEEN 1 AND",
      "SELECT * FROM items WHERE id BETWEEN :shared AND :shared OR memo = :shared",
      "SELECT * FROM items WHERE id = memo", "SELECT * FROM items WHERE id = absent",
      "SELECT * FROM items WHERE id LIKE '1'", "SELECT * FROM items WHERE memo LIKE 1",
      "SELECT * FROM items WHERE memo NOT = 'x'", "SELECT * FROM items WHERE id IS TRUE",
      "SELECT * FROM items WHERE memo LIKE '%' ESCAPE ''", "SELECT * FROM items WHERE memo LIKE '%' ESCAPE 'ab'",
      "SELECT * FROM items WHERE memo LIKE '%' ESCAPE :escape", "SELECT * FROM items WHERE memo = 'a' ESCAPE '~'",
      "SELECT * FROM items WHERE id = +TRUE", "SELECT * FROM items WHERE id = --3",
      "SELECT * FROM items WHERE id = 9223372036854775808", "SELECT * FROM items WHERE id = -9223372036854775809",
      "SELECT DISTINCT memo FROM items ORDER BY id", "SELECT DISTINCT FROM items",
      "SELECT DISTINCT ALL * FROM items", "SELECT DISTINCT ON (id) id FROM items",
      "SELECT id FROM items WHERE memo = :count LIMIT :count", "SELECT id FROM items LIMIT :",
      "SELECT id FROM items LIMIT :count + 1", "SELECT id FROM items LIMIT -1", "SELECT id FROM items LIMIT 1 OFFSET -1",
      "INSERT INTO items (id, active) VALUES (1, TRUE), (2)", "INSERT INTO items (id, active) VALUES (1, TRUE),",
      "INSERT INTO items (id, active) VALUES (1, TRUE), (2, 'true')", "INSERT INTO items (active) VALUES (TRUE), (FALSE)",
      "INSERT INTO items (id, active) VALUES ((1), TRUE)", "INSERT INTO items (id, id, active) VALUES (1, 2, TRUE)",
      "INSERT INTO items (id, active) VALUES", "INSERT INTO items DEFAULT VALUES",
      "INSERT INTO notes DEFAULT VALUES, DEFAULT VALUES",
      # Wave 1 negative tests: JOINs, aggregates, GROUP BY/HAVING, ON CONFLICT, UNION, CTEs, subqueries, new types
      "SELECT memo FROM items INNER JOIN notes ON notes.item_id = items.id",
      "SELECT i.id FROM items i RIGHT JOIN notes n ON n.item_id = i.id",
      "SELECT i.id FROM items i FULL JOIN notes n ON n.item_id = i.id",
      "SELECT i.id FROM items i CROSS JOIN notes n",
      "SELECT i.id FROM items i INNER JOIN items i ON i.id = i.id",
      "SELECT id, COUNT(*) AS n FROM items",
      "SELECT active, memo, COUNT(*) AS n FROM items GROUP BY active",
      "SELECT active FROM items GROUP BY active HAVING memo = 'x'",
      "SELECT id FROM items WHERE COUNT(*) > 1",
      "SELECT SUM(memo) AS s FROM items",
      "SELECT AVG(memo) AS a FROM items",
      "SELECT MIN(payload) AS m FROM items",
      "SELECT MAX(active) AS m FROM items",
      "SELECT COUNT(DISTINCT *) AS c FROM items",
      "SELECT COUNT(*) FROM items",
      "INSERT INTO items (id, active) VALUES (1, TRUE) ON CONFLICT (memo) DO NOTHING",
      "INSERT INTO items (id, active) VALUES (1, TRUE) ON CONFLICT (id) DO UPDATE SET active = NULL",
      "INSERT INTO items (id, active) VALUES (1, TRUE) ON CONFLICT (id) DO UPDATE SET score = excluded.memo",
      "INSERT INTO items (id, active) VALUES (1, TRUE) ON CONFLICT (id) DO UPDATE SET active = excluded.active + TRUE",
      "SELECT id, memo FROM items UNION SELECT item_id FROM notes",
      "SELECT id FROM items UNION SELECT memo FROM notes",
      "SELECT id FROM items ORDER BY id UNION SELECT item_id FROM notes",
      "WITH RECURSIVE r AS (SELECT id FROM items) SELECT id FROM r",
      "WITH a AS (SELECT id FROM items), a AS (SELECT id FROM items) SELECT id FROM a",
      "WITH a (x, y) AS (SELECT id FROM items) SELECT x FROM a",
      "SELECT * FROM items WHERE id IN (SELECT id, memo FROM items)",
      "SELECT * FROM items WHERE id IN (SELECT memo FROM notes)",
      "SELECT * FROM items WHERE id = (SELECT id, memo FROM items)",
      "SELECT * FROM items WHERE id = (SELECT memo FROM notes)",
      "SELECT id, (SELECT id, memo FROM items) AS bad FROM items",
      "SELECT * FROM items WHERE created_on = '2026-02-29'",
      "SELECT * FROM items WHERE payload = '[1,]'",
      "SELECT * FROM items WHERE raw = X'0'",
      "SELECT * FROM items WHERE created_on = memo"
    ], s)
    IO.print("query feature tests passed")
