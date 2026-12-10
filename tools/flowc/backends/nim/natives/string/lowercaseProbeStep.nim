import unicode

func $F_0(lowercaseProbeStep)*(s: RtString, pos, count: int32): int32 =
  when use16BitString: return count
  else:
    var next = int(pos)
    var c: Rune
    fastRuneAt(s, next, c)
    return int32(next - pos)
