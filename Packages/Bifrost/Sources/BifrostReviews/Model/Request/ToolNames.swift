// The commands of a project's checks whose version matters. git, make and the shell's own
// commands aren't here: closing one of those would stop everything else as well.
package enum ToolNames {
    package static let all = [
        "node", "npm", "npx", "pnpm", "pnpx", "yarn", "yarnpkg", "bun", "bunx", "deno",
        "corepack", "python", "python3", "pip", "pip3", "uv", "poetry", "pipenv", "ruby", "bundle",
        "bundler", "gem", "rake", "pod", "java", "javac", "gradle", "mvn", "kotlin", "kotlinc",
        "cargo", "rustc", "rustup", "go", "gofmt", "php", "composer", "swift", "swiftc", "dotnet",
        "dart", "flutter", "cmake", "ninja",
    ]
}
