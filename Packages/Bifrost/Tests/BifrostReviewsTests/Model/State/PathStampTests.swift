import BifrostFoundation
import BifrostReviews
import BifrostTestSupport
import Testing

@Suite("the stamp of a file", .testTimeLimit)
struct PathStampTests {
    // The device is not in the compare of two stamps: a volume can get another number after a
    // reboot. Another inode, size or time is a change.
    @Test func aStampWithAnotherDeviceIsTheSameStamp() throws {
        func stamp(device: Int = 16_777_234, inode: Int = 5, size: Int = 10) throws -> PathStamp {
            let list: [JSONValue] = [
                .int(1), .int(33_188), .int(device), .int(inode), .int(size), .int(100), .int(2),
                .int(100), .int(3),
            ]
            return try #require(PathStamp(stored: .array(list)))
        }
        try expectEqual(stamp(), stamp(device: 99))
        #expect(try stamp() != stamp(inode: 6))
        #expect(try stamp() != stamp(size: 11))
    }
}
