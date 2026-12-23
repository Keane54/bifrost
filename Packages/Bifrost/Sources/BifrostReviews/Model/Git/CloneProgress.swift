// How far a clone is, from what git says on stderr with --progress. git writes each new figure over
// the last one, so its lines end in a carriage return, and a piece of output can stop anywhere.
import Foundation

package enum CloneProgress: Sendable, Equatable {
    // GitHub is putting the download together, and there's nothing to count yet.
    case starting
    // The download, in percent.
    case receiving(Int)
    // Everything's here, and git is putting it in order.
    case finishing
}

struct CloneProgressReader {
    private var rest = Data()

    // What the new piece says, or nil when that's nothing new.
    mutating func read(_ piece: Data) -> CloneProgress? {
        rest.append(piece)
        guard let end = rest.lastIndex(where: { $0 == 0x0D || $0 == 0x0A }) else { return nil }
        let lines = String(decoding: rest[...end], as: UTF8.self)
        rest = Data(rest[rest.index(after: end)...])
        return lines.split(whereSeparator: \.isNewline).lazy.compactMap(Self.progress).last
    }

    // Lines of the server's own counting start with "remote:", so they don't match.
    private static func progress(_ line: Substring) -> CloneProgress? {
        if line.hasPrefix("Resolving deltas:") { return .finishing }
        guard let match = line.prefixMatch(of: /Receiving objects: +([0-9]{1,3})%/),
            let percent = Int(match.1)
        else { return nil }
        return .receiving(min(percent, 100))
    }

    // What git says went wrong, without the lines that only tell how far it was.
    static func errors(in stderr: String) -> String {
        stderr.split(whereSeparator: \.isNewline).filter { line in
            line.hasPrefix("fatal:") || line.hasPrefix("error:")
        }.joined(separator: "\n")
    }
}
