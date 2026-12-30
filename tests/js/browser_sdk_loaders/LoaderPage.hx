class LoaderPage {
    static function main() {
        untyped window.makeMath = function(text : String) { return new MathJaxClip(text); };
        untyped window.updateMath = MathJaxClip.updateMathJaxClip;
        untyped window.initFirebase = NotificationsSupport.initializeFBApp;
        untyped window.getToken = NotificationsSupport.getFBToken;
        untyped window.subscribeBackground = NotificationsSupport.subscribeOnBackgroundMessages;
    }
}
