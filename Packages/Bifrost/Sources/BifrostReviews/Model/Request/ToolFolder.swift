// The folders of known build tools in the home, which a round may read (docs/behaviour/
// reviews.md, "What a round can read"). The home is closed to a round's commands, so without
// these a project's tests couldn't find node, cargo or their packages. Only what a tool needs to
// run is here: a folder that also keeps a login in a file is opened in parts (~/.cargo/registry
// and not ~/.cargo), and Xcode's DerivedData stays out, as it holds pieces of other projects.
import BifrostFoundation

package struct ToolFolder: Sendable, Equatable {
    // The folder in the home, and the variable that can move it.
    package var place: String
    package var variable: String?
    // The parts of the folder that are opened, or none for the whole folder.
    package var parts: [String]

    init(_ place: String, _ variable: String? = nil, parts: [String] = []) {
        self.place = place
        self.variable = variable
        self.parts = parts
    }

    // The paths to open. A variable that moves the folder wins, as it does for the tool, but only
    // when the folder it names is one the user could open too.
    package func paths(home: String, environment: [String: String]) -> [String] {
        var folder = home + "/" + place
        if let variable, let moved = environment[variable], !moved.isEmpty {
            guard let path = FolderRule.path(moved, home: home),
                FolderRule.refusal(path, home: home) == nil
            else { return [] }
            folder = path
        }
        return parts.isEmpty ? [folder] : parts.map { folder + "/" + $0 }
    }

    // mise's own settings. Its shims pick a version from them, so they're opened only when they
    // hold no variables, and never the whole folder, as mise keeps a key and tokens in it too
    // (RoundAccessFinder).
    package static let miseSettings = ToolFolder(".config/mise", "MISE_CONFIG_DIR")
    package static let miseData = ToolFolder(
        ".local/share/mise", "MISE_DATA_DIR", parts: ["installs", "shims", "plugins"])

    package static let all: [ToolFolder] = [
        // Version managers.
        miseData,
        ToolFolder(".asdf", "ASDF_DATA_DIR"), ToolFolder(".tool-versions"), ToolFolder(".asdfrc"),
        ToolFolder(".nvm", "NVM_DIR"),
        ToolFolder(".local/share/fnm", "FNM_DIR"),
        ToolFolder("Library/Application Support/fnm"),
        ToolFolder(".local/state/fnm_multishells"),
        ToolFolder(".volta", "VOLTA_HOME"),
        ToolFolder(".rbenv", "RBENV_ROOT"), ToolFolder(".rvm"),
        ToolFolder(".pyenv", "PYENV_ROOT"),
        ToolFolder(".sdkman", "SDKMAN_DIR", parts: ["candidates"]),
        ToolFolder(".jenv"), ToolFolder(".swiftly", "SWIFTLY_HOME_DIR"),
        // JavaScript.
        ToolFolder("Library/pnpm", "PNPM_HOME"),
        ToolFolder(".cache/node/corepack", "COREPACK_HOME"),
        ToolFolder(".yarn", parts: ["berry/cache", "releases", "bin"]),
        ToolFolder(".bun", "BUN_INSTALL", parts: ["bin", "install/cache"]),
        ToolFolder(".deno", "DENO_INSTALL", parts: ["bin"]),
        // Rust, Go and Swift.
        ToolFolder(".rustup", "RUSTUP_HOME"),
        ToolFolder(".cargo", "CARGO_HOME", parts: ["bin", "registry", "git"]),
        ToolFolder("go", "GOPATH", parts: ["bin", "pkg/mod"]),
        ToolFolder("go/pkg/mod", "GOMODCACHE"),
        ToolFolder("Library/Caches/org.swift.swiftpm"),
        ToolFolder("Library/Developer/Toolchains"),
        // Java and Kotlin.
        ToolFolder("Library/Java"),
        ToolFolder(".gradle", "GRADLE_USER_HOME", parts: ["caches/modules-2", "wrapper", "jdks"]),
        ToolFolder(".m2", parts: ["repository", "wrapper"]),
        // Python, Ruby, PHP, .NET and Dart.
        ToolFolder(".local/bin"),
        ToolFolder(".local/share/uv", parts: ["python", "tools"]),
        ToolFolder(".local/share/pipx", parts: ["venvs", "shared", "py"]),
        ToolFolder(".local/pipx", parts: ["venvs", "shared", "py"]),
        ToolFolder("Library/Python"),
        ToolFolder("Library/Caches/pypoetry", parts: ["virtualenvs"]),
        ToolFolder("miniconda3"), ToolFolder("miniforge3"), ToolFolder("anaconda3"),
        ToolFolder(".gem", parts: ["ruby"]), ToolFolder(".local/share/gem", parts: ["ruby"]),
        ToolFolder(".cocoapods", parts: ["repos"]), ToolFolder("Library/Caches/CocoaPods"),
        ToolFolder(".composer", "COMPOSER_HOME", parts: ["vendor"]),
        ToolFolder("Library/Caches/composer"),
        ToolFolder(
            ".dotnet",
            parts: [
                "dotnet", "host", "packs", "sdk", "sdk-manifests", "shared", "templates", "tools",
            ]),
        ToolFolder(".nuget", parts: ["packages"]),
        ToolFolder(".pub-cache", "PUB_CACHE", parts: ["bin", "hosted"]),
    ]
}

package enum MiseSettings {
    private static let words = ["token", "secret", "password", "passwd", "credential"]

    // True when the text of a mise settings file sets variables or has a word of a login in it.
    // It reads the lines and not the TOML, so an odd way to write a table counts as well.
    static func holdVariables(_ text: String) -> Bool {
        let text = text.lowercased()
        if words.contains(where: text.contains) { return true }
        return text.split(whereSeparator: \.isNewline).contains { line in
            let line = line.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            guard !line.hasPrefix("#") else { return false }
            let name = line.drop { $0 == "[" }.prefix { $0 != "=" && $0 != "]" }
            return name.split(separator: ".").contains("env") || line.contains("env={")
        }
    }
}
