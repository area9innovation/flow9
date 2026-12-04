// Read the same classic configuration as the messaging worker without declaring
// either of its constants in a host page that already supplied the other one.
importScripts('firebase-config.js');
self.postMessage({
  firebaseConfig: typeof firebaseConfig === 'undefined' ? null : firebaseConfig,
  vapidKey: typeof vapidKey === 'undefined' ? null : vapidKey
});
