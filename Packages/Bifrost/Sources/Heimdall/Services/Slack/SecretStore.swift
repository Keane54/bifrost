import Foundation

// Why the keychain couldn't do what was asked: it was locked (or needed a person, which a
// background app can't be), it refused with this status, or it gave back something that wasn't
// data.
package enum KeychainProblem: Error, Sendable, Equatable {
    case locked
    case refused(Int32)
    case badData
}

// One secret, kept somewhere only Bifrost reads. Each store is bound to a single item, so the
// code above it never names a service or an account. A read gives nil when there's nothing
// there, and a delete of nothing is fine.
package protocol SecretStore: Sendable {
    func read() async -> Result<Data?, KeychainProblem>
    func write(_ data: Data) async -> Result<Void, KeychainProblem>
    func delete() async -> Result<Void, KeychainProblem>
}

// The keychain service of Slack's sign-in. It's the bundle id and ".slack", so Bifrost and
// Bifrost Dev each keep their own item, and a test home adds ".test-" and 12 hex characters of
// the SHA-256 of its path, so the screenshot copy never touches the real Dev item.
package enum SecretService {
    package static func name(bundleID: String, testHome: URL?) -> String {
        let service = "\(bundleID).slack"
        guard let testHome else { return service }
        // The same folder with or without a trailing slash is the same home.
        var path = testHome.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return "\(service).test-\(ModuleCode.sha256(of: Data(path.utf8)).prefix(12))"
    }
}
