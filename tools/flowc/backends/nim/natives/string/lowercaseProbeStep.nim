import unicode

func $F_0(lowercaseProbeStep)*(s: RtString, pos, count: int32): int32 =
  # The sole caller, lowercaseBoundary, passes 0 <= pos < s.len and
  # 1 <= count <= s.len - pos. These checks are defensive for direct calls.
  if pos < 0 or pos >= s.len or count <= 0: return 0
  when use16BitString:
    return int32(min(int(count), s.len - int(pos)))
  else:
    # lowercaseBoundary starts at a rune boundary. The proposed count is a
    # hint: advance by one whole rune even when it spans more bytes.
    var next = int(pos)
    var c: Rune
    fastRuneAt(s, next, c)
    return int32(next - pos)
