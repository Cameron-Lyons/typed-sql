# Pure row, cell, SQL value, parameter, and decoding types shared by decode.bend and runtime.bend.
import Base
import bend-kit-f64@0.1.4.0/f64.bend as Float

def Cell() -> Data:
  Maybe<&2, String>

def Row() -> Data:
  List<&2, Cell>

def Rows() -> Data:
  List<&2, Row>

def Checked(-A: Data) -> Data:
  Result<&2, &2, String, A>

# IEEE 754 binary64 floating-point value stored as two U32 limbs (hi and lo).
def Real() -> Data:
  Float.F64

# Binary byte sequence where each U32 is an octet in 0..255.
type Blob is Data:
  Blob{bytes: List<&2, U32>}

# Distinct ISO-8601 temporal wrapper types so DATE, TIMESTAMP, TIMESTAMPTZ, and TEXT cannot mix.
type Date is Data:
  Date{iso: String}

type Timestamp is Data:
  Timestamp{iso: String}

type Timestamptz is Data:
  Timestamptz{iso: String}

# Exact decimal string wrapper with validated decimal syntax and no float rounding.
type Decimal is Data:
  Decimal{text: String}

# JSON document wrapper with validated RFC 8259 syntax.
type Json is Data:
  Json{text: String}

# Typed parameter cells for SQLite (text, null, blob, or real) and PostgreSQL (text or null).
type Param is Data:
  NullParam{}
  TextParam{text: String}
  RealParam{value: Float.F64}
  BlobParam{bytes: List<&2, U32>}
  BadParam{message: String}

def Params() -> Data:
  List<&2, Param>

# Expected column storage type for PostgreSQL OID validation and result width checks.
type ColType is Data:
  ColInt{}
  ColText{}
  ColBool{}
  ColReal{}
  ColBlob{}
  ColDate{}
  ColTimestamp{}
  ColTimestamptz{}
  ColDecimal{}
  ColJson{}

def ColTypes() -> Data:
  List<&2, ColType>
