import BifrostModuleHostCore
import Foundation
import Testing

@testable import Heimdall

// The calls a module can make, with their names and args checked against the caps before
// anything runs.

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

private func job(_ prompt: String, input: String = "", json: Bool = false) -> ModuleCall {
    .job(JobRequest(prompt: prompt, input: input, json: json))
}

@Suite("Module calls")
struct ModuleCallTests {
    @Test func eachCallParses() throws {
        let card = DiscussCard(label: "Finding", text: "Line one\n\tLine two")
        let rows: [(String, String, ModuleCall)] = [
            ("storage.get", #"{"key":"notes.v1_a-b"}"#, .storageGet(key: "notes.v1_a-b")),
            (
                "storage.set", #"{"key":"a","value":[1,"b"]}"#,
                .storageSet(key: "a", value: .array([.number(1), .string("b")]))
            ),
            ("storage.set", #"{"key":"a","value":null}"#, .storageSet(key: "a", value: .null)),
            ("notify", #"{"title":"Hello"}"#, .notify(title: "Hello", body: "")),
            (
                "notify", #"{"title":"Hello","body":"One\nTwo"}"#,
                .notify(title: "Hello", body: "One\nTwo")
            ),
            ("sessions.list", "{}", .sessionsList),
            ("usage.get", "{}", .usageGet),
            ("serviceStatus.get", "{}", .serviceStatusGet),
            ("llm.job", #"{"prompt":"Sum up"}"#, job("Sum up")),
            (
                "llm.job", #"{"prompt":"Sum up","input":"Some text","json":true}"#,
                job("Sum up", input: "Some text", json: true)
            ),
            (
                "discuss.request", #"{"title":"Look at this"}"#,
                .discuss(DiscussRequest(title: "Look at this", cards: []))
            ),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"Finding","text":"Line one\n\tLine two"}]}"#,
                .discuss(DiscussRequest(title: "Look", cards: [card]))
            ),
        ]
        for (name, json, call) in rows {
            #expect(try parse(name, json) == .success(call), "\(name) \(json)")
        }
    }

    // A key Bifrost doesn't know is refused rather than skipped, and so are args that aren't an
    // object, as the module of a call only ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"a","module":"b"}"#),
            ("sessions.list", #"{"x":1}"#),
            ("usage.get", #"{"module":"b"}"#),
            ("llm.job", #"{"prompt":"Sum up","model":"opus"}"#),
            ("notify", #"{"title":"Hello","subtitle":"Hi"}"#),
            ("storage.set", #"{"key":"a","value":1,"module":"b"}"#),
            ("serviceStatus.get", #"{"x":1}"#),
            ("discuss.request", #"{"title":"Look","module":"b"}"#),
            ("sessions.list", "[]"),
            ("sessions.list", "null"),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func callNamesMatchExactly() throws {
        let names = [
            "Storage.get", "storage.get ", "storage.GET", "storage.get\u{200B}", "", "claude.job",
            "storage",
        ]
        for name in names {
            #expect(try parse(name, #"{"key":"a"}"#) == .failure(.unknownCall), "\(name)")
            #expect(ModuleCall.permission(forName: name) == nil, "\(name)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let nineCards = Array(repeating: #"{"label":"L","text":"T"}"#, count: 9)
            .joined(separator: ",")
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"\#(repeated(65))"}"#),
            ("storage.get", #"{"key":"a/b"}"#),
            ("storage.get", #"{"key":""}"#),
            ("storage.get", #"{"key":"Notes"}"#),
            ("storage.get", #"{"key":5}"#),
            ("storage.get", "{}"),
            ("storage.set", #"{"key":"\#(repeated(65))","value":1}"#),
            ("storage.set", #"{"key":"a"}"#),
            ("notify", #"{"title":"\#(repeated(81))"}"#),
            ("notify", #"{"title":"One\nTwo"}"#),
            ("notify", #"{"title":"Hello\u202e"}"#),
            ("notify", #"{"title":""}"#),
            ("notify", #"{"body":"Hi"}"#),
            ("notify", #"{"title":"Hello","body":"\#(repeated(301))"}"#),
            ("notify", #"{"title":"Hello","body":"One\tTwo"}"#),
            ("notify", #"{"title":"Hello","body":null}"#),
            ("llm.job", #"{"prompt":" \n\t "}"#),
            ("llm.job", #"{"prompt":"\u200b\u202e"}"#),
            ("llm.job", #"{"prompt":"\#(repeated(8_001))"}"#),
            ("llm.job", #"{"prompt":"Sum up","input":"\#(repeated(24_001))"}"#),
            ("llm.job", #"{"prompt":"Sum up","json":"yes"}"#),
            ("llm.job", #"{"prompt":"Sum up","json":1}"#),
            ("llm.job", #"{"prompt":"\u200c\u200d\ufe0f \u00ad"}"#),
            ("llm.job", #"{"prompt":"Sum up","input":5}"#),
            ("llm.job", #"{"input":"Some text"}"#),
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
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let eightCards = Array(
            repeating: #"{"label":"\#(repeated(40))","text":"\#(repeated(4_000))"}"#, count: 8
        ).joined(separator: ",")
        let rows: [(String, String)] = [
            ("storage.get", #"{"key":"\#(repeated(64))"}"#),
            ("notify", #"{"title":"\#(repeated(80))","body":"\#(repeated(300))"}"#),
            ("llm.job", #"{"prompt":"\#(repeated(8_000))","input":"\#(repeated(24_000))"}"#),
            ("discuss.request", #"{"title":"\#(repeated(80))","cards":[\#(eightCards)]}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json).map { _ in true } == .success(true), "\(name)")
        }
    }

    // Job text is the one text that's cleaned rather than refused, and the caps and the blank
    // check read the cleaned text.
    @Test func jobTextIsCleanedNotRefused() throws {
        let call = try parse(
            "llm.job", #"{"prompt":"Sum\u200b up\u202e\n\tthis","input":"a\u202eb\nc\td\u200b"}"#)
        #expect(call == .success(job("Sum up\n\tthis", input: "ab\nc\td")))
        let padded = try parse(
            "llm.job",
            #"{"prompt":"\#(repeated(8_000))\u200b","input":"\#(repeated(24_000))\u202e"}"#)
        #expect(padded == .success(job(repeated(8_000), input: repeated(24_000))))
    }

    // F2: a title, a label or a card's text with a character carrying more than four combining
    // marks is refused, while four pass. A job's text is cleaned rather than shown, so it's left
    // alone.
    @Test func aCharacterPiledWithMarksIsRefused() throws {
        let four = "a" + repeated(4, #"\u0316"#)
        let five = "a" + repeated(5, #"\u0316"#)
        let rows: [(String, String)] = [
            ("notify", #"{"title":"\#(five)"}"#),
            ("discuss.request", #"{"title":"\#(five)"}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"\#(five)","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"\#(five)"}]}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(json)")
        }
        let fine = try parse(
            "discuss.request", #"{"title":"\#(four)","cards":[{"label":"\#(four)","text":"T"}]}"#)
        guard case .success(.discuss(let request)) = fine else {
            Issue.record("Four marks were refused: \(fine)")
            return
        }
        #expect(request.title.unicodeScalars.count == 5)
        let piled = "a" + repeated(5, "\u{0316}")
        #expect(try parse("llm.job", #"{"prompt":"\#(five)"}"#) == .success(job(piled)))
    }

    @Test func theRightPermissionGoesWithEachName() {
        let rows: [(String, ModulePermission?)] = [
            ("storage.get", nil), ("storage.set", nil), ("notify", .notify),
            ("sessions.list", .readSessions), ("usage.get", .readUsage),
            ("serviceStatus.get", .readServiceStatus), ("llm.job", .jobs),
            ("discuss.request", .discuss),
        ]
        #expect(ModuleCall.Name.allCases.map(\.rawValue) == rows.map { $0.0 })
        for (name, permission) in rows {
            #expect(ModuleCall.permission(forName: name) == .some(permission), "\(name)")
        }
    }

    // The DiscussButton block's cards prop reads the same rule, where a prop that's left out
    // means no cards.
    @Test func cardsLeftOutAreNone() {
        #expect(DiscussRequest.cards(nil, limits: .standard) == [])
        #expect(DiscussRequest.cards(.array([]), limits: .standard) == [])
        #expect(DiscussRequest.cards(.null, limits: .standard) == nil)
        #expect(DiscussRequest.parse(title: nil, cards: nil, limits: .standard) == nil)
        var limits = CallLimits.standard
        limits.discussCards = 1
        let two = WireValue.array(
            Array(
                repeating: .object(["label": .string("L"), "text": .string("T")]), count: 2))
        #expect(DiscussRequest.cards(two, limits: limits) == nil)
        #expect(DiscussRequest.cards(two, limits: .standard)?.count == 2)
    }
}
