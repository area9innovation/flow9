class CredentialExports {
	static function main() {
		js.Syntax.code("window.credentialFixture = { enable: {0}, custom: {1}, stream: {2}, download: {3}, scene: {4}, gltf: {5}, pdf: {6}, loadLibraries: {7} }",
			HttpSupport.enableCORSCredentials, HttpSupport.httpCustomRequestNative, HttpSupport.httpStreamingRequestNative,
			HttpSupport.downloadFile, RenderSupport3D.load3DScene, RenderSupport3D.load3DGLTFObject, PDF.getPdfDocument, RenderSupport3D.load3DLibraries);
		@:privateAccess PDF.pdfjsLib = js.Syntax.code("window.testPdfLibrary");
	}
}
