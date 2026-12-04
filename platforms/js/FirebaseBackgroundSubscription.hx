import js.html.MessageChannel;
import js.html.MessagePort;
import js.html.ServiceWorker;
import js.html.ServiceWorkerRegistration;

// A transferred port belongs to one worker instance, even if its registration survives.
class FirebaseBackgroundSubscription {
    public var worker(default, null) : ServiceWorker;
    public var delay(default, null) : Int;
    private var registration : ServiceWorkerRegistration;
    private var onNotification : Dynamic -> Void;
    private var onClosed : Void -> Void;
    private var port : MessagePort;
    private var ready = false;
    private var listeners : Array<{ok : Void -> Void, error : String -> Void}> = [];

    public function new(registration, delay, onNotification, onClosed) {
        this.registration = registration;
        this.worker = registration.active;
        this.delay = delay;
        this.onNotification = onNotification;
        this.onClosed = onClosed;
    }

    public function listen(onOK : Void -> Void, onError : String -> Void) : Void -> Void {
        var listener = {ok: onOK, error: onError};
        listeners.push(listener);
        if (ready) {
            onOK();
        } else if (port == null) {
            var channel = new MessageChannel();
            port = channel.port1;
            port.onmessage = function(event) {
                if (port == null) return;
                if (registration.active != worker || worker.state == REDUNDANT) {
                    replaced();
                } else if (event.data.action == 'subscribe_on_messages' && !ready) {
                    if (event.data.status == 'OK' && event.data.error == null) {
                        ready = true;
                        for (entry in listeners.copy()) if (listeners.indexOf(entry) >= 0) entry.ok();
                    } else {
                        close('ServiceWorker could not subscribe to background messages');
                    }
                } else if (ready && event.data.action == 'notification') {
                    onNotification(event.data.payload);
                }
            };
            worker.addEventListener('statechange', workerChanged);
            try {
                worker.postMessage({action: 'subscribe_on_messages', delay: delay}, [channel.port2]);
            } catch (e:Dynamic) {
                close('ServiceWorker could not subscribe to background messages');
            }
        }
        return function() {
            if (listeners.remove(listener) && listeners.length == 0) close(null);
        };
    }

    private function workerChanged(_) : Void {
        if (worker.state == REDUNDANT || registration.active != worker) replaced();
    }

    public function replaced() : Void {
        close('Firebase worker was replaced; subscribe again after activation');
    }

    private function close(error : String) : Void {
        if (port == null) return;
        worker.removeEventListener('statechange', workerChanged);
        port.close();
        port = null;
        if (worker.state != REDUNDANT) {
            // port2 was transferred on subscribe; it cannot be transferred again.
            try { worker.postMessage({action: 'unsubscribe_from_messages'}); } catch (e:Dynamic) {}
        }
        var previous = listeners;
        listeners = [];
        onClosed();
        if (error != null) for (entry in previous) entry.error(error);
    }
}
