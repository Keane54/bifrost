import BifrostFoundation
import BifrostSessions

// What an Overview remembers (docs/behaviour/overview.md, "What an Overview remembers"). Up to 2.2
// the same value held its tabs. They're ignored here and written back as they were, so an older
// Bifrost still finds them.
package struct OverviewConfig: Sendable, Equatable {
    // Whether the details of the selected session show beside the rows.
    package var showsDetails = false
    package var folded = Self.foldedAtFirst
    // The fields of the saved value that nothing here uses.
    private var unknown = UnknownFields()

    package static let standard = OverviewConfig()
    private static let foldedAtFirst: Set<SessionGroup> = [.dismissed, .parked]
    private static let keys: Set<String> = ["details", "folded"]

    // nil for a value that isn't an object.
    package static func parse(_ value: JSONValue?) -> OverviewConfig? {
        guard let fields = value?.object else { return nil }
        var config = OverviewConfig()
        config.unknown = UnknownFields(fields, known: keys)
        config.showsDetails = fields["details"] == .bool(true)
        if let folded = fields["folded"]?.array {
            config.folded = Set(folded.compactMap { $0.string.flatMap(SessionGroup.init) })
        }
        return config
    }

    // Each has a key only when somebody changed it.
    package var json: JSONValue {
        var known: [String: JSONValue] = [:]
        if showsDetails { known["details"] = .bool(true) }
        if folded != Self.foldedAtFirst {
            known["folded"] = .array(
                SessionGroup.allCases.filter(folded.contains).map { .string($0.rawValue) })
        }
        return .object(unknown.merged(with: known))
    }
}
