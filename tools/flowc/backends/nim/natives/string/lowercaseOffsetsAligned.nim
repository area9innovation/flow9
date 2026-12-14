import unicode

func $F_0(lowercaseOffsetsAligned)*(s, lower: RtString): bool =
  if s.len != lower.len: return false
  when not use16BitString:
    # Nim's simple lowercase emits one rune per input rune. Compare the actual
    # byte boundaries once before using direct offsets for the replacement.
    var pos = 0
    while pos < s.len:
      if ord(s[pos]) < 128 and ord(lower[pos]) < 128:
        inc pos
      else:
        var nextLower = pos
        var c: Rune
        fastRuneAt(s, pos, c)
        fastRuneAt(lower, nextLower, c)
        if pos != nextLower: return false
  return true
