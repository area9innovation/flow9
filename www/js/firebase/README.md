# Web push delivery

`firebase-messaging-sw.js` applies `data.badge` once per push, even when Firebase notifies several tabs. Deploy the worker, `../db-helper.js` and the page together. While older pages or workers are still running, increments can be missed or counted twice and background callbacks can be missed.

For background delivery the worker sends the payload to **all windows loaded from the app directory**, including unsubscribed windows. Keep unrelated apps on separate origins. The directory comes from the document's navigation URL, even after `pushState` or `replaceState`. Load the document from the app directory and initialize messaging before routing to another directory.

`subscribeOnBackgroundMessages` calls `onError` and returns a no-op disposer if the navigation entry is unavailable, its URL cannot serve as a base (for example, `about:srcdoc`), or `js/firebase/` relative to that URL does not match the registered scope.

Subscriptions live on the page, so a worker restart needs no resubscription. The page applies the delay (at least 10 ms; browsers can throttle background timers). Disposing the last handle cancels pending callbacks.
