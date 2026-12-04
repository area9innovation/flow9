class LocalPermissionPage {
    static function main() {
        var granted = NotificationsSupport.hasPermissionLocalNotification();
        js.Browser.window.parent.postMessage({kind: 'local-permission', granted: granted}, '*');
    }
}
