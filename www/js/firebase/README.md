# Browser push badge ownership

The standard `firebase-messaging-sw.js` entry keeps the existing delivery contract: the worker applies background badges, and a listening page applies foreground badges. Firebase may deliver one foreground message to several tabs; older pages each apply the badge independently. They cannot acknowledge a change of ownership or suppress their write.

For a new deployment, set `const useWorkerOwnedPushBadges = true;` in the page's Firebase configuration before initializing messaging. The page registers `firebase-messaging-badge-sw.js` in the same directory and scope. This worker changes the shared badge once per push, even when multiple tabs are notified. Listener payloads are unchanged.

For an existing deployment:

1. Keep the option absent or `false`. Ship the updated page, both worker entry scripts, and `../db-helper.js`. An older page remains compatible with the standard entry. An updated page receiving a message from an older worker still applies its foreground badge. It checks the sending worker, not the worker currently installing or active.
2. Before enabling the option, drain or require an update of **all** already-open notification pages, including suspended/installed PWA windows. Prevent older cached builds from reopening. If the count must be exact across legacy tabs during the transition, suspend badge-bearing sends or use absolute counts until the cutover. The old `inc` command carries no receipt a worker can use to undo duplicate writes by unmodified pages.
3. Enable the option and reinitialize messaging. Verify that the badge worker entry is active on the existing registration before resuming incremental sends. Do not serve older pages again while it is active. To roll back, reverse the cutover with sends paused and the standard entry active before admitting old pages.
