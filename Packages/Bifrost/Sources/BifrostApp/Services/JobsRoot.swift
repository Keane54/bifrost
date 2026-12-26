import CryptoKit
import Foundation

// Module jobs, Explain and the writer of the Daily update each run in this support folder's own
// folder in the per-user temporary folder. Its name is the support folder's name and a short hash
// of its full path, so Bifrost Dev and Bifrost never share one, and neither does a test home whose
// support folder has the same name, which would otherwise empty the real one's job folders at its
// start.
enum JobsRoot {
    // The folder under the temporary folder that holds every support folder's job folders.
    static let modules = "bifrost-module-jobs"

    static func folder(support: URL, temporary: URL, name: String = modules) -> URL {
        var path = support.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let key = SHA256.hash(data: Data(path.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return temporary.appending(path: name, directoryHint: .isDirectory)
            .appending(path: "\(support.lastPathComponent)-\(key)", directoryHint: .isDirectory)
    }
}
