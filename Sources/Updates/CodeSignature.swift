import Foundation
import Security

/// What macOS says about how a copy of the app is signed.
enum CodeSignature {
    /// Whether the app at `url` is signed ad-hoc: with no certificate, as `scripts/bundle.sh` signs when its signing
    /// identity is not in the keychain. macOS then takes each new copy for another app and asks for its permissions
    /// again. `false` when the signature cannot be read, so nothing is said about it.
    static func isAdHoc(at url: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let flags = (information as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32
        else { return false }
        return flags & SecCodeSignatureFlags.adhoc.rawValue != 0
    }
}
