From the repository root, compile the browser fixture, then open `tests/js/http_credentials/test.html`. It should display `PASS`. It uses the bundled Three.js loaders, an in-memory XHR and a PDF.js options recorder; no server is required.

```sh
haxe -cp tests/js/http_credentials -cp platforms/js -cp platforms/common/haxe -lib pixijs -lib threejs -lib format -lib perf.js -D jsruntime -D js-classic -D no-deprecation-warnings -dce full -main CredentialExports -js tests/js/http_credentials/client.js
```

For the host-preloaded path, place an unmodified compatible Three.js r119 build in `tests/js/http_credentials/host-three.js` and open `test.html?host`. For example, `git show 48589a34a:www/js/threejs/build/three.min.js > tests/js/http_credentials/host-three.js` extracts the repository's distribution before the manager hook. Both modes should pass, including concurrent and completed page/Flow loads of the same URL. Keep the generated files local.

The fixture selects the classic OBJ/MTL path and uses small triangle, DXT1 DDS and PVRTC PVR fixtures. It verifies both request orders, cached and overlapping material/mesh or texture loads, cubemap faces, and changes to the credential setting before texture dispatch or between material and mesh reads.

The canvas picture cases compare Flow-created and page-created Pixi textures in Chrome. They cover case-insensitive SVG filenames, queries, SVG view fragments, and inline images with and without the legacy filename marker.

`tests/js/svg_picture.test.js` checks the compiled Flow picture app with intercepted image responses. Its atlas cases compare HTML image pixels, decoded stage snapshot pixels and the canvas texture for named and functional SVG views, including query endpoints and generic XML. It exercises `preloadAndCachePicture` without attaching a clip, and checks ordinary bitmap loads with `img-src` allowing the original URL but not `data:`.

An opaque picture ID alone doesn't request SVG inspection. Native cross-origin image display can work without permission to read its pixels. Reading pixels on canvas still requires the browser's usual origin permission; a repaired SVG served as an image data URL requires `img-src` to allow that source.
