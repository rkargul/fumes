import Foundation

/// Checks a token before it is put in a request header.
///
/// Tokens come from a text field, from another tool's output, and from another
/// app's Keychain item, and all of them end up in `Authorization`. Anything but
/// visible ASCII, which includes the CR and LF that would let a value end its
/// header and start another, means it is not a token.
enum CredentialToken {
    static let maximumLength = 4096

    static func isValid(_ token: String) -> Bool {
        !token.isEmpty
            && token.utf8.count <= maximumLength
            && token.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}
