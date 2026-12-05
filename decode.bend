import Base
import bend-kit-int@0.2.0.0/int.bend as Int
import bend-kit-f64@0.1.4.0/f64.bend as Float
import ./rows.bend as R

def Checked(-A: Data) -> Data:
  R.Checked(A)

def I64() -> Data:
  Int.I64

def F64() -> Data:
  R.Real

def Real() -> Data:
  R.Real

def Blob() -> Data:
  R.Blob

def Date() -> Data:
  R.Date

def Timestamp() -> Data:
  R.Timestamp

def Timestamptz() -> Data:
  R.Timestamptz

def Decimal() -> Data:
  R.Decimal

def Json() -> Data:
  R.Json

def real_from_u32(n: U32) -> F64:
  Float.F64.from_u32(n)

def real_from_bits(hi: U32, lo: U32) -> F64:
  Float.F64{hi, lo}

def real_hi(x: F64) -> U32:
  Float.F64.hi(x)

def real_lo(x: F64) -> U32:
  Float.F64.lo(x)

def real_eq(a: F64, b: F64) -> Bool:
  Float.F64.is_eq(a, b)

def real_is_nan(a: F64) -> Bool:
  Float.F64{+hi, lo} = a
  U32.is_eq(((hi >> 20n) .&. 2047 : U32), 2047) && (U32.is_ne((hi .&. 1048575 : U32), 0) || U32.is_ne(lo, 0))

def real_is_inf(a: F64) -> Bool:
  Float.F64{+hi, lo} = a
  U32.is_eq(((hi >> 20n) .&. 2047 : U32), 2047) && U32.is_zero((hi .&. 1048575 : U32)) && U32.is_zero(lo)

def real_add(a: F64, b: F64) -> F64:
  Float.F64.add(a, b)

def real_sub(a: F64, b: F64) -> F64:
  Float.F64.sub(a, b)

def real_mul(a: F64, b: F64) -> F64:
  Float.F64.mul(a, b)

def real_div(a: F64, b: F64) -> F64:
  Float.F64.div(a, b)

def real_neg(a: F64) -> F64:
  Float.F64.neg(a)

def write_int(value: I64) -> String:
  Int.I64.show(value)

# Reuse the text codec: Bend 2.0.40's native backend exceeds its arity limit
# when specializing the dependency's bit-level I64.is_neg implementation.
def is_nonnegative_str(s: String) -> Bool:
  match s:
    case SCon{Chr{45}, _}: False{}
    case _: True{}

def nonnegative(value: I64) -> Bool:
  is_nonnegative_str(Int.I64.show(value))

def write_text(value: String) -> String:
  value

def write_bool(value: Bool) -> String:
  match value:
    case False{}: "0"
    case True{}: "1"

def write_real(value: F64) -> String:
  Float.F64.show(value)

def real_is_neg(value: F64) -> Bool:
  U32.is_ge(Float.F64.hi(value), 2147483648)

def real_sqlite_inf(inf: Bool, +value: F64) -> Checked(String):
  match inf:
    case True{}: Done{Bool.pick(String, real_is_neg(value), "-9e999", "9e999")}
    case False{}: Done{Float.F64.show(value)}

def real_sqlite_nan(nan: Bool, +value: F64) -> Checked(String):
  match nan:
    case True{}: Fail{"SQLite cannot store NaN in a REAL column"}
    case False{}: real_sqlite_inf(real_is_inf(value), value)

def real_sqlite_text(+value: F64) -> Checked(String):
  real_sqlite_nan(real_is_nan(value), value)

def real_pg_inf(inf: Bool, +value: F64) -> String:
  match inf:
    case True{}: Bool.pick(String, real_is_neg(value), "-Infinity", "Infinity")
    case False{}: Float.F64.show(value)

def real_pg_nan(nan: Bool, +value: F64) -> String:
  match nan:
    case True{}: "NaN"
    case False{}: real_pg_inf(real_is_inf(value), value)

def real_pg_text(+value: F64) -> String:
  real_pg_nan(real_is_nan(value), value)

def hex_digit(+n: U32) -> Char:
  Bool.pick(Char, U32.is_lt(n, 10), Chr{(48 + n : U32)}, Chr{(87 + n : U32)})

def write_blob_go(bs: List<&2, U32>, acc: String) -> String:
  match bs:
    case Nil{}: String.reverse(acc)
    case +b <> rest:
      hi = hex_digit(((b >> 4n) .&. 15 : U32))
      lo = hex_digit((b .&. 15 : U32))
      write_blob_go(rest, SCon{lo, SCon{hi, acc}})

def write_blob(value: Blob) -> String:
  R.Blob{bs} = value
  write_blob_go(bs, SCon{'x', SCon{'\\', ""}})

def write_date(value: Date) -> String:
  R.Date{iso} = value
  iso

def write_timestamp(value: Timestamp) -> String:
  R.Timestamp{iso} = value
  iso

def write_timestamptz(value: Timestamptz) -> String:
  R.Timestamptz{iso} = value
  iso

def write_decimal(value: Decimal) -> String:
  R.Decimal{text} = value
  text

def write_json(value: Json) -> String:
  R.Json{text} = value
  text

def read_text(text: String) -> Checked(String):
  Done{text}

def read_bool(text: String) -> Checked(Bool):
  match text:
    case "1": Done{True{}}
    case "t": Done{True{}}
    case "0": Done{False{}}
    case "f": Done{False{}}
    case _: Fail{"expected a boolean"}

def integer_result(value: Maybe<&2, I64>) -> Checked(I64):
  match value:
    case Some{x}: Done{x}
    case None{}: Fail{"expected a signed 64-bit integer"}

def read_int(text: String) -> Checked(I64):
  integer_result(Int.I64.read(text))

def real_result(value: Maybe<&2, F64>) -> Checked(F64):
  match value:
    case Some{x}: Done{x}
    case None{}: Fail{"expected a 64-bit floating-point number"}

def read_real(text: String) -> Checked(F64):
  real_result(Float.F64.read(text))

def valid_blob_bytes(bs: List<&2, U32>) -> Bool:
  match bs:
    case Nil{}: True{}
    case b <> rest: U32.is_le(b, 255) && valid_blob_bytes(rest)

def hex_val(+code: U32) -> U32:
  Bool.pick(U32, U32.is_ge(code, 48) && U32.is_le(code, 57), (code - 48 : U32),
    Bool.pick(U32, U32.is_ge(code, 97) && U32.is_le(code, 102), (code - 87 : U32),
      Bool.pick(U32, U32.is_ge(code, 65) && U32.is_le(code, 70), (code - 55 : U32), 255)))

def blob_step_ok(ok: Bool, hi: U32, lo: U32, acc: List<&2, U32>) -> Checked(List<&2, U32>):
  match ok:
    case False{}: Fail{"invalid hex digit in BLOB/BYTEA value"}
    case True{}: Done{(((hi << 4n) .|. lo : U32)) <> acc}

def blob_step(+hi: U32, +lo: U32, acc: List<&2, U32>) -> Checked(List<&2, U32>):
  blob_step_ok(U32.is_lt(hi, 16) && U32.is_lt(lo, 16), hi, lo, acc)

def read_blob_hex(s: String, state: Checked(List<&2, U32>)) -> Checked(Blob):
  match s state:
    case _ Fail{err}: Fail{err}
    case SNil{} Done{acc}: Done{R.Blob{List.reverse(&2, U32, acc)}}
    case SCon{Chr{a}, SCon{Chr{b}, rest}} Done{acc}:
      read_blob_hex(rest, blob_step(hex_val(a), hex_val(b), acc))
    case SCon{_, SNil{}} Done{_}: Fail{"odd number of hex digits in BLOB/BYTEA value"}

def read_blob(text: String) -> Checked(Blob):
  match text:
    case SCon{Chr{92}, SCon{Chr{120}, rest}}: read_blob_hex(rest, Done{Nil{}})
    case _: Fail{"expected hex-encoded BLOB/BYTEA starting with \\x"}

# ---- ISO-8601 DATE / TIMESTAMP / TIMESTAMPTZ validation ----

def digit_u32(+c: Char) -> U32:
  +code = Char.to_u32(c)
  Bool.pick(U32, U32.is_ge(code, 48) && U32.is_le(code, 57), (code - 48 : U32), 255)

def is_leap_year(+y: U32) -> Bool:
  (U32.is_zero((y % 4 : U32)) && Bool.not(U32.is_zero((y % 100 : U32))))
    || U32.is_zero((y % 400 : U32))

def days_in_month(y: U32, m: U32) -> U32:
  match m:
    case 1: 31
    case 2: Bool.pick(U32, is_leap_year(y), 29, 28)
    case 3: 31
    case 4: 30
    case 5: 31
    case 6: 30
    case 7: 31
    case 8: 31
    case 9: 30
    case 10: 31
    case 11: 30
    case 12: 31
    case _: 0

def valid_ymd(+y: U32, +m: U32, +d: U32) -> Bool:
  U32.is_ge(m, 1) && U32.is_le(m, 12) && U32.is_ge(d, 1) && U32.is_le(d, days_in_month(y, m))

def parse_2digits(a: Char, b: Char) -> Maybe<&2, U32>:
  +da = digit_u32(a)
  +db = digit_u32(b)
  Bool.pick(Maybe<&2, U32>, U32.is_lt(da, 10) && U32.is_lt(db, 10), Some{(da * 10 + db : U32)}, None{})

def parse_4digits(a: Char, b: Char, c: Char, d: Char) -> Maybe<&2, U32>:
  +da = digit_u32(a)
  +db = digit_u32(b)
  +dc = digit_u32(c)
  +dd = digit_u32(d)
  ok = U32.is_lt(da, 10) && U32.is_lt(db, 10) && U32.is_lt(dc, 10) && U32.is_lt(dd, 10)
  Bool.pick(Maybe<&2, U32>, ok, Some{(((da * 10 + db) * 10 + dc) * 10 + dd : U32)}, None{})

def valid_date_parts(ym: Maybe<&2, U32>, mo: Maybe<&2, U32>, da: Maybe<&2, U32>) -> Bool:
  match ym mo da:
    case Some{y} Some{m} Some{d}: valid_ymd(y, m, d)
    case _ _ _: False{}

type DateSplit is Data:
  DateSplit{ok: Bool, rest: String}

def parse_date_prefix(s: String) -> DateSplit:
  match s:
    case SCon{y1, SCon{y2, SCon{y3, SCon{y4, SCon{'-', SCon{m1, SCon{m2, SCon{'-', SCon{d1, SCon{d2, rest}}}}}}}}}}:
      DateSplit{valid_date_parts(parse_4digits(y1, y2, y3, y4), parse_2digits(m1, m2), parse_2digits(d1, d2)), rest}
    case _: DateSplit{False{}, ""}

def read_date_split(sp: DateSplit, text: String) -> Checked(Date):
  match sp:
    case DateSplit{True{}, SNil{}}: Done{R.Date{text}}
    case _: Fail{"expected ISO-8601 DATE (YYYY-MM-DD)"}

def read_date(text: String) -> Checked(Date):
  +t = text
  read_date_split(parse_date_prefix(t), t)

def valid_hms_parts(hh: Maybe<&2, U32>, mm: Maybe<&2, U32>, ss: Maybe<&2, U32>) -> Bool:
  match hh mm ss:
    case Some{h} Some{m} Some{s}: U32.is_le(h, 23) && U32.is_le(m, 59) && U32.is_le(s, 59)
    case _ _ _: False{}

def skip_frac_pick(is_dig: Bool, c: Char, rest: String, seen: Bool, tail: DateSplit) -> DateSplit:
  match is_dig:
    case True{}: tail
    case False{}: DateSplit{seen, SCon{c, rest}}

def skip_frac_digits(s: String, seen: Bool) -> DateSplit:
  match s:
    case SNil{}: DateSplit{seen, ""}
    case SCon{+c, +rest}: skip_frac_pick(Char.is_digit(c), c, rest, seen, skip_frac_digits(rest, True{}))

def parse_optional_frac(s: String) -> DateSplit:
  match s:
    case SCon{'.', rest}: skip_frac_digits(rest, False{})
    case other: DateSplit{True{}, other}

def parse_hms_ok(ok: Bool, rest: String) -> DateSplit:
  match ok:
    case True{}: parse_optional_frac(rest)
    case False{}: DateSplit{False{}, ""}

def parse_hms_tail(s: String) -> DateSplit:
  match s:
    case SCon{h1, SCon{h2, SCon{':', SCon{m1, SCon{m2, SCon{':', SCon{s1, SCon{s2, rest}}}}}}}}:
      parse_hms_ok(valid_hms_parts(parse_2digits(h1, h2), parse_2digits(m1, m2), parse_2digits(s1, s2)), rest)
    case _: DateSplit{False{}, ""}

def parse_datetime_sep(ok: Bool, rest: String) -> DateSplit:
  match ok:
    case True{}: parse_hms_tail(rest)
    case False{}: DateSplit{False{}, ""}

def parse_datetime_split(sp: DateSplit) -> DateSplit:
  match sp:
    case DateSplit{True{}, SCon{Chr{+sep}, rest}}:
      parse_datetime_sep(U32.is_eq(sep, 84) || U32.is_eq(sep, 116) || U32.is_eq(sep, 32), rest)
    case _: DateSplit{False{}, ""}

def parse_datetime_prefix(s: String) -> DateSplit:
  parse_datetime_split(parse_date_prefix(s))

def read_timestamp_split(sp: DateSplit, text: String) -> Checked(Timestamp):
  match sp:
    case DateSplit{True{}, SNil{}}: Done{R.Timestamp{text}}
    case _: Fail{"expected ISO-8601 TIMESTAMP without timezone (YYYY-MM-DD[T ]HH:MM:SS[.frac])"}

def read_timestamp(text: String) -> Checked(Timestamp):
  +t = text
  read_timestamp_split(parse_datetime_prefix(t), t)

def valid_tz_hms(hh: Maybe<&2, U32>, mm: Maybe<&2, U32>, ss: Maybe<&2, U32>) -> Bool:
  match hh mm ss:
    case Some{h} Some{m} Some{s}: U32.is_le(h, 23) && U32.is_le(m, 59) && U32.is_le(s, 59)
    case _ _ _: False{}

def valid_tz_offset(s: String) -> Bool:
  match s:
    case SCon{h1, SCon{h2, SNil{}}}:
      valid_tz_hms(parse_2digits(h1, h2), Some{0}, Some{0})
    case SCon{h1, SCon{h2, SCon{':', SCon{m1, SCon{m2, SNil{}}}}}}:
      valid_tz_hms(parse_2digits(h1, h2), parse_2digits(m1, m2), Some{0})
    case SCon{h1, SCon{h2, SCon{m1, SCon{m2, SNil{}}}}}:
      valid_tz_hms(parse_2digits(h1, h2), parse_2digits(m1, m2), Some{0})
    case SCon{h1, SCon{h2, SCon{':', SCon{m1, SCon{m2, SCon{':', SCon{s1, SCon{s2, SNil{}}}}}}}}}:
      valid_tz_hms(parse_2digits(h1, h2), parse_2digits(m1, m2), parse_2digits(s1, s2))
    case _: False{}

def valid_tz_suffix(s: String) -> Bool:
  match s:
    case "Z": True{}
    case "z": True{}
    case SCon{'+', rest}: valid_tz_offset(rest)
    case SCon{'-', rest}: valid_tz_offset(rest)
    case _: False{}

def read_timestamptz_tz(ok: Bool, text: String) -> Checked(Timestamptz):
  match ok:
    case True{}: Done{R.Timestamptz{text}}
    case False{}: Fail{"expected ISO-8601 TIMESTAMPTZ with timezone (Z or +/-HH[:MM])"}

def read_timestamptz_split(sp: DateSplit, text: String) -> Checked(Timestamptz):
  match sp:
    case DateSplit{True{}, tz}: read_timestamptz_tz(valid_tz_suffix(tz), text)
    case _: Fail{"expected ISO-8601 TIMESTAMPTZ (YYYY-MM-DD[T ]HH:MM:SS[.frac](Z|+/-HH[:MM]))"}

def read_timestamptz(text: String) -> Checked(Timestamptz):
  +t = text
  read_timestamptz_split(parse_datetime_prefix(t), t)

# ---- Exact Decimal validation (no float rounding) ----

type DecMode is Data:
  DecStart{}
  DecInt{}
  DecDot{had_int: Bool}
  DecFrac{}
  DecExp{}
  DecExpSign{}
  DecExpDig{}
  DecErr{}

def dec_step_flags(mode: DecMode, +code: U32, is_dig: Bool, is_exp: Bool, is_sign: Bool) -> DecMode:
  match mode:
    case DecStart{}:
      Bool.pick(DecMode, is_dig, DecInt{},
        Bool.pick(DecMode, U32.is_eq(code, 46), DecDot{False{}}, DecErr{}))
    case DecInt{}:
      Bool.pick(DecMode, is_dig, DecInt{},
        Bool.pick(DecMode, U32.is_eq(code, 46), DecDot{True{}},
          Bool.pick(DecMode, is_exp, DecExp{}, DecErr{})))
    case DecDot{had_int}:
      Bool.pick(DecMode, is_dig, DecFrac{},
        Bool.pick(DecMode, had_int && is_exp, DecExp{}, DecErr{}))
    case DecFrac{}:
      Bool.pick(DecMode, is_dig, DecFrac{},
        Bool.pick(DecMode, is_exp, DecExp{}, DecErr{}))
    case DecExp{}:
      Bool.pick(DecMode, is_dig, DecExpDig{},
        Bool.pick(DecMode, is_sign, DecExpSign{}, DecErr{}))
    case DecExpSign{}:
      Bool.pick(DecMode, is_dig, DecExpDig{}, DecErr{})
    case DecExpDig{}:
      Bool.pick(DecMode, is_dig, DecExpDig{}, DecErr{})
    case DecErr{}: DecErr{}

def dec_step(mode: DecMode, +code: U32) -> DecMode:
  dec_step_flags(mode, code, U32.is_ge(code, 48) && U32.is_le(code, 57),
    U32.is_eq(code, 101) || U32.is_eq(code, 69),
    U32.is_eq(code, 43) || U32.is_eq(code, 45))

def dec_accept(mode: DecMode) -> Bool:
  match mode:
    case DecInt{}: True{}
    case DecDot{True{}}: True{}
    case DecFrac{}: True{}
    case DecExpDig{}: True{}
    case _: False{}

def dec_scan(s: String, mode: DecMode) -> Bool:
  match s:
    case SNil{}: dec_accept(mode)
    case SCon{Chr{code}, rest}: dec_scan(rest, dec_step(mode, code))

def valid_decimal_str(s: String) -> Bool:
  match s:
    case SCon{'+', rest}: dec_scan(rest, DecStart{})
    case SCon{'-', rest}: dec_scan(rest, DecStart{})
    case other: dec_scan(other, DecStart{})

def read_decimal_ok(ok: Bool, text: String) -> Checked(Decimal):
  match ok:
    case True{}: Done{R.Decimal{text}}
    case False{}: Fail{"expected an exact decimal number"}

def read_decimal(text: String) -> Checked(Decimal):
  +t = text
  read_decimal_ok(valid_decimal_str(t), t)

# ---- Strict single-pass RFC 8259 JSON validator ----

type JsonFrame is Data:
  JObj{}
  JArr{}

type JsonMode is Data:
  JVal{}
  JAfter{}
  JArrFirst{}
  JObjFirst{}
  JObjKey{}
  JObjColon{}
  JStr{is_key: Bool}
  JEsc{is_key: Bool}
  JUni{is_key: Bool, left: U32}
  JNumSign{}
  JNumZero{}
  JNumInt{}
  JNumDot{}
  JNumFrac{}
  JNumExp{}
  JNumExpSign{}
  JNumExpDig{}
  JLit{expect: String}
  JErr{}

type JsonState is Data:
  JsonState{mode: JsonMode, stack: List<&2, JsonFrame>}

def json_ws(+code: U32) -> Bool:
  U32.is_eq(code, 32) || U32.is_eq(code, 9) || U32.is_eq(code, 10) || U32.is_eq(code, 13)

def json_after_ws(ws: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JAfter{}, stack}
    case False{}:
      match code stack:
        case 44 JArr{} <> rest: JsonState{JVal{}, JArr{} <> rest}
        case 93 JArr{} <> rest: JsonState{JAfter{}, rest}
        case 44 JObj{} <> rest: JsonState{JObjKey{}, JObj{} <> rest}
        case 125 JObj{} <> rest: JsonState{JAfter{}, rest}
        case _ _: JsonState{JErr{}, Nil{}}

def json_after(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_after_ws(json_ws(code), code, stack)

def json_val_code(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match code:
    case 123: JsonState{JObjFirst{}, JObj{} <> stack}
    case 91: JsonState{JArrFirst{}, JArr{} <> stack}
    case 34: JsonState{JStr{False{}}, stack}
    case 45: JsonState{JNumSign{}, stack}
    case 48: JsonState{JNumZero{}, stack}
    case 116: JsonState{JLit{"rue"}, stack}
    case 102: JsonState{JLit{"alse"}, stack}
    case 110: JsonState{JLit{"ull"}, stack}
    case _:
      Bool.pick(JsonState, U32.is_ge(code, 49) && U32.is_le(code, 57),
        JsonState{JNumInt{}, stack}, JsonState{JErr{}, Nil{}})

def json_val_ws(ws: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JVal{}, stack}
    case False{}: json_val_code(code, stack)

def json_val(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_val_ws(json_ws(code), code, stack)

def json_arr_first_ws(ws: Bool, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JArrFirst{}, stack}
    case False{}:
      match code stack:
        case 93 JArr{} <> rest: JsonState{JAfter{}, rest}
        case _ st: json_val_code(code, st)

def json_arr_first(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_arr_first_ws(json_ws(code), code, stack)

def json_obj_first_ws(ws: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JObjFirst{}, stack}
    case False{}:
      match code stack:
        case 125 JObj{} <> rest: JsonState{JAfter{}, rest}
        case 34 st: JsonState{JStr{True{}}, st}
        case _ _: JsonState{JErr{}, Nil{}}

def json_obj_first(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_obj_first_ws(json_ws(code), code, stack)

def json_obj_key_ws(ws: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JObjKey{}, stack}
    case False{}:
      Bool.pick(JsonState, U32.is_eq(code, 34), JsonState{JStr{True{}}, stack}, JsonState{JErr{}, Nil{}})

def json_obj_key(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_obj_key_ws(json_ws(code), code, stack)

def json_obj_colon_ws(ws: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match ws:
    case True{}: JsonState{JObjColon{}, stack}
    case False{}:
      Bool.pick(JsonState, U32.is_eq(code, 58), JsonState{JVal{}, stack}, JsonState{JErr{}, Nil{}})

def json_obj_colon(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_obj_colon_ws(json_ws(code), code, stack)

def json_str(+is_key: Bool, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match code:
    case 34: JsonState{Bool.pick(JsonMode, is_key, JObjColon{}, JAfter{}), stack}
    case 92: JsonState{JEsc{is_key}, stack}
    case _:
      Bool.pick(JsonState, U32.is_ge(code, 32), JsonState{JStr{is_key}, stack}, JsonState{JErr{}, Nil{}})

def json_esc(is_key: Bool, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match code:
    case 117: JsonState{JUni{is_key, 4}, stack}
    case _:
      ok = U32.is_eq(code, 34) || U32.is_eq(code, 92) || U32.is_eq(code, 47) ||
        U32.is_eq(code, 98) || U32.is_eq(code, 102) || U32.is_eq(code, 110) ||
        U32.is_eq(code, 114) || U32.is_eq(code, 116)
      Bool.pick(JsonState, ok, JsonState{JStr{is_key}, stack}, JsonState{JErr{}, Nil{}})

def json_uni_ok(ok: Bool, +is_key: Bool, +left: U32, +stack: List<&2, JsonFrame>) -> JsonState:
  match ok:
    case False{}: JsonState{JErr{}, Nil{}}
    case True{}:
      Bool.pick(JsonState, U32.is_eq(left, 1),
        JsonState{JStr{is_key}, stack},
        JsonState{JUni{is_key, (left - 1 : U32)}, stack})

def json_uni(is_key: Bool, +left: U32, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_uni_ok(U32.is_lt(hex_val(code), 16), is_key, left, stack)

def json_num_zero_exp(is_exp: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match is_exp:
    case True{}: JsonState{JNumExp{}, stack}
    case False{}: json_after(code, stack)

def json_num_zero_dot(is_dot: Bool, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match is_dot:
    case True{}: JsonState{JNumDot{}, stack}
    case False{}: json_num_zero_exp(U32.is_eq(code, 101) || U32.is_eq(code, 69), code, stack)

def json_num_zero(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_num_zero_dot(U32.is_eq(code, 46), code, stack)

def json_num_int_dig(is_dig: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match is_dig:
    case True{}: JsonState{JNumInt{}, stack}
    case False{}: json_num_zero(code, stack)

def json_num_int(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_num_int_dig(U32.is_ge(code, 48) && U32.is_le(code, 57), code, stack)

def json_num_frac_dig(is_dig: Bool, +code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match is_dig:
    case True{}: JsonState{JNumFrac{}, stack}
    case False{}: json_num_zero_exp(U32.is_eq(code, 101) || U32.is_eq(code, 69), code, stack)

def json_num_frac(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_num_frac_dig(U32.is_ge(code, 48) && U32.is_le(code, 57), code, stack)

def json_num_exp_dig_ok(is_dig: Bool, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match is_dig:
    case True{}: JsonState{JNumExpDig{}, stack}
    case False{}: json_after(code, stack)

def json_num_exp_dig(+code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  json_num_exp_dig_ok(U32.is_ge(code, 48) && U32.is_le(code, 57), code, stack)

def json_lit(expect: String, code: U32, stack: List<&2, JsonFrame>) -> JsonState:
  match expect:
    case SCon{Chr{want}, SNil{}}:
      Bool.pick(JsonState, U32.is_eq(code, want), JsonState{JAfter{}, stack}, JsonState{JErr{}, Nil{}})
    case SCon{Chr{want}, rest}:
      Bool.pick(JsonState, U32.is_eq(code, want), JsonState{JLit{rest}, stack}, JsonState{JErr{}, Nil{}})
    case SNil{}: JsonState{JErr{}, Nil{}}

def json_step_mode(mode: JsonMode, +stack: List<&2, JsonFrame>, +code: U32) -> JsonState:
  match mode:
    case JVal{}: json_val(code, stack)
    case JAfter{}: json_after(code, stack)
    case JArrFirst{}: json_arr_first(code, stack)
    case JObjFirst{}: json_obj_first(code, stack)
    case JObjKey{}: json_obj_key(code, stack)
    case JObjColon{}: json_obj_colon(code, stack)
    case JStr{is_key}: json_str(is_key, code, stack)
    case JEsc{is_key}: json_esc(is_key, code, stack)
    case JUni{is_key, left}: json_uni(is_key, left, code, stack)
    case JNumSign{}:
      Bool.pick(JsonState, U32.is_eq(code, 48), JsonState{JNumZero{}, stack},
        Bool.pick(JsonState, U32.is_ge(code, 49) && U32.is_le(code, 57),
          JsonState{JNumInt{}, stack}, JsonState{JErr{}, Nil{}}))
    case JNumZero{}: json_num_zero(code, stack)
    case JNumInt{}: json_num_int(code, stack)
    case JNumDot{}:
      Bool.pick(JsonState, U32.is_ge(code, 48) && U32.is_le(code, 57),
        JsonState{JNumFrac{}, stack}, JsonState{JErr{}, Nil{}})
    case JNumFrac{}: json_num_frac(code, stack)
    case JNumExp{}:
      Bool.pick(JsonState, U32.is_ge(code, 48) && U32.is_le(code, 57), JsonState{JNumExpDig{}, stack},
        Bool.pick(JsonState, U32.is_eq(code, 43) || U32.is_eq(code, 45),
          JsonState{JNumExpSign{}, stack}, JsonState{JErr{}, Nil{}}))
    case JNumExpSign{}:
      Bool.pick(JsonState, U32.is_ge(code, 48) && U32.is_le(code, 57),
        JsonState{JNumExpDig{}, stack}, JsonState{JErr{}, Nil{}})
    case JNumExpDig{}: json_num_exp_dig(code, stack)
    case JLit{expect}: json_lit(expect, code, stack)
    case JErr{}: JsonState{JErr{}, Nil{}}

def json_step(state: JsonState, code: U32) -> JsonState:
  JsonState{mode, stack} = state
  json_step_mode(mode, stack, code)

def json_accept_mode(mode: JsonMode) -> Bool:
  match mode:
    case JAfter{}: True{}
    case JNumZero{}: True{}
    case JNumInt{}: True{}
    case JNumFrac{}: True{}
    case JNumExpDig{}: True{}
    case _: False{}

def json_finish(state: JsonState) -> Bool:
  match state:
    case JsonState{mode, Nil{}}: json_accept_mode(mode)
    case _: False{}

def json_scan(s: String, state: JsonState) -> Bool:
  match s:
    case SNil{}: json_finish(state)
    case SCon{Chr{code}, rest}: json_scan(rest, json_step(state, code))

def read_json_ok(ok: Bool, text: String) -> Checked(Json):
  match ok:
    case True{}: Done{R.Json{text}}
    case False{}: Fail{"expected valid JSON"}

def read_json(text: String) -> Checked(Json):
  +t = text
  read_json_ok(json_scan(t, JsonState{JVal{}, Nil{}}), t)

# ---- Typed parameter encoders for generated queries ----

def param_opt(-A: Data, f: A -> R.Param, value: Maybe<&2, A>) -> R.Param:
  match value:
    case None{}: R.NullParam{}
    case Some{x}: f(x)

def param_int(value: I64) -> R.Param:
  R.TextParam{write_int(value)}

def param_int_opt(value: Maybe<&2, I64>) -> R.Param:
  param_opt(I64, param_int, value)

def param_text(value: String) -> R.Param:
  R.TextParam{value}

def param_text_opt(value: Maybe<&2, String>) -> R.Param:
  param_opt(String, param_text, value)

def param_bool(value: Bool) -> R.Param:
  R.TextParam{write_bool(value)}

def param_bool_opt(value: Maybe<&2, Bool>) -> R.Param:
  param_opt(Bool, param_bool, value)

def param_real(value: F64) -> R.Param:
  R.RealParam{value}

def param_real_opt(value: Maybe<&2, F64>) -> R.Param:
  param_opt(F64, param_real, value)

def param_blob(value: Blob) -> R.Param:
  R.Blob{+bs} = value
  Bool.pick(R.Param, valid_blob_bytes(bs), R.BlobParam{bs}, R.BadParam{"BLOB byte out of range (0..255)"})

def param_blob_opt(value: Maybe<&2, Blob>) -> R.Param:
  param_opt(Blob, param_blob, value)

def checked_text_param(-A: Data, label: String, s: String, r: Checked(A)) -> R.Param:
  match r:
    case Done{_}: R.TextParam{s}
    case Fail{err}: R.BadParam{label ++ ": " ++ err}

def param_date(value: Date) -> R.Param:
  R.Date{+iso} = value
  checked_text_param(Date, "DATE parameter", iso, read_date(iso))

def param_date_opt(value: Maybe<&2, Date>) -> R.Param:
  param_opt(Date, param_date, value)

def param_timestamp(value: Timestamp) -> R.Param:
  R.Timestamp{+iso} = value
  checked_text_param(Timestamp, "TIMESTAMP parameter", iso, read_timestamp(iso))

def param_timestamp_opt(value: Maybe<&2, Timestamp>) -> R.Param:
  param_opt(Timestamp, param_timestamp, value)

def param_timestamptz(value: Timestamptz) -> R.Param:
  R.Timestamptz{+iso} = value
  checked_text_param(Timestamptz, "TIMESTAMPTZ parameter", iso, read_timestamptz(iso))

def param_timestamptz_opt(value: Maybe<&2, Timestamptz>) -> R.Param:
  param_opt(Timestamptz, param_timestamptz, value)

def param_decimal(value: Decimal) -> R.Param:
  R.Decimal{+text} = value
  checked_text_param(Decimal, "NUMERIC/DECIMAL parameter", text, read_decimal(text))

def param_decimal_opt(value: Maybe<&2, Decimal>) -> R.Param:
  param_opt(Decimal, param_decimal, value)

def param_json(value: Json) -> R.Param:
  R.Json{+text} = value
  checked_text_param(Json, "JSON parameter", text, read_json(text))

def param_json_opt(value: Maybe<&2, Json>) -> R.Param:
  param_opt(Json, param_json, value)

# ---- Row decoding combinators ----

def named(-A: Data, name: String, result: Checked(A)) -> Checked(A):
  match result:
    case Fail{err}: Fail{name ++ ": " ++ err}
    case Done{x}: Done{x}

def required(-A: Data, parse: String -> Checked(A), name: String, cell: R.Cell) -> Checked(A):
  match cell:
    case None{}: Fail{name ++ ": unexpected NULL"}
    case Some{s}: named(A, name, parse(s))

def named_some(-A: Data, name: String, result: Checked(A)) -> Checked(Maybe<&2, A>):
  match result:
    case Fail{err}: Fail{name ++ ": " ++ err}
    case Done{x}: Done{Some{x}}

def nullable(-A: Data, parse: String -> Checked(A), name: String, cell: R.Cell) -> Checked(Maybe<&2, A>):
  match cell:
    case None{}: Done{None{}}
    case Some{s}: named_some(A, name, parse(s))

def prepend(-A: Data, result: Checked(A), acc: List<&2, A>) -> Checked(List<&2, A>):
  match result:
    case Fail{err}: Fail{err}
    case Done{x}: Done{x <> acc}

# Tail recursion also keeps large result sets off the JavaScript call stack.
def read_rows_into(~A: Data, ~read_row: R.Row -> Checked(A), rows: R.Rows, result: Checked(List<&2, A>)) -> Checked(List<&2, A>):
  match rows result:
    case _ Fail{err}: Fail{err}
    case Nil{} Done{acc}: Done{List.reverse(&2, A, acc)}
    case row <> tail Done{acc}:
      read_rows_into(~A, ~read_row, tail, prepend(A, read_row(row), acc))

def read_rows(~A: Data, ~read_row: R.Row -> Checked(A), rows: R.Rows) -> Checked(List<&2, A>):
  read_rows_into(~A, ~read_row, rows, Done{Nil{}})

def expect_empty(rows: R.Rows) -> Checked(Unit):
  match rows:
    case Nil{}: Done{Unit{}}
    case Con{_, _}: Fail{"command unexpectedly returned rows"}
