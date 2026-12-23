// How far a clone is, read from output that git 2.98 gave against a slow local server.
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the progress of a clone")
struct CloneProgressTests {
    private static let output =
        "Cloning into '.'...\n"
        + "remote: Enumerating objects: 18000, done.        \n"
        + "remote: Counting objects:  57% (10260/18000)        \r"
        + "remote: Compressing objects: 100% (6202/6202), done.        \n"
        + "Receiving objects:   0% (1/18000)\r"
        + "Receiving objects:  30% (5400/18000), 1.62 MiB | 443.00 KiB/s\r"
        + "Receiving objects: 100% (18000/18000), 3.10 MiB | 460.00 KiB/s, done.\n"
        + "Resolving deltas:   0% (0/11757)\rResolving deltas: 100% (11757/11757), done.\n"

    // A pipe can cut the output anywhere, in the middle of a number too, and the figures are the
    // same however it's cut. A piece with several of them says only the newest.
    @Test(arguments: [1, 7]) func theFiguresComeInOrderHoweverTheOutputIsCut(_ size: Int) {
        var reader = CloneProgressReader()
        var said: [CloneProgress] = []
        var rest = Data(Self.output.utf8)
        while !rest.isEmpty {
            if let new = reader.read(Data(rest.prefix(size))), new != said.last { said.append(new) }
            rest = Data(rest.dropFirst(size))
        }
        #expect(said == [.receiving(0), .receiving(30), .receiving(100), .finishing])
        var whole = CloneProgressReader()
        #expect(whole.read(Data(Self.output.utf8)) == .finishing)
    }

    // The reason of a failed clone is git's own, and never "Cloning into" or a figure.
    @Test func theReasonIsWhatWentWrong() {
        let stalled =
            "Cloning into '.'...\nReceiving objects:   9% (1620/18000), 383.88 KiB\r"
            + "error: RPC failed; curl 28 Operation too slow.\nfatal: early EOF\n"
        #expect(
            CloneProgressReader.errors(in: stalled)
                == "error: RPC failed; curl 28 Operation too slow.\nfatal: early EOF")
        #expect(CloneProgressReader.errors(in: Self.output).isEmpty)
    }
}
