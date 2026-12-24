// Compile the browser and Node natives separately and run both in Node:
// haxe -cp platforms/js -cp tests/js/uuid -main UuidTest -js uuid-test.js && node uuid-test.js
// haxe -cp platforms/js -cp tests/js/uuid -main UuidTest -D flow_nodejs -lib hxnodejs -js uuid-node.js && node uuid-node.js
class UuidTest {
	static function main() {
		var supplied = "12345678-1234-4234-8234-123456789abc";
		var fill = function(bytes : js.lib.Uint8Array) {
			if (bytes.length != 16) throw "Expected 16 random bytes";
			for (i in 0...bytes.length) bytes[i] = i * 17;
			bytes[8] = 0xce; // Exercise setting the variant, not just preserving its low bits.
			return bytes;
		};
		#if (flow_nodejs || nwjs)
		if (js.Syntax.code("typeof window !== 'undefined'")) throw "Expected windowless Node";
		var crypto : Dynamic = js.node.Crypto;
		crypto.randomBytes = function(size : Int) { return fill(new js.lib.Uint8Array(size)); };
		#else
		var crypto : Dynamic = { getRandomValues: fill };
		js.Syntax.code("global.window = { crypto: {0} }", crypto);
		#end
		crypto.randomUUID = function() { return supplied; };
		if (Crypto.randomUUID() != supplied) throw "Expected the platform UUID";
		crypto.randomUUID = null;
		var expected = "00112233-4455-4677-8e99-aabbccddeeff";
		if (Crypto.randomUUID() != expected) throw "Wrong byte-based UUID";
		crypto.randomUUID = function() { throw "Unavailable"; };
		if (Crypto.randomUUID() != expected) throw "Expected a UUID from available random bytes";
		#if (flow_nodejs || nwjs)
		crypto.randomBytes = null;
		#else
		crypto.getRandomValues = null;
		#end
		if (Crypto.randomUUID() != "") throw "Expected an empty string without a secure source";
	}
}
