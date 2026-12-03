import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions

// The filter Bifrost's own data goes through before a module gets it, and the prompt and input
// of a module job go through before they leave: every token of a known form and every one of
// Bifrost's secrets (8 units or more) becomes ***, wherever it sits, keys included, as a module
// can ask for data whose keys are the text it wants. Text the user types into a module's field
// isn't filtered, as handing that text over is what the field is for (user decision,
// 2026-12-01).
package enum SecretFilter {
    // The value with every string cleaned and masked, keys too. The clean (cleanText with lines)
    // takes out every hidden character but tab and LF, so a module that shows Bifrost's own data,
    // a session's name or folder, a branch or a job's answer, never pauses on one, and it comes
    // first, so a token a hidden character split is masked whole. Two keys that come out as the
    // same text can't both stay, so the one that sorts first keeps its value, the same way on
    // every run.
    package static func filter(_ value: WireValue, secrets: [String]) -> WireValue {
        switch value {
        case .null, .bool, .number:
            return value
        case .string(let text):
            return .string(filter(cleanText(text, lines: true), secrets: secrets))
        case .array(let items):
            return .array(items.map { filter($0, secrets: secrets) })
        case .object(let fields):
            var kept: [String: WireValue] = [:]
            for key in fields.keys.sorted() {
                let masked = filter(cleanText(key, lines: true), secrets: secrets)
                guard kept[masked] == nil, let item = fields[key] else { continue }
                kept[masked] = filter(item, secrets: secrets)
            }
            return .object(kept)
        }
    }

    // The text with every token of a known form and every secret masked.
    package static func filter(_ text: String, secrets: [String]) -> String {
        TokenMask.mask(text, secrets: secrets)
    }
}
