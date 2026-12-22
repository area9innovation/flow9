From this directory, compile the public Flow request fixture:

```sh
../../../bin/flowc1 server=0 client.flow js=client.js jslibrary=readTextFixture,setTextFixtureDefault,syncByteFixture jslibraryobject=httpFixture
```

Open `test.html` in a browser and check that it displays `PASS`. The fixture only requests local Blob URLs. The generated `client.js` is not a test input to commit.

Use asynchronous requests for raw bytes in browsers. Chrome rejects synchronous document XHR with `responseType = "arraybuffer"`. The callback must receive status 0 immediately, with or without a timeout style. If a browser supports the operation, the fixture checks the raw bytes.
