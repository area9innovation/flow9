import JSBinflowBuffer;
import Native;
import HaxeRuntime;

// Compiled by test.js: exposes the deserialiser and the runtime it needs
@:access(Native)
class BinflowBufferExports {
	// Exercise the wire boundaries without generating tens of thousands of JS struct constructors.
	static function footerForArity(arity : Int) : String {
		Native.structDefs = [[arity, "Wide"]];
		var buf = new StringBuf();
		Native.writeStructDefs(buf);
		return buf.toString();
	}

	static function writerAtLastIndex() : Dynamic -> String {
		Native.structIdxs = new Map();
		Native.structDefs = [];
		Native.structDefs.resize(0xFFFF); // The body writer only needs the preceding entries' count.
		return function(value) {
			var buf = new StringBuf();
			Native.writeBinaryValue(value, buf);
			return buf.toString();
		};
	}

	static function main() {
		HaxeRuntime._structnames_ = new haxe.ds.IntMap<String>();
		HaxeRuntime._structids_ = new haxe.ds.StringMap<Int>();
		HaxeRuntime._structargs_ = new haxe.ds.IntMap<Array<String>>();
		HaxeRuntime._structargtypes_ = new haxe.ds.IntMap<Array<RuntimeType>>();
		untyped __js__("module.exports = { JSBinflowBuffer: JSBinflowBuffer, Native: Native, HaxeRuntime: HaxeRuntime, RuntimeType: RuntimeType, FlowRefObject: FlowRefObject }");
		untyped module.exports.footerForArity = footerForArity;
		untyped module.exports.writerAtLastIndex = writerAtLastIndex;
	}
}
