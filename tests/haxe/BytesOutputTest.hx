// From the repository root:
// haxe -cp tools/flow -cp platforms/common/haxe -cp tests/haxe -lib format -main BytesOutputTest -neko bytes-test.n
// neko bytes-test.n
class BytesOutputTest {
	static function check(name : String, input : String, expected : Array<Int>) {
		var output = new BytesOutput(new DebugInfo());
		output.writeWideString(input);
		var rawStart = output.getPc();
		var rawUnits = output.writeWideStringRaw(input);
		var end = output.getPc();
		var bytes = output.extractBytes();
		if (rawUnits != expected.length || bytes.get(0) != expected.length)
			throw name + ": wrong UTF-16 unit count";
		if (rawStart != 1 + 2 * expected.length || end != rawStart + 2 * expected.length || bytes.length != end)
			throw name + ": wrong byte count";
		for (start in [1, rawStart]) {
			for (i in 0...expected.length) {
				if (bytes.getUInt16(start + 2 * i) != expected[i])
					throw name + ": wrong UTF-16LE unit at " + i;
			}
		}
	}

	static function main() {
		check("empty", "", []);
		check("mixed", "A\x00é€😀", [0x41, 0, 0xe9, 0x20ac, 0xd83d, 0xde00]);
		#if neko
		// Neko strings are byte-indexed, so substr can split a character.
		var partial = "€".substr(0, 2);
		check("interrupted character", partial + "A", [0xfffd, 0x41]);
		check("unfinished character", "A" + partial, [0x41, 0xfffd]);
		check("missing start", "€".substr(2), [0xfffd]);
		#end
	}
}
