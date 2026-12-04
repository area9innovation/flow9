import haxe.ds.Vector;

// haxe -cp platforms/js -cp tests/js/md5 -main Md5Test -js md5-test.js && node md5-test.js
@:access(JsMd5)
class Md5Test {
	static function checkFooter(bytes : Int, blocks : Int, low : Int, high : Int) {
		// Exercise the final block without hashing hundreds of MiB of data.
		var md5 = new JsMd5("");
		md5.inputBytes = bytes;
		var words = new Vector<Int>(16);
		md5.setBlockData(words, blocks - 1, blocks);
		if (words[14] != low || words[15] != high) throw 'Wrong MD5 length for $bytes bytes';
	}

	static function main() {
		for (text in ["", "abc", "é😸", StringTools.lpad("", "a", 55), StringTools.lpad("", "a", 56)]) {
			var expected = js.Syntax.code("require('crypto').createHash('md5').update({0}).digest('hex')", text);
			if (JsMd5.encode(text) != expected) throw 'Wrong MD5 for "$text"';
		}
		checkFooter(0x1fffffff, 0x800001, -8, 0);
		checkFooter(0x20000000, 0x800001, 0, 1);
		checkFooter(0x20000001, 0x800001, 8, 1);
	}
}
