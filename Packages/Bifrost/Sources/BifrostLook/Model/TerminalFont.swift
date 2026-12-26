// The font of the chat windows and the trust terminal, as the settings keep it.
//
// The encode writes the family and the size. The decode of the settings reads each part alone.
public struct TerminalFont: Sendable, Equatable, Encodable {
    // The font until somebody picks another one.
    package static let standard = TerminalFont(family: "SF Mono", size: 13)

    package var family: String
    package var size: Int

    package init(family: String, size: Int) {
        self.family = family
        self.size = size
    }
}
