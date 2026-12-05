import Base
import ../decode.bend as D
import ../rows.bend as R

def check(ok: Bool, name: String) -> IO(Unit):
  match ok:
    case True{}: IO.pure(Unit, Unit{})
    case False{}: IO.die(Unit, 1, name)

def integer_is(result: D.Checked(D.I64), want: String) -> Bool:
  match result:
    case Done{x}: String.eq(D.write_int(x), want)
    case Fail{_}: False{}

def roundtrip(+text: String) -> Bool:
  integer_is(D.read_int(text), text)

def nonnegative(result: D.Checked(D.I64)) -> Bool:
  match result:
    case Done{value}: D.nonnegative(value)
    case Fail{_}: False{}

def rejected(-A: Data, result: D.Checked(A)) -> Bool:
  match result:
    case Done{_}: False{}
    case Fail{_}: True{}

def accepted(-A: Data, result: D.Checked(A)) -> Bool:
  match result:
    case Done{_}: True{}
    case Fail{_}: False{}

def bool_is(result: D.Checked(Bool), want: Bool) -> Bool:
  match result want:
    case Done{True{}} True{}: True{}
    case Done{False{}} False{}: True{}
    case _ _: False{}

def null_result(result: D.Checked(Maybe<&2, Bool>)) -> Bool:
  match result:
    case Done{None{}}: True{}
    case _: False{}

def real_roundtrip_res(r: D.Checked(D.F64), expected: String) -> Bool:
  match r:
    case Done{x}: String.eq(D.write_real(x), expected)
    case Fail{_}: False{}

def real_roundtrip(text: String, expected: String) -> Bool:
  real_roundtrip_res(D.read_real(text), expected)

def checked_str_eq(a: D.Checked(String), b: Maybe<&2, String>) -> Bool:
  match a b:
    case Fail{_} None{}: True{}
    case Done{x} Some{y}: String.eq(x, y)
    case _ _: False{}

def real_sqlite_res(r: D.Checked(D.F64), want: Maybe<&2, String>) -> Bool:
  match r:
    case Done{x}: checked_str_eq(D.real_sqlite_text(x), want)
    case Fail{_}: False{}

def real_sqlite_is(text: String, want: Maybe<&2, String>) -> Bool:
  real_sqlite_res(D.read_real(text), want)

def real_pg_res(r: D.Checked(D.F64), want: String) -> Bool:
  match r:
    case Done{x}: String.eq(D.real_pg_text(x), want)
    case Fail{_}: False{}

def real_pg_is(text: String, want: String) -> Bool:
  real_pg_res(D.read_real(text), want)

def bytes_eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}: True{}
    case x <> xs y <> ys: U32.is_eq(x, y) && bytes_eq(xs, ys)
    case _ _: False{}

def blob_res(r: D.Checked(D.Blob), want_bytes: List<&2, U32>, want_hex: String) -> Bool:
  match r:
    case Done{R.Blob{+bs}}: bytes_eq(bs, want_bytes) && String.eq(D.write_blob(R.Blob{bs}), want_hex)
    case Fail{_}: False{}

def blob_roundtrip(hex: String, want_bytes: List<&2, U32>, want_hex: String) -> Bool:
  blob_res(D.read_blob(hex), want_bytes, want_hex)

def date_res(r: D.Checked(D.Date), want: String) -> Bool:
  match r:
    case Done{R.Date{iso}}: String.eq(iso, want)
    case Fail{_}: False{}

def date_is(text: String, want: String) -> Bool:
  date_res(D.read_date(text), want)

def ts_res(r: D.Checked(D.Timestamp), want: String) -> Bool:
  match r:
    case Done{R.Timestamp{iso}}: String.eq(iso, want)
    case Fail{_}: False{}

def ts_is(text: String, want: String) -> Bool:
  ts_res(D.read_timestamp(text), want)

def tstz_res(r: D.Checked(D.Timestamptz), want: String) -> Bool:
  match r:
    case Done{R.Timestamptz{iso}}: String.eq(iso, want)
    case Fail{_}: False{}

def tstz_is(text: String, want: String) -> Bool:
  tstz_res(D.read_timestamptz(text), want)

def dec_res(r: D.Checked(D.Decimal), want: String) -> Bool:
  match r:
    case Done{R.Decimal{s}}: String.eq(s, want)
    case Fail{_}: False{}

def dec_is(text: String, want: String) -> Bool:
  dec_res(D.read_decimal(text), want)

def json_res(r: D.Checked(D.Json), want: String) -> Bool:
  match r:
    case Done{R.Json{s}}: String.eq(s, want)
    case Fail{_}: False{}

def json_is(text: String, want: String) -> Bool:
  json_res(D.read_json(text), want)

def is_bad_param(p: R.Param) -> Bool:
  match p:
    case R.BadParam{_}: True{}
    case _: False{}

def is_text_param(p: R.Param, want: String) -> Bool:
  match p:
    case R.TextParam{s}: String.eq(s, want)
    case _: False{}

def is_null_param(p: R.Param) -> Bool:
  match p:
    case R.NullParam{}: True{}
    case _: False{}

def string_row(row: R.Row) -> D.Checked(String):
  match row:
    case [Some{text}]: Done{text}
    case _: Fail{"invalid row"}

def input_rows(n: Nat, acc: R.Rows) -> R.Rows:
  match n:
    case 0n: acc
    case 1n+p: input_rows(p, [Some{"middle"}] <> acc)

def expected_tail(values: List<&2, String>, n: Nat) -> Bool:
  match values n:
    case ["last"] 0n: True{}
    case "middle" <> t 1n+p: expected_tail(t, p)
    case _ _: False{}

def decoded_batch(result: D.Checked(List<&2, String>), n: Nat) -> Bool:
  match result:
    case Done{"first" <> t}: expected_tail(t, n)
    case _: False{}

def main() -> IO(Unit):
  do IO<Unit>:
    check(roundtrip("-9223372036854775808") && roundtrip("9223372036854775807") && roundtrip("0"), "signed 64-bit endpoints")
    check(nonnegative(D.read_int("0")) && nonnegative(D.read_int("9223372036854775807")) && Bool.not(nonnegative(D.read_int("-1"))) && Bool.not(nonnegative(D.read_int("-9223372036854775808"))), "pagination bound signs")
    check(rejected(D.I64, D.read_int("-9223372036854775809")) && rejected(D.I64, D.read_int("9223372036854775808")), "integer overflow")
    check(rejected(D.I64, D.read_int("12x")) && rejected(D.I64, D.read_int("")), "malformed integer")
    check(bool_is(D.read_bool("0"), False{}) && bool_is(D.read_bool("1"), True{}), "SQLite booleans")
    check(bool_is(D.read_bool("f"), False{}) && bool_is(D.read_bool("t"), True{}), "PostgreSQL booleans")
    check(rejected(Bool, D.read_bool("2")), "invalid boolean")
    check(rejected(String, D.required(String, D.read_text, "name", None{})), "required NULL")
    check(null_result(D.nullable(Bool, D.read_bool, "enabled", None{})), "nullable NULL")
    check(rejected(Maybe<&2, Bool>, D.nullable(Bool, D.read_bool, "enabled", Some{"broken"})), "malformed non-NULL value in nullable column")
    # REAL / DOUBLE PRECISION (IEEE-754 F64)
    check(real_roundtrip("3.141592653589793", "3.141592653589793") && real_roundtrip("0.30000000000000004", "0.30000000000000004") && real_roundtrip("-42.5", "-42.5"), "F64 finite roundtrip")
    check(accepted(D.F64, D.read_real("4.9406564584124654e-324")) && accepted(D.F64, D.read_real("0")) && accepted(D.F64, D.read_real("-0.0")), "F64 subnormal and zero")
    check(real_sqlite_is("Inf", Some{"9e999"}) && real_sqlite_is("-Infinity", Some{"-9e999"}) && real_sqlite_is("NaN", None{}), "F64 SQLite Inf/NaN wire handling")
    check(real_pg_is("Inf", "Infinity") && real_pg_is("-Inf", "-Infinity") && real_pg_is("NaN", "NaN"), "F64 Postgres Inf/NaN wire handling")
    check(rejected(D.F64, D.read_real("")) && rejected(D.F64, D.read_real("not-a-float")), "F64 malformed rejection")
    # BLOB / BYTEA (\x hex wire format)
    check(blob_roundtrip("\\x", Nil{}, "\\x") && blob_roundtrip("\\x000102ff", [0, 1, 2, 255], "\\x000102ff") && blob_roundtrip("\\xDEADBEEF", [222, 173, 190, 239], "\\xdeadbeef"), "BLOB hex roundtrip")
    check(rejected(D.Blob, D.read_blob("")) && rejected(D.Blob, D.read_blob("00ff")) && rejected(D.Blob, D.read_blob("\\x0")) && rejected(D.Blob, D.read_blob("\\xzz")), "BLOB malformed hex rejection")
    check(is_bad_param(D.param_blob(R.Blob{[0, 256]})) && is_null_param(D.param_blob_opt(None{})), "BLOB param validation")
    # DATE (ISO-8601 + leap-year calendar validation)
    check(date_is("2024-02-29", "2024-02-29") && date_is("2000-02-29", "2000-02-29") && date_is("2026-12-31", "2026-12-31"), "DATE valid leap and normal dates")
    check(rejected(D.Date, D.read_date("2026-02-29")) && rejected(D.Date, D.read_date("1900-02-29")) && rejected(D.Date, D.read_date("2026-04-31")) && rejected(D.Date, D.read_date("2026-13-01")) && rejected(D.Date, D.read_date("2026-00-10")) && rejected(D.Date, D.read_date("2026-01-00")) && rejected(D.Date, D.read_date("2026/01/01")), "DATE invalid calendar rejection")
    check(is_text_param(D.param_date(R.Date{"2024-02-29"}), "2024-02-29") && is_bad_param(D.param_date(R.Date{"2025-02-29"})), "DATE param validation")
    # TIMESTAMP (no timezone)
    check(ts_is("2026-05-10 14:30:05", "2026-05-10 14:30:05") && ts_is("2026-05-10T14:30:05.123456", "2026-05-10T14:30:05.123456"), "TIMESTAMP valid forms")
    check(rejected(D.Timestamp, D.read_timestamp("2026-05-10 24:00:00")) && rejected(D.Timestamp, D.read_timestamp("2026-05-10 14:60:00")) && rejected(D.Timestamp, D.read_timestamp("2026-05-10T14:30:05Z")) && rejected(D.Timestamp, D.read_timestamp("2026-05-10")), "TIMESTAMP rejects invalid time or timezone")
    check(is_bad_param(D.param_timestamp(R.Timestamp{"2026-05-10T14:30:05Z"})), "TIMESTAMP param rejects TZ")
    # TIMESTAMPTZ (required timezone)
    check(tstz_is("2026-05-10T14:30:05Z", "2026-05-10T14:30:05Z") && tstz_is("2026-05-10 14:30:05+00", "2026-05-10 14:30:05+00") && tstz_is("2026-05-10 14:30:05.5-05:30", "2026-05-10 14:30:05.5-05:30") && tstz_is("2026-05-10T14:30:05+0530", "2026-05-10T14:30:05+0530"), "TIMESTAMPTZ valid offsets")
    check(rejected(D.Timestamptz, D.read_timestamptz("2026-05-10 14:30:05")) && rejected(D.Timestamptz, D.read_timestamptz("2026-05-10T14:30:05+25:00")) && rejected(D.Timestamptz, D.read_timestamptz("2026-05-10T14:30:05+00:60")), "TIMESTAMPTZ rejects missing or out-of-range offset")
    check(is_bad_param(D.param_timestamptz(R.Timestamptz{"2026-05-10 14:30:05"})), "TIMESTAMPTZ param requires TZ")
    # NUMERIC / DECIMAL (exact string preservation, no float precision loss)
    check(dec_is("123456789012345678901234567890.1234567890", "123456789012345678901234567890.1234567890") && dec_is("-0.10", "-0.10") && dec_is("1.5e-10", "1.5e-10") && dec_is("+42.0", "+42.0"), "DECIMAL exact string preservation")
    check(rejected(D.Decimal, D.read_decimal("")) && rejected(D.Decimal, D.read_decimal("NaN")) && rejected(D.Decimal, D.read_decimal("Inf")) && rejected(D.Decimal, D.read_decimal("12.34.56")) && rejected(D.Decimal, D.read_decimal(".")) && rejected(D.Decimal, D.read_decimal("1e")), "DECIMAL malformed rejection")
    check(is_bad_param(D.param_decimal(R.Decimal{"NaN"})), "DECIMAL param rejects NaN")
    # JSON / JSONB (RFC 8259 validator)
    check(json_is("{}", "{}") && json_is("[]", "[]") && json_is("null", "null") && json_is("true", "true") && json_is("false", "false") && json_is("-0.5e+2", "-0.5e+2"), "JSON primitives")
    check(json_is("{\"a\":[1,true,{\"b\":\"hi\\n\\u0041\\\"\\\\\"}]}", "{\"a\":[1,true,{\"b\":\"hi\\n\\u0041\\\"\\\\\"}]}"), "JSON nested and escapes")
    check(rejected(D.Json, D.read_json("")) && rejected(D.Json, D.read_json("{a:1}")) && rejected(D.Json, D.read_json("[1,]")) && rejected(D.Json, D.read_json("01")) && rejected(D.Json, D.read_json("\"unterminated")) && rejected(D.Json, D.read_json("true false")) && rejected(D.Json, D.read_json("\"\\x\"")) && rejected(D.Json, D.read_json("\"\\u123g\"")), "JSON malformed rejection")
    check(is_bad_param(D.param_json(R.Json{"[1,]"})), "JSON param rejects invalid JSON")
    rows : R.Rows = [Some{"first"}] <> input_rows(20000n, [[Some{"last"}]])
    check(decoded_batch(D.read_rows(~String, ~string_row, rows), 20000n), "large result set preserves row order")
    check(rejected(List<&2, String>, D.read_rows(~String, ~string_row, [[Some{"ok"}], [None{}]])), "failure after a valid row")
    check(Bool.not(rejected(Unit, D.expect_empty(Nil{}))), "empty rows accepted for command")
    check(rejected(Unit, D.expect_empty([[Some{"unexpected"}]])), "non-empty rows rejected for command")
    IO.print("decoder checks passed")
