// The variables that a round's commands don't get (docs/behaviour/reviews.md, "What a round can
// read").
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the variables a round doesn't get")
struct SecretVariablesTests {
    @Test(arguments: [
        "GITHUB_TOKEN", "NPMTOKEN", "AWS_SECRET_ACCESS_KEY", "OPENAI_API_KEY", "db_password",
        "SENTRY_DSN", "SSH_AUTH_SOCK", "GH_PAT",
    ])
    func aNameThatSaysSecret(name: String) {
        expectEqual(SecretVariables.of([name: "x"]), [name: "x"])
    }

    @Test(arguments: [
        "PATH", "HOME", "PWD", "NVM_DIR", "KEYBOARD", "MONKEY_ISLAND", "PATTERN", "AUTHOR",
        "GIT_CONFIG_KEY_0", "COMPASS",
    ])
    func anOrdinaryNameStays(name: String) {
        #expect(SecretVariables.of([name: "/usr/bin"]).isEmpty)
    }

    // A value with the form of a login goes whatever its name is.
    @Test func aValueThatLooksLikeALogin() {
        let token = "ghp_" + String(repeating: "a", count: 36)
        expectEqual(SecretVariables.of(["EDITOR_THING": token]).count, 1)
        let database = "postgres://me:" + "pw@localhost/a"
        expectEqual(SecretVariables.of(["DATABASE_URL": database]).count, 1)
        expectEqual(SecretVariables.of(["GIT_CONFIG_VALUE_0": token]).count, 1)
        #expect(SecretVariables.of(["SITE": "https://example.com:80/a@b"]).isEmpty)
    }

    // Claude Code refuses a list with a name that no shell could use.
    @Test func aNameNoShellCanUseIsLeftOut() {
        #expect(SecretVariables.of(["A.TOKEN": "x", "1TOKEN": "x"]).isEmpty)
    }
}
