import BifrostModuleHostCore

// A JSON value as it comes over the wire from a module's host, and the number that names a node
// in a module's tree. Node 0 is the root.
package typealias WireValue = BifrostModuleHostCore.JSONValue
package typealias NodeID = Int

// Every node ID but the root's, and every handler ID, is a whole number in this range.
package let wireIDs: ClosedRange<Int> = 1...Int(Int32.max)

// True when a JSON number is a whole number inside the range. NaN and the infinities never are.
func isWhole(_ number: Double, in range: ClosedRange<Int>) -> Bool {
    number == number.rounded(.towardZero) && number >= Double(range.lowerBound)
        && number <= Double(range.upperBound)
}
