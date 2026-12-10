import unicode

func $F_0(lowercaseMappingStep)*(s: RtString, pos, limit: int32): int32 =
  when use16BitString: return 1
  else:
    var next = int(pos)
    var c: Rune
    fastRuneAt(s, next, c)
    return int32(next - pos)
