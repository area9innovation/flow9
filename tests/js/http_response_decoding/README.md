From this directory, compile the public Flow request fixture:

```sh
../../../bin/flowc1 client.flow js=client.js jslibrary=readTextFixture,setTextFixtureDefault jslibraryobject=httpFixture
```

Open `test.html` in a browser and check that it displays `PASS`. The fixture only requests local Blob URLs. The generated `client.js` is not a test input to commit.
