import BifrostTestSupport
import Foundation
import Testing

// The sources of the app, read as text by the tests that keep a list of files.
enum ProductSources {
    // The files with a line of code that matches, by their path in Sources. A comment never counts.
    static func files(with match: (Substring) -> Bool) throws -> Set<String> {
        let sources = try Repo.root()
            .appending(path: "Packages/Bifrost/Sources", directoryHint: .isDirectory)
        let root = sources.path(percentEncoded: false)
        let files = try #require(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let path = file.path(percentEncoded: false)
            guard !path.contains("TestSupport/") else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            let matches = text.split(separator: "\n").contains { line in
                !line.trimmingPrefix(while: \.isWhitespace).hasPrefix("//") && match(line)
            }
            if matches { found.insert(String(path.dropFirst(root.count))) }
        }
        return found
    }
}
