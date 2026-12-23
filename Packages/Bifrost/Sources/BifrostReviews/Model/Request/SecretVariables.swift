// The variables that a round's commands don't get (docs/behaviour/reviews.md, "What a round can
// read"). The sessions start with the environment of the user's login shell, and people keep
// tokens there. The rule goes by the name, and by a value that looks like a login whatever its
// name is. It can't know every secret, so one with an ordinary name and value stays.
import BifrostFoundation
import Foundation

package enum SecretVariables {
    // A part of a name between two "_" that says the value is a secret.
    private static let parts: Set<String> = [
        "TOKEN", "TOKENS", "SECRET", "SECRETS", "PASSWORD", "PASSWORDS", "PASSWD", "PASS",
        "PASSPHRASE", "CREDENTIAL", "CREDENTIALS", "KEY", "KEYS", "APIKEY", "AUTH", "PAT", "JWT",
        "BEARER", "COOKIE", "DSN",
    ]
    // The ends of a part written as one word, such as NPMTOKEN.
    private static let ends = ["TOKEN", "SECRET", "PASSWORD", "PASSWD", "APIKEY", "CREDENTIALS"]

    // A URL with a login in it, such as postgres://name:password@host. A Regex isn't Sendable, so
    // this is computed.
    private static var login: Regex<Substring> { /:\/\/[^\/\s:@]*:[^\/\s@]+@/ }

    // The variables to take away, by name, with their values.
    package static func of(_ environment: [String: String]) -> [String: String] {
        environment.filter { name, value in
            isName(name) && (saysSecret(name) || looksSecret(value))
        }
    }

    // Claude Code only takes away a variable with a plain name.
    private static func isName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
    }

    // git finds its settings in the environment by a number (GIT_CONFIG_KEY_0) and fails when one
    // is missing, so those go by their value only.
    private static func saysSecret(_ name: String) -> Bool {
        guard !name.hasPrefix("GIT_CONFIG_") else { return false }
        return name.uppercased().split(separator: "_").contains { part in
            parts.contains(String(part)) || ends.contains(where: part.hasSuffix)
        }
    }

    private static func looksSecret(_ value: String) -> Bool {
        TokenMask.holdsToken(value) || value.contains(login)
    }
}
