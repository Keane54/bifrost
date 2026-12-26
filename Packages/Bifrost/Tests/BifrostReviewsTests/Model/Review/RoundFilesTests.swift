// The names of the files of one round in the round folder of a PR (docs/behaviour/reviews.md,
// "Request rounds"). Each name carries the round ID, so a file of an earlier round never counts.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the files of a round", .testTimeLimit)
struct RoundFilesTests {
    // The round ID is the first 12 hex digits of the token, and each name of the round has it.
    // Only the hex digits of the token count, so a name never holds a path character.
    @Test func namesCarryTheRoundIDOfTheToken() {
        let folder = URL(filePath: "/tmp/io/7", directoryHint: .isDirectory)
        let files = RoundFiles(folder: folder, token: "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e")
        expectEqual(files.folder, folder)
        expectEqual(files.id, "0f8a2c1e5b7d")
        expectEqual(files.input.path(percentEncoded: false), "/tmp/io/7/input-0f8a2c1e5b7d.json")
        expectEqual(files.result.path(percentEncoded: false), "/tmp/io/7/result-0f8a2c1e5b7d.json")
        expectEqual(
            files.file("log-101", "txt").path(percentEncoded: false),
            "/tmp/io/7/log-101-0f8a2c1e5b7d.txt")
        expectEqual(RoundFiles(folder: folder, token: "../ab/cd-ef").id, "abcdef")
    }

    // Only the names Bifrost gives, each with its own ending and all 12 digits. Anything close to
    // one can be a file you asked for.
    @Test func onlyExactNamesAreBifrostsOwn() {
        let id = "0f8a2c1e5b7d"
        for name in [
            "input-\(id).json", "result-\(id).json", "access-\(id).json", "mode-\(id).md",
            "rules-\(id).md", "full-\(id).diff", "ours-\(id).diff", "log-101-\(id).txt",
            "job-101-\(id).txt", "output-\(id).txt", "input.json",
        ] {
            #expect(RoundFiles.isOwn(name), "\(name)")
        }
        for name in [
            "rules-1.md", "input-2.txt", "log-1-2.txt", "full-1.diff", "input-\(id).txt",
            "log-\(id).txt", "job-\(id).txt", "job-1-2.txt", "access-\(id).md",
            "input-\(id)0.json", "my-input-\(id).json", "input-\(id).json.bak", "output-1.txt",
        ] {
            #expect(!RoundFiles.isOwn(name), "\(name)")
        }
    }
}
