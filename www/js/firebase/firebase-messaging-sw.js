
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

// Worker diagnostics.
function logMessage(message, data) {
  const logMessage = '[firebase-messaging-sw.js] ' + message;
  console.log(logMessage, data || '');
}

// App windows are normally outside the worker's js/firebase/ control scope.
// Firebase awaits this callback as part of the push event's lifetime.
messaging.onBackgroundMessage(async function(payload) {
  const windows = await clients.matchAll({type: 'window', includeUncontrolled: true});
  for (const client of windows) {
    try {
      if (new URL('js/firebase/', client.url).href === self.registration.scope) {
        client.postMessage({action: 'flow_background_notification', payload});
      }
    } catch (err) {
      logMessage('Failed to forward background message', err);
    }
  }
});

// A push event belongs to this worker once, even when Firebase delivers its
// payload to several visible tabs. Only this receiver changes the shared badge.
self.addEventListener('push', function(event) {
  if (!event.data) return;
  var payload;
  try { payload = event.data.json(); } catch (err) { return; }
  if (payload && payload.data && payload.data.badge != null) {
    event.waitUntil(applyNotificationBadge(payload.data.badge).catch(function(err) {
      logMessage('Failed to apply notification badge', err);
    }));
  }
});

self.addEventListener('notificationclose', function(event) {
  logMessage('Notification closed', event.notification.tag);
});
