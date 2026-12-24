From the repository root, compile the browser fixture:

```sh
haxe -cp tests/js/http_credentials -cp platforms/js -cp platforms/common/haxe -D jsruntime -D js-classic -D no-deprecation-warnings -dce full -main CredentialExports -js tests/js/http_credentials/client.js
```

Open `tests/js/http_credentials/test.html` in a browser. It should display `PASS`.
The fixture records the credential flag at send time using an in-memory XHR. No server is required. Keep the generated `client.js` local.
