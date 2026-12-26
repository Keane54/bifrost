// "PRQueue.swift" and "Sources/Model".
struct FileName {
    let name: String
    let folder: String

    init(_ path: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        name = parts.last.map(String.init) ?? path
        folder = parts.dropLast().joined(separator: "/")
    }
}
