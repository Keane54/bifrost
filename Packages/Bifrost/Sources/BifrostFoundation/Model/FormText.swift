import Foundation

// Form and query text: name=value pairs joined with "&", where only RFC 3986's unreserved
// characters stay as they are and everything else is percent-encoded, a colon, a comma, a slash, a
// plus or a space included, so a value always reaches the server as it was given.
package enum FormText {
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    package static func encode(_ items: [(String, String)]) -> String {
        items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    package static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
