// How a text field keeps its text inside maxLength. Lengths count UTF-16 units, as the module's
// caps do, and a cut only ever falls between whole characters, so it can't split a surrogate
// pair or leave half a flag behind.
package enum FieldText {
    // The text after a cut, and where the caret goes, in UTF-16 units from the start.
    package struct Fit: Sendable, Equatable {
        package var text: String
        package var caret: Int
    }

    // Fits an edit that took the text past max. The cut comes out of what the edit put in, as a
    // browser does with maxlength, so a paste in the middle keeps the text after it. Nil when
    // the text already fits.
    //
    // The runs the two texts share are found on Unicode scalars rather than characters, so they
    // are exactly the old text. A combining mark, a skin tone or a second flag letter joins the
    // character before it, and comparing characters would count that character as part of the
    // edit and cut it away with the mark. Only what was put in is cut, on its own character
    // boundaries, so at worst the result is the text from before and the keystroke is refused.
    package static func fit(_ text: String, replacing before: String, max: Int) -> Fit? {
        guard text.utf16.count > max else { return nil }
        let new = text.unicodeScalars
        let old = before.unicodeScalars
        var start = new.startIndex
        var oldStart = old.startIndex
        while start < new.endIndex, oldStart < old.endIndex, new[start] == old[oldStart] {
            new.formIndex(after: &start)
            old.formIndex(after: &oldStart)
        }
        var end = new.endIndex
        var oldEnd = old.endIndex
        while end > start, oldEnd > oldStart {
            let previous = new.index(before: end)
            let oldPrevious = old.index(before: oldEnd)
            guard new[previous] == old[oldPrevious] else { break }
            end = previous
            oldEnd = oldPrevious
        }
        let head = string(new[..<start])
        let tail = string(new[end...])
        let room = max - head.utf16.count - tail.utf16.count
        guard room >= 0 else {
            // What was there before is already too long, so the whole text is cut from the end.
            let whole = cut(text[...], to: max)
            return Fit(text: whole, caret: whole.utf16.count)
        }
        let added = cut(string(new[start..<end])[...], to: room)
        return Fit(text: head + added + tail, caret: head.utf16.count + added.utf16.count)
    }

    // A run of scalars as a string of exactly those scalars. Slicing the string itself can't
    // promise that, as a string rounds its indices to whole characters.
    private static func string(_ scalars: Substring.UnicodeScalarView) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    // The longest run of whole characters from the start that fits in max UTF-16 units.
    package static func cut(_ text: Substring, to max: Int) -> String {
        var units = 0
        var end = text.startIndex
        for index in text.indices {
            units += text[index].utf16.count
            if units > max { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    // Where the caret goes when a value takes the text's place: as far from the end as it was, so
    // somebody typing in the middle stays there. It never lands inside a character.
    package static func caret(in text: String, fromEnd units: Int) -> Int {
        var left = units
        var index = text.endIndex
        while left > 0, index > text.startIndex {
            index = text.index(before: index)
            left -= text[index].utf16.count
        }
        return text.utf16.distance(from: text.startIndex, to: index)
    }
}
