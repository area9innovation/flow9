@:access(NotificationsSupport) class BadgePage {
    static function main() {
        untyped window.listen = NotificationsSupport.addFBNotificationListener;
        untyped window.receiveFirebaseMessage = NotificationsSupport.callbackNotification;
        untyped window.startMessaging = NotificationsSupport.initializeFBApp;
        untyped window.subscribeBackground = NotificationsSupport.subscribeOnBackgroundMessages;
    }
}
