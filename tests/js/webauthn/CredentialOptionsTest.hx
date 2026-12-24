// haxe -cp platforms/js -cp tests/js/webauthn -main CredentialOptionsTest -js options-test.js && node options-test.js
class CredentialOptionsTest {
    static function main() {
        for (id in ["-_8", "+/8=", "+/8"]) {
            var user = CredentialManagement.makePublicKeyCredentialUserEntityNative(id, "name", "name")[0];
            if (user.id.length != 2 || user.id.get(0) != 251 || user.id.get(1) != 255) throw "Wrong user handle";
        }
        var descriptor = CredentialManagement.makePublicCredentialDescriptor("-_8")[0];
        if (descriptor.id.length != 2 || descriptor.id.get(0) != 251 || descriptor.id.get(1) != 255) throw "Wrong credential ID";
        for (id in ["A", "AB", "A~", "AQ==", "+/8"]) {
            try {
                CredentialManagement.makePublicCredentialDescriptor(id);
            } catch (e : Dynamic) {
                continue;
            }
            throw "Expected an invalid credential ID";
        }
        if (CredentialManagement.makeAuthenticatorSelectionCriteria().length != 0) throw "Expected absent selection";
        var selection = CredentialManagement.makeAuthenticatorSelectionCriteria(null, false)[0];
        if (selection.requireResidentKey != false) throw "Lost explicit false selection";
    }
}
