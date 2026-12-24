class HttpSizeExports {
	static function main() {
		js.Syntax.code("module.exports = { plain: {0}, custom: {1}, stream: {2} }",
			HttpSupport.httpRequest, HttpSupport.httpCustomRequestNative, HttpSupport.httpStreamingRequestNative);
	}
}
