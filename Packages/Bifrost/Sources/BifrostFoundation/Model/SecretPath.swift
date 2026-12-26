// The places in the home that hold logins or keys (docs/behaviour/reviews.md, "What a round can
// read").

// A file or a folder below the home of the user that a request session never reads: the sandbox
// read rules refuse Bash, and the deny list refuses the file tools. This enum is the one list of
// them.
package enum SecretPath: String, CaseIterable, Sendable {
    // The folder of Bifrost: the Reviews state (the token of each round) and every clone.
    case bifrost = ".bifrost"
    case ssh = ".ssh"
    case gnupg = ".gnupg"
    case aws = ".aws"
    case gh = ".config/gh"
    case ghData = "Library/Application Support/gh"
    case netrc = ".netrc"
    case gitCredentials = ".git-credentials"
    // The whole folder, so also its config.json with the logins of the registries.
    case docker = ".docker"
    case npm = ".npmrc"
    case gem = ".gem/credentials"
    case kube = ".kube"
    case keychains = "Library/Keychains"
    case gcloud = ".config/gcloud"
    case azure = ".azure"
    case vault = ".vault-token"
    // The logins that build tools keep next to the packages a round may read.
    case cargo = ".cargo/credentials.toml"
    case oldCargo = ".cargo/credentials"
    case maven = ".m2/settings.xml"
    case gradle = ".gradle/gradle.properties"
    case composer = ".composer/auth.json"
    case bundler = ".bundle/config"
    case pypi = ".pypirc"
    case yarn = ".yarnrc.yml"
    case dart = ".pub-cache/credentials.json"
    case newDart = "Library/Application Support/dart/pub-credentials.json"
    case uv = ".local/share/uv/credentials"
    case newGem = ".local/share/gem/credentials"
    case miseKey = ".config/mise/age.txt"
    case miseTokens = ".config/mise/github_tokens.toml"
    case mavenKey = ".m2/settings-security.xml"
    case newComposer = ".config/composer/auth.json"
    case nuget = ".nuget/NuGet/NuGet.Config"
    // The address of a private channel has its token in it.
    case miniconda = "miniconda3/.condarc"
    case miniforge = "miniforge3/.condarc"
    case anaconda = "anaconda3/.condarc"

    // True for a file. Each other secret path is a folder.
    package var isFile: Bool {
        switch self {
        case .netrc, .gitCredentials, .npm, .gem, .vault, .cargo, .oldCargo, .maven, .gradle,
            .composer, .bundler, .pypi, .yarn, .dart, .newDart, .newGem, .miseKey, .miseTokens,
            .mavenKey, .newComposer, .nuget, .miniconda, .miniforge, .anaconda:
            true
        default: false
        }
    }
}
