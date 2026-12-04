Run `node --test test.js` to exercise redirect handling and cancellation with an in-memory Node transport. For real browser XHR, compile the same public Flow caller from this directory:

```sh
../../../bin/flowc1 requests.flow js=requests.js jslibrary=startStream,pendingCount jslibraryobject=streamFixture
```

Open `browser.html` and check that it displays `PASS`. The browser requests a small local Blob URL. Do not commit the generated `requests.js`.
