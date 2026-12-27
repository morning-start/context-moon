///|
/// Pack selected lines into whole-line text within a UTF-8 byte budget.
pub fn pack_lines(lines : Array[String], budget : Int64) -> String {
  let sb = StringBuilder()
  let mut used : Int64 = 0L
  for line in lines {
    let size = @utf8.encode(line).length().to_int64()
    let cost = size + (if used > 0L { 1L } else { 0L })
    if used + cost > budget {
      continue
    }
    if used > 0L {
      sb.write_char('\n')
    }
    for ch in line {
      sb.write_char(ch)
    }
    used += cost
  }
  sb.to_string()
}
