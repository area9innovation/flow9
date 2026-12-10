func $F_0(strRangeHasUtf16Units)*(s: RtString, units: int32): bool =
  return rt_has_utf16_units(s, units)
