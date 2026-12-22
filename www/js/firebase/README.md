# Web push delivery

`firebase-messaging-sw.js` applies `data.badge` once per push, even when Firebase notifies several tabs. Deploy the worker, `../db-helper.js` and the page together. While older pages or workers are still running, increments can be missed or counted twice and background callbacks can be missed.

For background delivery the worker sends the payload to **all open windows in the app directory** (where `js/firebase/` resolves to its registration scope), including unsubscribed windows. Keep unrelated apps on separate origins. `subscribeOnBackgroundMessages` enables callbacks locally, so a worker restart needs no resubscription. The page applies the delay (at least 10 ms; browsers can throttle background timers). Disposing the last handle cancels pending callbacks.
