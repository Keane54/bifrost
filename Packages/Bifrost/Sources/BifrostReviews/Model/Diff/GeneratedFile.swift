// Which files of a pull request a tool wrote (docs/behaviour/review-diff.md). They're listed last
// and counted apart, always with the reason, so a wrong guess costs a click and hides nothing.

package enum GeneratedFile {
    // The reason, or nil for a file somebody wrote. marked is what .gitattributes says about
    // linguist-generated, and it wins in both directions.
    package static func reason(_ path: String, marked: Bool?) -> String? {
        if marked == false { return nil }
        return byName(path) ?? (marked == true ? "Set in .gitattributes" : nil)
    }

    private static let lockfiles: Set = [
        "bun.lock", "bun.lockb", "cargo.lock", "cartfile.resolved", "composer.lock", "deno.lock",
        "flake.lock", "gemfile.lock", "go.sum", "gradle.lockfile", "mix.lock",
        "npm-shrinkwrap.json", "package-lock.json", "package.resolved", "packages.lock.json",
        "pdm.lock", "pipfile.lock", "pnpm-lock.yaml", "podfile.lock", "poetry.lock",
        "pubspec.lock", "uv.lock", "yarn.lock", ".terraform.lock.hcl",
    ]
    private static let endings = [
        (".min.js", "Minified"), (".min.css", "Minified"), (".js.map", "Source map"),
        (".css.map", "Source map"), (".pb.go", "Protocol Buffers"),
        (".pb.swift", "Protocol Buffers"), (".pb.cc", "Protocol Buffers"),
        (".pb.h", "Protocol Buffers"), ("_pb2.py", "Protocol Buffers"),
    ]

    private static func byName(_ path: String) -> String? {
        let path = path.lowercased()
        let parts = path.split(separator: "/")
        guard let name = parts.last else { return nil }
        if lockfiles.contains(String(name)) { return "Lockfile" }
        if parts.dropLast().contains("node_modules") { return "Installed package" }
        return endings.first { name.hasSuffix($0.0) }?.1
    }
}
