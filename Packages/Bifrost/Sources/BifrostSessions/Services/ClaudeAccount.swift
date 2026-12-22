import BifrostFoundation
import Foundation
import Synchronization

// Who pays for what Bifrost runs, for Settings. leavesKeyOut is true when the user's shell has an
// API key that Bifrost leaves out of its runs.
package enum AccountPayer: Sendable, Equatable {
    case plan(leavesKeyOut: Bool)
    // The API key in the user's shell.
    case shellKey
    // Another key, a token, a gateway or a cloud provider, from the shell or the agent's own
    // settings.
    case other
    case nobody
    // No check has worked, or its answer has a name that this version doesn't know.
    case unknown(leavesKeyOut: Bool)
}

// The one home of the rule that a run of Bifrost only gets an API key when it's known that no plan
// would pay (docs/behaviour/process.md, "Which account pays"). Claude Code always takes
// ANTHROPIC_API_KEY before a plan in a print run, and a background session can too, so a key
// that's in the shell for another program would be billed for the lot. ClaudeRunner asks this for
// the env of every run, so no caller can forget it, and its copies share one answer.
//
// The key goes in only after a check whose answer this version understands. A run that would be
// billed to it asks again just before it starts (mayStart), so a sign-in with a plan counts from
// the next run, and nobody else pays for a check.
package final class ClaudeAccount: Sendable {
    private enum SignIn {
        case plan, other, nobody
        // A cloud provider from the agent's own settings, which comes before the key.
        case provider
        // Signed in without the key, in a way that this version has no name for.
        case unnamed

        var letsTheKeyIn: Bool { self != .plan && self != .unnamed }
    }

    private struct State {
        // nil until a check works, and after one that failed, unless a plan was known.
        var signIn: SignIn?
        // The check that runs, for each run that needs its answer.
        var check: Task<Void, Never>?
    }

    private struct Status: Decodable {
        var authMethod: String
        var loggedIn: Bool?
    }

    static let key = "ANTHROPIC_API_KEY"
    static let statusArguments = ["auth", "status", "--json"]

    // Why a run didn't start while the account isn't known.
    package static let unknownText =
        "Bifrost couldn't check which account pays, so it didn't start this, as your API key could "
        + "be billed. Try again, or look in Settings > General."

    private let state = Mutex(State())

    package init() {}

    // The env of a run, from the clean base env.
    func environment(_ base: [String: String]) -> [String: String] {
        guard leavesKeyOut(base) else { return base }
        return Self.withoutKey(base)
    }

    func payer(_ base: [String: String]) -> AccountPayer {
        if Self.isSetUp(base) || Self.hasProvider(base) { return .other }
        let leavesKeyOut = leavesKeyOut(base)
        switch signIn {
        case nil, .unnamed: return .unknown(leavesKeyOut: leavesKeyOut)
        case .plan: return .plan(leavesKeyOut: leavesKeyOut)
        case .provider: return .other
        case .other: return Self.hasKey(base) ? .shellKey : .other
        case .nobody: return Self.hasKey(base) ? .shellKey : .nobody
        }
    }

    // True when a run that a model answers may start now. With a key that would go in, or with an
    // account that isn't known, it checks first. false: the account still isn't known.
    func mayStart(
        _ base: [String: String], path: String, runner: any CommandRunner
    ) async -> Bool {
        guard Self.hasKey(base), signIn?.letsTheKeyIn ?? true else { return true }
        await check(base, path: path, runner: runner)
        return signIn != nil
    }

    // Asks Claude Code how it signs in without the key. A call while a check runs waits for that
    // one. The check has a task of its own, so a cancel of one caller doesn't end it for the rest.
    func check(_ base: [String: String], path: String, runner: any CommandRunner) async {
        let command = Command(
            path, Self.statusArguments, environment: Self.withoutKey(base), timeout: .seconds(10))
        let task = state.withLock { state in
            if let check = state.check { return check }
            let check = Task {
                // It exits with 1 when nobody is signed in, so only the output counts.
                let answer = Self.signIn(await runner.run(command).stdout)
                self.state.withLock { state in
                    // A plan that's known keeps the key out, so a failed check changes nothing.
                    if answer != nil || state.signIn != .plan { state.signIn = answer }
                    state.check = nil
                }
            }
            state.check = check
            return check
        }
        await task.value
    }

    private var signIn: SignIn? { state.withLock { $0.signIn } }

    // The sign-in that the output names, or nil when it says nothing Bifrost can use. The methods
    // are the ones that Claude Code documents. Only those let the key in, so a new one never does
    // by accident.
    private static func signIn(_ output: String) -> SignIn? {
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(output.utf8)) else {
            return nil
        }
        switch status.authMethod {
        // oauth_token is a plan's long-lived token. It's also ANTHROPIC_AUTH_TOKEN, which comes
        // before the key (isSetUp).
        case "claude.ai", "oauth_token": return .plan
        case "none": return .nobody
        case "api_key", "api_key_helper": return .other
        case "third_party": return .provider
        default: return status.loggedIn == true ? .unnamed : nil
        }
    }

    // True when the env has a key that a run could be billed to.
    static func hasKey(_ base: [String: String]) -> Bool {
        base[key]?.isEmpty == false && !isSetUp(base) && !hasProvider(base)
    }

    // A provider comes before the key, so the key has no use there.
    private func leavesKeyOut(_ base: [String: String]) -> Bool {
        if Self.hasProvider(base) { return !Self.isSetUp(base) }
        return Self.hasKey(base) && signIn?.letsTheKeyIn != true
    }

    private static func withoutKey(_ base: [String: String]) -> [String: String] {
        isSetUp(base) ? base : base.filter { name, _ in name != key }
    }

    // True for an env that the user set up for Claude Code itself, which stays whole: a gateway,
    // whose key it is, as the plan's own token would go there without it, or a token for the API,
    // which Claude Code takes before the key.
    private static func isSetUp(_ base: [String: String]) -> Bool {
        if base["ANTHROPIC_AUTH_TOKEN"]?.trimmed().isEmpty == false { return true }
        guard let address = base["ANTHROPIC_BASE_URL"]?.trimmed(),
            let host = URL(string: address)?.host()?.lowercased()
        else { return false }
        return host != "api.anthropic.com" && host != "api.anthropic.com."
    }

    // True when the user chose a cloud provider in their shell. A value that doesn't switch it on
    // for certain doesn't count, as the key or a plan would pay then.
    private static func hasProvider(_ base: [String: String]) -> Bool {
        ChildEnvironment.providers.contains { name in
            let value = base[name]?.trimmed().lowercased() ?? ""
            return ["1", "true", "yes", "on"].contains(value)
        }
    }
}
