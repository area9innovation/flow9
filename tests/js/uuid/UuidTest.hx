// Compile the browser native and supply its Web Crypto API locally:
// haxe -cp platforms/js -cp tests/js/uuid -main UuidTest -js uuid-test.js && node uuid-test.js
class UuidTest {
	static function main() {
		var supplied = "12345678-1234-4234-8234-123456789abc";
		var crypto : Dynamic = {
			randomUUID: function() { return supplied; },
			getRandomValues: function(bytes : js.lib.Uint8Array) {
				for (i in 0...bytes.length) bytes[i] = 0xff;
				return bytes;
			}
		};
		js.Syntax.code("global.window = { crypto: {0} }", crypto);
		if (Crypto.randomUUID() != supplied) throw "Expected the platform UUID";
		crypto.randomUUID = null;
		var expected = "ffffffff-ffff-4fff-bfff-ffffffffffff";
		if (Crypto.randomUUID() != expected) throw "Wrong byte-based UUID";
		crypto.randomUUID = function() { throw "Unavailable"; };
		if (Crypto.randomUUID() != expected) throw "Expected a UUID from available random bytes";
	}
}
