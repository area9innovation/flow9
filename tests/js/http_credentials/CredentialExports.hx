class CredentialExports {
	static function main() {
		untyped window.credentialFixture = {
			enable: HttpSupport.enableCORSCredentials,
			ordinary: HttpSupport.httpRequest,
			custom: HttpSupport.httpCustomRequestNative,
			stream: HttpSupport.httpStreamingRequestNative,
			download: HttpSupport.downloadFile,
			upload: HttpSupport.uploadNativeFile,
			uploadMany: HttpSupport.uploadNativeFiles,
			multipart: HttpSupport.sendHttpRequestWithAttachments,
			file: FlowFileSystem.makeFileByBlobUrl
		};
	}
}
