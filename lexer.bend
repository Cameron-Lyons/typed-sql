import Base
import ./model.bend as M

def Tokens() -> Data:
  List<&2, String>

def Groups() -> Data:
  List<&2, Tokens>

def letter_code(+code: U32) -> Bool:
  (U32.is_ge(code, 97) && U32.is_le(code, 122))
    || (U32.is_ge(code, 65) && U32.is_le(code, 90))
    || U32.is_eq(code, 95)

def word_code(+code: U32) -> Bool:
  (U32.is_ge(code, 97) && U32.is_le(code, 122))
    || (U32.is_ge(code, 48) && U32.is_le(code, 57))
    || (U32.is_ge(code, 65) && U32.is_le(code, 90))
    || U32.is_eq(code, 95)

def identifier_tail(s: String, +remaining: U32) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{Chr{code}, t}: U32.is_ne(remaining, 0) && word_code(code) && identifier_tail(t, (remaining - 1 : U32))

def identifier(s: String) -> Bool:
  match s:
    case SNil{}: False{}
    case SCon{Chr{code}, t}: letter_code(code) && identifier_tail(t, 62)

def digits(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{c, t}: Char.is_digit(c) && digits(t)

def significant(s: String) -> String:
  match s:
    case SCon{Chr{48}, t}: significant(t)
    case _: s

def integer_literal(+s: String, negative: Bool) -> Bool:
  +magnitude = significant(s)
  +n = String.length(magnitude)
  limit = Bool.pick(String, negative, "9223372036854775808", "9223372036854775807")
  Bool.not(String.is_empty(s)) && digits(magnitude) && (Nat.is_lt(n, 19n) || (Nat.is_eq(n, 19n) && String.is_le(magnitude, limit)))

def flush(buf: String, acc: Tokens) -> Tokens:
  match buf:
    case SNil{}: acc
    case SCon{c, t}: String.reverse.go(t, SCon{c, ""}) <> acc

type Scan is Data:
  Normal{word: String, tokens: Tokens}
  Literal{reversed: String, tokens: Tokens}
  LiteralQuote{reversed: String, tokens: Tokens}
  Pending{first: Char, tokens: Tokens}
  LineComment{tokens: Tokens}
  LineCR{tokens: Tokens}
  BlockComment{tokens: Tokens}
  BlockSlash{tokens: Tokens}
  BlockStar{tokens: Tokens}
  ScanErr{msg: String}

def normal_rare(code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match code:
    case 58: Normal{":", flush(buf, acc)}
    case 95: Normal{SCon{c, buf}, acc}
    case 10: Normal{"", flush(buf, acc)}
    case 9: Normal{"", flush(buf, acc)}
    case 13: Normal{"", flush(buf, acc)}
    case 11: Normal{"", flush(buf, acc)}
    case 12: Normal{"", flush(buf, acc)}
    case 39: Literal{"'", flush(buf, acc)}
    case 45: Pending{c, flush(buf, acc)}
    case 47: Pending{c, flush(buf, acc)}
    case 60: Pending{c, flush(buf, acc)}
    case 62: Pending{c, flush(buf, acc)}
    case 33: Pending{c, flush(buf, acc)}
    case _: Normal{"", SCon{c, ""} <> flush(buf, acc)}

def normal_upper(upper: Bool, code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match upper:
    case True{}: Normal{SCon{Chr{(code + 32 : U32)}, buf}, acc}
    case False{}: normal_rare(code, c, buf, acc)

def normal_space(space: Bool, +code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match space:
    case True{}: Normal{"", flush(buf, acc)}
    case False{}: normal_upper(U32.is_ge(code, 65) && U32.is_le(code, 90), code, c, buf, acc)

def normal_word(ok: Bool, +code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match ok:
    case True{}: Normal{SCon{c, buf}, acc}
    case False{}: normal_space(U32.is_eq(code, 32), code, c, buf, acc)

def normal_code(+code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  low = (U32.is_ge(code, 97) && U32.is_le(code, 122)) || (U32.is_ge(code, 48) && U32.is_le(code, 57))
  normal_word(low, code, c, buf, acc)

def pending_comment(matched: Bool, line: Bool, first: Char, code: U32, c: Char, acc: Tokens) -> Scan:
  match matched:
    case True{}:
      match line:
        case True{}: LineComment{acc}
        case False{}: BlockComment{acc}
    case False{}: normal_code(code, c, "", SCon{first, ""} <> acc)

def pending_pair(matched: Bool, first: Char, code: U32, +c: Char, acc: Tokens) -> Scan:
  match matched:
    case True{}: Normal{"", SCon{first, SCon{c, ""}} <> acc}
    case False{}: normal_code(code, c, "", SCon{first, ""} <> acc)

def pending_code(fcode: U32, first: Char, +code: U32, c: Char, acc: Tokens) -> Scan:
  match fcode:
    case 45: pending_comment(U32.is_eq(code, 45), True{}, first, code, c, acc)
    case 47: pending_comment(U32.is_eq(code, 42), False{}, first, code, c, acc)
    case 60: pending_pair(U32.is_eq(code, 61) || U32.is_eq(code, 62), first, code, c, acc)
    case _: pending_pair(U32.is_eq(code, 61), first, code, c, acc)

def pending_char(+first: Char, code: U32, c: Char, acc: Tokens) -> Scan:
  pending_code(Char.to_u32(first), first, code, c, acc)

def literal_code(code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match code:
    case 39: LiteralQuote{SCon{c, buf}, acc}
    case 92: ScanErr{"backslashes in string literals are not supported; use a parameter"}
    case _: Literal{SCon{c, buf}, acc}

def literal_quote(doubled: Bool, code: U32, c: Char, buf: String, acc: Tokens) -> Scan:
  match doubled:
    case True{}: Literal{SCon{c, buf}, acc}
    case False{}: normal_code(code, c, "", String.reverse(buf) <> acc)

def line_code(code: U32, acc: Tokens) -> Scan:
  match code:
    case 10: Normal{"", acc}
    case 13: LineCR{acc}
    case _: LineComment{acc}

def line_cr(newline: Bool, acc: Tokens) -> Scan:
  match newline:
    case True{}: Normal{"", acc}
    case False{}: ScanErr{"use LF or CRLF to end a SQL line comment"}

def block_code(code: U32, acc: Tokens) -> Scan:
  match code:
    case 42: BlockStar{acc}
    case 47: BlockSlash{acc}
    case _: BlockComment{acc}

def block_slash(nested: Bool, code: U32, acc: Tokens) -> Scan:
  match nested:
    case True{}: ScanErr{"nested block comments are not portable"}
    case False{}: block_code(code, acc)

def block_star(closed: Bool, code: U32, acc: Tokens) -> Scan:
  match closed:
    case True{}: Normal{"", acc}
    case False{}: block_code(code, acc)

# Carry one pending character in the state instead of matching nested source
# strings against all modes. Every step consumes exactly one source character.
def scan_step(state: Scan, +code: U32, c: Char) -> Scan:
  match state:
    case Normal{buf, acc}: normal_code(code, c, buf, acc)
    case Pending{first, acc}: pending_char(first, code, c, acc)
    case Literal{buf, acc}: literal_code(code, c, buf, acc)
    case LiteralQuote{buf, acc}: literal_quote(U32.is_eq(code, 39), code, c, buf, acc)
    case LineComment{acc}: line_code(code, acc)
    case LineCR{acc}: line_cr(U32.is_eq(code, 10), acc)
    case BlockComment{acc}: block_code(code, acc)
    case BlockSlash{acc}: block_slash(U32.is_eq(code, 42), code, acc)
    case BlockStar{acc}: block_star(U32.is_eq(code, 47), code, acc)
    case ScanErr{msg}: ScanErr{msg}

def scan_finish_rev(state: Scan) -> M.Checked(Tokens):
  match state:
    case Normal{buf, acc}: Done{flush(buf, acc)}
    case Pending{first, acc}: Done{SCon{first, ""} <> acc}
    case LiteralQuote{buf, acc}: Done{String.reverse(buf) <> acc}
    case Literal{_, _}: Fail{"unterminated string literal"}
    case LineComment{acc}: Done{acc}
    case LineCR{_}: Fail{"use LF or CRLF to end a SQL line comment"}
    case ScanErr{msg}: Fail{msg}
    case _: Fail{"unterminated block comment"}

def scan_chars_rev(s: String, state: Scan) -> M.Checked(Tokens):
  match s:
    case SNil{}: scan_finish_rev(state)
    case SCon{Chr{0}, _}:
      match state:
        case ScanErr{msg}: Fail{msg}
        case _: Fail{"NUL in SQL"}
    case SCon{Chr{+code}, tail}:
      scan_chars_rev(tail, scan_step(state, code, Chr{code}))

def tokenize_rev(sql: String) -> M.Checked(Tokens):
  scan_chars_rev(M.strip_bom(sql), Normal{"", Nil{}})

def reverse_tokens(r: M.Checked(Tokens)) -> M.Checked(Tokens):
  match r:
    case Fail{msg}: Fail{msg}
    case Done{ts}: Done{List.reverse(&2, String, ts)}

def tokenize(sql: String) -> M.Checked(Tokens):
  reverse_tokens(tokenize_rev(sql))

type Split is Data:
  Split{before: Tokens, after: Tokens, found: Bool}

def keep_before(hit: Bool, h: String, acc: Tokens) -> Tokens:
  match hit:
    case True{}: acc
    case False{}: h <> acc

def split_at_go(ts: Tokens, +sep: String, acc: Tokens, found: Bool) -> Split:
  match ts found:
    case rest True{}: Split{List.reverse(&2, String, acc), rest, True{}}
    case Nil{} False{}: Split{List.reverse(&2, String, acc), Nil{}, False{}}
    case +h <> t False{}:
      +hit = String.eq(h, sep)
      split_at_go(t, sep, keep_before(hit, h, acc), hit)

def split_at(ts: Tokens, sep: String, acc: Tokens) -> Split:
  split_at_go(ts, sep, acc, False{})

def groups_step(hit: Bool, h: String, acc: Tokens, parts: Groups) -> Tokens & Groups:
  match hit:
    case True{}: (Nil{}, List.reverse(&2, String, acc) <> parts)
    case False{}: (h <> acc, parts)

def groups_go(ts: Tokens, +sep: String, state: Tokens & Groups) -> Groups:
  match ts:
    case Nil{}:
      (acc, parts) = state
      List.reverse(&2, Tokens, List.reverse(&2, String, acc) <> parts)
    case +h <> t:
      (acc, parts) = state
      groups_go(t, sep, groups_step(String.eq(h, sep), h, acc, parts))

def chunks(ts: Tokens, sep: String) -> Groups:
  groups_go(ts, sep, (Nil{}, Nil{}))

# Split only at the current nesting level, rejecting unmatched parentheses.
# Literal tokens are opaque, so punctuation inside a string is never a delimiter.
def balanced_go(ts: Tokens, +sep: String, depth: Nat, state: Tokens & Groups) -> M.Checked(Groups):
  match ts depth:
    case Nil{} 0n:
      (acc, parts) = state
      Done{List.reverse(&2, Tokens, List.reverse(&2, String, acc) <> parts)}
    case Nil{} _: Fail{"unclosed parenthesis"}
    case "(" <> t n:
      (acc, parts) = state
      balanced_go(t, sep, 1n+n, ("(" <> acc, parts))
    case ")" <> _ 0n: Fail{"unexpected closing parenthesis"}
    case ")" <> t 1n+n:
      (acc, parts) = state
      balanced_go(t, sep, n, (")" <> acc, parts))
    case +h <> t 0n:
      (acc, parts) = state
      balanced_go(t, sep, 0n, groups_step(String.eq(h, sep), h, acc, parts))
    case h <> t 1n+n:
      (acc, parts) = state
      balanced_go(t, sep, 1n+n, (h <> acc, parts))

def balanced_chunks(ts: Tokens, sep: String) -> M.Checked(Groups):
  balanced_go(ts, sep, 0n, (Nil{}, Nil{}))

# Depth-0 single split, checking balanced parentheses up to the split point.
def split_top_go(ts: Tokens, +sep: String, depth: Nat, acc: Tokens, found: Bool) -> M.Checked(Split):
  match ts depth found:
    case rest _ True{}: Done{Split{List.reverse(&2, String, acc), rest, True{}}}
    case Nil{} 0n False{}: Done{Split{List.reverse(&2, String, acc), Nil{}, False{}}}
    case Nil{} _ False{}: Fail{"unclosed parenthesis"}
    case "(" <> t n False{}: split_top_go(t, sep, 1n+n, "(" <> acc, False{})
    case ")" <> _ 0n False{}: Fail{"unexpected closing parenthesis"}
    case ")" <> t 1n+n False{}: split_top_go(t, sep, n, ")" <> acc, False{})
    case +h <> t 0n False{}:
      +hit = String.eq(h, sep)
      split_top_go(t, sep, 0n, keep_before(hit, h, acc), hit)
    case h <> t 1n+n False{}: split_top_go(t, sep, 1n+n, h <> acc, False{})

def split_at_top(ts: Tokens, sep: String) -> M.Checked(Split):
  split_top_go(ts, sep, 0n, Nil{}, False{})

# Consume tokens right after an opening "(" until its matching ")".
def take_paren_go(ts: Tokens, depth: Nat, acc: Tokens) -> M.Checked(Split):
  match ts depth:
    case Nil{} _: Fail{"unclosed parenthesis"}
    case "(" <> t n: take_paren_go(t, 1n+n, "(" <> acc)
    case ")" <> t 0n: Done{Split{List.reverse(&2, String, acc), t, True{}}}
    case ")" <> t 1n+n: take_paren_go(t, n, ")" <> acc)
    case h <> t n: take_paren_go(t, n, h <> acc)

def take_paren(ts: Tokens) -> M.Checked(Split):
  take_paren_go(ts, 0n, Nil{})

type TopSplit is Data:
  TopSplit{before: Tokens, hit: String, after: Tokens, found: Bool}

def split_any_go(ts: Tokens, +seps: Tokens, depth: Nat, acc: Tokens, found: Maybe<&2, String>) -> M.Checked(TopSplit):
  match ts depth found:
    case rest _ Some{kw}: Done{TopSplit{List.reverse(&2, String, acc), kw, rest, True{}}}
    case Nil{} 0n None{}: Done{TopSplit{List.reverse(&2, String, acc), "", Nil{}, False{}}}
    case Nil{} _ None{}: Fail{"unclosed parenthesis"}
    case "(" <> t n None{}: split_any_go(t, seps, 1n+n, "(" <> acc, None{})
    case ")" <> _ 0n None{}: Fail{"unexpected closing parenthesis"}
    case ")" <> t 1n+n None{}: split_any_go(t, seps, n, ")" <> acc, None{})
    case +h <> t 0n None{}:
      +hit = List.contains(~String, ~String.eq, seps, h)
      split_any_go(t, seps, 0n, keep_before(hit, h, acc), Bool.pick(Maybe<&2, String>, hit, Some{h}, None{}))
    case h <> t 1n+n None{}: split_any_go(t, seps, 1n+n, h <> acc, None{})

def split_at_top_any(ts: Tokens, seps: Tokens) -> M.Checked(TopSplit):
  split_any_go(ts, seps, 0n, Nil{}, None{})

# ---- Unquoting SQL string literals and recognizing typed numeric/hex literals ----

def unquote_go(s: String, acc: String) -> Maybe<&2, String>:
  match s:
    case SNil{}: None{}
    case SCon{Chr{39}, SNil{}}: Some{String.reverse(acc)}
    case SCon{Chr{39}, SCon{Chr{39}, rest}}: unquote_go(rest, SCon{Chr{39}, acc})
    case SCon{Chr{39}, _}: None{}
    case SCon{c, rest}: unquote_go(rest, SCon{c, acc})

def unquote_string(raw: String) -> Maybe<&2, String>:
  match raw:
    case SCon{Chr{39}, rest}: unquote_go(rest, "")
    case _: None{}

def hex_char(+code: U32) -> Bool:
  (U32.is_ge(code, 48) && U32.is_le(code, 57))
    || (U32.is_ge(code, 97) && U32.is_le(code, 102))
    || (U32.is_ge(code, 65) && U32.is_le(code, 70))

def all_hex_even(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{Chr{a}, SCon{Chr{b}, rest}}: hex_char(a) && hex_char(b) && all_hex_even(rest)
    case SCon{_, SNil{}}: False{}

def hex_literal_body(raw: Maybe<&2, String>) -> Maybe<&2, String>:
  match raw:
    case Some{+s}: Bool.pick(Maybe<&2, String>, all_hex_even(s), Some{s}, None{})
    case None{}: None{}

def hex_blob_literal(ts: Tokens) -> Maybe<&2, String>:
  match ts:
    case [tag, raw]:
      Bool.pick(Maybe<&2, String>, String.eq(tag, "x"), hex_literal_body(unquote_string(raw)), None{})
    case _: None{}

# Reassemble numeric literal token sequences like ["3", ".", "14"], ["1e", "-", "5"],
# ["3", ".", "14e", "+", "2"], [".", "5"], etc.
def is_exp_sign(+s: String) -> Bool:
  String.eq(s, "+") || String.eq(s, "-")

def ends_with_e(s: String) -> Bool:
  String.ends_with(s, "e")

def numeric_unsigned(ts: Tokens) -> Maybe<&2, String>:
  match ts:
    case [a]: Some{a}
    case [+a, +b]:
      Bool.pick(Maybe<&2, String>, String.eq(a, "."), Some{"." ++ b},
        Bool.pick(Maybe<&2, String>, String.eq(b, "."), Some{a ++ "."}, None{}))
    case [+a, +b, +c]:
      Bool.pick(Maybe<&2, String>, String.eq(b, "."), Some{a ++ "." ++ c},
        Bool.pick(Maybe<&2, String>, ends_with_e(a) && is_exp_sign(b) && digits(c),
          Some{a ++ b ++ c}, None{}))
    case [+a, +b, +c, +d]:
      Bool.pick(Maybe<&2, String>, String.eq(a, ".") && ends_with_e(b) && is_exp_sign(c) && digits(d),
        Some{"." ++ b ++ c ++ d}, None{})
    case [+a, +b, +c, +d, +e]:
      Bool.pick(Maybe<&2, String>, String.eq(b, ".") && ends_with_e(c) && is_exp_sign(d) && digits(e),
        Some{a ++ "." ++ c ++ d ++ e}, None{})
    case _: None{}

def prepend_sign(sign: String, r: Maybe<&2, String>) -> Maybe<&2, String>:
  match r:
    case Some{s}: Some{sign ++ s}
    case None{}: None{}

def numeric_text(ts: Tokens) -> Maybe<&2, String>:
  match ts:
    case Nil{}: None{}
    case +h <> +rest:
      Bool.pick(Maybe<&2, String>, String.eq(h, "+"), prepend_sign("+", numeric_unsigned(rest)),
        Bool.pick(Maybe<&2, String>, String.eq(h, "-"), prepend_sign("-", numeric_unsigned(rest)),
          numeric_unsigned(h <> rest)))
