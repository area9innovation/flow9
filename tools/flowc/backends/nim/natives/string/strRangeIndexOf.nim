#  native strRangeIndexOf : (string, string, int, int) -> int = Native.strRangeIndexOf;

from strutils import find

func $F_0(strRangeIndexOf)*(s : RtString, sub : RtString, start : int32, aend0 : int32) : int32 =
  if start < 0 or (aend0 >= 0 and start > aend0): return -1
  if sub.len == 0:
    return if rt_has_utf16_units(s, start): start else: -1
  let aend = if aend0 < 0: s.len else: min(int(aend0), s.len)
  if sub.len > aend - start: return -1
  when use16BitString:
    for i in int(start) .. aend - sub.len:
      var j = 0
      while j < sub.len and s[i + j] == sub[j]: inc j
      if j == sub.len: return int32(i)
    return -1i32
  else:
    return int32(find(s, sub, start, aend - 1))
