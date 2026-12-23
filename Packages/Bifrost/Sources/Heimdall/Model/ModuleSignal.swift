import BifrostModuleHostCore

// Every signal Bifrost sends a module, with the value each one carries. The specs list the same
// ones for the SDK, each in the capability it's about, and ModuleSignalTests holds these to them,
// names and values alike, so this is the only place that makes one.
package enum ModuleSignal: Sendable, Equatable {
    // The title bar's Refresh.
    case refresh
    // The ids of the module's open panels, in its manifest's order.
    case panels([String])
    // The id of the panel that got the focus.
    case focus(String)
    // The Slack channels with something new, with connection when Slack has connected or gone and
    // chosen when the user has changed what the module can read.
    case update(slack: [String], connection: Bool, chosen: Bool)

    var name: String {
        switch self {
        case .refresh: "refresh"
        case .panels: "panels"
        case .focus: "focus"
        case .update: "update"
        }
    }

    // connection and chosen are only ever true, so each is left out otherwise.
    var value: WireValue {
        switch self {
        case .refresh: return .null
        case .panels(let ids): return .array(ids.map(WireValue.string))
        case .focus(let panel): return .string(panel)
        case .update(let slack, let connection, let chosen):
            var value: [String: WireValue] = ["slack": .array(slack.map(WireValue.string))]
            if connection { value["connection"] = .bool(true) }
            if chosen { value["chosen"] = .bool(true) }
            return .object(value)
        }
    }
}
