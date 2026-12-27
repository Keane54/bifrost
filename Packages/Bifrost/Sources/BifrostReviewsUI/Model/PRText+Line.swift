// A comment, a note or a finding as one line, for wherever there's no room for all of it
// (docs/behaviour/review-window.md, "Overview" and "The panel at the side").
import BifrostLook
import Foundation

extension PRText {
    // A comment as one line: its own words, without what it quotes, its blocks of code, its tags
    // and the marks of Markdown. When there's nothing else in it, it's all there.
    static func line(_ text: String) -> String {
        let text = start(text)
        let own = text.replacing(/```[\s\S]*?(```|$)/, with: " ")
            .split(whereSeparator: \.isNewline)
            .filter { !$0.starts(with: /\s*>/) }
            .map { $0.replacing(/^\s*(#{1,6}|[-*+])\s+/, with: "") }
            .joined(separator: " ")
        let line = plain(own)
        return line.isEmpty ? plain(text) : line
    }

    // A few lines are all that shows, and this is made each time a list is drawn. An answer by mail
    // can start with a long quote, so what's counted is what comes after it.
    private static func start(_ text: String) -> String {
        var rest = text[...]
        while rest.first(where: { !$0.isWhitespace }) == ">" {
            let quote = rest.firstIndex(of: ">") ?? rest.startIndex
            let end = rest[quote...].firstIndex(where: \.isNewline)
            rest = end.map { rest[rest.index(after: $0)...] } ?? ""
        }
        return String((rest.isEmpty ? text[...] : rest).prefix(1000))
    }

    // Neither half of the pattern can go past a place where it could begin again.
    private static func plain(_ text: String) -> String {
        HTMLToken.words(text).replacing(/!?\[([^\[\]]*)\]\([^()]*\)/) { $0.output.1 }
            .replacing("**", with: "").replacing("`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
