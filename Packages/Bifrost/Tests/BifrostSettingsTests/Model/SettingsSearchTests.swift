// The match of a key in the search of Settings, and Esc and Cmd+F in its field
// (docs/behaviour/settings.md, "Finding a setting"). SettingsFinderTests has the rest.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

// The key of a binding text.
private func key(_ text: String) -> KeyBinding {
    .chord(chord(text))
}

@Suite("the match of a key")
struct KeyMatchTests {
    @Test func theShownFormMatchesWithOrWithoutSpacesInAnyOrder() {
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+T"), "⇧ ⌘ T"))
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+T"), "⌘⇧T"))
        #expect(SettingsSearch.keyMatches(key("Mod+Alt+Shift+Backspace"), "⌥ ⇧ ⌘ ⌫"))
        #expect(SettingsSearch.keyMatches(key("Mod+Enter"), "⌘↵"))
    }

    @Test func aTypedFormMatchesWithSpacesOrWithPlus() {
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+T"), "cmd shift t"))
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+T"), "cmd+shift+t"))
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+T"), "Command + Shift + T"))
        #expect(SettingsSearch.keyMatches(key("Mod+,"), "cmd+,"))
        #expect(SettingsSearch.keyMatches(key("Escape"), "esc"))
        #expect(SettingsSearch.keyMatches(key("Enter"), "return"))
        #expect(SettingsSearch.keyMatches(key("ArrowUp"), "up"))
    }

    @Test func oneModifierAloneMatchesByItsShortNameOrItsSymbol() {
        #expect(SettingsSearch.keyMatches(key("Mod+Control+1"), "ctrl"))
        #expect(SettingsSearch.keyMatches(key("Mod+Control+1"), "⌃"))
        #expect(SettingsSearch.keyMatches(key("Mod+Alt+Shift+Backspace"), "opt"))
        #expect(SettingsSearch.keyMatches(key("Mod+Alt+S"), "option"))
        #expect(!SettingsSearch.keyMatches(key("Mod+N"), "ctrl"))
    }

    // The list shows Ctrl as ⌃, which looks like the caret ^ of the keyboard.
    @Test func theCaretFindsAControlKey() {
        #expect(SettingsSearch.keyMatches(key("Mod+Control+1"), "^ ⌘ 1"))
        #expect(SettingsSearch.keyMatches(key("Mod+Control+1"), "^1"))
        #expect(SettingsSearch.keyMatches(key("Mod+Control+F"), "^"))
        #expect(!SettingsSearch.keyMatches(key("Mod+N"), "^"))
    }

    @Test func aSingleLetterMustBeTheKeyAndALongerWordCanStartAName() {
        #expect(!SettingsSearch.keyMatches(key("Mod+Shift+Tab"), "cmd shift t"))
        #expect(SettingsSearch.keyMatches(key("Mod+Shift+Tab"), "cmd shift ta"))
        #expect(!SettingsSearch.keyMatches(key("Mod+Shift+T"), "cmd shift ta"))
        #expect(!SettingsSearch.keyMatches(key("Mod+Shift+T"), "cmd shift r"))
        #expect(SettingsSearch.keyMatches(key("Shift+Backspace"), "sh back"))
    }

    // A key with no symbol, for example a function key or a punctuation key, is its own name.
    @Test func aKeyWithNoSymbolIsItsOwnName() {
        #expect(SettingsSearch.keyMatches(key("Mod+F5"), "cmd f5"))
        #expect(SettingsSearch.keyMatches(key("Mod+["), "⌘["))
        #expect(!SettingsSearch.keyMatches(key("Mod+F5"), "cmd f6"))
    }

    @Test func noKeyAndAnEmptyQueryNeverMatch() {
        #expect(!SettingsSearch.keyMatches(.off, "cmd"))
        #expect(!SettingsSearch.keyMatches(key("Mod+N"), "  "))
        #expect(!SettingsSearch.keyMatches(key("Mod+N"), "+"))
    }
}

@Suite("the keys of the search field")
struct SearchFieldTests {
    // The F key of a US keyboard.
    private let fKey = KeyCode(us: "F") ?? KeyCode(.space)

    @Test func escClearsAQueryFirstAndClosesSettingsFromAnEmptyField() {
        expectEqual(SettingsSearch.escape(value: "flash", composing: false), .clear)
        expectEqual(SettingsSearch.escape(value: " ", composing: false), .clear)
        expectEqual(SettingsSearch.escape(value: "", composing: false), .close)
    }

    // During a composition of an input method, Esc only cancels the composition.
    @Test func aSearchDuringACompositionDoesNotClearOrClose() {
        expectEqual(SettingsSearch.escape(value: "flash", composing: true), .ignore)
        expectEqual(SettingsSearch.escape(value: "", composing: true), .ignore)
    }

    @Test func cmdFIsTheShortcut() {
        #expect(SettingsSearch.isSearchShortcut(ev(.keydown, "f", Mods(meta: true))))
        #expect(SettingsSearch.isSearchShortcut(ev(.keydown, "F", Mods(meta: true))))
    }

    // On a layout of another script, the F key types another letter. The place of the key
    // stands in, as for each Bifrost key.
    @Test func cmdFWorksOnALayoutOfAnotherScript() {
        for letter in ["а", "φ"] {
            let event = KeyEvent(keyCode: fKey, characters: letter, modifiers: .command)
            #expect(SettingsSearch.isSearchShortcut(event))
        }
    }

    // On Dvorak, the key at the place of the QWERTY F types "u". A Latin letter is its own key.
    @Test func aLatinLetterAtThePlaceOfFIsNotTheShortcut() {
        let event = KeyEvent(keyCode: fKey, characters: "u", modifiers: .command)
        #expect(!SettingsSearch.isSearchShortcut(event))
    }

    @Test func aKeyOfACompositionIsNotTheShortcut() {
        let event = ev(.keydown, "f", Mods(meta: true, isComposing: true))
        #expect(!SettingsSearch.isSearchShortcut(event))
    }

    @Test func onlyCmdFWithNoOtherModifierIsTheShortcut() {
        let other = [
            ev(.keydown, "f", Mods(shift: true, meta: true)),
            ev(.keydown, "f", Mods(ctrl: true, meta: true)),
            ev(.keydown, "f", Mods(alt: true, meta: true)),
            ev(.keydown, "f"),
            ev(.keydown, "g", Mods(meta: true)),
            ev(.keyup, "f", Mods(meta: true)),
        ]
        for event in other {
            #expect(!SettingsSearch.isSearchShortcut(event))
        }
    }
}
