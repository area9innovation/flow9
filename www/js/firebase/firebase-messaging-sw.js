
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

const backgroundSubscribers = new Map();

// Worker diagnostics.
function logMessage(message, data) {
  const logMessage = '[firebase-messaging-sw.js] ' + message;
  console.log(logMessage, data || '');
}

// Critical: Handle background messages - This is the main FCM handler
messaging.onBackgroundMessage(function(payload) {
  logMessage('FCM Background message received', payload);

  // Send message to client for internal handling
  const deliveries = [];
  backgroundSubscribers.forEach(function(sub, key) {
    deliveries.push(new Promise(resolve => setTimeout(resolve, sub.delay)).then(async () => {
      if (backgroundSubscribers.get(key) !== sub) return;
      const client = sub.clientId ? await clients.get(sub.clientId) : null;
      if (sub.clientId && !client) {
        backgroundSubscribers.delete(key);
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
  logMessage('Received message', event);
  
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
    if (delay < 10) delay = 10;
    
    const clientId = event.source && event.source.id;
    const port = event.ports && event.ports[0];
    if (clientId || port) {
      backgroundSubscribers.set(clientId || port, { clientId, port, delay });
      respond({ action: "subscribe_on_messages", status: "OK" });
    } else {
      respond({ action: "subscribe_on_messages", status: "Failed", error: "No client connection available" });
    }
  } else if (event.data && event.data.action == "unsubscribe_from_messages") {
    backgroundSubscribers.delete((event.source && event.source.id) || (event.ports && event.ports[0]));
    respond({ action: "unsubscribe_from_messages", status: "OK" });
  } else {
    respond({ status: "Failed", error: "Unknown operation: " + (event.data ? event.data.action : 'undefined') });
  }
});

self.addEventListener('notificationclose', function(event) {
  logMessage('Notification closed', event.notification.tag);
});
