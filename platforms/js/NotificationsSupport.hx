#if js
import js.Browser;
import haxe.Timer;
import NativeTime;
import js.html.MessageChannel;

// Notification class was removed somehow in the haxe 3.3
// DesktopNotificationCenter was introduced instead
// Although it is supported only in Mozilla
// So we are making those work in all browsers here:
import js.html.EventTarget;
import js.Promise;

// Missing classes from haxe 3.3

@:native("Notification")
extern class Notification extends EventTarget {
    static var permission(default,null) : NotificationPermission;
    
    /** @throws DOMError */
    static function requestPermission( ?permissionCallback : NotificationPermission -> Void ) : Void;
    /** @throws DOMError */
    static function get( ?filter : GetNotificationOptions ) : Promise<Array<Notification>>;
    var onclick : haxe.Constraints.Function;
    var onshow : haxe.Constraints.Function;
    var onerror : haxe.Constraints.Function;
    var onclose : haxe.Constraints.Function;
    var title(default,null) : String;
    var dir(default,null) : NotificationDirection;
    var lang(default,null) : String;
    var body(default,null) : String;
    var tag(default,null) : String;
    var icon(default,null) : String;
    var data(default,null) : Dynamic;
    
    /** @throws DOMError */
    function new( title : String, ?options : NotificationOptions ) : Void;
    function close() : Void;
}

@:enum abstract NotificationPermission(String) {
    var DEFAULT_ = "default";
    var DENIED = "denied";
    var GRANTED = "granted";
}

typedef GetNotificationOptions = {
    @:optional var tag : String;
}

@:enum abstract NotificationDirection(String) {
    var AUTO = "auto";
    var LTR = "ltr";
    var RTL = "rtl";
}

typedef NotificationOptions = {
    @:optional var body : String;
    @:optional var data : Dynamic;
    @:optional var dir : NotificationDirection;
    @:optional var icon : String;
    @:optional var lang : String;
    @:optional var tag : String;
}
#end

class NotificationsSupport {
    private static var messaging : Dynamic;
    #if (js && !flow_nodejs)
    private static var firebaseReady : Promise<Bool>;
    private static var isolatedFirebaseConfig : Promise<Dynamic>;
    private static var configuredVapidKey : String;
    #end
    private static var globalFBRegistration : Dynamic = null;
    private static var subscribedOnBackgroundMessage : Bool = false;

    private static var onNotificationFBListeners : Array<Dynamic> = [];
    private static var onTokenResreshFBListeners : Array<Dynamic> = [];


    public function new() {}

    public static function __init__() {
    }

    public static function hasPermissionLocalNotification() : Bool {
        var result = false;

        #if flash
        #elseif js
        result = untyped __js__("typeof Notification !== 'undefined'")
                && Notification.permission == GRANTED;
        #end

        return result;
    }

    public static function requestPermissionLocalNotification(cb : Bool -> Void) : Void {
        #if flash
        #elseif js
        if (untyped __js__("typeof Notification === 'undefined'")) {
            cb(false);
            return;
        }

        Notification.requestPermission(function(permission : NotificationPermission) {
            cb(permission == GRANTED);
        });
        #end
    }

    #if js
    private static var FlowLocalNotificationCallbacks : Array< Int-> String -> Void > = new Array< Int-> String -> Void >();
    private static var timersForScheduledNotifications : Map<String, Timer> = new Map<String, Timer>();
    private static var createdNotifications : Map<String, Notification> = new Map<String, Notification>();

    private static function executeNotificationCallbacks(notificationId : Int, notificationCallbackArgs : String) : Void {
        for (cb in FlowLocalNotificationCallbacks.slice(0, FlowLocalNotificationCallbacks.length)) cb(notificationId, notificationCallbackArgs);
    }

    private static function waitForNotification(id : String, deadline : Float, show : Void -> Void) : Void {
        // Browser timers accept a signed 32-bit delay in milliseconds.
        var delay = Math.ceil(Math.max(0, Math.min(deadline - NativeTime.timestamp(), 0x7fffffff)));
        var timer = Timer.delay(function() {
            if (NativeTime.timestamp() < deadline) {
                waitForNotification(id, deadline, show);
            } else {
                timersForScheduledNotifications.remove(id);
                show();
            }
        }, delay);
        timersForScheduledNotifications.set(id, timer);
    }
    #end

    public static function addOnClickListenerLocalNotification(cb : Int -> String -> Void) : Void -> Void {
        #if flash
        #elseif js
        FlowLocalNotificationCallbacks.push(cb);
        return function() { FlowLocalNotificationCallbacks.remove(cb); };
        #end

        // NOP
        return function() { };
    }

    public static function scheduleLocalNotification(time : Float, notificationId : Int, notificationCallbackArgs : String, notificationTitle : String, notificationText : String, withSound : Bool, pinNotification : Bool, notificationIconUrl : String) : Void {
        #if flash
        #elseif js
        // TODO: Implement pin notification if possible
        // Notificaitons API is not available
        if (untyped __js__("typeof Notification === 'undefined'")) return;

        NotificationsSupport.cancelLocalNotification(notificationId);
        var strNotificationId = Std.string(notificationId);
        waitForNotification(strNotificationId, time, function() {
            var notification : Notification = new Notification(
                notificationTitle,
                {
                    body : notificationText,
                    tag : strNotificationId,
                    icon : notificationIconUrl != "" ? notificationIconUrl : null
                }
            );
            notification.onclick = function() {
                executeNotificationCallbacks(notificationId, notificationCallbackArgs);
            };
            notification.onclose = function() {
                if (createdNotifications.get(strNotificationId) == notification) {
                    createdNotifications.remove(strNotificationId);
                }
            };
            createdNotifications.set(strNotificationId, notification);
        });
        #end
    }

    public static function cancelLocalNotification(notificationId : Int) : Void {
        #if flash
        #elseif js
        var strNotificationId : String = Std.string(notificationId);
        if (timersForScheduledNotifications.exists(strNotificationId)) {
            timersForScheduledNotifications.get(strNotificationId).stop();
            timersForScheduledNotifications.remove(strNotificationId);
        } else if (createdNotifications.exists(strNotificationId)) {
            createdNotifications.get(strNotificationId).close();
            createdNotifications.remove(strNotificationId);
        }
        #end
    }

    private static var dbHelperLoaded : Bool = false;

    private static function ensureDbHelper(onReady : Void->Void) : Void {
        #if (js && !flow_nodejs)
        if (dbHelperLoaded) {
            onReady();
        } else {
            Util.loadJS("js/db-helper.js").then(function(res) {
                dbHelperLoaded = true;
                onReady();
            }, function(e) {
                trace("Failed to load db-helper.js: " + e);
                onReady();
            });
        }
        #else
        onReady();
        #end
    }

    public static function getBadgeCount(callback : Int -> Void) : Void {
        #if (js && !flow_nodejs)
        ensureDbHelper(function() {
            try {
                untyped window.getBadgeCount().then(
                    function(count) {
                        callback(count);
                    },
                    function(e) {
                        trace("Error getting badge count: " + e);
                        callback(0);
                    }
                );
            } catch (e:Dynamic) {
                trace("Error calling getBadgeCount: " + e);
                callback(0);
            }
        });
        #else
        callback(0);
        #end
    }

    public static function setBadgeCount(value : Int) : Void {
        #if (js && !flow_nodejs)
        ensureDbHelper(function() {
            var badgeCount = value < 0 ? 0 : value;
            try {
                untyped window.setBadgeCount(badgeCount);
            } catch (e:Dynamic) {
                trace("Error setting badge count: " + e);
            }
        });
        #end
    }

    public static function clearBadgeCount() : Void {
        #if (js && !flow_nodejs)
        ensureDbHelper(function() {
            try {
                untyped window.clearBadgeCount();
            } catch (e:Dynamic) {
                trace("Error clearing badge count: " + e);
            }
        });
        #end
    }

    public static function incrementBadgeCount() : Void {
        #if (js && !flow_nodejs)
        ensureDbHelper(function() {
            try {
                untyped window.incrementBadgeCount();
            } catch (e:Dynamic) {
                trace("Error incrementing badge count: " + e);
            }
        });
        #end
    }

    private static function callbackNotification(payload : Dynamic) : Void {
        var data : Array<Array<String>> = [];
        if (payload.data) {
            var payloadData : Dynamic = payload.data;

            // Handle badge property if exists
            if (Reflect.hasField(payloadData, "badge")) {
                var badgeValue = Reflect.field(payloadData, "badge");
                var badgeStr = Std.string(badgeValue);

                if (badgeStr == "inc") {
                    incrementBadgeCount();
                } else {
                    var badgeNum = Std.parseInt(badgeStr);
                    if (badgeNum != null) {
                        setBadgeCount(badgeNum);
                    }
                }
            }

            // Use Reflect to iterate over JavaScript object properties
            for (key in Reflect.fields(payloadData)) {
                var value = Reflect.field(payloadData, key);
                data.push([key, Std.string(value)]);
            }
        }

        var title = (payload.notification && payload.notification.title) ? payload.notification.title : (payload.data && payload.data.title ? payload.data.title : "Undefined");
        var body = (payload.notification && payload.notification.body) ? payload.notification.body : (payload.data && payload.data.body ? payload.data.body : "Undefined");

        for(listener in onNotificationFBListeners) {
            listener(payload.message_id,
                title,
                body,
                payload.from,
                Date.now(),
                data
            );
        }
    }

    #if (js && !flow_nodejs)
    private static function waitForActiveWorker(registration : js.html.ServiceWorkerRegistration) : Promise<js.html.ServiceWorkerRegistration> {
        var worker = registration.active;
        if (worker == null) worker = registration.waiting;
        if (worker == null) worker = registration.installing;
        return new Promise(function(resolve, reject) {
            if (worker == null) {
                reject("Firebase worker is unavailable");
                return;
            }
            function check(_) {
                if (worker.state == ACTIVATED || worker.state == REDUNDANT) {
                    worker.removeEventListener('statechange', check);
                    if (worker.state == ACTIVATED && registration.active == worker) resolve(registration);
                    else reject("Firebase worker did not activate");
                }
            }
            worker.addEventListener('statechange', check);
            check(null);
        });
    }

    // A classic config script declares two global constants. If the host already
    // declared just one, read the deployment's other value in a separate realm.
    private static function readIsolatedFirebaseConfig() : Promise<Dynamic> {
        if (isolatedFirebaseConfig == null) {
            isolatedFirebaseConfig = new Promise(function(resolve, reject) {
                var worker = new js.html.Worker("js/firebase/firebase-config-reader.js");
                worker.onmessage = function(event) {
                    worker.terminate();
                    resolve(event.data);
                };
                worker.onerror = function(event) {
                    worker.terminate();
                    reject("Could not read the Firebase configuration");
                };
            });
            isolatedFirebaseConfig.catchError(function(error) { isolatedFirebaseConfig = null; return null; });
        }
        return isolatedFirebaseConfig;
    }

    private static function loadFirebase() : Promise<Bool> {
        var sdk = "https://www.gstatic.com/firebasejs/11.9.1/";
        var appReady = untyped window.firebase != null ? Promise.resolve(null) :
            Util.loadJS(sdk + "firebase-app-compat.js", "", "sha384-EbGxBIYjlLqfsDcOHvhArT+tBuarzhWdi0myiClKalObDWx9b4Ta1NAUKA3dRxqy");
        return appReady.then(function(_) {
            var hasDefaultApp : Bool = untyped firebase.apps.some(function(app) { return app.name == "[DEFAULT]"; });
            // The config declares top-level constants; don't execute it twice on a retry.
            var hasConfig : Bool = untyped __js__("typeof firebaseConfig !== 'undefined'");
            var hasKey : Bool = untyped __js__("typeof vapidKey !== 'undefined'");
            if (!hasKey && hasConfig || hasKey && !hasConfig && !hasDefaultApp) {
                return readIsolatedFirebaseConfig().then(function(local) {
                    if (!hasKey) configuredVapidKey = local.vapidKey;
                    if (!hasDefaultApp) untyped firebase.initializeApp(hasConfig ? firebaseConfig : local.firebaseConfig);
                    return null;
                });
            }
            var configReady = hasKey ? Promise.resolve(null) : Util.loadJS("js/firebase/firebase-config.js");
            return configReady.then(function(_) {
                if (!hasDefaultApp) untyped firebase.initializeApp(firebaseConfig);
                return null;
            });
        }).then(function(_) {
            if (untyped firebase.messaging == null) {
                return Util.loadJS(sdk + "firebase-messaging-compat.js", "", "sha384-mliYZdOJ8sEHdJkqUHLFJuy4zl0Vm62wD/crsAwzAU/WjU3r1XBGdWUG9/C71AbP");
            }
            return Promise.resolve(null);
        }).then(function(_) {
            return Browser.navigator.serviceWorker.register('js/firebase/firebase-messaging-sw.js');
        }).then(waitForActiveWorker).then(function(registration) {
            var instance = untyped firebase.messaging();
            instance.onMessage(callbackNotification);
            globalFBRegistration = registration;
            messaging = instance;
            return true;
        });
    }
    #end

    public static function initializeFBApp(onReady : Void->Void) : Void {
    #if (js && !flow_nodejs)
        if (messaging != null) {
            onReady();
            return;
        }
        if (firebaseReady == null) {
            firebaseReady = loadFirebase().catchError(function(error) {
                firebaseReady = null;
                trace("Firebase initialization failed: " + error);
                return false;
            });
        }
        firebaseReady.then(function(ready) { if (ready) onReady(); });
    #end
    }

    public static function addFBNotificationListener(
        listener : String->String->String->String->Int->Array<Array<String>>->Void
    ) : (Void -> Void) {
        onNotificationFBListeners.push(listener);
        return function(){
            onNotificationFBListeners.remove(listener);
        };
    }

    public static function onRefreshFBToken(listener : String->Void) : Void->Void {
        onTokenResreshFBListeners.push(listener);
        return function() {
            onTokenResreshFBListeners.remove(listener);
        };
    }

    public static function getFBToken(callback : String->Void) : Void {
    #if (js && !flow_nodejs)
        if (messaging == null || globalFBRegistration == null) {
            callback("");
            return;
        }

        var options : Dynamic = {serviceWorkerRegistration: globalFBRegistration};
        if (untyped __js__("typeof vapidKey !== 'undefined'")) options.vapidKey = untyped vapidKey;
        else if (configuredVapidKey != null) options.vapidKey = configuredVapidKey;
        messaging.getToken(options).then(function(token) {
            if (token != null) {
                callback(token);
            } else {
                callback("");
            }
        }, function(err) {
            trace("FCM Token Error: " + err);
            callback("");
        });
    #end
    }

    private static function callFirebaseServiceSubscription(doSubscribe : Bool, topic : String) : Void {
    #if (js && !flow_nodejs)
        getFBToken(function(token) {
            if (token != "") {
                HttpSupport.httpRequest("php/firebase/messaging.php", 
                    true,
                    [],
                    [
                        ["doSubscribe", doSubscribe ? "true" : "false"],
                        ["topic", topic],
                        ["token", token]
                    ],
                    function(data) {},
                    function(err) { trace("Firebase topic " + (doSubscribe ? "subscribe" : "unsubscribe") + " request failed"); },
                    function(status) {}
                );
            }
        });
    #end
    }

    public static function subscribeToFBTopic(name : String) : Void {
    #if (js && !flow_nodejs)
        callFirebaseServiceSubscription(true, name);
    #end
    }

    public static function unsubscribeFromFBTopic(name : String) : Void {
    #if (js && !flow_nodejs)
        callFirebaseServiceSubscription(false, name);
    #end
    }

    public static function subscribeOnBackgroundMessages(
        delay : Int,
        onOK : Void -> Void,
        onError : String -> Void
    ) : (Void -> Void) {
        #if flash
        onError("Works only for JS target");
        #elseif js
        if (globalFBRegistration && !subscribedOnBackgroundMessage) {
            var messageChannel = new MessageChannel();
            var registerResultEnt = false;
            
            messageChannel.port1.onmessage = function(event) {
                if (event.data.action != null) {
                    if (event.data.action == "subscribe_on_messages" || event.data.action == "unsubscribe_from_messages") {
                        if (registerResultEnt) {
                            /*skip onOK/onError callbacks*/
                        } else if (event.data.error || event.data.status == null) {
                            onError("ServiceWorker can't subscribe on messages");
                        } else if (event.data.status == "OK") {
                            subscribedOnBackgroundMessage = true;
                            onOK();
                        } else {
                            onError("ServiceWorker can't subscribe on messages");
                        }
                        registerResultEnt = true;
                    } else if (event.data.action == "notification") {
                        if (subscribedOnBackgroundMessage) {
                            callbackNotification(event.data.payload);
                        }
                    } else {
                        trace("Unsupported responce");
                    }
                }
            };

            globalFBRegistration.active.postMessage({
                    "action" : "subscribe_on_messages",
                    "delay" : delay
                },
                [messageChannel.port2]
            );

            return function() {
                subscribedOnBackgroundMessage = false;
                globalFBRegistration.active.postMessage({
                        "action" : "unsubscribe_from_messages"
                    },
                    [messageChannel.port2]
                );
            };
        } else {
            onError("ServiceWorker is not initialized");
            return function() { /*nothing*/ };
        }
        #end
    }

}
