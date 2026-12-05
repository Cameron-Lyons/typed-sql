# Pure PostgreSQL DATABASE_URL parser (postgres:// and postgresql://).
import Base

def Checked(-A: Data) -> Data:
  Result<&2, &2, String, A>

def Checked.pure(-A: Data, value: A) -> Checked(A):
  Done{value}

def Checked.bind(-A: Data, -B: Data, r: Checked(A), next: A -> Checked(B)) -> Checked(B):
  match r:
    case Done{x}: next(x)
    case Fail{msg}: Fail{msg}

def require(ok: Bool, reason: String) -> Checked(Unit):
  match ok:
    case True{}: Done{Unit{}}
    case False{}: Fail{reason}

type PgUrl is Data:
  PgUrl{
    host: String,
    port: U32,
    tls: Bool,
    user: String,
    password: String,
    database: String,
    timeout_ms: U32,
    is_unix: Bool
  }

def hex_digit(+c: Char) -> Maybe<&2, U32>:
  +code = Char.to_u32(c)
  is_num = U32.is_ge(code, 48) && U32.is_le(code, 57)
  is_upper = U32.is_ge(code, 65) && U32.is_le(code, 70)
  is_lower = U32.is_ge(code, 97) && U32.is_le(code, 102)
  Bool.pick(Maybe<&2, U32>, is_num, Some{(code - 48 : U32)},
    Bool.pick(Maybe<&2, U32>, is_upper, Some{(code - 55 : U32)},
      Bool.pick(Maybe<&2, U32>, is_lower, Some{(code - 87 : U32)}, None{})))

def hex_byte_of(hi_opt: Maybe<&2, U32>, lo_opt: Maybe<&2, U32>) -> Checked(U32):
  match hi_opt lo_opt:
    case Some{hi} Some{lo}:
      +byte = ((hi * 16 : U32) + lo : U32)
      do Checked<U32>:
        require(U32.is_ne(byte, 0), "NUL byte (%00) is not allowed in DATABASE_URL")
        return byte
    case _ _: Fail{"invalid percent-encoding in DATABASE_URL"}

def hex_byte(a: Char, b: Char) -> Checked(U32):
  hex_byte_of(hex_digit(a), hex_digit(b))

# Strict incremental UTF-8 decoder for percent-encoded byte sequences.
type Utf8Dec is Data:
  Utf8Dec{need: U32, lo: U32, hi: U32, cp: U32, out: String}

def utf8_lead_4(+b: U32, out: String) -> Checked(Utf8Dec):
  lo = Bool.pick(U32, U32.is_eq(b, 240), 144, 128)
  hi = Bool.pick(U32, U32.is_eq(b, 244), 143, 191)
  Done{Utf8Dec{3, lo, hi, (b - 240 : U32), out}}

def utf8_lead_3(+b: U32, out: String) -> Checked(Utf8Dec):
  lo = Bool.pick(U32, U32.is_eq(b, 224), 160, 128)
  hi = Bool.pick(U32, U32.is_eq(b, 237), 159, 191)
  Done{Utf8Dec{2, lo, hi, (b - 224 : U32), out}}

def utf8_lead_of(is_ascii: Bool, is_2: Bool, is_3: Bool, is_4: Bool, b: U32, out: String) -> Checked(Utf8Dec):
  match is_ascii is_2 is_3 is_4:
    case True{} _ _ _: Done{Utf8Dec{0, 128, 191, 0, SCon{Chr{b}, out}}}
    case False{} True{} _ _: Done{Utf8Dec{1, 128, 191, (b - 192 : U32), out}}
    case False{} False{} True{} _: utf8_lead_3(b, out)
    case False{} False{} False{} True{}: utf8_lead_4(b, out)
    case _ _ _ _: Fail{"invalid UTF-8 percent-encoding in DATABASE_URL"}

def utf8_lead(+b: U32, out: String) -> Checked(Utf8Dec):
  utf8_lead_of(U32.is_lt(b, 128), U32.is_ge(b, 194) && U32.is_le(b, 223),
    U32.is_ge(b, 224) && U32.is_le(b, 239), U32.is_ge(b, 240) && U32.is_le(b, 244), b, out)

def utf8_cont_step(need: U32, next_cp: U32, out: String) -> Checked(Utf8Dec):
  match need:
    case 1: Done{Utf8Dec{0, 128, 191, 0, SCon{Chr{next_cp}, out}}}
    case n: Done{Utf8Dec{(n - 1 : U32), 128, 191, next_cp, out}}

def utf8_cont_ok(ok: Bool, need: U32, cp: U32, b: U32, out: String) -> Checked(Utf8Dec):
  match ok:
    case False{}: Fail{"invalid UTF-8 percent-encoding in DATABASE_URL"}
    case True{}: utf8_cont_step(need, ((cp * 64 : U32) + (b - 128 : U32) : U32), out)

def utf8_byte(st: Utf8Dec, +b: U32) -> Checked(Utf8Dec):
  match st:
    case Utf8Dec{0, _, _, _, out}: utf8_lead(b, out)
    case Utf8Dec{need, lo, hi, cp, out}:
      utf8_cont_ok(U32.is_ge(b, lo) && U32.is_le(b, hi), need, cp, b, out)

def utf8_char(st: Utf8Dec, +c: Char) -> Checked(Utf8Dec):
  match st:
    case Utf8Dec{0, _, _, _, out}:
      do Checked<Utf8Dec>:
        require(U32.is_ne(Char.to_u32(c), 0), "NUL character is not allowed in DATABASE_URL")
        return Utf8Dec{0, 128, 191, 0, SCon{c, out}}
    case _: Fail{"incomplete UTF-8 percent-encoding in DATABASE_URL"}

def utf8_finish(st: Utf8Dec) -> Checked(String):
  match st:
    case Utf8Dec{0, _, _, _, out}: Done{String.reverse(out)}
    case _: Fail{"incomplete UTF-8 percent-encoding in DATABASE_URL"}

def pct_decode_go(s: String, st: Utf8Dec) -> Checked(String):
  match s:
    case SNil{}: utf8_finish(st)
    case SCon{'%', SCon{a, SCon{b, rest}}}:
      do Checked<String>:
        byte : U32 <- hex_byte(a, b)
        next : Utf8Dec <- utf8_byte(st, byte)
        pct_decode_go(rest, next)
    case SCon{'%', _}: Fail{"incomplete percent-encoding in DATABASE_URL"}
    case SCon{c, rest}:
      do Checked<String>:
        next : Utf8Dec <- utf8_char(st, c)
        pct_decode_go(rest, next)

def pct_decode(s: String) -> Checked(String):
  pct_decode_go(s, Utf8Dec{0, 128, 191, 0, ""})

type Split2 is Data:
  NoSplit{}
  SplitAt{left: String, right: String}

def split_step(hit: Bool, c: Char, acc: String) -> Bool & String:
  match hit:
    case True{}: (True{}, acc)
    case False{}: (False{}, SCon{c, acc})

def split_first_go(s: String, +sep: Char, state: Bool & String) -> Split2:
  match s state:
    case rest Tuple{True{}, acc}: SplitAt{String.reverse(acc), rest}
    case SNil{} Tuple{False{}, _}: NoSplit{}
    case SCon{+c, rest} Tuple{False{}, acc}:
      split_first_go(rest, sep, split_step(Char.is_eq(c, sep), c, acc))

def split_first(s: String, sep: Char) -> Split2:
  split_first_go(s, sep, (False{}, ""))

def split_last_of(r: Split2) -> Split2:
  match r:
    case NoSplit{}: NoSplit{}
    case SplitAt{rev_right, rev_left}: SplitAt{String.reverse(rev_left), String.reverse(rev_right)}

def split_last(s: String, sep: Char) -> Split2:
  split_last_of(split_first(String.reverse(s), sep))

def strip_scheme_of(r: Split2) -> Checked(String):
  match r:
    case SplitAt{raw_scheme, SCon{'/', SCon{'/', rest}}}:
      +scheme = String.to_lower(raw_scheme)
      do Checked<String>:
        require(String.eq(scheme, "postgres") || String.eq(scheme, "postgresql"),
          "unsupported DATABASE_URL scheme (expected postgres:// or postgresql://)")
        return rest
    case _: Fail{"invalid DATABASE_URL (expected postgres:// or postgresql://)"}

def strip_scheme(url: String) -> Checked(String):
  strip_scheme_of(split_first(url, ':'))

def parse_port_of(parsed: Maybe<&2, U32>) -> Checked(U32):
  match parsed:
    case Some{+n}:
      do Checked<U32>:
        require(U32.is_gt(n, 0) && U32.is_le(n, 65535), "DATABASE_URL port must be from 1 to 65535")
        return n
    case None{}: Fail{"DATABASE_URL port must be from 1 to 65535"}

def parse_port(raw: String) -> Checked(U32):
  parse_port_of(U32.read(raw))

def parse_timeout_of(parsed: Maybe<&2, U32>) -> Checked(U32):
  match parsed:
    case Some{+secs}:
      do Checked<U32>:
        require(U32.is_le(secs, 4294967), "DATABASE_URL connect_timeout must be from 0 to 4294967 seconds")
        return (secs * 1000 : U32)
    case None{}: Fail{"DATABASE_URL connect_timeout must be from 0 to 4294967 seconds"}

def parse_timeout_secs(raw: String) -> Checked(U32):
  parse_timeout_of(U32.read(raw))

def parse_sslmode(+raw: String) -> Checked(Bool):
  Bool.pick(Checked(Bool), String.eq(raw, "verify-full"), Done{True{}},
    Bool.pick(Checked(Bool), String.eq(raw, "disable"), Done{False{}},
      Fail{"DATABASE_URL sslmode must be verify-full or disable"}))

def valid_host_chars(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{+c, rest}:
      +code = Char.to_u32(c)
      U32.is_gt(code, 32) && U32.is_ne(code, 127) && valid_host_chars(rest)

def valid_ipv6_char(+c: Char) -> Bool:
  +code = Char.to_u32(c)
  (U32.is_ge(code, 48) && U32.is_le(code, 57))
    || (U32.is_ge(code, 65) && U32.is_le(code, 70))
    || (U32.is_ge(code, 97) && U32.is_le(code, 102))
    || U32.is_eq(code, 58) # ':'
    || U32.is_eq(code, 46) # '.'

def valid_ipv6_chars(s: String) -> Bool:
  match s:
    case SNil{}: True{}
    case SCon{c, rest}: valid_ipv6_char(c) && valid_ipv6_chars(rest)

type HostPort is Data:
  HostPort{host: String, port: Maybe<&2, U32>}

def parse_ipv6_after(host: String, after: String) -> Checked(HostPort):
  match after:
    case SNil{}: Done{HostPort{host, None{}}}
    case SCon{':', port_str}:
      do Checked<HostPort>:
        port : U32 <- parse_port(port_str)
        return HostPort{host, Some{port}}
    case _: Fail{"unexpected characters after IPv6 host in DATABASE_URL"}

def parse_ipv6_of(r: Split2) -> Checked(HostPort):
  match r:
    case NoSplit{}: Fail{"unterminated IPv6 bracket in DATABASE_URL"}
    case SplitAt{+raw_host, after}:
      do Checked<HostPort>:
        require(Bool.not(String.is_empty(raw_host)), "empty IPv6 host in DATABASE_URL")
        require(valid_ipv6_chars(raw_host) && String.contains(raw_host, ":"), "invalid IPv6 address in DATABASE_URL")
        parse_ipv6_after(raw_host, after)

def parse_ipv6_host(rest: String) -> Checked(HostPort):
  parse_ipv6_of(split_first(rest, ']'))

def parse_plain_split(raw: String, r: Split2) -> Checked(HostPort):
  match r:
    case NoSplit{}:
      do Checked<HostPort>:
        +host : String <- pct_decode(raw)
        require(valid_host_chars(host), "invalid character in DATABASE_URL host")
        return HostPort{host, None{}}
    case SplitAt{raw_host, +port_str}:
      do Checked<HostPort>:
        require(Bool.not(String.contains(port_str, ":")), "enclose IPv6 addresses in brackets [...] in DATABASE_URL")
        +host : String <- pct_decode(raw_host)
        require(valid_host_chars(host), "invalid character in DATABASE_URL host")
        port : U32 <- parse_port(port_str)
        return HostPort{host, Some{port}}

def parse_plain_hostport(+raw: String) -> Checked(HostPort):
  do Checked<HostPort>:
    require(Bool.not(String.contains(raw, "]")), "unexpected ']' in DATABASE_URL host")
    require(Bool.not(String.contains(raw, "[")), "unexpected '[' in DATABASE_URL host")
    parse_plain_split(raw, split_first(raw, ':'))

def parse_hostport(raw: String) -> Checked(HostPort):
  match raw:
    case SNil{}: Done{HostPort{"", None{}}}
    case SCon{'[', rest}: parse_ipv6_host(rest)
    case SCon{c, rest}: parse_plain_hostport(SCon{c, rest})

type UserInfo is Data:
  UserInfo{user: String, password: String}

def parse_userinfo_of(raw: String, r: Split2) -> Checked(UserInfo):
  match r:
    case NoSplit{}:
      do Checked<UserInfo>:
        user : String <- pct_decode(raw)
        return UserInfo{user, ""}
    case SplitAt{raw_user, raw_pass}:
      do Checked<UserInfo>:
        user : String <- pct_decode(raw_user)
        pass : String <- pct_decode(raw_pass)
        return UserInfo{user, pass}

def parse_userinfo(raw: String) -> Checked(UserInfo):
  match raw:
    case SNil{}: Done{UserInfo{"", ""}}
    case SCon{c, rest}:
      +s : String = SCon{c, rest}
      parse_userinfo_of(s, split_first(s, ':'))

type Authority is Data:
  Authority{user: String, password: String, host: String, port: Maybe<&2, U32>}

def mk_authority_plain(hp: HostPort) -> Authority:
  HostPort{host, port} = hp
  Authority{"", "", host, port}

def mk_authority_ui(ui: UserInfo, hp: HostPort) -> Authority:
  UserInfo{user, pass} = ui
  HostPort{host, port} = hp
  Authority{user, pass, host, port}

def parse_authority_of(raw: String, r: Split2) -> Checked(Authority):
  match r:
    case NoSplit{}:
      do Checked<Authority>:
        hp : HostPort <- parse_hostport(raw)
        return mk_authority_plain(hp)
    case SplitAt{raw_ui, raw_hp}:
      do Checked<Authority>:
        ui : UserInfo <- parse_userinfo(raw_ui)
        hp : HostPort <- parse_hostport(raw_hp)
        return mk_authority_ui(ui, hp)

def parse_authority(+raw: String) -> Checked(Authority):
  parse_authority_of(raw, split_last(raw, '@'))

type QueryOpts is Data:
  QueryOpts{
    host: Maybe<&2, String>,
    port: Maybe<&2, U32>,
    sslmode: Maybe<&2, Bool>,
    user: Maybe<&2, String>,
    password: Maybe<&2, String>,
    dbname: Maybe<&2, String>,
    timeout_ms: Maybe<&2, U32>
  }

def empty_opts() -> QueryOpts:
  QueryOpts{None{}, None{}, None{}, None{}, None{}, None{}, None{}}

def opt_kind(+key: String) -> U32:
  Bool.pick(U32, String.eq(key, "host"), 1,
    Bool.pick(U32, String.eq(key, "port"), 2,
      Bool.pick(U32, String.eq(key, "sslmode"), 3,
        Bool.pick(U32, String.eq(key, "user"), 4,
          Bool.pick(U32, String.eq(key, "password"), 5,
            Bool.pick(U32, String.eq(key, "dbname"), 6,
              Bool.pick(U32, String.eq(key, "connect_timeout"), 7,
                Bool.pick(U32, String.eq(key, "application_name"), 8, 0))))))))

def apply_opt_kind(opts: QueryOpts, kind: U32, key: String, +val: String) -> Checked(QueryOpts):
  match opts kind:
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 1:
      do Checked<QueryOpts>:
        require(Bool.not(String.is_empty(val)), "DATABASE_URL host parameter cannot be empty")
        require(valid_host_chars(val), "invalid character in DATABASE_URL host parameter")
        return QueryOpts{Some{val}, port, sslmode, user, password, dbname, timeout_ms}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 2:
      do Checked<QueryOpts>:
        p : U32 <- parse_port(val)
        return QueryOpts{host, Some{p}, sslmode, user, password, dbname, timeout_ms}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 3:
      do Checked<QueryOpts>:
        tls : Bool <- parse_sslmode(val)
        return QueryOpts{host, port, Some{tls}, user, password, dbname, timeout_ms}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 4:
      Done{QueryOpts{host, port, sslmode, Some{val}, password, dbname, timeout_ms}}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 5:
      Done{QueryOpts{host, port, sslmode, user, Some{val}, dbname, timeout_ms}}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 6:
      Done{QueryOpts{host, port, sslmode, user, password, Some{val}, timeout_ms}}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 7:
      do Checked<QueryOpts>:
        ms : U32 <- parse_timeout_secs(val)
        return QueryOpts{host, port, sslmode, user, password, dbname, Some{ms}}
    case QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms} 8:
      Done{QueryOpts{host, port, sslmode, user, password, dbname, timeout_ms}}
    case _ _:
      Fail{"unsupported DATABASE_URL parameter: " ++ key}

def apply_opt(opts: QueryOpts, +key: String, val: String) -> Checked(QueryOpts):
  apply_opt_kind(opts, opt_kind(key), key, val)

def parse_query_pair_of(r: Split2, opts: QueryOpts) -> Checked(QueryOpts):
  match r:
    case NoSplit{}: Fail{"expected key=value in DATABASE_URL query"}
    case SplitAt{raw_k, raw_v}:
      do Checked<QueryOpts>:
        k : String <- pct_decode(raw_k)
        v : String <- pct_decode(raw_v)
        apply_opt(opts, k, v)

def parse_query_pair(pair: String, opts: QueryOpts) -> Checked(QueryOpts):
  match pair:
    case SNil{}: Done{opts}
    case SCon{c, rest}: parse_query_pair_of(split_first(SCon{c, rest}, '='), opts)

def parse_query_pairs(pairs: List<&2, String>, opts: QueryOpts) -> Checked(QueryOpts):
  match pairs:
    case Nil{}: Done{opts}
    case pair <> rest:
      do Checked<QueryOpts>:
        next : QueryOpts <- parse_query_pair(pair, opts)
        parse_query_pairs(rest, next)

def parse_query(raw: Maybe<&2, String>) -> Checked(QueryOpts):
  match raw:
    case None{}: Done{empty_opts()}
    case Some{SNil{}}: Done{empty_opts()}
    case Some{q}: parse_query_pairs(String.split(q, '&'), empty_opts())

def parse_db_path(+raw_path: String) -> Checked(String):
  do Checked<String>:
    require(Bool.not(String.contains(raw_path, "/")), "unexpected '/' in DATABASE_URL database name (percent-encode as %2F)")
    pct_decode(raw_path)

def pick_nonempty(opt: Maybe<&2, String>, +primary: String, fallback: String) -> String:
  match opt:
    case Some{+v}: Bool.pick(String, String.is_empty(v), Bool.pick(String, String.is_empty(primary), fallback, primary), v)
    case None{}: Bool.pick(String, String.is_empty(primary), fallback, primary)

def pick_opt_or(opt: Maybe<&2, String>, fallback: String) -> String:
  match opt:
    case Some{v}: v
    case None{}: fallback

def pick_port(opt_p: Maybe<&2, U32>, auth_p: Maybe<&2, U32>) -> U32:
  match opt_p auth_p:
    case Some{p} _: p
    case None{} Some{p}: p
    case None{} None{}: 5432

def resolve_tls(is_unix: Bool, sslmode: Maybe<&2, Bool>) -> Checked(Bool):
  match is_unix sslmode:
    case True{} None{}: Done{False{}}
    case True{} Some{False{}}: Done{False{}}
    case True{} Some{True{}}: Fail{"sslmode=verify-full is not supported for Unix domain sockets"}
    case False{} None{}: Done{True{}}
    case False{} Some{tls}: Done{tls}

def strip_trailing_slashes_rev(s: String) -> String:
  match s:
    case SCon{'/', SCon{c, rest}}: strip_trailing_slashes_rev(SCon{c, rest})
    case other: other

def strip_trailing_slashes(s: String) -> String:
  String.reverse(strip_trailing_slashes_rev(String.reverse(s)))

def basename_of(path: String, r: Split2) -> String:
  match r:
    case SplitAt{_, name}: name
    case NoSplit{}: path

def basename(+path: String) -> String:
  basename_of(path, split_last(path, '/'))

def unix_socket_of(is_abs: Bool, host: String, +port: U32) -> Maybe<&2, String>:
  match is_abs:
    case False{}: None{}
    case True{}:
      +trimmed = strip_trailing_slashes(host)
      +base = basename(trimmed)
      direct = String.starts_with(base, ".s.PGSQL.") || String.ends_with(base, ".sock")
      dir_path = Bool.pick(String, String.eq(trimmed, "/"),
        "/.s.PGSQL." ++ U32.show(port),
        trimmed ++ "/.s.PGSQL." ++ U32.show(port))
      Some{Bool.pick(String, direct, trimmed, dir_path)}

# Resolve a PostgreSQL Unix socket host path (either a directory like
# /var/run/postgresql or an explicit socket file like /tmp/.s.PGSQL.5432).
def unix_socket_path(+host: String, port: U32) -> Maybe<&2, String>:
  unix_socket_of(String.starts_with(host, "/"), host, port)

type UrlParts is Data:
  UrlParts{raw_auth: String, raw_path: String, maybe_q: Maybe<&2, String>}

def split_auth_of(before_q: String, maybe_q: Maybe<&2, String>, r: Split2) -> UrlParts:
  match r:
    case NoSplit{}: UrlParts{before_q, "", maybe_q}
    case SplitAt{auth, path}: UrlParts{auth, path, maybe_q}

def split_query_of(+rest: String, r: Split2) -> UrlParts:
  match r:
    case NoSplit{}: split_auth_of(rest, None{}, split_first(rest, '/'))
    case SplitAt{+before_q, q}: split_auth_of(before_q, Some{q}, split_first(before_q, '/'))

def split_url_parts(+rest: String) -> UrlParts:
  split_query_of(rest, split_first(rest, '?'))

def finish_url(auth: Authority, path_db: String, opts: QueryOpts) -> Checked(PgUrl):
  Authority{a_user, a_pass, a_host, a_port} = auth
  QueryOpts{q_host, q_port, q_ssl, q_user, q_pass, q_db, q_ms} = opts
  +final_host = pick_nonempty(q_host, a_host, "localhost")
  +is_unix = String.starts_with(final_host, "/")
  final_port = pick_port(q_port, a_port)
  +final_user = pick_nonempty(q_user, a_user, "postgres")
  final_pass = pick_opt_or(q_pass, a_pass)
  final_db = pick_nonempty(q_db, path_db, final_user)
  final_ms = Maybe.default(&2, U32, q_ms, 10000)
  do Checked<PgUrl>:
    final_tls : Bool <- resolve_tls(is_unix, q_ssl)
    return PgUrl{final_host, final_port, final_tls, final_user, final_pass, final_db, final_ms, is_unix}

def parse_parts(parts: UrlParts) -> Checked(PgUrl):
  UrlParts{raw_auth, raw_path, maybe_q} = parts
  do Checked<PgUrl>:
    auth : Authority <- parse_authority(raw_auth)
    path_db : String <- parse_db_path(raw_path)
    opts : QueryOpts <- parse_query(maybe_q)
    finish_url(auth, path_db, opts)

def parse(+url: String) -> Checked(PgUrl):
  do Checked<PgUrl>:
    require(Bool.not(String.contains(url, "#")), "DATABASE_URL fragments (#) are not supported; percent-encode # as %23")
    rest : String <- strip_scheme(url)
    parse_parts(split_url_parts(rest))
