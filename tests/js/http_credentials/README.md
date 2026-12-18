From the repository root, compile the browser fixture, then open `tests/js/http_credentials/test.html`. It should display `PASS`. It uses the bundled Three.js loaders, an in-memory XHR and a PDF.js options recorder; no server is required.

```sh
haxe -cp tests/js/http_credentials -cp platforms/js -cp platforms/common/haxe -lib pixijs -lib threejs -lib format -lib perf.js -D jsruntime -D js-classic -D no-deprecation-warnings -dce full -main CredentialExports -js tests/js/http_credentials/client.js
```

To test a compatible host-provided Three.js r119 build, place it in `tests/js/http_credentials/host-three.js` and open `test.html?host`. Both modes should pass, including concurrent and completed page/Flow loads of the same URL. Keep the generated files local.

The fixture selects the classic OBJ/MTL path and uses small triangle, DXT1 DDS and PVRTC PVR fixtures. It verifies both request orders, cached and overlapping material/mesh or texture loads, cubemap faces, and changes to the credential setting before texture dispatch or between material and mesh reads.

The parsed cache test keeps 144 textures live and checks that repeated hits need no new requests or URL parsing. It also alternates OBJ materials, changes the document base and credential mode, and replaces the loading manager. Different spellings of the same glTF, scene or texture must allow independent placement, mutation and disposal.

The DDS/PVR preload cases bind a passive texture during an existing load and another after completion. They check single delivery without a second download, mode and spelling isolation, cancellation with surviving consumers, disposal and retry after failure.

The material release cases discard the preload handle and dispose the sole active joining material. Reopening must fetch fresh bytes. With two bound materials, disposing the first must leave the second usable until its own disposal.

The first disposal evicts the cache entry without clearing a sibling's mipmaps. The replacement cases cover pending, reentrant and completed bindings, shared materials across meshes, and ordinary dispose events on all four map slots.

The pending slot cases use one DDS/PVR placeholder in two slots on the same or different materials. Replacing one slot must preserve the other, while explicit cancellation and disposal of the last passive use must suppress delivery.

The retry cases reuse that same placeholder after a 404, including repeated failures, changes between attempts, stale cancellation handles and removal of the final slot.

The picture cases compare Flow-created and page-created Pixi textures in Chrome. They cover credential changes while an image is loading, simultaneous cached textures, views and inline images.

`tests/js/svg_picture.test.js` checks the compiled Flow picture app. Chrome HTML uses the original case-sensitive `.svg` check. Canvas also has Pixi's separate image sizing XHR. A query hint alone does not turn a native image into an XHR.
