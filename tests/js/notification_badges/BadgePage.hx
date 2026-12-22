class BadgePage {
    static function main() {
        untyped window.listen = NotificationsSupport.addFBNotificationListener;
        untyped window.startMessaging = NotificationsSupport.initializeFBApp;
        untyped window.subscribeBackground = NotificationsSupport.subscribeOnBackgroundMessages;
    }
}
