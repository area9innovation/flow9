import js.Promise;
import js.Browser;
import haxe.io.UInt8Array;
import js.html.Uint8Array;
import js.html.ArrayBuffer;
import haxe.io.Bytes;
import haxe.crypto.Base64;
import haxe.crypto.BaseCode;
import haxe.Json;
import PublicKeyCredentialOptions;

@:native("AuthenticatorResponse")
extern class AuthenticatorResponse {
    // https://developer.mozilla.org/en-US/docs/Web/API/AuthenticatorResponse/clientDataJSON
    var clientDataJSON : ArrayBuffer;
}

@:native("AuthenticatorAttestationResponse")
extern class AuthenticatorAttestationResponse extends AuthenticatorResponse {
    // https://developer.mozilla.org/en-US/docs/Web/API/AuthenticatorAttestationResponse/attestationObject
    var attestationObject : ArrayBuffer;
    function getTransports() : Array<AuthenticationTransport>;
}

@:native("AuthenticatorAssertionResponse")
extern class AuthenticatorAssertionResponse extends AuthenticatorResponse {
    // https://developer.mozilla.org/en-US/docs/Web/API/AuthenticatorAssertionResponse/authenticatorData
    var authenticatorData : ArrayBuffer;
    // An ArrayBuffer object which the signature of the authenticator (using its private key)
    // for both AuthenticatorAssertionResponse.authenticatorData and a SHA-256 hash given by the client for its data
    // (the challenge, the origin, etc. and available from AuthenticatorAssertionResponse.clientDataJSON).
    var signature : ArrayBuffer;
    var userHandle : ArrayBuffer;
}

@:native("Credential")
extern class Credential {
    var id : String;
    var name : String;
    var type : String;
}

@:native("PublicKeyCredential")
extern class PublicKeyCredential extends Credential {
    // we get rawId as a js.html.ArrayBuffer from js;
    var rawId : ArrayBuffer;
    var response : AuthenticatorResponse;
}

@:native("navigator.credentials")
extern class CredentialsContainer {
    /** @throws DOMError */
    static function create( ?credentialRequestOptions : PublicKeyCredentialCreationOptions ) : Promise<PublicKeyCredential>;
    /** @throws DOMError */
    static function get( ?credentialRequestOptions : PublicKeyCredentialRequestOptions ) : Promise<PublicKeyCredential>;
    /** @throws DOMError */
    static function store( credential : PublicKeyCredential) : Promise<PublicKeyCredential>;
    /** @throws DOMError */
    static function preventSilentAccess() : Promise<Void>;
}

class CredentialManagement {

    public static function webauthnSupported() : Bool {
        return untyped window.PublicKeyCredential;
    }

    public static function createCredentials(
        rp : Array<PublicKeyCredentialRPEntity>,
        user : Array<PublicKeyCredentialUserEntity>,
        challenge : String,
        pubKeyCredParams : Array<Int>,
        timeout : Int,
        excludeCredentials : Array<PublicCredentialDescriptor>,
        authenticatorSelection : Array<AuthenticatorSelectionCriteria>,
        attestation : String,
        callback : (String) -> Void,
        onError : (String) -> Void
    ) : Void {

        var credentialsCreationOptions = CredentialManagement.makeCredentialCreationOptions(
            rp.length == 0 ? {id:"", name:""} : rp[0],
            user.length == 0 ? {id:new UInt8Array(0), name:"", displayName:""} : user[0],
            challenge,
            pubKeyCredParams.map(function(alg) {return {type: PublicKey, alg: alg};}),
            timeout > 1000 ? timeout : null,
            excludeCredentials.length == 0 ? null : excludeCredentials,
            authenticatorSelection.length == 0 ? null : authenticatorSelection[0],
            if (attestation == "direct") Direct
            else if (attestation == "indirect") Indirect
            else if (attestation == "none") None
            else null
        );
        var createCredentialsPromise = CredentialsContainer.create(credentialsCreationOptions);
        createCredentialsPromise.then(
            function(credential : PublicKeyCredential) {
                callback(CredentialManagement.publicKeyCredentialToString(credential, true));
            },
            function(e) {
                onError(e.message);
            }
        );
    }

    public static function getCredentials(
        challenge : String,
        allowCredentials : Array<PublicCredentialDescriptor>,
        timeout : Int,
        rpId : String,
        userVerification : String,
        callback : (String) -> Void,
        onError : (String) -> Void
    ) : Void {

        var credentialRequestOptions = CredentialManagement.makeCredentialRequestOptions(
            challenge,
            allowCredentials,
            timeout > 1000 ? timeout : null,
            rpId != "" ? rpId : null,
            if (userVerification == "required") Required
            else if (userVerification == "discouraged") Discouraged
            else if (userVerification == "preferred") Preferred
            else null
        );
        var getCredentialsPromise = CredentialsContainer.get(credentialRequestOptions);
        getCredentialsPromise.then(
            function(credential : PublicKeyCredential) {
                callback(CredentialManagement.publicKeyCredentialToString(credential, false));
            },
            function(e) {
                onError(e.message);
            }
        );
    }

    public static function makePublicCredentialDescriptor(id : String, ?transports : Array<AuthenticationTransport>) : Array<PublicCredentialDescriptor> {
        var arr : Array<PublicCredentialDescriptor> = [{type: PublicKey, id: UInt8Array.fromBytes(CredentialManagement.base64UrlDecode(id), 0), transports: transports}];
        return arr;
    }

    public static function makeAuthenticatorSelectionCriteria(
        ?authenticatorAttachment : AuthenticatorAttachment,
        ?requireResidentKey : Bool,
        ?userVerification : UserVerificationRequirement
    ) : Array<AuthenticatorSelectionCriteria> {

        if (authenticatorAttachment == null && requireResidentKey == null && userVerification == null) return [];
        var asc : AuthenticatorSelectionCriteria = {};
        if (authenticatorAttachment != null) Reflect.setField(asc, "authenticatorAttachment", authenticatorAttachment);
        if (requireResidentKey != null) Reflect.setField(asc, "requireResidentKey", requireResidentKey);
        if (userVerification != null) Reflect.setField(asc, "userVerification", userVerification);
        return [asc];
    }

    public static function makePublicKeyCredentialUserEntityNative(
        id : String,
        name : String,
        displayName : String,
        ?icon : String
    ) : Array<PublicKeyCredentialUserEntity> {

        var pkcue : PublicKeyCredentialUserEntity = {
            id: UInt8Array.fromBytes(decodeUserId(id), 0),
            name: name,
            displayName: displayName,
        };
        if (icon != "") Reflect.setField(pkcue, "icon", icon);
        var arr : Array<PublicKeyCredentialUserEntity> = [pkcue];
        return arr;
    }

    public static function makePublicKeyCredentialRPEntityNative(
        id : String,
        name : String,
        ?icon : String
    ) : Array<PublicKeyCredentialRPEntity> {

        var pkcrpe : PublicKeyCredentialRPEntity = {
            id: id == "" ? Browser.location.hostname : id,
            name: name,
        };
        if (icon != "") Reflect.setField(pkcrpe, "icon", icon);
        var arr : Array<PublicKeyCredentialRPEntity> = [pkcrpe];
        return arr;
    }

    private static function makeCredentialCreationOptions(
        rp : PublicKeyCredentialRPEntity,
        user : PublicKeyCredentialUserEntity,
        challenge : String,
        pubKeyCredParams : Array<PublicKeyCredParam>,
        ?timeout : Int,
        ?excludeCredentials : Array<PublicCredentialDescriptor>,
        ?authenticatorSelection : AuthenticatorSelectionCriteria,
        ?attestation : AttestationConveyancePreference
    ) : PublicKeyCredentialCreationOptions {

        var pkcco = {
            rp: rp,
            user: user,
            // This is randomly generated then sent from the relying party's server.
            // This value (among other client data) will be signed by the authenticator,
            // using its private key, and must be sent back for verification to the server
            // as part of AuthenticatorAttestationResponse.attestationObject.
            challenge: UInt8Array.fromBytes(CredentialManagement.base64UrlDecode(challenge), 0),
            pubKeyCredParams: pubKeyCredParams.length == 0 ? [{type: PublicKey, alg: -7/* -7 is for yubikey */}] : pubKeyCredParams,
        };
        if (timeout != null) Reflect.setField(pkcco, "timeout", timeout);
        if (excludeCredentials != null) Reflect.setField(pkcco, "excludeCredentials", excludeCredentials);
        if (authenticatorSelection != null) Reflect.setField(pkcco, "authenticatorSelection", authenticatorSelection);
        if (attestation != null) Reflect.setField(pkcco, "attestation", attestation);
        return {publicKey: pkcco};
    }

    private static function makeCredentialRequestOptions(
        challenge : String,
        allowCredentials : Array<PublicCredentialDescriptor>,
        ?timeout : Int,
        ?rpId : String,
        ?userVerification : UserVerificationRequirement
    ) : PublicKeyCredentialRequestOptions {

        var pkcro = {
            challenge: UInt8Array.fromBytes(CredentialManagement.base64UrlDecode(challenge), 0),
            allowCredentials: allowCredentials,
            rpId: rpId != null ? rpId : Browser.location.hostname
        };
        if (timeout != null) Reflect.setField(pkcro, "timeout", timeout);
        if (userVerification != null) Reflect.setField(pkcro, "userVerification", userVerification);
        return {publicKey: pkcro};
    }

    private static function base64UrlEncode(bytes : Bytes) : String {
        return Base64.urlEncode(bytes);
    }

    // Reuse BaseCode's alphabet lookup table across challenges and descriptors.
    private static final urlDecoder = new BaseCode(Base64.URL_BYTES);

    private static function base64UrlDecode(s : String) : Bytes {
        var bytes = urlDecoder.decodeBytes(Bytes.ofString(s));
        if (Base64.urlEncode(bytes) != s) throw "Invalid unpadded base64url";
        return bytes;
    }

    private static function decodeUserId(id : String) : Bytes {
        // Older registration options use standard Base64, with or without padding.
        if (id.indexOf("+") >= 0 || id.indexOf("/") >= 0 || StringTools.endsWith(id, "=")) {
            var bytes = Base64.decode(id);
            if (Base64.encode(bytes, StringTools.endsWith(id, "=")) != id) throw "Invalid Base64 user ID";
            return bytes;
        }
        return base64UrlDecode(id);
    }

    private static function arrayBufferToBytes(ab : ArrayBuffer) : Bytes {
        var source : Uint8Array = new Uint8Array(ab);
        var recipient : UInt8Array = new UInt8Array(source.length);
        for (i in 0...source.length) {
            recipient.set(i, source[i]);
        }
        return recipient.view.buffer;
    }

    private static function publicKeyCredentialToString(credential : PublicKeyCredential, isAttestationResponse : Bool) : String {

        var rawId : String = CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(credential.rawId));
        if (isAttestationResponse) {
            var attsttnResponse : AuthenticatorAttestationResponse = cast credential.response;
            return Json.stringify({
                id:         credential.id,
                rawId:      rawId,
                response:   {
                                attestationObject: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(attsttnResponse.attestationObject)),
                                clientDataJSON: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(attsttnResponse.clientDataJSON)),
                            },
                type:       credential.type
            });
        } else {
            var assrtnResponse : AuthenticatorAssertionResponse = cast credential.response;
            return Json.stringify({
                id:         credential.id,
                rawId:      rawId,
                response:   {
                                authenticatorData: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(assrtnResponse.authenticatorData)),
                                signature: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(assrtnResponse.signature)),
                                userHandle: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(assrtnResponse.userHandle)),
                                clientDataJSON: CredentialManagement.base64UrlEncode(CredentialManagement.arrayBufferToBytes(assrtnResponse.clientDataJSON)),
                            },
                type:       credential.type
            });
        }
    }

}
