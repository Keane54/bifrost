import Testing

@testable import BifrostFoundation

@Suite("kept values")
struct KeptTests {
    @Test func itIsWorkedOutAgainOnlyWhenSomethingChanged() {
        var kept = Kept<[Int], Int>()
        func sum(_ numbers: [Int]) -> Int {
            kept.value(for: numbers) { $0.reduce(0, +) }
        }
        #expect(sum([1, 2]) == 3 && sum([1, 2]) == 3 && kept.count == 1)
        #expect(sum([1, 3]) == 4 && kept.count == 2)
        // Only the last one is kept.
        #expect(sum([1, 2]) == 3 && kept.count == 3)
    }
}
