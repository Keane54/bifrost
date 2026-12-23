import Foundation
import Testing

@testable import BifrostModuleHostCore

// The lines between the module host and its parent. Both sides parse them as JSON, but the lines
// are pinned byte for byte anyway, so a change to their shape can't slip through.

private func decode(_ text: String) throws -> HostMessage {
    try JSONDecoder().decode(HostMessage.self, from: Data(text.utf8))
}

private func reply(_ text: String) throws -> HostReply {
    try JSONDecoder().decode(HostReply.self, from: Data(text.utf8))
}

private func line(_ reply: HostReply) throws -> String {
    String(decoding: try reply.encoded(), as: UTF8.self)
}

private func line(_ message: HostMessage) throws -> String {
    String(decoding: try message.encoded(), as: UTF8.self)
}

private let passingSelfTest = SelfTestResult(
    fds: .closed, read: .denied, socket: .denied, spawn: .denied, write: .denied, lookup: .denied)

@Suite("Host protocol")
struct HostProtocolTests {
    @Test func aCodeLineCarriesTheLocaleAndTimeZone() throws {
        let load = CodeLoad(source: "x", locale: "en-GB", timeZone: "Europe/London")
        let expected =
            #"{"locale":"en-GB","source":"x","timeZone":"Europe/London","type":"code"}"#
        #expect(try line(.code(load)) == expected)
        #expect(try decode(expected) == .code(load))
    }

    // Protocol 3's code line carries what the build implements, in its sorted place, and a line
    // without it, or with it null, reads as one that has none, as Bifrost from before it sent.
    @Test func aCodeLineCanCarryTheInventory() throws {
        let inventory: JSONValue = .object([
            "schema": .number(1),
            "capabilities": .object([
                "storage": .object([
                    "revision": .number(1),
                    "calls": .object(["storage.get": .array([.string("key")])]),
                ])
            ]),
        ])
        let load = CodeLoad(
            source: "x", locale: "en-GB", timeZone: "Europe/London", inventory: inventory)
        let expected =
            #"{"inventory":{"capabilities":{"storage":{"calls":{"storage.get":["key"]},"#
            + #""revision":1}},"schema":1},"locale":"en-GB","source":"x","#
            + #""timeZone":"Europe/London","type":"code"}"#
        #expect(try line(.code(load)) == expected)
        #expect(try decode(expected) == .code(load))
        let none = CodeLoad(source: "x", locale: "en-GB", timeZone: "Europe/London")
        let null = #"{"inventory":null,"locale":"en-GB","source":"x","#
            + #""timeZone":"Europe/London","type":"code"}"#
        #expect(try decode(null) == .code(none))
        #expect(!(try line(.code(none))).contains("inventory"))
    }

    // A code line without the locale or the time zone is a protocol 0 line, so it's refused.
    @Test func aCodeLineWithoutLocaleOrTimeZoneIsRefused() {
        let lines = [
            #"{"source":"x","type":"code"}"#,
            #"{"locale":"en-GB","source":"x","type":"code"}"#,
            #"{"source":"x","timeZone":"Europe/London","type":"code"}"#,
        ]
        for text in lines {
            #expect(throws: DecodingError.self) { try decode(text) }
        }
    }

    // An event's value is any JSON, null included.
    @Test func aPingAndAnEventDecode() throws {
        #expect(try decode(#"{"type":"ping","id":7}"#) == .ping(7))
        let event = try decode(
            #"{"type":"event","handler":3,"value":{"text":"abc","list":[true,null,1.5]}}"#)
        let value: JSONValue = .object([
            "text": .string("abc"), "list": .array([.bool(true), .null, .number(1.5)]),
        ])
        #expect(event == .event(handler: 3, value: value, seq: nil))
        #expect(try decode(#"{"type":"event","handler":4,"value":null}"#)
            == .event(handler: 4, value: .null, seq: nil))
    }

    @Test func anEventHasASeqOnlyWhenGiven() throws {
        #expect(try line(.event(handler: 3, value: .string("abc"), seq: 12))
            == #"{"handler":3,"seq":12,"type":"event","value":"abc"}"#)
        #expect(try line(.event(handler: 4, value: .null, seq: nil))
            == #"{"handler":4,"type":"event","value":null}"#)
        #expect(try decode(#"{"handler":3,"seq":12,"type":"event","value":"abc"}"#)
            == .event(handler: 3, value: .string("abc"), seq: 12))
    }

    // A null value is still a value, so it goes out as "value":null rather than being left off.
    @Test func resultLinesAreExact() throws {
        #expect(try line(.result(id: 5, outcome: .value(.null)))
            == #"{"id":5,"type":"result","value":null}"#)
        let refused = HostMessage.result(
            id: 5, outcome: .refused(code: "not-available-yet", message: "m"))
        #expect(try line(refused)
            == #"{"error":{"code":"not-available-yet","message":"m"},"id":5,"type":"result"}"#)
    }

    // A signal carries its value even when it's null, the same as an event.
    @Test func aSignalLineIsExact() throws {
        let signal = HostMessage.signal(name: "refresh", value: .null)
        let line = String(decoding: try signal.encoded(), as: UTF8.self)
        #expect(line == #"{"name":"refresh","type":"signal","value":null}"#)
        #expect(try decode(line) == signal)
    }

    // A signal needs a name that's a string and a value, null or not, so one without either is
    // refused like any other broken line.
    @Test func aBrokenSignalIsRefused() {
        let lines = [
            #"{"type":"signal","value":null}"#,
            #"{"name":"refresh","type":"signal"}"#,
            #"{"name":1,"type":"signal","value":null}"#,
        ]
        for text in lines {
            #expect(throws: DecodingError.self) { try decode(text) }
        }
    }

    @Test func everyMessageAndReplyRoundTrips() throws {
        let nested: JSONValue = .object([
            "text": .string("abc"), "list": .array([.bool(true), .null, .number(1.5)]),
        ])
        let messages: [HostMessage] = [
            .code(CodeLoad(source: "render()", locale: "en-GB", timeZone: "Europe/London")),
            .ping(7),
            .event(handler: 3, value: nested, seq: 12),
            .event(handler: 4, value: .null, seq: nil),
            .result(id: 5, outcome: .value(nested)),
            .result(id: 6, outcome: .value(.null)),
            .result(id: 7, outcome: .refused(code: "not-available-yet", message: "Not yet")),
            .signal(name: "refresh", value: .null),
            .signal(name: "update", value: nested),
        ]
        for message in messages {
            #expect(try JSONDecoder().decode(HostMessage.self, from: message.encoded()) == message)
        }
        let replies: [HostReply] = [
            .hello(protocol: HostReply.protocolVersion, selfTest: passingSelfTest),
            .batch([.array([.string("create"), .number(1), .string("Text"), .object([:])])]),
            .pong(12),
            .log("a \"b\"\nc"),
            .call(id: 5, name: "storage.get", args: nested),
        ]
        for reply in replies {
            #expect(try JSONDecoder().decode(HostReply.self, from: reply.encoded()) == reply)
        }
    }

    @Test func aResultWithNeitherValueNorErrorIsRefused() {
        #expect(throws: DecodingError.self) { try decode(#"{"id":5,"type":"result"}"#) }
    }

    // A result can't be a value and a refusal at once, so a line with both is refused too.
    @Test func aResultWithBothValueAndErrorIsRefused() {
        let text = #"{"error":{"code":"c","message":"m"},"id":5,"type":"result","value":1}"#
        #expect(throws: DecodingError.self) { try decode(text) }
    }

    // A line with a type the host doesn't know, or with no type at all, is refused rather than
    // skipped, so a parent that speaks another version finds out on its first line. A call only
    // ever goes from the host to the parent, so the host refuses one, and the parent refuses a
    // ping or a signal the same way.
    @Test func anUnknownTypeIsRefused() {
        for text in [#"{"type":"eval","source":"x"}"#, #"{"source":"x"}"#, #"{"type":"call"}"#] {
            #expect(throws: DecodingError.self) { try decode(text) }
        }
        let replies = [
            #"{"id":7,"type":"ping"}"#, #"{"name":"refresh","type":"signal","value":null}"#,
        ]
        for text in replies {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(HostReply.self, from: Data(text.utf8))
            }
        }
    }

    // Protocol 3 adds the inventory to the code line, so a host from before it fails at its
    // hello rather than quietly dropping it, as one from before protocol 2's signal line does.
    @Test func theHelloSaysProtocolThree() {
        #expect(HostReply.protocolVersion == 3)
    }

    @Test func theHelloLineIsExact() throws {
        let expected =
            #"{"protocol":3,"selfTest":{"fds":"closed","lookup":"denied","read":"denied","#
            + #""socket":"denied","spawn":"denied","write":"denied"},"type":"hello"}"#
        #expect(
            try line(.hello(protocol: HostReply.protocolVersion, selfTest: passingSelfTest))
                == expected)
    }

    // The write and the lookup go out under their own keys like the other probes. A hello
    // without either, as a host from before them sends, fails to decode, so Bifrost treats it as a
    // bad hello and never runs a module behind it, even though the protocol is the right one.
    @Test func theHelloCarriesBothProbes() throws {
        let probes = SelfTestResult(
            fds: .closed, read: .denied, socket: .denied, spawn: .denied, write: .allowed,
            lookup: .denied)
        let text = try line(.hello(protocol: HostReply.protocolVersion, selfTest: probes))
        #expect(text.contains(#""write":"allowed""#) && text.contains(#""lookup":"denied""#))
        #expect(try reply(text) == .hello(protocol: 3, selfTest: probes))
        let start = #"{"protocol":3,"selfTest":{"fds":"closed","read":"denied","#
        let end = #""socket":"denied","spawn":"denied"},"type":"hello"}"#
        for probe in ["", #""lookup":"denied","#, #""write":"denied","#] {
            let old = start + probe + end
            #expect(throws: DecodingError.self, "\(old)") { try reply(old) }
        }
        let both = start + #""lookup":"denied","write":"denied","# + end
        #expect(try reply(both) == .hello(protocol: 3, selfTest: passingSelfTest))
    }

    // A whole number goes out without a fraction, and a newline in a log stays escaped, so every
    // reply is one line.
    @Test func theOtherRepliesKeepTheirShapes() throws {
        let op: JSONValue = .array([.string("create"), .number(1), .string("Text"), .object([:])])
        #expect(try line(.batch([op])) == #"{"ops":[["create",1,"Text",{}]],"type":"batch"}"#)
        #expect(try line(.pong(12)) == #"{"id":12,"type":"pong"}"#)
        #expect(try line(.log("a \"b\"\nc")) == #"{"text":"a \"b\"\nc","type":"log"}"#)
        let call = HostReply.call(id: 5, name: "storage.get", args: .object(["key": .string("k")]))
        #expect(
            try line(call) == #"{"args":{"key":"k"},"id":5,"name":"storage.get","type":"call"}"#)
    }

    // The cap counts the args as the call line carries them, with sorted keys and each slash as
    // it is, so the host and Heimdall can't measure the same args two ways. {"path":"..."} is 11
    // bytes around its text, and a slash that went out escaped would take two.
    @Test func theArgsCapCountsTheEncodedArgs() {
        let room = HostLimits.callArgsBytes - 11
        let fits = JSONValue.object(["path": .string(String(repeating: "/", count: room))])
        let over = JSONValue.object(["path": .string(String(repeating: "/", count: room + 1))])
        #expect(HostLimits.callArgsFit(fits))
        #expect(!HostLimits.callArgsFit(over))
        #expect(!HostLimits.callArgsFit(.object(["n": .number(.infinity)])))
    }

    // The parent tells how a host ended by its exit code alone, so the numbers can't move.
    @Test func theExitCodesAreFixed() {
        let codes: [HostExitCode] = [
            .inputClosed, .sandboxFailed, .selfTestFailed, .badLine, .engineFailed,
        ]
        #expect(codes.map(\.rawValue) == [0, 71, 72, 73, 74])
    }
}
