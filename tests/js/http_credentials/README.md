From the repository root, compile the browser fixture, then open `tests/js/http_credentials/test.html`. It should display `PASS`. It uses the bundled Three.js loaders, an in-memory XHR and a PDF.js options recorder; no server is required.

```sh
haxe -cp tests/js/http_credentials -cp platforms/js -cp platforms/common/haxe -lib pixijs -lib threejs -lib format -lib perf.js -D jsruntime -D js-classic -D no-deprecation-warnings -dce full -main CredentialExports -js tests/js/http_credentials/client.js
```
