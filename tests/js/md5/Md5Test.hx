import haxe.ds.Vector;

// haxe -cp platforms/js -cp tests/js/md5 -main Md5Test -js md5-test.js && node md5-test.js
@:access(JsMd5)
class Md5Test {
	static function checkPadding(bytes : Float, expectedBlocks : Int, low : Int, high : Int) {
		// JS counts encoded bytes as numbers. Only construct the padding blocks.
		var md5 = new JsMd5("");
		md5.inputBytes = cast bytes;
		var blocks = md5.blockCount();
		if (blocks != expectedBlocks) throw 'Wrong block count for $bytes bytes';
		var words = new Vector<Int>(16);
		md5.setBlockData(words, Math.floor(bytes / 64), blocks);
		var marker = Std.int(bytes % 64);
		if (words[marker >> 2] != (0x80 << (8 * (marker % 4)))) throw 'Wrong padding marker for $bytes bytes';
		md5.setBlockData(words, blocks - 1, blocks);
		if (words[14] != low || words[15] != high) throw 'Wrong MD5 length for $bytes bytes';
	}

	static function main() {
		for (text in ["", "abc", "é😸", StringTools.lpad("", "a", 55), StringTools.lpad("", "a", 56)]) {
			var expected = js.Syntax.code("require('crypto').createHash('md5').update({0}).digest('hex')", text);
			if (JsMd5.encode(text) != expected) throw 'Wrong MD5 for "$text"';
		}
		checkPadding(0x1fffffff, 0x800001, -8, 0);
		checkPadding(0x20000000, 0x800001, 0, 1);
		checkPadding(0x20000001, 0x800001, 8, 1);
		checkPadding(0x7ffffff8, 0x2000001, -64, 3);
		checkPadding(2147483648.0, 0x2000001, 0, 4);
	}
}
