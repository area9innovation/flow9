import js.html.MessageChannel;
import js.html.MessagePort;
import js.html.ServiceWorker;
import js.html.ServiceWorkerRegistration;

// Current workers forward to the live browser client. Older workers need a
// transferred port, which must be re-established if their thread went idle.
class FirebaseBackgroundSubscription {
    private static var nextId = 0;
    private var id = Std.string(++nextId);
    public var worker(default, null) : ServiceWorker;
    public var delay(default, null) : Int;
    private var registration : ServiceWorkerRegistration;
    private var onNotification : Dynamic -> Void;
    private var onClosed : Void -> Void;
    private var pending : MessagePort;
    private var legacyPort : MessagePort;
    private var timeout : haxe.Timer;
    private var closed = false;
    private var listeners : Array<{ok : Void -> Void, error : String -> Void, acknowledged : Bool}> = [];

    public function new(registration, delay, onNotification, onClosed) {
        this.registration = registration;
        this.worker = registration.active;
        this.delay = delay;
        this.onNotification = onNotification;
        this.onClosed = onClosed;
        worker.addEventListener('statechange', workerChanged);
    }

    public function listen(onOK : Void -> Void, onError : String -> Void) : Void -> Void {
        var listener = {ok: onOK, error: onError, acknowledged: false};
        listeners.push(listener);
        if (pending == null) {
            var channel = new MessageChannel();
            var reply = channel.port1;
            pending = reply;
            timeout = haxe.Timer.delay(function() { close('Firebase worker did not acknowledge the background subscription'); }, 10000);
            reply.onmessage = function(event) {
                if (closed) return;
                if (registration.active != worker || worker.state == REDUNDANT) {
                    replaced();
                } else if (event.data.action == 'subscribe_on_messages' && pending == reply) {
                    if (event.data.status == 'OK' && event.data.error == null) {
                        timeout.stop();
                        timeout = null;
                        pending = null;
                        legacyPort = null;
                        if (event.data.delivery == 'client') {
                            reply.onmessage = null;
                            reply.close();
                        } else {
                            // A released worker's pending timers retain the port they selected.
                            // Let each drain through the same logical subscription. The page
                            // only retains the newest port; an entangled sender or queued
                            // message keeps an older receiver alive as long as it can deliver.
                            reply.onmessage = legacyNotification;
                            legacyPort = reply;
                        }
                        // Snapshot before calling user code: a reentrant subscribe needs its own ACK.
                        var newlyAcknowledged = listeners.filter(function(entry) { return !entry.acknowledged; });
                        for (entry in newlyAcknowledged) entry.acknowledged = true;
                        for (entry in newlyAcknowledged) if (listeners.indexOf(entry) >= 0) entry.ok();
                    } else {
                        close('ServiceWorker could not subscribe to background messages');
                    }
                }
            };
            try {
                worker.postMessage({action: 'subscribe_on_messages', subscriptionId: id, delay: delay}, [channel.port2]);
            } catch (e:Dynamic) {
                close('ServiceWorker could not subscribe to background messages');
            }
        }
        return function() {
            if (listeners.remove(listener) && listeners.length == 0) close(null);
        };
    }

    private function legacyNotification(event : js.html.MessageEvent) : Void {
        if (closed) {
            // A delayed message from a retired port can outlive final disposal.
            var port : MessagePort = cast event.currentTarget;
            port.close();
        } else if (registration.active != worker || worker.state == REDUNDANT) {
            replaced();
        } else if (event.data.action == 'notification') {
            onNotification(event.data.payload);
        }
    }

    public function receiveMessage(event : Dynamic) : Void {
        // An ACK covers all pending listeners. New listeners append and removal
        // preserves order, so acknowledged listeners always form a prefix.
        if (!closed && event.source == worker && registration.active == worker && event.data.subscriptionId == id &&
            listeners.length > 0 && listeners[0].acknowledged) onNotification(event.data.payload);
    }

    private function workerChanged(_) : Void {
        if (worker.state == REDUNDANT || registration.active != worker) replaced();
    }

    public function replaced() : Void {
        close('Firebase worker was replaced; subscribe again after activation');
    }

    private function close(error : String) : Void {
        if (closed) return;
        closed = true;
        worker.removeEventListener('statechange', workerChanged);
        if (timeout != null) timeout.stop();
        if (pending != null) pending.close();
        if (legacyPort != null) legacyPort.close();
        if (worker.state != REDUNDANT) {
            // port2 was transferred on subscribe; it cannot be transferred again.
            try { worker.postMessage({action: 'unsubscribe_from_messages', subscriptionId: id}); } catch (e:Dynamic) {}
        }
        var previous = listeners;
        listeners = [];
        onClosed();
        if (error != null) for (entry in previous) entry.error(error);
    }
}
