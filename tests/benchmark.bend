# Build once, then run the binary with optional `COUNT ITERATIONS` (or no args for full v1.0.0 suite).
import Base
import ../checker.bend as C
import ../model.bend as M
import ../generate.bend as G
import ../decode.bend as D
import ../rows.bend as RowData
import ../url.bend as Url

def unwrap(-A: Data, r: M.Checked(A)) -> IO(A):
  match r:
    case Done{x}: IO.pure(A, x)
    case Fail{why}: IO.die(A, 1, why)

def conditions(n: Nat, +index: U32) -> List<&2, String>:
  match n:
    case 0n: Nil{}
    case 1n+rest: ("id >= :p" ++ U32.show(index)) <> conditions(rest, (index + 1 : U32))

def repeat(n: Nat, +schema: M.Schema, +sql: String, total: Nat) -> IO(Nat):
  match n:
    case 0n: IO.pure(Nat, total)
    case 1n+rest:
      do IO<Nat>:
        query : M.Query <- unwrap(M.Query, C.query(schema, "bench", sql))
        size : Nat = String.length(G.emit([query], "./runtime.bend", "./decode.bend"))
        repeat(rest, schema, sql, Nat.add(total, size))

def positive(value: Maybe<&2, U32>) -> IO(U32):
  match value:
    case Some{0}: IO.die(U32, 2, "benchmark counts must be positive")
    case Some{n}: IO.pure(U32, n)
    case None{}: IO.die(U32, 2, "expected unsigned benchmark count")

def bench(+count: U32, +iterations: U32) -> IO(Unit):
  do IO<Unit>:
    schema : M.Schema = [M.Table{"items", [M.Field{"id", M.SqlInt{}, False{}}], Nil{}, [["id"]]}]
    sql : String = "SELECT id FROM items WHERE " ++ String.join(conditions(U32.to_nat(count), 1), " AND ")
    started : Nat <- IO.now()
    bytes : Nat <- repeat(U32.to_nat(iterations), schema, sql, 0n)
    ended : Nat <- IO.now()
    IO.print("parameters=" ++ U32.show(count) ++ " iterations=" ++ U32.show(iterations)
      ++ " elapsed_ms=" ++ Nat.show(Nat.sub(ended, started)) ++ " generated_characters=" ++ Nat.show(bytes))

def url_port_of(r: M.Checked(Url.PgUrl)) -> U32:
  match r:
    case Done{Url.PgUrl{_, p, _, _, _, _, _, _}}: p
    case Fail{_}: 0

def url_loop(n: Nat, +raw: String, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+rest: url_loop(rest, raw, (acc + url_port_of(Url.parse(raw)) : U32))

def decode_row_bench(row: RowData.Row) -> D.Checked(U32):
  match row:
    case [c1, c2, c3, c4, c5]:
      do Result<&2, &2, String, U32>:
        _ : D.I64 <- D.required(D.I64, D.read_int, "id", c1)
        _ : D.F64 <- D.required(D.F64, D.read_real, "score", c2)
        _ : D.Blob <- D.required(D.Blob, D.read_blob, "raw", c3)
        _ : D.Date <- D.required(D.Date, D.read_date, "d", c4)
        _ : D.Json <- D.required(D.Json, D.read_json, "meta", c5)
        return 1
    case _: Fail{"bad width"}

def decoded_count(r: D.Checked(List<&2, U32>)) -> U32:
  match r:
    case Done{xs}: U32.from_nat(List.length(&2, U32, xs))
    case Fail{_}: 0

def decode_loop(n: Nat, +rows: RowData.Rows, acc: U32) -> U32:
  match n:
    case 0n: acc
    case 1n+rest: decode_loop(rest, rows, (acc + decoded_count(D.read_rows(~U32, ~decode_row_bench, rows)) : U32))

def bench_extras() -> IO(Unit):
  do IO<Unit>:
    +url_s : String = "postgresql://alice:s%40cr%3Aet@[::1]:5433/app%20db?sslmode=verify-full&connect_timeout=15"
    t0 : Nat <- IO.now()
    u_sum : U32 = url_loop(5000n, url_s, 0)
    t1 : Nat <- IO.now()
    IO.print("url_parse iterations=5000 elapsed_ms=" ++ Nat.show(Nat.sub(t1, t0)) ++ " checksum=" ++ U32.show(u_sum))
    +sample_row : RowData.Row = [Some{"9223372036854775807"}, Some{"3.14159265"}, Some{"\\x00017f80ff"}, Some{"2026-12-05"}, Some{"{\"ok\":true,\"n\":42}"}]
    +batch : RowData.Rows = List.replicate(RowData.Row, 10n, sample_row)
    t2 : Nat <- IO.now()
    d_sum : U32 = decode_loop(50n, batch, 0)
    t3 : Nat <- IO.now()
    IO.print("decode_typed_rows rows=500 elapsed_ms=" ++ Nat.show(Nat.sub(t3, t2)) ++ " decoded=" ++ U32.show(d_sum))

def dispatch(args: List<String>) -> IO(Unit):
  match args:
    case _ <> a <> b <> Nil{}:
      do IO<Unit>:
        count : U32 <- positive(U32.read(a))
        iterations : U32 <- positive(U32.read(b))
        bench(count, iterations)
    case _:
      do IO<Unit>:
        bench(256, 20)
        bench(1024, 20)
        bench_extras()

def main() -> IO(Unit):
  do IO<Unit>:
    args : List<String> <- IO.args()
    dispatch(args)
