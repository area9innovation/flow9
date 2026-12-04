@:access(NotificationsSupport) class BadgePage {
    static function main() {
        untyped window.listen = NotificationsSupport.addFBNotificationListener;
        untyped window.receiveFirebaseMessage = NotificationsSupport.callbackNotification;
    }
}
