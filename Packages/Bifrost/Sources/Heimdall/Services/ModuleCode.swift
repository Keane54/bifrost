import CryptoKit
import Foundation

// A module's code as read for one start, with the SHA-256 that Load or Reload recorded. The
// runtime only starts the host when the bytes still hash to it, so a module.js edited since Load
// never runs unseen.
package struct ModuleCode: Sendable {
    package let bytes: Data
    package let sha256: String

    package init(bytes: Data, sha256: String) {
        self.bytes = bytes
        self.sha256 = sha256
    }

    // The SHA-256 of the data in lower-case hex.
    package static func sha256(of data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(SHA256.byteCount * 2)
        for byte in SHA256.hash(data: data) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }
}
