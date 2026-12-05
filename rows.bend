# Pure row, cell, and checked-decoding types shared by decode.bend and runtime.bend.
import Base

def Cell() -> Data:
  Maybe<&2, String>

def Row() -> Data:
  List<&2, Cell>

def Rows() -> Data:
  List<&2, Row>

def Checked(-A: Data) -> Data:
  Result<&2, &2, String, A>
