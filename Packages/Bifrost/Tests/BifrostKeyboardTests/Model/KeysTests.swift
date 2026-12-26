// The slots, the bindings and the stored key changes (docs/behaviour/keys.md).
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation
@testable import BifrostKeyboard

private let zones: [FocusZone] = [.chat, .sendBox, .text, .control, .modal, .other]

private func allowedZones(_ slotId: String, _ binding: String) -> [FocusZone] {
    let slot = keySlot(slotId)
    let chord = chord(binding)
    return zones.filter { slot.acts(chord, in: $0) }
}

// The refusal of a key for a slot of a map, or nil when the slot takes the key.
private func refusal(_ slotId: String, _ binding: String, _ keys: KeyMap) -> BindingRefusal? {
    do throws(BindingRefusal) {
        try keys.check(chord(binding), for: keySlot(slotId))
        return nil
    } catch {
        return error
    }
}

private func conflict(_ id: String) -> BindingRefusal { .conflict(with: keySlot(id)) }

// The JSON value of a text, or nil when the text is not JSON.
private func json(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Suite("keys")
struct KeysTests {
    @Test("the menu has two of the slots")
    func menuSlots() {
        let menu = KeySlot.all.filter(\.isMenu).map(\.description).sorted()
        expectEqual(menu, ["close-panel:mod", "toggle-fullscreen:mod"])
    }

    @Test("the slot table keeps its order and defaults")
    func slotOrder() {
        let ids = KeySlot.all.map(\.description)
        expectEqual(ids[0], "new-session:mod")
        expectEqual(ids[1], "select-row.1:mod")
        expectEqual(ids[9], "select-row.9:mod")
        expectEqual(ids[50], "toggle-fullscreen:mod")
        expectEqual(ids[51], "select-prev:key")
        expectEqual(ids[78], "escape:key")
        expectEqual(ids[79], "open:hold")
        expectEqual(ids[88], "set-priority.5:hold")
        expectEqual(ids[89], "dictation:hold")
        expectEqual(KeySlot.dictation.description, "dictation:hold")
        expectEqual(KeySlot("dictation:hold"), .dictation)
        expectEqual(KeySlot.dictation.command, .dictation)
        expectEqual(KeySlot.dictation.defaultBinding, chord("Space"))
        expectEqual(KeySlot.dictation.group, .dictation)
        let row3 = KeySlot("select-row.3:mod")
        expectEqual(row3?.command, .selectRow(3))
        expectEqual(row3?.defaultBinding, chord("Mod+3"))
        expectEqual(KeySlot("set-priority.0:mod")?.command, .setPriority(0))
        expectEqual(KeySlot("set-priority.0:mod")?.defaultBinding, chord("Mod+Control+0"))
        expectEqual(KeySlot("set-priority.4:hold")?.defaultBinding, chord("4"))
        expectEqual(KeySlot("set-priority.4:hold")?.group, .hold)
        expectEqual(KeySlot("load-layout.9:mod")?.defaultBinding, chord("Mod+Alt+9"))
        expectEqual(KeySlot("open:key2")?.defaultBinding, chord("Enter"))
        expectEqual(KeySlot("delete:mod")?.defaultBinding, chord("Mod+Alt+Shift+Backspace"))
        #expect(KeySlot("nope:mod") == nil)
        #expect(KeySlot("select-row.10:mod") == nil)
    }

    @Test("the default map has no conflicts and no reserved keys")
    func defaultsClean() {
        #expect(KeyMap.defaults.conflicts.isEmpty)
        for slot in KeySlot.all {
            #expect(BindingRefusal.reserved(slot.defaultBinding) == nil)
            expectEqual(Chord(slot.defaultBinding.description), slot.defaultBinding)
        }
    }

    @Test("a binding gets sorted modifiers and standard aliases")
    func canonical() {
        expectEqual(Chord("shift+cmd+m")?.description, "Mod+Shift+M")
        expectEqual(Chord("Ctrl+Cmd+1")?.description, "Mod+Control+1")
        expectEqual(Chord("Option+Cmd+Shift+Backspace")?.description, "Mod+Alt+Shift+Backspace")
        expectEqual(Chord("esc")?.description, "Escape")
        expectEqual(Chord("return")?.description, "Enter")
        expectEqual(Chord("meta+up")?.description, "Mod+ArrowUp")
        expectEqual(Chord("Command+f12")?.description, "Mod+F12")
        expectEqual(Chord("Mod+\\")?.description, "Mod+\\")
        for text in [
            "Mod+Shift", "Mod+A+B", "Mod+Mod+A", "Cmd+Mod+A", "Hyper+A", "Mod+F13", "",
            "constructor+K", "__proto__+K", "Mod+toString",
        ] {
            #expect(Chord(text) == nil, "\(text)")
        }
        expectEqual(Chord("Mod+Alt+K"), Chord([.command, .option], key: .character("K")))
    }

    @Test("the reserved shortcuts and the menus are refused")
    func reserved() {
        let mac = [
            "Mod+Tab", "Mod+Space", "Mod+H", "Mod+M", "Mod+Q", "Mod+Alt+Escape", "Mod+Shift+3",
            "Mod+Shift+4", "Mod+Shift+5", "Mod+Shift+Q", "Mod+Shift+/", "Mod+Control+Q",
            "Control+Space",
        ]
        let menu = [
            "Mod+Z", "Mod+Shift+Z", "Mod+X", "Mod+C", "Mod+V", "Mod+A", "Mod+Alt+H", "Mod+=",
            "Mod+-",
        ]
        for binding in mac { expectEqual(BindingRefusal.reserved(chord(binding)), .reservedByMac) }
        for binding in menu {
            expectEqual(BindingRefusal.reserved(chord(binding)), .reservedByMenu)
        }
        expectEqual(BindingRefusal.reserved(chord("cmd+q")), .reservedByMac)
        #expect(BindingRefusal.reserved(chord("Mod+N")) == nil)
    }

    @Suite("checking a binding")
    struct CheckBinding {
        let keys = KeyMap.defaults

        @Test("a conflict is refused and names the other slot")
        func refusesConflict() {
            expectEqual(refusal("new-session:mod", "Mod+L", keys), conflict("event-log:mod"))
        }

        @Test("the current key of a slot is accepted")
        func acceptsCurrent() {
            #expect(refusal("open:mod", "cmd+enter", keys) == nil)
        }

        @Test
        func holdAndSingleShare() {
            #expect(refusal("open:hold", "O", keys) == nil)
            expectEqual(refusal("send-message:hold", "O", keys), conflict("open:hold"))
            expectEqual(refusal("send-message:key", "O", keys), conflict("open:key"))
        }

        @Test("a hold slot takes one letter or one digit")
        func holdForm() {
            for binding in ["Shift+O", "Control+O", "Mod+O", "Enter", "Alt+7", "/"] {
                expectEqual(refusal("open:hold", binding, keys), .holdForm)
            }
            #expect(refusal("open:hold", "7", keys) == nil)
            #expect(refusal("open:hold", "k", keys) == nil)
        }

        @Test("a reserved key is refused")
        func refusesReserved() {
            expectEqual(refusal("open:mod", "Mod+Q", keys), .reservedByMac)
            expectEqual(refusal("open:mod", "Mod+Z", keys), .reservedByMenu)
        }

        @Test
        func menuNeedsMod() {
            for slotId in ["close-panel:mod", "toggle-fullscreen:mod"] {
                for binding in ["W", "Shift+W", "Control+W", "Alt+F", "Control+Shift+F"] {
                    expectEqual(refusal(slotId, binding, keys), .menuNeedsCommand)
                }
            }
            #expect(refusal("close-panel:mod", "Mod+Shift+W", keys) == nil)
            #expect(refusal("toggle-fullscreen:mod", "Mod+Alt+F", keys) == nil)
            // A slot that the menu does not own keeps a key without Mod.
            #expect(refusal("new-session:mod", "Control+K", keys) == nil)
        }

        @Test
        func selfAndNull() {
            let changed = KeyMap([keySlot("event-log:mod"): .off])
            #expect(refusal("event-log:mod", "Mod+L", changed) == nil)
            #expect(refusal("new-session:mod", "Mod+L", changed) == nil)
        }
    }

    @Suite("custom keys")
    struct ParseCustomKeys {
        @Test("known slots with good keys stay")
        func keepsGood() {
            let data = json(
                #"""
                {"copy-id:key": null, "foo:mod": "Mod+J", "open:hold": "Shift+O",
                 "open:mod": "cmd+k", "stop:mod": "Mod+Q", "x": 5}
                """#)
            let kept = keyChanges(["copy-id:key": nil, "open:mod": "Mod+K"])
            expectEqual(KeyChanges(stored: data), kept)
        }

        @Test("data that is not a plain object gives an empty object")
        func notObject() {
            #expect(KeyChanges(stored: json("null")).isEmpty)
            #expect(KeyChanges(stored: json("[]")).isEmpty)
            #expect(KeyChanges(stored: json("\"x\"")).isEmpty)
            #expect(KeyChanges(stored: nil).isEmpty)
        }

        @Test
        func dropsMenuWithoutMod() {
            let data = json(#"{"close-panel:mod": "W", "toggle-fullscreen:mod": "Mod+Alt+F"}"#)
            let kept = keyChanges(["toggle-fullscreen:mod": "Mod+Alt+F"])
            expectEqual(KeyChanges(stored: data), kept)
        }

        @Test("a conflict in the file stays")
        func keepsConflict() {
            let parsed = KeyChanges(stored: json(#"{"new-session:mod": "cmd+l"}"#))
            expectEqual(parsed, keyChanges(["new-session:mod": "Mod+L"]))
        }

        // A key named "__proto__" is not a slot, so the stored changes keep only the slot.
        @Test("the prototype key is ignored")
        func prototypeKey() {
            let result = KeyChanges(stored: json(#"{"__proto__": "Mod+K", "open:mod": "Mod+K"}"#))
            expectEqual(Array(result.bindings.keys), [keySlot("open:mod")])
        }
    }

    @Test("changes apply and null removes a key")
    func effective() {
        let keys = KeyMap(keyChanges(["open:mod": "Mod+K", "stop:mod": nil]))
        expectEqual(keys[keySlot("open:mod")], .chord(chord("Mod+K")))
        expectEqual(keys[keySlot("stop:mod")], .off)
        expectEqual(keys[keySlot("new-session:mod")], .chord(chord("Mod+N")))
    }

    @Test("setting a slot key to its default removes the entry, and no change keeps the value")
    func setAndReset() {
        let open = keySlot("open:mod")
        let stop = keySlot("stop:mod")
        var changes = KeyChanges()
        changes.set(.chord(chord("cmd+enter")), for: open)
        #expect(changes.isEmpty)
        changes.set(.chord(chord("Mod+K")), for: open)
        expectEqual(changes, keyChanges(["open:mod": "Mod+K"]))
        let changed = changes
        changes.set(.chord(chord("Mod+K")), for: open)
        expectEqual(changes, changed)
        changes.set(.off, for: stop)
        expectEqual(changes, keyChanges(["open:mod": "Mod+K", "stop:mod": nil]))
        changes.reset(stop)
        expectEqual(changes, changed)
        changes.reset(stop)
        expectEqual(changes, changed)
        changes.set(.chord(chord("Mod+Enter")), for: open)
        #expect(changes.isEmpty)
    }

    @Test("conflicts list the pairs of one class in slot order")
    func conflicts() {
        let keys = KeyMap(keyChanges(["event-log:mod": "Mod+N", "send-message:hold": "O"]))
        let pairs = [
            KeyConflict(first: keySlot("new-session:mod"), second: keySlot("event-log:mod")),
            KeyConflict(first: keySlot("open:hold"), second: keySlot("send-message:hold")),
        ]
        expectEqual(keys.conflicts, pairs)
        #expect(KeyMap(keyChanges(["open:key": nil, "send-message:key": nil])).conflicts.isEmpty)
    }

    @Test("active bindings skip menu slots, null keys and later conflicts")
    func activeSkips() {
        let list = KeyMap(keyChanges(["event-log:mod": "Mod+N", "stop:mod": nil])).activeBindings
        let ids = list.filter { $0.chord == chord("Mod+N") }.map(\.slot.description)
        expectEqual(ids, ["new-session:mod"])
        // Every other slot has its key. The chat input reads the dictation key itself.
        let skipped = [keySlot("stop:mod"), keySlot("event-log:mod"), .dictation]
        let active = KeySlot.all.filter { !$0.isMenu && !skipped.contains($0) }
        expectEqual(list.map(\.slot), active)
    }

    @Test("a key that something else already had stays there")
    func reviewWindowKey() {
        expectEqual(KeyMap.defaults[.openReviewWindow].chord, chord("Mod+P"))
        let keys = KeyMap(keyChanges(["event-log:mod": "Mod+P"]))
        expectEqual(keys[keySlot("event-log:mod")].chord, chord("Mod+P"))
        #expect(keys[.openReviewWindow].chord == nil && keys.conflicts.isEmpty)
        // N, E and D came later too, so a key of theirs that somebody uses isn't taken away.
        let taken = KeyMap(keyChanges(["stop:key": "D"]))
        expectEqual(taken[keySlot("stop:key")].chord, chord("D"))
        #expect(taken[.dismiss].chord == nil && taken.conflicts.isEmpty)
        #expect(taken[.nextAlert].chord == chord("N") && taken[.showAgents].chord == chord("E"))
        let moved = KeyMap(keyChanges(["new-session:mod": "Mod+Shift+N"]))
        expectEqual(moved[keySlot("new-session:mod")].chord, chord("Mod+Shift+N"))
        #expect(moved[.openNextAlert].chord == nil && moved.conflicts.isEmpty)
        expectEqual(moved[.nextAlert].chord, chord("N"))
        let details = KeyMap(keyChanges(["rename:key": "Shift+I"]))
        expectEqual(details[keySlot("rename:key")].chord, chord("Shift+I"))
        #expect(details[.toggleDetails].chord == nil && details.conflicts.isEmpty)
    }

    @Test
    func menuKeepsKey() {
        let list = KeyMap(keyChanges(["event-log:mod": "Mod+W"])).activeBindings
        #expect(!list.contains { $0.slot == keySlot("event-log:mod") })
    }

    @Test("allowed keys follow the key rules")
    func allowedSpec() {
        let noModal: [FocusZone] = [.chat, .sendBox, .text, .control, .other]
        expectEqual(allowedZones("new-session:mod", "Mod+N"), noModal)
        expectEqual(allowedZones("copy-id:mod", "Control+K"), [.sendBox, .text, .control, .other])
        expectEqual(allowedZones("open:key", "O"), [.control, .other])
        expectEqual(allowedZones("open:key2", "Enter"), [.other])
        expectEqual(allowedZones("next-overview-tab:key", "Tab"), [.other])
        expectEqual(allowedZones("prev-overview-tab:key", "Shift+Tab"), [.other])
        expectEqual(allowedZones("escape:key", "Escape"), [.sendBox, .control, .other])
        expectEqual(allowedZones("select-next:key", "ArrowDown"), [.other])
        expectEqual(allowedZones("delete:key", "Shift+Backspace"), [.control, .other])
    }

    @Test("arrow keys, Home and End stay allowed with a control")
    func allowedControl() {
        let down = keySlot("select-next:key")
        let up = keySlot("select-prev:key")
        // A tab list, a radio group, a pop-up button and a menu move with these keys.
        expectEqual(down.acts(chord("ArrowDown"), in: .control), false)
        expectEqual(down.acts(chord("ArrowDown"), in: .other), true)
        expectEqual(allowedZones("select-prev:key", "ArrowUp"), [.other])
        expectEqual(allowedZones("select-prev:key", "ArrowLeft"), [.other])
        expectEqual(allowedZones("select-next:key", "ArrowRight"), [.other])
        expectEqual(allowedZones("select-next:key", "Shift+ArrowDown"), [.other])
        expectEqual(allowedZones("select-prev:key", "Home"), [.other])
        expectEqual(allowedZones("select-next:key", "End"), [.other])
        expectEqual(up.acts(chord("Home"), in: .control), false)
        // Mod+ArrowDown works at all times. Another single key still acts on a control.
        #expect(allowedZones("select-next:mod", "Mod+ArrowDown").contains(.control))
        expectEqual(allowedZones("stop:key", "Backspace"), [.control, .other])
    }

    @Test("a hold key acts only in the other zone")
    func allowedHold() {
        expectEqual(allowedZones("open:hold", "O"), [.other])
        expectEqual(allowedZones("set-priority.3:hold", "3"), [.other])
    }

    @Suite("the dictation slot")
    struct DictationSlot {
        let keys = KeyMap.defaults

        @Test("a slot takes Space, a letter, a digit or punctuation with no modifier")
        func takes() {
            for binding in ["Space", "space", "k", "7", "/", "`"] {
                #expect(refusal("dictation:hold", binding, keys) == nil, "\(binding)")
            }
        }

        @Test("a modifier and a key that types no character are refused")
        func refuses() {
            for binding in ["Shift+Space", "Mod+K", "Alt+7", "Control+/", "Enter", "F5", "Tab"] {
                expectEqual(refusal("dictation:hold", binding, keys), .dictationForm)
            }
        }

        @Test("the slot may share a key because it acts only in a chat window")
        func shares() {
            #expect(refusal("dictation:hold", "O", keys) == nil)
            #expect(refusal("dictation:hold", "1", keys) == nil)
            expectEqual(refusal("open:hold", "Space", keys), .holdForm)
            #expect(KeyMap([.dictation: .chord(chord("O"))]).conflicts.isEmpty)
        }

        @Test("the slot can be Off and the stored key stays")
        func off() {
            expectEqual(KeyChanges(stored: json(#"{"dictation:hold": null}"#)), [.dictation: .off])
            let slash = KeyChanges(stored: json(#"{"dictation:hold": "/"}"#))
            expectEqual(slash, [.dictation: .chord(chord("/"))])
            #expect(KeyChanges(stored: json(#"{"dictation:hold": "Shift+K"}"#)).isEmpty)
            expectEqual(KeyMap([.dictation: .off])[.dictation], .off)
            #expect(KeyMap([.dictation: .off]).dictationKey == nil)
            expectEqual(KeyMap.defaults.dictationKey, KeyCode(.space))
        }

        @Test("the slot is not a registered binding and acts only in a chat window")
        func notRegistered() {
            #expect(!keys.activeBindings.contains { $0.slot == .dictation })
            expectEqual(allowedZones("dictation:hold", "Space"), [.chat])
        }
    }

    // The native menu gets a key equivalent: the key text and the modifier flags of the item.
    @Test func keyEquivalentGivesTheKeyAndTheModifiersOfTheMenuItem() {
        let cases: [(String, String, KeyEvent.Modifiers)] = [
            ("Mod+W", "w", .command), ("Mod+Control+F", "f", [.command, .control]),
            ("Mod+ArrowUp", "\u{F700}", .command), ("Mod+Enter", "\r", .command),
            ("Mod+Alt+Shift+Backspace", "\u{8}", [.command, .option, .shift]),
            ("Escape", "\u{1B}", []), ("Mod+ArrowLeft", "\u{F702}", .command),
            ("Mod+F12", "\u{F70F}", .command), ("Mod+F1", "\u{F704}", .command),
            ("Mod+Shift+/", "/", [.command, .shift]), ("Space", " ", []),
        ]
        for (binding, key, modifiers) in cases {
            expectEqual(chord(binding).keyEquivalent, key, "\(binding)")
            expectEqual(chord(binding).modifiers, modifiers, "\(binding)")
        }
    }

    @Test func theTwoMenuSlotsHaveTheirKeys() {
        expectEqual(KeyMap.defaults[.closePanel], .chord(chord("Mod+W")))
        expectEqual(KeyMap.defaults[.toggleFullscreen], .chord(chord("Mod+Control+F")))
        // A changed key of a menu slot gives its own key equivalent.
        let changed = KeyMap([.closePanel: .chord(chord("Mod+Shift+W"))])
        expectEqual(changed[.closePanel].chord?.keyEquivalent, "w")
        expectEqual(changed[.closePanel].chord?.modifiers, [.command, .shift])
    }
}
