#if js
import js.Browser;
import haxe.Timer;
import NativeTime;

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
    private static var globalFBRegistration : Dynamic = null;
    #if (js && !flow_nodejs)
    private static var backgroundSubscription : FirebaseBackgroundSubscription;
    private static var registeredFirebaseScript : String;
    #end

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

    #if (js && !flow_nodejs)
    private static function firebaseWorkerScript() : String {
        return untyped __js__("typeof useWorkerOwnedPushBadges !== 'undefined' && useWorkerOwnedPushBadges === true")
            ? 'js/firebase/firebase-messaging-badge-sw.js' : 'js/firebase/firebase-messaging-sw.js';
    }

    private static function firebaseWorkerContainer() : js.html.ServiceWorkerContainer {
        try {
            // Access itself can throw in a sandboxed frame. Local notifications
            // do not require this capability and must not read it at startup.
            var workers = Browser.navigator.serviceWorker;
            if (workers != null) workers.addEventListener('message', onFirebaseWorkerMessage);
            return workers;
        } catch (e:Dynamic) {
            return null;
        }
    }

    private static function registerFirebaseWorker(workers : js.html.ServiceWorkerContainer) : Promise<js.html.ServiceWorkerRegistration> {
        var script = firebaseWorkerScript();
        var expected = new js.html.URL(script, Browser.document.baseURI).href;
        return workers.register(script).then(function(registration) {
            registeredFirebaseScript = expected;
            return registration;
        });
    }

    private static var dbHelperReady : Promise<Dynamic>;
    #end

    private static function ensureDbHelper(onReady : Void->Void) : Void {
        #if (js && !flow_nodejs)
        if (dbHelperReady == null) {
            dbHelperReady = Util.loadJS("js/db-helper.js").catchError(function(e) {
                dbHelperReady = null;
                trace("Failed to load db-helper.js: " + e);
                return null;
            });
        }
        dbHelperReady.then(function(_) { onReady(); });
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

    #if (js && !flow_nodejs)
    private static function onFirebaseWorkerMessage(event : Dynamic) : Void {
        var msg = event.data;
        if (msg != null && msg.action == 'flow_background_notification' && backgroundSubscription != null) {
            backgroundSubscription.receiveMessage(event);
            return;
        }
        if (messaging == null || msg == null || msg.isFirebaseMessaging != true || msg.messageType != 'push-received' || msg.data == null || msg.data.badge == null) return;
        // Use the worker that delivered this message, even if a different one is now active.
        var script : String = event.source != null ? event.source.scriptURL : null;
        var badgeEntry = '/firebase-messaging-badge-sw.js';
        if (script != null && script.indexOf(badgeEntry) >= 0 &&
            StringTools.endsWith(new js.html.URL(script).pathname, badgeEntry)) return;

        // These two badge operations are also available in earlier db-helper.js versions.
        var badge = Std.string(msg.data.badge);
        if (badge == 'inc') {
            incrementBadgeCount();
        } else {
            badge = StringTools.trim(badge);
            if (!~/^[+-]?\d+$/.match(badge)) return;
            var count = Std.parseFloat(badge);
            if (count >= -2147483648.0 && count <= 2147483647.0) setBadgeCount(Std.int(count));
        }
    }
    #end

    private static function callbackNotification(payload : Dynamic) : Void {
        var data : Array<Array<String>> = [];
        if (payload.data) {
            var payloadData : Dynamic = payload.data;

            // Use Reflect to iterate over JavaScript object properties
            for (key in Reflect.fields(payloadData)) {
                var value = Reflect.field(payloadData, key);
                data.push([key, Std.string(value)]);
            }
        }

        var title = (payload.notification && payload.notification.title) ? payload.notification.title : (payload.data && payload.data.title ? payload.data.title : "Undefined");
        var body = (payload.notification && payload.notification.body) ? payload.notification.body : (payload.data && payload.data.body ? payload.data.body : "Undefined");

        for(listener in onNotificationFBListeners) {
            listener(payload.messageId != null ? payload.messageId : payload.message_id,
                title,
                body,
                payload.from,
                Date.now(),
                data
            );
        }
    }

    public static function initializeFBApp(onReady : Void->Void) : Void {
    #if (js && !flow_nodejs)
        var workers = firebaseWorkerContainer();
        if (workers == null) {
            trace('Firebase messaging requires service worker access');
            return;
        }
        if (untyped window.firebase) {
            onReady();
        } else {
            var appPromise = Util.loadJS("https://www.gstatic.com/firebasejs/11.9.1/firebase-app-compat.js");
            var configPromise = Util.loadJS("js/firebase/firebase-config.js");
            Promise.all([appPromise, configPromise]).then(function(res) {
                untyped __js__("firebase.initializeApp(firebaseConfig)");
                Util.loadJS("https://www.gstatic.com/firebasejs/11.9.1/firebase-messaging-compat.js").then(function(res) {
                    registerFirebaseWorker(workers).then(function(registration) {
                        globalFBRegistration = registration;
                        messaging = untyped firebase.messaging();
                        messaging.onMessage(callbackNotification);

                        onReady();
                    }, function(e) {});
                }, function(e){});
            }, function(e) {});
        }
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

        messaging.getToken(untyped { 
            vapidKey: vapidKey, 
            serviceWorkerRegistration: globalFBRegistration 
        }).then(function(token) {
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
        #if (js && !flow_nodejs)
        var registration : js.html.ServiceWorkerRegistration = globalFBRegistration;
        if (registration == null) {
            onError("ServiceWorker is not initialized");
            return function() {};
        }
        var worker = registration.active;
        if (backgroundSubscription != null && backgroundSubscription.worker != worker) backgroundSubscription.replaced();
        if (worker == null || worker.state != ACTIVATED || worker.scriptURL != registeredFirebaseScript) {
            onError("Wait for the configured Firebase worker to activate, then subscribe again");
            return function() {};
        }
        if (backgroundSubscription == null) {
            backgroundSubscription = new FirebaseBackgroundSubscription(registration, delay, callbackNotification, function() { backgroundSubscription = null; });
        } else if (backgroundSubscription.delay != delay) {
            onError("A background subscription with a different delay is already active");
            return function() {};
        }
        return backgroundSubscription.listen(onOK, onError);
        #else
        onError("Background messaging requires a browser service worker");
        return function() {};
        #end
    }

}
