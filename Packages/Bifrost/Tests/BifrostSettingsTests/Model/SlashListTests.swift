// The edits of the list of slash commands in Settings
// (docs/behaviour/settings.md, "The slash list").
import BifrostTestSupport
import Testing

@testable import BifrostSettings

@Suite("the slash list")
struct SlashListTests {
    @Test func addPutsTheTrimmedCommandAtTheEnd() {
        expectEqual(SlashList.add(["/a"], " /b "), .success(["/a", "/b"]))
        expectEqual(SlashList.add([], "/a"), .success(["/a"]))
    }

    @Test func addRefusesACopyABadCommandAndAFullList() {
        expectEqual(SlashList.add(["/a"], "/a"), .failure(.slashCopy))
        expectEqual(SlashList.add(["/a"], " /a "), .failure(.slashCopy))
        expectEqual(SlashList.add(["/a"], "b"), .failure(.slashStart))
        expectEqual(SlashList.add(["/a"], "/a\nb"), .failure(.slashLines))
        let full = (0..<12).map { "/c\($0)" }
        expectEqual(SlashList.add(full, "/new"), .failure(.slashFull))
        let eleven = Array(full.prefix(11))
        expectEqual(SlashList.add(eleven, "/new"), .success(eleven + ["/new"]))
    }

    // The check of the command comes first, then the copy, then the size of the list.
    @Test func theFirstReasonInTheOrderOfTheChecksShows() {
        let full = (0..<12).map { "/c\($0)" }
        expectEqual(SlashList.add(full, "b"), .failure(.slashStart))
        expectEqual(SlashList.add(full, "/c0"), .failure(.slashCopy))
    }

    @Test func eachRefusalOfTheListHasItsText() {
        expectEqual(SettingsRefusal.slashCopy.message, "That command is already in the list.")
        expectEqual(SettingsRefusal.slashFull.message, "You can keep up to 12 commands.")
    }

    @Test func removeAndMoveChangeTheOrderAndKeepTheListAtAnEdge() {
        let list = ["/a", "/b", "/c"]
        expectEqual(SlashList.remove(list, at: 1), ["/a", "/c"])
        expectEqual(SlashList.remove(list, at: 3), list)
        expectEqual(SlashList.remove(list, at: -1), list)
        expectEqual(SlashList.move(list, at: 1, by: -1), ["/b", "/a", "/c"])
        expectEqual(SlashList.move(list, at: 1, by: 1), ["/a", "/c", "/b"])
        expectEqual(SlashList.move(list, at: 0, by: -1), list)
        expectEqual(SlashList.move(list, at: 2, by: 1), list)
        expectEqual(SlashList.move(list, at: 5, by: -1), list)
        expectEqual(SlashList.move(list, at: -1, by: 1), list)
    }
}
