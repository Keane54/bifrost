import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Discuss's call as a module makes it, with its name and args checked against the caps before
// anything runs, read through ModuleCall's parse as the router reads it, and the DiscussButton's
// cards, which go through the same card check.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

private func repeated(_ count: Int, _ unit: String = "a") -> String {
    String(repeating: unit, count: count)
}

@Suite("Discuss calls")
struct DiscussCallTests {
    @Test func eachCallParses() throws {
        let card = DiscussCard(label: "Finding", text: "Line one\n\tLine two")
        let rows: [(String, String, ModuleCall)] = [
            (
                "discuss.request", #"{"title":"Look at this"}"#,
                .discuss(.discuss(title: "Look at this", cards: []))
            ),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"Finding","text":"Line one\n\tLine two"}]}"#,
                .discuss(.discuss(title: "Look", cards: [card]))
            ),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped, as the module of a call only
    // ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"Look","module":"b"}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let nineCards = Array(repeating: #"{"label":"L","text":"T"}"#, count: 9)
            .joined(separator: ",")
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"Look","cards":[\#(nineCards)]}"#),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"\#(repeated(41))","text":"T"}]}"#
            ),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"L","text":"\#(repeated(4_001))"}]}"#
            ),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":""}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L\nM","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"T\u200b"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"T","x":1}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":["T"]}"#),
            ("discuss.request", #"{"title":"Look","cards":{"label":"L","text":"T"}}"#),
            ("discuss.request", #"{"title":"Look","cards":null}"#),
            ("discuss.request", #"{"title":"\#(repeated(81))"}"#),
            ("discuss.request", #"{"title":"Look\tHere"}"#),
            ("discuss.request", #"{"cards":[]}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let eightCards = Array(
            repeating: #"{"label":"\#(repeated(40))","text":"\#(repeated(4_000))"}"#, count: 8
        ).joined(separator: ",")
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"\#(repeated(80))","cards":[\#(eightCards)]}"#)
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json).map { _ in true }, .success(true), "\(name)")
        }
    }

    // F2: a title, a label or a card's text with a character carrying more than four combining
    // marks is refused, while four pass.
    @Test func aCharacterPiledWithMarksIsRefused() throws {
        let four = "a" + repeated(4, #"\u0316"#)
        let five = "a" + repeated(5, #"\u0316"#)
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"\#(five)"}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"\#(five)","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"\#(five)"}]}"#),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(json)")
        }
        let fine = try parse(
            "discuss.request", #"{"title":"\#(four)","cards":[{"label":"\#(four)","text":"T"}]}"#)
        guard case .success(.discuss(.discuss(let title, _))) = fine else {
            Issue.record("Four marks were refused: \(fine)")
            return
        }
        expectEqual(title.unicodeScalars.count, 5)
    }

    // The DiscussButton block's cards prop reads the same rule, where a prop that's left out
    // means no cards.
    @Test func cardsLeftOutAreNone() {
        expectEqual(DiscussRequest.cards(nil, limits: .standard), [])
        expectEqual(DiscussRequest.cards(.array([]), limits: .standard), [])
        #expect(DiscussRequest.cards(.null, limits: .standard) == nil)
        #expect(DiscussRequest.parse(title: nil, cards: nil, limits: .standard) == nil)
        var limits = CallLimits.standard
        limits.discussCards = 1
        let two = WireValue.array(
            Array(
                repeating: .object(["label": .string("L"), "text": .string("T")]), count: 2))
        #expect(DiscussRequest.cards(two, limits: limits) == nil)
        expectEqual(DiscussRequest.cards(two, limits: .standard)?.count, 2)
    }
}
