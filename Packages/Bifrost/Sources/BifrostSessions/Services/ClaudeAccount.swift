import BifrostFoundation
import Foundation
import Synchronization

// Who pays for what Bifrost runs, for Settings. leavesKeyOut is true when the user's shell has an
// API key that Bifrost leaves out of its runs.
package enum AccountPayer: Sendable, Equatable {
    case plan(leavesKeyOut: Bool)
    // The API key in the user's shell.
    case shellKey
    // Another key, a token or a gateway, from the shell or the agent's own settings.
    case other
    case nobody
    // The check failed.
    case unknown(leavesKeyOut: Bool)
}

// The one home of the rule that a run of Bifrost never gets an API key while the user has a plan
// (docs/behaviour/process.md, "Which account pays"). Claude Code always takes ANTHROPIC_API_KEY
// before a plan in a print run, and a background session can too, so a key that's in the shell for
// another program would be billed for the lot. ClaudeRunner asks this for the env of every run,
// so no caller can forget it, and its copies share one answer.
//
// Until a check has said there's no plan the key stays out, because a run that can't sign in says
// so and a bill doesn't.
package final class ClaudeAccount: Sendable {
    private enum SignIn {
        case plan, other, nobody
    }

    private struct Status: Decodable {
        var authMethod: String
    }

    static let key = "ANTHROPIC_API_KEY"
    static let statusArguments = ["auth", "status", "--json"]

    // nil until a check works. A later check that fails keeps the last answer.
    private let signIn = Mutex<SignIn?>(nil)

    package init() {}

    // The env of a run, from the clean base env.
    func environment(_ base: [String: String]) -> [String: String] {
        guard leavesKeyOut(base) else { return base }
        return Self.withoutKey(base)
    }

    func payer(_ base: [String: String]) -> AccountPayer {
        if Self.hasGateway(base) { return .other }
        let leavesKeyOut = leavesKeyOut(base)
        let keyPays = Self.hasKey(base) && !Self.has("ANTHROPIC_AUTH_TOKEN", base)
        switch signIn.withLock({ $0 }) {
        case nil: return .unknown(leavesKeyOut: leavesKeyOut)
        case .plan: return .plan(leavesKeyOut: leavesKeyOut)
        // A token in the shell comes before the key.
        case .other: return keyPays ? .shellKey : .other
        case .nobody: return keyPays ? .shellKey : .nobody
        }
    }

    // Asks Claude Code how it signs in without the key. It exits with 1 when nobody is signed in,
    // so only the output counts.
    func check(_ base: [String: String], path: String, runner: any CommandRunner) async {
        let result = await runner.run(
            Command(
                path, Self.statusArguments, environment: Self.withoutKey(base),
                timeout: .seconds(10)))
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(result.stdout.utf8))
        else { return }
        let answer: SignIn =
            switch status.authMethod {
            case "claude.ai": .plan
            case "none": .nobody
            default: .other
            }
        signIn.withLock { $0 = answer }
    }

    // A key beside a gateway is the gateway's, and without it the plan's own token would go there.
    static func hasKey(_ base: [String: String]) -> Bool {
        has(key, base) && !hasGateway(base)
    }

    private func leavesKeyOut(_ base: [String: String]) -> Bool {
        guard Self.hasKey(base) else { return false }
        return signIn.withLock { $0 == nil || $0 == .plan }
    }

    private static func withoutKey(_ base: [String: String]) -> [String: String] {
        hasGateway(base) ? base : base.filter { name, _ in name != key }
    }

    private static func hasGateway(_ base: [String: String]) -> Bool {
        guard let address = base["ANTHROPIC_BASE_URL"], !address.isEmpty else { return false }
        return URL(string: address)?.host() != "api.anthropic.com"
    }

    private static func has(_ name: String, _ base: [String: String]) -> Bool {
        base[name]?.isEmpty == false
    }
}
