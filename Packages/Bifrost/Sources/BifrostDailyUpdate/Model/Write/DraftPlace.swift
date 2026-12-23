import BifrostFoundation
import Foundation

// Which sentence of a draft the user is in, so the evidence for it can be shown.
package struct DraftPlace: Sendable, Equatable {
    package var heading: Int
    package var sentences: [DraftSentence]
    // True when the words there are the user's own, and the sentences are what they were before.
    package var isChanged: Bool

    package init(heading: Int, sentences: [DraftSentence], isChanged: Bool = false) {
        self.heading = heading
        self.sentences = sentences
        self.isChanged = isChanged
    }

    // offset counts the characters of plain, which is the draft as the editor shows it, with no
    // stars. nil on a heading or a fixed line.
    package static func at(
        _ offset: Int, in plain: String, _ work: AreaWork, headings: [String]
    ) -> DraftPlace? {
        guard let index = plain.index(plain.startIndex, offsetBy: offset, limitedBy: plain.endIndex)
        else { return nil }
        let line = plain.lineRange(for: index..<index)
        guard !plain[line].trimmed().isEmpty else { return nil }
        // The last heading above the line, or the one on it.
        var heading: Int?
        for text in plain[..<line.upperBound].split(separator: "\n") {
            if let found = headings.firstIndex(where: { !$0.isEmpty && Self.names(text, $0) }) {
                heading = found
            }
        }
        if let heading, Self.names(plain[line], headings[heading]) { return nil }
        guard let heading = heading ?? headings.firstIndex(of: "") else { return nil }
        let own = work.sentences.filter { $0.heading == heading }
        for sentence in own {
            for range in plain[line].ranges(of: sentence.text)
            where range.lowerBound <= index && index <= range.upperBound {
                return DraftPlace(heading: heading, sentences: [sentence], isChanged: false)
            }
        }
        let changed = own.filter { !plain.contains($0.text) }
        return DraftPlace(heading: heading, sentences: changed, isChanged: true)
    }

    private static func names(_ line: some StringProtocol, _ heading: String) -> Bool {
        let line = line.trimmed().drop { $0 == "#" || $0 == "*" || $0 == " " }
        return line.hasPrefix(heading) && line.count <= heading.count + 2
    }
}
