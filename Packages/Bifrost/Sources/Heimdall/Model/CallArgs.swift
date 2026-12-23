import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions

// The primitives a call's args are read with, by ModuleCall and by the code the capability specs
// generate. Each reader takes a WireValue? and gives nil when it's missing or isn't its shape, so
// a guard chain can read every arg in turn and refuse the call at the first that doesn't fit.

// True when the two match byte for byte. String's == treats canonically equivalent text as equal,
// so a name or key with a look-alike character would pass it.
func isExactly(_ name: String, _ given: String) -> Bool {
    name.utf8.elementsEqual(given.utf8)
}

// The object's fields when every key is one of these, matched byte for byte. A key Bifrost
// doesn't know refuses the object rather than being skipped, so a misspelt optional key fails
// instead of quietly doing nothing, and a call can never name its own module.
func objectFields(_ value: WireValue, only keys: [String]) -> [String: WireValue]? {
    guard case .object(let fields) = value,
        fields.keys.allSatisfy({ key in keys.contains { isExactly($0, key) } })
    else { return nil }
    return fields
}

// The object's fields when it has exactly these keys, each matched byte for byte, as a type's
// wire always writes every one.
func exactFields(_ value: WireValue, _ keys: [String]) -> [String: WireValue]? {
    guard case .object(let fields) = value, fields.count == keys.count,
        keys.allSatisfy({ key in fields.keys.contains { isExactly($0, key) } })
    else { return nil }
    return fields
}

// The object's fields when it has each of these keys, matched byte for byte, and any others, as a
// sample file from a later Bifrost can give a field this one hasn't got (SampleData.unused).
func sampleFields(_ value: WireValue, _ keys: [String]) -> [String: WireValue]? {
    guard case .object(let fields) = value,
        keys.allSatisfy({ key in fields.keys.contains { isExactly($0, key) } })
    else { return nil }
    return fields
}

func wireBool(_ value: WireValue?) -> Bool? {
    guard case .bool(let flag)? = value else { return nil }
    return flag
}

func wireString(_ value: WireValue?) -> String? {
    guard case .string(let text)? = value else { return nil }
    return text
}

// The string when it's one of the values, as an enum's are, matched byte for byte, as a Set's
// contains would take a Kelvin sign for a K.
func wireString(_ value: WireValue?, in values: Set<String>) -> String? {
    guard case .string(let text)? = value, values.contains(where: { isExactly($0, text) })
    else { return nil }
    return text
}

func wireWhole(_ value: WireValue?, in range: ClosedRange<Int>) -> Int? {
    guard case .number(let number)? = value, isWhole(number, in: range) else { return nil }
    return Int(number)
}

// The same for an arg whose default is a limit, which it takes as it is when it's left out, as
// slack.history's limit always has.
func wireWhole(_ value: WireValue?, in range: ClosedRange<Int>, orLeftOut fallback: Int) -> Int? {
    guard let value else { return fallback }
    return wireWhole(value, in: range)
}

// A time in whole milliseconds since 1970, up to the largest whole number a module's JavaScript
// holds exactly.
func wireTime(_ value: WireValue?) -> Int? {
    wireWhole(value, in: 0...9_007_199_254_740_991)
}

// The string when it holds a number of UTF-16 units in the range, no unsafe character
// (isUnsafeInText) apart from the ones allowed and no character piled with combining marks.
// Text outside a job is refused rather than cleaned, so what Bifrost shows is exactly what the
// module sent.
func callText(
    _ value: WireValue?, _ units: ClosedRange<Int>, allowing allowed: Set<Unicode.Scalar> = []
) -> String? {
    guard case .string(let text)? = value, units.contains(text.utf16.count),
        !text.unicodeScalars.contains(where: { isUnsafeInText($0) && !allowed.contains($0) }),
        !hasStackedMarks(text)
    else { return nil }
    return text
}

// The most combining marks (Mn and Me) one character can carry in a text a module gives Bifrost
// to show: its manifest's name, panel titles and reasons, and a call's titles, labels and card
// texts. Real text stacks two or three on a letter at most, while a pile of them hangs far
// enough below the line to paint over the next one.
let maxMarksPerCharacter = 4

// True when a character of the text carries more than maxMarksPerCharacter combining marks.
func hasStackedMarks(_ text: String) -> Bool {
    text.contains { character in
        character.unicodeScalars.count { scalar in
            let category = scalar.properties.generalCategory
            return category == .nonspacingMark || category == .enclosingMark
        } > maxMarksPerCharacter
    }
}

// Text that's cleaned rather than refused, as a job's prompt and input are, since they often come
// from pasted text. The blank check and the cap read the cleaned text, and text is blank when it
// holds nothing but white space and characters that show nothing.
func cleanedText(_ value: WireValue?, most: Int, lines: Bool = false, notBlank: Bool = false)
    -> String?
{
    guard case .string(let given)? = value else { return nil }
    let text = cleanText(given, lines: lines)
    guard !(notBlank && text.unicodeScalars.allSatisfy(isBlank)), text.utf16.count <= most
    else { return nil }
    return text
}

// Text Bifrost hands out, cleaned, trimmed when trim is set and cut at a whole character to most
// units, with an ellipsis when it's asked for. Trimmed text that ends up empty is nil.
func keptText(
    _ value: WireValue?, most: Int, trim: Bool = false, lines: Bool = false,
    ellipsis: Bool = false
) -> String? {
    guard case .string(let given)? = value else { return nil }
    var text = cleanText(given, lines: lines)
    if trim { text = text.trimmed() }
    if text.utf16.count > most {
        text =
            ellipsis
            ? FieldText.cut(text[...], to: most - 1) + "\u{2026}"
            : FieldText.cut(text[...], to: most)
    }
    return trim && text.isEmpty ? nil : text
}

// An array of at most most items, each read with read, or nil when any item doesn't read.
func wireList<T>(_ value: WireValue?, most: Int? = nil, _ read: (WireValue) -> T?) -> [T]? {
    guard case .array(let items)? = value, items.count <= most ?? .max else { return nil }
    var list: [T] = []
    for item in items {
        guard let each = read(item) else { return nil }
        list.append(each)
    }
    return list
}

// The same, where no two items share the value at unique.
func wireList<T, Key: Hashable>(
    _ value: WireValue?, most: Int? = nil, unique: KeyPath<T, Key>, _ read: (WireValue) -> T?
) -> [T]? {
    guard let list = wireList(value, most: most, read),
        Set(list.map { $0[keyPath: unique] }).count == list.count
    else { return nil }
    return list
}

// An object whose every key passes keys, each holding a value read with read.
func wireMap<T>(_ value: WireValue?, keys: (String) -> Bool, _ read: (WireValue) -> T?)
    -> [String: T]?
{
    guard case .object(let fields)? = value else { return nil }
    var map: [String: T] = [:]
    for (key, item) in fields {
        guard keys(key), let each = read(item) else { return nil }
        map[key] = each
    }
    return map
}

// .some(nil) for null, .some(the value) when read takes it, and nil when it's missing or read
// doesn't take it.
func nullable<T>(_ value: WireValue?, _ read: (WireValue) -> T?) -> T?? {
    guard let value else { return nil }
    if value == .null { return .some(nil) }
    return read(value).map { .some($0) }
}

// .some(nil) for an arg that's left out, .some(the value) when read takes it, and nil when it
// doesn't. A null that's there is a value, so it goes to read rather than counting as left out.
func optionalArg<T>(_ value: WireValue?, _ read: (WireValue) -> T?) -> T?? {
    guard let value else { return .some(nil) }
    return read(value).map { .some($0) }
}

func wireObject<T>(_ value: WireValue?, _ read: (WireValue) -> T?) -> T? {
    value.flatMap(read)
}

// True for a key of two parts with one slash between, such as a thread's "C.../ts", each passing
// its own check.
func isKeyPair(_ key: String, _ first: (String) -> Bool, _ second: (String) -> Bool) -> Bool {
    let parts = key.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 2 && first(String(parts[0])) && second(String(parts[1]))
}

extension Substring.UTF8View {
    // Takes as many bytes from the front as fall in the ranges, up to count's upper bound, and
    // says whether that came to at least its lower bound. A generated format check reads a
    // string's UTF-8 with it one atom at a time, so a character outside ASCII never matches a
    // class, as it could in a Regex over Characters.
    mutating func take(_ count: ClosedRange<Int>, of ranges: [ClosedRange<Unicode.Scalar>])
        -> Bool
    {
        var taken = 0
        while taken < count.upperBound, let byte = first,
            ranges.contains(where: { $0.contains(Unicode.Scalar(byte)) })
        {
            removeFirst()
            taken += 1
        }
        return taken >= count.lowerBound
    }
}

private func isBlank(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint
}
