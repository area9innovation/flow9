
// Important to initialize notificationclick listener before Firebase Initialization
self.addEventListener('notificationclick', function(event) {
  logMessage('Notification click received', event);
  
  event.notification.close();

  // Get the URL to open
  var targetUrl = '/';
  const message = event.notification.data.FCM_MSG;
  // message.notification.click_action not supported on V1 API
  // Known issue for iOS 26 and previous version: when the app is in foreground notification click doesn't work correctly
  if (message && message.data && message.data.click_action) {
    targetUrl = message.data.click_action;
  }

  // Handle action clicks
  if (event.action === 'open' || !event.action) {
    logMessage('Opening URL', targetUrl);

    // Enhanced client handling specifically
    event.waitUntil(
      clients.matchAll({
        type: "window",
        includeUncontrolled: true
      }).then(function (clientList) {
        logMessage('Found clients', clientList.length);
        
        // Try to find an existing client with the same origin
        for (const client of clientList) {
          try {
            const clientUrl = new URL(client.url);
            let targetUrlObj = new URL(targetUrl);
            
            if (clientUrl.origin === targetUrlObj.origin && 'focus' in client) {
              logMessage('Focusing existing client');

              // For macOS Safari, try navigation if needed
              if (clientUrl.pathname === targetUrlObj.pathname) {
                let newUrl = new URL(clientUrl.href);
                targetUrlObj.searchParams.forEach((value, key) => {
                  newUrl.searchParams.set(key, value);
                });

                if (targetUrlObj.hash) {
                    newUrl.hash = targetUrlObj.hash;
                }

                targetUrlObj = newUrl;
              }

              if (targetUrlObj.href !== clientUrl.href) {
                if ('navigate' in client) {
                  return client.navigate(targetUrlObj.href).then(() => client.focus());
                }
                client.postMessage({
                  action: 'navigate',
                  url: targetUrlObj.href
                });
              }

              return client.focus();
            }
          } catch (e) {
            logMessage('Error processing client URL', e);
          }
        }

        // If we didn't find an existing client, open a new one
        logMessage('Opening new window');
        return clients.openWindow(targetUrl);
      }).catch(function(error) {
        logMessage('Error handling notification click', error);
      })
    );
  }
});

// Import Firebase scripts using the new modular SDK
importScripts('https://www.gstatic.com/firebasejs/11.9.1/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/11.9.1/firebase-messaging-compat.js');
importScripts('firebase-config.js');
importScripts('../db-helper.js');

// Initialize Firebase using the compat version for service workers
firebase.initializeApp(firebaseConfig);
const messaging = firebase.messaging();
// The legacy entry keeps foreground writes on the page. The opt-in entry owns
// all badge writes and is identifiable by its scriptURL on each delivered event.
const ownsForegroundBadge = self.flowBadgeWorkerEntry === true;

const legacyBackgroundPorts = new Map();
const minimumForwardingDelay = 10;

// Keep just live-client subscription metadata, never notification contents. A
// composite key shares the existing v1 database without changing its count key.
function subscriberKey(clientId) {
  return ['firebase-background', self.registration.scope, clientId];
}

function subscriberRange() {
  return IDBKeyRange.bound(['firebase-background', self.registration.scope], subscriberKey([]));
}

function subscriberStore(mode, operation) {
  return openBadgeDB().then(db => new Promise((resolve, reject) => {
    const tx = db.transaction('badge', mode);
    const request = operation(tx.objectStore('badge'));
    tx.onabort = () => reject(tx.error);
    tx.oncomplete = () => resolve(request.result);
    // Reads queue all work up front. Writes may still enqueue a conditional
    // delete from onsuccess, so leave those transactions to auto-commit.
    if (mode === 'readonly' && typeof tx.commit === 'function') tx.commit();
  }));
}

function removeSubscriber(clientId, subscriptionId) {
  return subscriberStore('readwrite', store => {
    const key = subscriberKey(clientId);
    const read = store.get(key);
    read.onsuccess = () => {
      if (read.result && read.result.subscriptionId === subscriptionId) store.delete(key);
    };
    return read;
  });
}

async function liveClient(sub) {
  const client = await clients.get(sub.clientId);
  if (!client) await removeSubscriber(sub.clientId, sub.subscriptionId);
  return client;
}

function readSubscribers() {
  return subscriberStore('readonly', store => store.getAll(subscriberRange()));
}

async function forwardToSubscribers(payload) {
  // Every subscriber waits at least this long. Start that timer at receipt,
  // alongside discovery, but never move the final ID check ahead of the timer.
  let timer;
  const minimumWait = new Promise(resolve => { timer = setTimeout(resolve, minimumForwardingDelay); });
  const records = await readSubscribers();
  // Batch tabs ready for the same deadline. A late lookup still needs a fresh
  // read, as does a subscription with its own longer delay.
  let batch = records.length > 1 && records.every(sub => sub.delay === minimumForwardingDelay);
  let validation;
  await Promise.all(records.map(async sub => {
    try {
      const client = await liveClient(sub);
      if (!client) return;
      if (batch) {
        if (!validation) validation = minimumWait.then(async () => {
          batch = false;
          const rows = await readSubscribers();
          return new Map(rows.map(row => [row.clientId, row.subscriptionId]));
        });
        if ((await validation).get(sub.clientId) !== sub.subscriptionId) return;
      } else {
        if (sub.delay === minimumForwardingDelay) await minimumWait;
        else await new Promise(resolve => setTimeout(resolve, sub.delay));
        const current = await subscriberStore('readonly', store => store.get(subscriberKey(sub.clientId)));
        if (!current || current.subscriptionId !== sub.subscriptionId) return;
      }
      client.postMessage({action: 'flow_background_notification', subscriptionId: sub.subscriptionId, payload});
    } catch (err) {
      logMessage('Failed to forward background message to a subscribed client', err);
    }
  }));
  clearTimeout(timer);
}

// Activation denotes a version handoff. Ordinary idle stop/wake does not run
// this handler, so it keeps the same version's acknowledged subscriptions.
self.addEventListener('activate', event => {
  event.waitUntil(subscriberStore('readwrite', store => store.delete(subscriberRange()))
    .catch(err => logMessage('Failed to clear replaced background subscriptions', err)));
});

// Worker diagnostics.
function logMessage(message, data) {
  const logMessage = '[firebase-messaging-sw.js] ' + message;
  console.log(logMessage, data || '');
}

// Critical: Handle background messages - This is the main FCM handler
messaging.onBackgroundMessage(function(payload) {
  const deliveries = [forwardToSubscribers(payload).catch(err => logMessage('Failed to read background subscriptions', err))];
  legacyBackgroundPorts.forEach(function(sub, key) {
    deliveries.push(new Promise(resolve => setTimeout(resolve, sub.delay)).then(async () => {
      if (legacyBackgroundPorts.get(key) !== sub) return;
      const client = sub.clientId ? await clients.get(sub.clientId) : null;
      if (sub.clientId && !client) {
        legacyBackgroundPorts.delete(key);
        return;
      }
      (sub.port || client).postMessage({ action: 'notification', payload });
    }).catch(err => logMessage('Failed to forward background message', err)));
  });
  if (!ownsForegroundBadge && payload.data && payload.data.badge != null) {
    deliveries.push(applyNotificationBadge(payload.data.badge).catch(function(err) {
      logMessage('Failed to apply notification badge', err);
    }));
  }
  return Promise.all(deliveries);
});

// A push event belongs to this worker once, even when Firebase delivers its
// payload to several visible tabs. Only this receiver changes the shared badge.
self.addEventListener('push', function(event) {
  if (!ownsForegroundBadge || !event.data) return;
  var payload;
  try { payload = event.data.json(); } catch (err) { return; }
  if (payload && payload.data && payload.data.badge != null) {
    event.waitUntil(applyNotificationBadge(payload.data.badge).catch(function(err) {
      logMessage('Failed to apply notification badge', err);
    }));
  }
});

// Enhanced message handling specifically
self.addEventListener('message', function(event) {
  var respond = function(data) {
    try {
      if (event.ports && event.ports.length > 0) {
        event.ports[0].postMessage(data);
      } else if (event.source) {
        event.source.postMessage(data);
      } else {
        logMessage("No way to respond to message!");
      }
    } catch (e) {
      logMessage("Failed to respond", e);
    }
  };

  if (event.data && event.data.action == "subscribe_on_messages" && typeof event.data.delay !== "undefined" && event.data.delay !== null) {
    var delay = event.data.delay;
    if (delay < minimumForwardingDelay) delay = minimumForwardingDelay;
    
    const clientId = event.source && event.source.id;
    const port = event.ports && event.ports[0];
    const subscriptionId = event.data.subscriptionId;
    if (clientId && port && typeof subscriptionId === 'string') {
      event.waitUntil(subscriberStore('readwrite', store => {
        store.put({clientId, subscriptionId, delay}, subscriberKey(clientId));
        return store.getAll(subscriberRange());
      }).then(records => {
        legacyBackgroundPorts.delete(clientId);
        respond({action: 'subscribe_on_messages', status: 'OK', delivery: 'client'});
        // Prune using the committed snapshot, even if no push arrives.
        return Promise.all(records.map(liveClient)).catch(err => logMessage('Failed to prune subscriptions', err));
      }, () => respond({action: 'subscribe_on_messages', status: 'Failed'})));
    } else if (clientId || port) {
      legacyBackgroundPorts.set(clientId || port, { clientId, port, delay });
      respond({ action: "subscribe_on_messages", status: "OK" });
    } else {
      respond({ action: "subscribe_on_messages", status: "Failed", error: "No client connection available" });
    }
  } else if (event.data && event.data.action == "unsubscribe_from_messages") {
    const clientId = event.source && event.source.id;
    const subscriptionId = event.data.subscriptionId;
    legacyBackgroundPorts.delete(clientId || (event.ports && event.ports[0]));
    if (clientId && typeof subscriptionId === 'string') {
      // Retry once in a fresh transaction. A new subscription may have
      // committed after the abort, so repeat the ID check as well as the delete.
      const remove = () => removeSubscriber(clientId, subscriptionId);
      event.waitUntil(remove().catch(remove).then(
        () => respond({action: 'unsubscribe_from_messages', status: 'OK'}),
        () => respond({action: 'unsubscribe_from_messages', status: 'Failed'})));
    } else {
      respond({action: 'unsubscribe_from_messages', status: 'OK'});
    }
  } else {
    respond({ status: "Failed", error: "Unknown operation: " + (event.data ? event.data.action : 'undefined') });
  }
});

self.addEventListener('notificationclose', function(event) {
  logMessage('Notification closed', event.notification.tag);
});
