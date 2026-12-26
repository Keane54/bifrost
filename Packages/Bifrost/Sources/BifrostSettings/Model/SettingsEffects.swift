import BifrostKeyboard

// The effects of a settings change (docs/behaviour/settings.md, "When a setting changes"): the
// work that a change starts outside the settings file. The registry follows the escalation time
// and the poll interval itself, Reviews follows its settings and the window applies the look at
// each change, so these settings give no effect here. A change of the terminal app needs no effect:
// the app finds the installed apps at each use and keeps no cache.
public enum SettingsEffect: Sendable, Equatable {
    // Start at login: register or remove the login item.
    case loginItem(on: Bool)
    // A key that the menu shows changed: build the menu again.
    case menu
    // Start or stop the poll of the account usage.
    case accountUsage(on: Bool)
    // Check for updates automatically.
    case updates(on: Bool)
}

package enum SettingsEffects {
    // The effects of a change from old to new, in this order: login item, menu, account usage,
    // updates. Each of these settings that changed gives one effect.
    package static func effects(_ old: Settings, _ new: Settings) -> [SettingsEffect] {
        var effects: [SettingsEffect] = []
        if old.startAtLogin != new.startAtLogin {
            effects.append(.loginItem(on: new.startAtLogin))
        }
        if menuKeysChanged(old, new) { effects.append(.menu) }
        if old.accountUsage != new.accountUsage {
            effects.append(.accountUsage(on: new.accountUsage))
        }
        if old.autoUpdate != new.autoUpdate { effects.append(.updates(on: new.autoUpdate)) }
        return effects
    }

    // The value of Start at login that the start of a release app saves: the real state of the
    // login item. The user can change the login item in System Settings while Bifrost does not
    // run, so the real state wins over the file. nil: the two agree, and nothing changes.
    package static func loginItemFix(_ settings: Settings, realOn: Bool) -> Bool? {
        settings.startAtLogin == realOn ? nil : realOn
    }

    // True when a key that the menu shows changed. The key map reads the stored keys with the key
    // rules, so a stored default key or an entry that the rules do not read changes no key.
    private static func menuKeysChanged(_ old: Settings, _ new: Settings) -> Bool {
        guard old.keys != new.keys else { return false }
        let before = KeyMap(stored: old.keys)
        let after = KeyMap(stored: new.keys)
        return KeySlot.all.contains { slot in
            (slot.isMenu || slot == .settings || slot == .openReviewWindow)
                && before[slot] != after[slot]
        }
    }
}
