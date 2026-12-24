// haxe -cp platforms/common/haxe -cp tests/haxe -main Utf16LengthTest --interp
// haxe -cp platforms/common/haxe -cp tests/haxe -cp tools/flow -cp tools/flow/redefines/abc -lib format -main Utf16LengthTest -dce full -neko utf16.n
// For C++, replace -neko utf16.n with -cpp out and test both with and without -D disable-unicode-strings.
class Utf16LengthTest {
	static function check(text : String, expected : Int) {
		var length = Util.utf16Length(text);
		if (length != expected) throw 'Expected $expected UTF-16 units for "$text", got $length';

		#if (neko || cpp || hl)
		var native = new Native(null);
		var str = Flow.ConstantString(text, null);
		if (FlowUtil.getInt(native.strRangeUtf16Length([str], null)) != expected)
			throw 'Incorrect native UTF-16 length for "$text"';
		for (units in 0...expected + 2) {
			var fits = FlowUtil.getBool(native.strRangeHasUtf16Units([str, Flow.ConstantI32(units, null)], null));
			if (fits != (units <= expected)) throw 'Incorrect range check for "$text" at $units';
		}
		#end
	}

	static function main() {
		check("", 0);
		check("abc", 3);
		check("é漢", 2);
		check("😀", 2);
		check("é😀x", 4);
		check("😀𝄞", 4);
	}
}
