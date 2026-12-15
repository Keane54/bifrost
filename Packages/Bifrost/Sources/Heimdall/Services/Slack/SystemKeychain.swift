import Foundation
import Security
import Synchronization

// The one file that touches the system keychain, for Slack's sign-in. Everything else goes
// through SecretStore, and check_forbidden.py holds that in two rules: only this file may import
// Security, and only the shell's Heimdall links and the keychain check may name SystemKeychain at
// all. Tests never make one, as the test sandbox stops /usr/bin/security but not the framework,
// so a test that made one would read and write the user's real keychain; they use
// MemorySecretStore, and check KeychainChoices with fake calls.
//
// It keeps one generic password item, account "tokens", under the service it's given. With
// dataProtection the item goes in the data protection keychain, readable only while the Mac is
// unlocked, never synchronised and never moved to another Mac, under the first access group of
// the app's entitlement. A build that isn't entitled to it gets errSecMissingEntitlement, and with
// fallback the item goes in the login keychain instead, with one Event log line a launch; reads
// then look in both, data protection first, a delete clears both, and the next write the data
// protection keychain takes clears the login copy. Without dataProtection (Bifrost Dev, signed ad
// hoc) it only ever uses the login keychain.
package struct SystemKeychain: SecretStore {
    package static let account = "tokens"
    static let fallbackLine =
        "Slack: the keychain wouldn't keep Bifrost's sign-in in its own item, so it's in your "
        + "login keychain instead."

    // The services whose fallback line has gone out this launch.
    private static let fellBack = Mutex<Set<String>>([])

    private let choices: KeychainChoices<SecItemCalls>

    package init(
        service: String, dataProtection: Bool, fallback: Bool,
        log: @escaping @Sendable (String) -> Void
    ) {
        choices = KeychainChoices(
            calls: SecItemCalls(service: service), dataProtection: dataProtection,
            fallback: fallback, fellBack: { Self.noteFallback(service, log: log) })
    }

    // The keychain can block while it talks to securityd, so the work never runs on the caller's
    // actor, which is usually the main one.
    @concurrent package func read() async -> Result<Data?, KeychainProblem> { readNow() }

    @concurrent package func write(_ data: Data) async -> Result<Void, KeychainProblem> {
        writeNow(data)
    }

    @concurrent package func delete() async -> Result<Void, KeychainProblem> { deleteNow() }

    package func readNow() -> Result<Data?, KeychainProblem> { choices.read() }

    package func writeNow(_ data: Data) -> Result<Void, KeychainProblem> { choices.write(data) }

    package func deleteNow() -> Result<Void, KeychainProblem> { choices.delete() }

    private static func noteFallback(_ service: String, log: @Sendable (String) -> Void) {
        let first = fellBack.withLock { $0.insert(service).inserted }
        if first { log(fallbackLine) }
    }
}

// Where the item can be.
package enum KeychainPlace: Sendable, Equatable {
    case dataProtection, login
}

// The keychain's statuses that the choices turn on, named in the one file that may import
// Security, so a test can script them.
package enum KeychainStatus {
    package static let success = errSecSuccess
    package static let notFound = errSecItemNotFound
    package static let missingEntitlement = errSecMissingEntitlement
    package static let interactionNotAllowed = errSecInteractionNotAllowed
}

// The keychain calls on the one item in one place, each giving the keychain's status.
// SystemKeychain makes them with SecItem and a test makes them with a fake, so KeychainChoices
// is tested without going near a keychain.
package protocol KeychainCalls: Sendable {
    // The item's data. A hit that isn't data gives success with no data.
    func read(in place: KeychainPlace) -> (status: OSStatus, data: Data?)
    // Updates the item, or adds it when it isn't there.
    func write(_ data: Data, in place: KeychainPlace) -> OSStatus
    func delete(in place: KeychainPlace) -> OSStatus
}

// Which place each call goes to and what each status means, kept apart from the calls
// themselves. Only a missing entitlement falls back to the login keychain, and only with
// fallback on; a locked keychain (or one that wants a person, which a background app can't be)
// is .locked; nothing there is nil for a read and fine for a delete; and any other status is
// refused as it is.
package struct KeychainChoices<Calls: KeychainCalls>: Sendable {
    private let calls: Calls
    private let dataProtection: Bool
    private let fallback: Bool
    // Runs after a write went to the login keychain because the data protection keychain
    // refused it.
    private let fellBack: @Sendable () -> Void

    package init(
        calls: Calls, dataProtection: Bool, fallback: Bool,
        fellBack: @escaping @Sendable () -> Void
    ) {
        self.calls = calls
        self.dataProtection = dataProtection
        self.fallback = fallback
        self.fellBack = fellBack
    }

    package func read() -> Result<Data?, KeychainProblem> {
        guard dataProtection else { return read(in: .login) }
        let found = read(in: .dataProtection)
        guard fallback else { return found }
        switch found {
        case .success(nil), .failure(.refused(KeychainStatus.missingEntitlement)):
            // An earlier write may have fallen back, so the item can be in the login keychain.
            return read(in: .login)
        default:
            return found
        }
    }

    package func write(_ data: Data) -> Result<Void, KeychainProblem> {
        guard dataProtection else { return Self.outcome(calls.write(data, in: .login)) }
        let status = calls.write(data, in: .dataProtection)
        if status == KeychainStatus.success {
            // A copy an earlier fallback left in the login keychain is out of date now, so it
            // goes rather than sitting there with an old sign-in in it.
            if fallback { _ = calls.delete(in: .login) }
            return .success(())
        }
        guard status == KeychainStatus.missingEntitlement && fallback else {
            return .failure(Self.problem(status))
        }
        let fallen = calls.write(data, in: .login)
        if fallen == KeychainStatus.success { fellBack() }
        return Self.outcome(fallen)
    }

    package func delete() -> Result<Void, KeychainProblem> {
        guard dataProtection else { return Self.outcome(delete(in: .login)) }
        var status = delete(in: .dataProtection)
        guard fallback else { return Self.outcome(status) }
        // Clear the login keychain too, even when the first delete failed, so as little as
        // possible is left behind.
        if status == KeychainStatus.missingEntitlement { status = KeychainStatus.success }
        let login = delete(in: .login)
        return Self.outcome(status == KeychainStatus.success ? login : status)
    }

    private func read(in place: KeychainPlace) -> Result<Data?, KeychainProblem> {
        let found = calls.read(in: place)
        switch found.status {
        case KeychainStatus.success:
            guard let data = found.data else { return .failure(.badData) }
            return .success(data)
        case KeychainStatus.notFound:
            return .success(nil)
        default:
            return .failure(Self.problem(found.status))
        }
    }

    private func delete(in place: KeychainPlace) -> OSStatus {
        let status = calls.delete(in: place)
        return status == KeychainStatus.notFound ? KeychainStatus.success : status
    }

    private static func outcome(_ status: OSStatus) -> Result<Void, KeychainProblem> {
        status == KeychainStatus.success ? .success(()) : .failure(problem(status))
    }

    private static func problem(_ status: OSStatus) -> KeychainProblem {
        status == KeychainStatus.interactionNotAllowed ? .locked : .refused(status)
    }
}

// The real calls, on one generic password item, account "tokens", under the service.
private struct SecItemCalls: KeychainCalls {
    let service: String

    func read(in place: KeychainPlace) -> (status: OSStatus, data: Data?) {
        var query = item(in: place)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    // Updates the item and only adds it when it isn't there, so an item in the login keychain
    // keeps the access list the user gave it. A data protection item gets its accessibility on
    // the update as well as the add, so an older item can't keep a looser one.
    func write(_ data: Data, in place: KeychainPlace) -> OSStatus {
        let query = item(in: place)
        var change: [String: Any] = [kSecValueData as String: data]
        if place == .dataProtection {
            change[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let updated = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        guard updated == errSecItemNotFound else { return updated }
        let add = query.merging(change) { _, new in new }
        let added = SecItemAdd(add as CFDictionary, nil)
        // Another write added it in between, so this one updates it after all.
        guard added == errSecDuplicateItem else { return added }
        return SecItemUpdate(query as CFDictionary, change as CFDictionary)
    }

    func delete(in place: KeychainPlace) -> OSStatus {
        SecItemDelete(item(in: place) as CFDictionary)
    }

    // The data protection item is never synchronisable. ThisDeviceOnly already keeps it off
    // iCloud, and saying so in the query too means none of the calls can touch a synchronised
    // item by mistake.
    private func item(in place: KeychainPlace) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: SystemKeychain.account,
        ]
        if place == .dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrSynchronizable as String] = false
        }
        return query
    }
}
