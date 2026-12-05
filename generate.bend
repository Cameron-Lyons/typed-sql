import Base
import ./model.bend as M

def bend_type(kind: M.SqlType) -> String:
  match kind:
    case M.SqlInt{}: "D.I64"
    case M.SqlText{}: "String"
    case M.SqlBool{}: "Bool"
    case M.SqlReal{}: "D.F64"
    case M.SqlBlob{}: "D.Blob"
    case M.SqlDate{}: "D.Date"
    case M.SqlTimestamp{}: "D.Timestamp"
    case M.SqlTimestamptz{}: "D.Timestamptz"
    case M.SqlDecimal{}: "D.Decimal"
    case M.SqlJson{}: "D.Json"

def codec(kind: M.SqlType) -> String:
  match kind:
    case M.SqlInt{}: "int"
    case M.SqlText{}: "text"
    case M.SqlBool{}: "bool"
    case M.SqlReal{}: "real"
    case M.SqlBlob{}: "blob"
    case M.SqlDate{}: "date"
    case M.SqlTimestamp{}: "timestamp"
    case M.SqlTimestamptz{}: "timestamptz"
    case M.SqlDecimal{}: "decimal"
    case M.SqlJson{}: "json"

def push_char_quoted(plain: Bool, is_quote: Bool, c: Char, acc: String) -> String:
  match plain:
    case True{}: SCon{c, acc}
    case False{}:
      match is_quote:
        case True{}: SCon{'"', SCon{'\\', acc}}
        case False{}: String.reverse.go(Char.quote(34, c), acc)

def push_quoted_go(s: String, acc: String) -> String:
  match s:
    case SNil{}: SCon{'"', acc}
    case SCon{+c, t}:
      +code = Char.to_u32(c)
      plain = U32.is_ge(code, 32) && U32.is_lt(code, 127) && U32.is_ne(code, 34) && U32.is_ne(code, 92)
      push_quoted_go(t, push_char_quoted(plain, U32.is_eq(code, 34), c, acc))

def push_quoted(s: String, acc: String) -> String:
  push_quoted_go(s, SCon{'"', acc})

def push_field_type(kind: M.SqlType, nullable: Bool, acc: String) -> String:
  match nullable:
    case False{}: M.push(bend_type(kind), acc)
    case True{}: SCon{'>', M.push(bend_type(kind), M.push("Maybe<&2, ", acc))}

def push_sep(sep: Bool, delim: String, acc: String) -> String:
  match sep:
    case True{}: M.push(delim, acc)
    case False{}: acc

# The checker accepts ASCII identifiers. The prefixes also let SQL names like
# "type" appear in the generated Bend module.
def push_declarations_rest(fields: M.Fields, +prefix: String, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{name, kind, nullable} <> rest:
      push_declarations_rest(rest, prefix, push_field_type(kind, nullable, SCon{' ', SCon{':', M.push(name, M.push(prefix, acc))}}))

def push_declarations(fields: M.Fields, +first_prefix: String, rest_prefix: String, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{name, kind, nullable} <> rest:
      push_declarations_rest(rest, rest_prefix, push_field_type(kind, nullable, SCon{' ', SCon{':', M.push(name, M.push(first_prefix, acc))}}))

def push_field_names(fields: M.Fields, +prefix: String, +delim: String, acc: String, sep: Bool) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{name, _, _} <> rest:
      a0 = push_sep(sep, delim, acc)
      push_field_names(rest, prefix, delim, M.push(name, M.push(prefix, a0)), True{})

def push_binding(name: String, kind: M.SqlType, nullable: Bool, acc: String) -> String:
  match nullable:
    case False{}: SCon{')', M.push(name, M.push("(p_", M.push(codec(kind), M.push("D.param_", acc))))}
    case True{}: SCon{')', M.push(name, M.push("_opt(p_", M.push(codec(kind), M.push("D.param_", acc))))}

def push_bindings_rest(fields: M.Fields, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{name, kind, nullable} <> rest:
      push_bindings_rest(rest, push_binding(name, kind, nullable, SCon{' ', SCon{',', acc}}))

def push_bindings(fields: M.Fields, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{name, kind, nullable} <> rest:
      push_bindings_rest(rest, push_binding(name, kind, nullable, acc))

def push_col_type(kind: M.SqlType, acc: String) -> String:
  M.push(codec(kind), M.push("R.col_", acc))

def push_col_types_rest(fields: M.Fields, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{_, kind, _} <> rest:
      push_col_types_rest(rest, push_col_type(kind, SCon{' ', SCon{',', acc}}))

def push_col_types(fields: M.Fields, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{_, kind, _} <> rest:
      push_col_types_rest(rest, push_col_type(kind, acc))

def push_decode_lines(fields: M.Fields, acc: String) -> String:
  match fields:
    case Nil{}: acc
    case M.Field{+name, +kind, +nullable} <> rest:
      read = Bool.pick(String, nullable, "D.nullable", "D.required")
      a1 = M.push(" : ", M.push(name, M.push("        col_", acc)))
      a2 = M.push(" <- ", push_field_type(kind, nullable, a1))
      a3 = M.push("(", M.push(read, a2))
      a4 = M.push(", D.read_", M.push(bend_type(kind), a3))
      a5 = M.push(", ", M.push(codec(kind), a4))
      a6 = M.push(", raw_", push_quoted(name, a5))
      a7 = M.push(")\n", M.push(name, a6))
      push_decode_lines(rest, a7)

def push_row_decoder(+name: String, +cols: M.Fields, acc: String) -> String:
  +record = "Row_" ++ name
  a1 = M.push(" is Data:\n  ", M.push(record, M.push("type ", acc)))
  a2 = M.push("{", M.push(record, a1))
  a3 = M.push("}\n\ndef decode_", push_declarations(cols, "col_", ", col_", a2))
  a4 = M.push("(row: R.Row) -> D.Checked(", M.push(name, a3))
  a5 = M.push("):\n  match row:\n    case ", M.push(record, a4))
  a6 = M.push(" <> Nil{}:\n      do Result<&2, &2, String, ", push_field_names(cols, "raw_", " <> ", a5, False{}))
  a7 = M.push(">:\n", M.push(record, a6))
  a8 = M.push("        return ", push_decode_lines(cols, a7))
  a9 = M.push("{", M.push(record, a8))
  a10 = M.push("}\n    case _: Fail{\"unexpected result row width\"}\n\n", push_field_names(cols, "col_", ", ", a9, False{}))
  a10

def push_guards(bounds: List<&2, String>, acc: String, sep: Bool) -> String:
  match bounds:
    case Nil{}: acc
    case name <> rest:
      a0 = push_sep(sep, " && ", acc)
      a1 = M.push(")", M.push(name, M.push("D.nonnegative(p_", a0)))
      push_guards(rest, a1, True{})

def push_function_body(sqlite: String, pg: String, params: M.Fields, columns: M.Fields,
  +return_type: String, finish: String, +indent: String, acc: String) -> String:
  a1 = M.push(">>:\n", M.push(return_type, M.push("do IO<R.Outcome<", acc)))
  a2 = M.push("  result : R.Outcome<R.Rows> <- R.run_typed(db,\n", M.push(indent, a1))
  a3 = M.push("    ", M.push(indent, a2))
  a4 = M.push(",\n", push_quoted(sqlite, a3))
  a5 = M.push("    ", M.push(indent, a4))
  a6 = M.push(",\n", push_quoted(pg, a5))
  a7 = M.push("    [", M.push(indent, a6))
  a8 = M.push("], [", push_bindings(params, a7))
  a9 = M.push("])\n", push_col_types(columns, a8))
  a10 = M.push("  return ", M.push(indent, a9))
  M.push("\n", M.push(finish, a10))

def push_function_header(name: String, params: M.Fields, param_prefix: String, return_type: String, acc: String) -> String:
  a1 = M.push("(db: R.Db", M.push(name, M.push("def q_", acc)))
  a2 = push_declarations_rest(params, param_prefix, a1)
  M.push(">):\n  ", M.push(return_type, M.push(") -> IO(R.Outcome<", a2)))

def push_function(+name: String, sqlite: String, pg: String, +params: M.Fields, columns: M.Fields,
  +return_type: String, finish: String, bounds: List<&2, String>, acc: String) -> String:
  match bounds:
    case Nil{}:
      a4 = push_function_header(name, params, ", p_", return_type, acc)
      push_function_body(sqlite, pg, params, columns, return_type, finish, "  ", a4)
    case h <> t:
      a4 = push_function_header(name, params, ", +p_", return_type, acc)
      a5 = M.push(",\n    Done{Unit{}}, Fail{", push_guards(h <> t, M.push("valid = Bool.pick(Result<&2, &2, String, Unit>, ", a4), False{}))
      a6 = M.push("})\n  act = do R.Action<", push_quoted(name ++ ": LIMIT and OFFSET must be nonnegative", a5))
      a7 = M.push(">:\n    R.Action.checked(Unit, valid)\n    db => ", M.push(return_type, a6))
      a8 = push_function_body(sqlite, pg, params, columns, return_type, finish, "    ", a7)
      M.push("  act(db)\n", a8)

def push_query(name: String, sqlite: String, pg: String, params: M.Fields, columns: M.Fields, bounds: List<&2, String>, acc: String) -> String:
  match columns:
    case Nil{}:
      +n = name
      push_function(n, sqlite, pg, params, Nil{}, "Unit", "R.decode_command(" ++ String.quote(n) ++ ", result)", bounds, acc)
    case Con{first, rest}:
      +n = name
      +cols : M.Fields = first <> rest
      a1 = push_row_decoder(n, cols, acc)
      push_function(n, sqlite, pg, params, cols,
        "List<&2, Row_" ++ n ++ ">", "R.decode_select(~Row_" ++ n ++ ", ~decode_" ++ n ++ ", " ++ String.quote(n) ++ ", result)", bounds, a1)

def push_queries(items: List<&2, M.Query>, acc: String) -> String:
  match items:
    case Nil{}: acc
    case M.Query{name, sqlite, pg, params, columns, bounds} <> rest:
      push_queries(rest, push_query(name, sqlite, pg, params, columns, bounds, SCon{'\n', acc}))

def emit(items: List<&2, M.Query>, runtime_import: String, decode_import: String) -> String:
  a1 = M.push("# Generated by typed-sql. Edit the source SQL and regenerate.\nimport Base\nimport ", "")
  a2 = M.push(" as R\nimport ", M.push(runtime_import, a1))
  a3 = M.push(" as D\n", M.push(decode_import, a2))
  String.reverse(push_queries(items, a3))
