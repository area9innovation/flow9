class CredentialExports {
	static function main() {
		js.Syntax.code("window.credentialFixture = { enable: {0}, custom: {1}, stream: {2}, download: {3}, scene: {4}, gltf: {5}, pdf: {6}, loadLibraries: {7} }",
			HttpSupport.enableCORSCredentials, HttpSupport.httpCustomRequestNative, HttpSupport.httpStreamingRequestNative,
			HttpSupport.downloadFile, RenderSupport3D.load3DScene, RenderSupport3D.load3DGLTFObject, PDF.getPdfDocument, RenderSupport3D.load3DLibraries);
		@:privateAccess PDF.pdfjsLib = js.Syntax.code("window.testPdfLibrary");
		js.Syntax.code("Object.assign(window.credentialFixture, { object: {0}, makeTexture: {1}, loadTexture: {2}, cube: {3}, useClassicObj: {4} })",
			RenderSupport3D.load3DObject, RenderSupport3D.make3DTextureLoader, RenderSupport3D.load3DTexture,
			RenderSupport3D.load3DCubeTexture, function(classic : Bool) { Platform.isMobile = classic; });
		js.Syntax.code("window.credentialFixture.picture = {0}", RenderSupport.makePicture);
		js.Syntax.code("window.credentialFixture.bindMap = {0}", RenderSupport3D.set3DMaterialMap);
		js.Syntax.code("window.credentialFixture.maps = { map: {0}, alphaMap: {1}, displacementMap: {2}, bumpMap: {3} }",
			RenderSupport3D.set3DMaterialMap, RenderSupport3D.set3DMaterialAlphaMap,
			RenderSupport3D.set3DMaterialDisplacementMap, RenderSupport3D.set3DMaterialBumpMap);
		js.Syntax.code("Object.assign(window.credentialFixture, { materials: {0}, materialParams: {1}, objectParams: {2}, mesh: {3} })",
			RenderSupport3D.set3DObjectMaterials, RenderSupport3D.set3DObjectMaterialParameters, RenderSupport3D.set3DObjectParameters, RenderSupport3D.make3DMesh);
		js.Syntax.code("window.credentialFixture.pictureRenderer = {0}", function(name : String) { RenderSupport.RendererType = name; });
		if (RenderSupport.PixiStage == null) RenderSupport.PixiStage = cast new pixi.core.display.Container();
	}
}
