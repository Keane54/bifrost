// What was worked out last, for as long as everything it was made from is still the same. It
// compares that at each read rather than wait to be told of a change, so nothing old comes back.
package struct Kept<Facts: Equatable, Value> {
    private var last: (facts: Facts, value: Value)?
    // How often it was worked out, for a test.
    package private(set) var count = 0

    package init() {}

    package mutating func value(for facts: Facts, make: (Facts) -> Value) -> Value {
        let value: Value
        if let last, last.facts == facts {
            value = last.value
        } else {
            value = make(facts)
            count += 1
        }
        // Equal facts are kept as well, as comparing something with itself takes no time.
        last = (facts, value)
        return value
    }
}
