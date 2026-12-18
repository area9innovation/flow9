From the repository root, compile the browser fixture, then open `tests/js/http_credentials/test.html`. It should display `PASS`. It uses the bundled Three.js loaders, an in-memory XHR and a PDF.js options recorder; no server is required.

```sh
haxe -cp tests/js/http_credentials -cp platforms/js -cp platforms/common/haxe -lib pixijs -lib threejs -lib format -lib perf.js -D jsruntime -D js-classic -D no-deprecation-warnings -dce full -main CredentialExports -js tests/js/http_credentials/client.js
```

To test a compatible host-provided Three.js r119 build, place it in `tests/js/http_credentials/host-three.js` and open `test.html?host`. Both modes should pass, including concurrent and completed page/Flow loads of the same URL. Keep the generated files local.

The fixture selects the classic OBJ/MTL path and uses small triangle, DXT1 DDS and PVRTC PVR fixtures. It verifies both request orders, cached and overlapping material/mesh or texture loads, cubemap faces, and changes to the credential setting before texture dispatch or between material and mesh reads.

The parsed cache test keeps 144 textures live and checks that repeated hits need no new requests or URL parsing. It also alternates OBJ materials, changes the document base and credential mode, and replaces the loading manager. Different spellings of the same glTF, scene or texture must allow independent placement, mutation and disposal.

The DDS/PVR preload cases bind a passive texture during an existing load and another after completion. They check single delivery without a second download, mode and spelling isolation, cancellation with surviving consumers, disposal and retry after failure.

The material release cases discard the preload handle and dispose the sole active joining material. Reopening must fetch fresh bytes. With two bound materials, disposing the first must leave the second usable until its own disposal.

The replacement cases switch one of two bindings before, during or after delivery for the color, alpha, displacement and bump maps. The remaining binding must still hit, and reopening after its disposal must fetch fresh bytes. Parameter overrides and material list changes are covered as well.

The picture cases compare Flow-created and page-created Pixi textures in Chrome. They cover credential changes while an image is loading, simultaneous cached textures, views and inline images.

`tests/js/svg_picture.test.js` checks the compiled Flow picture app. Chrome HTML uses the original case-sensitive `.svg` check. Canvas also has Pixi's separate image sizing XHR. A query hint alone does not turn a native image into an XHR.
