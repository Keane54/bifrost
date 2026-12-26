// Pusher sends what this says.
enum Rule {
    case pusher
    static let address = "https://example.com"
    static func goes(_ step: Pusher.Step) -> Bool { step == Rule.Pusher }
    static let text = "\(Pusher.words) and \(Shared.words)"
}

struct Shared {}
