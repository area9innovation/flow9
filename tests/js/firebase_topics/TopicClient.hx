@:access(NotificationsSupport)
class TopicClient {
    static function main() {
        NotificationsSupport.globalFBRegistration = {};
        NotificationsSupport.messaging = untyped globalThis.messagingStub;
        untyped globalThis.subscribe = NotificationsSupport.subscribeToFBTopic;
        untyped globalThis.unsubscribe = NotificationsSupport.unsubscribeFromFBTopic;
    }
}
