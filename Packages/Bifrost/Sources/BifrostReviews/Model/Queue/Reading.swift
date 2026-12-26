// What was read from GitHub, and how well. A value that couldn't be read never looks like none, and
// one that was only read in part never looks complete.
import Foundation

package enum Reading<Value> {
    case whole(Value, at: Date)
    // GitHub gave a part of it. A count of a part is "at least".
    case part(Value, at: Date)
    // Why it couldn't be read, when there's something to say.
    case unread(String?)

    package var value: Value? {
        switch self {
        case .whole(let value, _), .part(let value, _): value
        case .unread: nil
        }
    }

    package var at: Date? {
        switch self {
        case .whole(_, let at), .part(_, let at): at
        case .unread: nil
        }
    }
}

extension Reading: Sendable where Value: Sendable {}
extension Reading: Equatable where Value: Equatable {}
