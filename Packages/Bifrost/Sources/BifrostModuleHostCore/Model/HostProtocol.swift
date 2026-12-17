import Foundation

// The lines between the module host and its parent, protocol version 3. Every line is one JSON
// object with a "type": the parent sends the module's code once, with the locale, the time zone
// and what the build implements, then pings, events, signals and the results of the module's
// calls, and the host answers with its hello first, then batches of screen changes, pongs, log
// lines and calls.

// The caps both sides of the protocol keep. A line's length never counts its newline.
package enum HostLimits {
    // The longest line the host takes from its parent. The module's code comes as one line, so it
    // gets far more room than the pings, events and results after it.
    package static let codeLineBytes = 8 * 1024 * 1024
    package static let lineBytes = 64 * 1024
    // The longest line the parent takes from the host, where a batch of screen changes is the big
    // one.
    package static let replyLineBytes = 1_048_576
    // How deep arrays and objects can nest in a line either way. Both sides check it on the raw
    // bytes before any decode, because the decoders recurse and a deep enough line runs a thread
    // out of stack.
    package static let nesting = 16
    // The calls a module can have waiting on a result at once.
    package static let callsInFlight = 32
    // The lines the host has read but the module hasn't handled yet. Past this the host ends, as
    // a parent that keeps sending to a module that never catches up has gone wrong.
    package static let queuedLines = 1_024
    // The host cuts the text of a log line to this many bytes.
    package static let logTextBytes = 4_096
    // The most a call's args can take once encoded, and the longest a call's name can be.
    package static let callArgsBytes = 32_768
    package static let callNameCharacters = 64

    // True when the args fit callArgsBytes as the call line carries them. The host and Heimdall
    // both measure with this, as JavaScript and Swift don't always write a number the same way,
    // so a host that checked the module's own JSON text could send args Heimdall would take as
    // the host going wrong. Args with no JSON form don't fit.
    package static func callArgsFit(_ args: JSONValue) -> Bool {
        guard let bytes = try? encodedLine(of: args) else { return false }
        return bytes.count <= callArgsBytes
    }
}

// Any JSON value. BifrostFoundation has its own, but the host links nothing but Foundation and
// JavaScriptCore, so this one lives here. JSON has one number type, so every number is a Double.
package enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    package init(from decoder: any Decoder) throws {
        if let object = try? decoder.container(keyedBy: Key.self) {
            var fields: [String: JSONValue] = [:]
            for key in object.allKeys {
                fields[key.stringValue] = try object.decode(JSONValue.self, forKey: key)
            }
            self = .object(fields)
        } else if var array = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !array.isAtEnd { items.append(try array.decode(JSONValue.self)) }
            self = .array(items)
        } else {
            let scalar = try decoder.singleValueContainer()
            if scalar.decodeNil() {
                self = .null
            } else if let flag = try? scalar.decode(Bool.self) {
                self = .bool(flag)
            } else if let number = try? scalar.decode(Double.self) {
                self = .number(number)
            } else {
                self = .string(try scalar.decode(String.self))
            }
        }
    }

    // A number that isn't finite has no JSON form, so the encode throws on it.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let flag): try container.encode(flag)
        case .number(let number): try container.encode(number)
        case .string(let text): try container.encode(text)
        case .array(let items): try container.encode(items)
        case .object(let fields): try container.encode(fields)
        }
    }

    // The keys of an object, which can be any string.
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

// The module's code and where it runs. The host has no locale or time zone of its own, as it
// starts with an empty environment and the sandbox keeps preferences out, so the parent sends
// both with the code. The inventory says what this build implements, which the host hands the
// module before its code runs, and a line without one gives the module none, as a Bifrost from
// before it did.
package struct CodeLoad: Codable, Equatable, Sendable {
    package let source: String
    package let locale: String
    package let timeZone: String
    package let inventory: JSONValue?

    package init(source: String, locale: String, timeZone: String, inventory: JSONValue? = nil) {
        self.source = source
        self.locale = locale
        self.timeZone = timeZone
        self.inventory = inventory
    }
}

// How a call ends: with a value, or refused with a code the module can act on and a message for
// people.
package enum CallOutcome: Equatable, Sendable {
    case value(JSONValue)
    case refused(code: String, message: String)
}

// A line from the parent. A type the host doesn't know is refused rather than skipped, so a
// parent that speaks another version of the protocol finds out on its first line.
package enum HostMessage: Codable, Equatable, Sendable {
    case code(CodeLoad)
    case ping(Int)
    // The seq comes only with a field edit, so the module can echo the last edit it saw.
    case event(handler: Int, value: JSONValue, seq: Int?)
    case result(id: Int, outcome: CallOutcome)
    // Something for the module from Bifrost itself rather than from a panel, such as "refresh",
    // with a value that can be null.
    case signal(name: String, value: JSONValue)

    private enum CodingKeys: String, CodingKey {
        case type, source, locale, timeZone, inventory, id, handler, value, seq, error, name
    }

    private enum ErrorKeys: String, CodingKey {
        case code, message
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "code":
            self = .code(
                CodeLoad(
                    source: try container.decode(String.self, forKey: .source),
                    locale: try container.decode(String.self, forKey: .locale),
                    timeZone: try container.decode(String.self, forKey: .timeZone),
                    inventory: try container.decodeIfPresent(JSONValue.self, forKey: .inventory)))
        case "ping":
            self = .ping(try container.decode(Int.self, forKey: .id))
        case "event":
            self = .event(
                handler: try container.decode(Int.self, forKey: .handler),
                value: try container.decode(JSONValue.self, forKey: .value),
                seq: try container.decodeIfPresent(Int.self, forKey: .seq))
        case "result":
            self = .result(
                id: try container.decode(Int.self, forKey: .id),
                outcome: try Self.outcome(in: container))
        case "signal":
            self = .signal(
                name: try container.decode(String.self, forKey: .name),
                value: try container.decode(JSONValue.self, forKey: .value))
        case let type:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown message type \(type)")
        }
    }

    // A result holds a value or an error, never both and never neither, so a broken result can't
    // pass for a null value.
    private static func outcome(in container: KeyedDecodingContainer<CodingKeys>) throws
        -> CallOutcome
    {
        switch (container.contains(.value), container.contains(.error)) {
        case (true, false):
            return .value(try container.decode(JSONValue.self, forKey: .value))
        case (false, true):
            let error = try container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
            return .refused(
                code: try error.decode(String.self, forKey: .code),
                message: try error.decode(String.self, forKey: .message))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .value, in: container,
                debugDescription: "A result needs a value or an error, and not both")
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .code(let load):
            try container.encode("code", forKey: .type)
            try container.encode(load.source, forKey: .source)
            try container.encode(load.locale, forKey: .locale)
            try container.encode(load.timeZone, forKey: .timeZone)
            try container.encodeIfPresent(load.inventory, forKey: .inventory)
        case .ping(let id):
            try container.encode("ping", forKey: .type)
            try container.encode(id, forKey: .id)
        case .event(let handler, let value, let seq):
            try container.encode("event", forKey: .type)
            try container.encode(handler, forKey: .handler)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(seq, forKey: .seq)
        case .result(let id, let outcome):
            try container.encode("result", forKey: .type)
            try container.encode(id, forKey: .id)
            switch outcome {
            case .value(let value):
                try container.encode(value, forKey: .value)
            case .refused(let code, let message):
                var error = container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
                try error.encode(code, forKey: .code)
                try error.encode(message, forKey: .message)
            }
        case .signal(let name, let value):
            try container.encode("signal", forKey: .type)
            try container.encode(name, forKey: .name)
            try container.encode(value, forKey: .value)
        }
    }

    // The message as one line of JSON, without its newline.
    package func encoded() throws -> Data {
        try encodedLine(of: self)
    }
}

// A line from the host. A type the parent doesn't know is refused, the same as on the way in.
package enum HostReply: Codable, Equatable, Sendable {
    case hello(`protocol`: Int, selfTest: SelfTestResult)
    case batch([JSONValue])
    case pong(Int)
    case log(String)
    case call(id: Int, name: String, args: JSONValue)

    // Protocol 3 added the inventory to the code line, so a host from before it, which would drop
    // the inventory and leave every module guessing, fails at its hello, as one from before
    // protocol 2's signal line does.
    package static let protocolVersion = 3

    private enum CodingKeys: String, CodingKey {
        case type, `protocol`, selfTest, ops, id, text, name, args
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "hello":
            self = .hello(
                protocol: try container.decode(Int.self, forKey: .protocol),
                selfTest: try container.decode(SelfTestResult.self, forKey: .selfTest))
        case "batch":
            self = .batch(try container.decode([JSONValue].self, forKey: .ops))
        case "pong":
            self = .pong(try container.decode(Int.self, forKey: .id))
        case "log":
            self = .log(try container.decode(String.self, forKey: .text))
        case "call":
            self = .call(
                id: try container.decode(Int.self, forKey: .id),
                name: try container.decode(String.self, forKey: .name),
                args: try container.decode(JSONValue.self, forKey: .args))
        case let type:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown reply type \(type)")
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hello(let version, let result):
            try container.encode("hello", forKey: .type)
            try container.encode(version, forKey: .protocol)
            try container.encode(result, forKey: .selfTest)
        case .batch(let ops):
            try container.encode("batch", forKey: .type)
            try container.encode(ops, forKey: .ops)
        case .pong(let id):
            try container.encode("pong", forKey: .type)
            try container.encode(id, forKey: .id)
        case .log(let text):
            try container.encode("log", forKey: .type)
            try container.encode(text, forKey: .text)
        case .call(let id, let name, let args):
            try container.encode("call", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(args, forKey: .args)
        }
    }

    // The reply as one line of JSON, without its newline.
    package func encoded() throws -> Data {
        try encodedLine(of: self)
    }
}

// Both ways send their keys sorted, so the same line always gives the same bytes, and a slash goes
// out as it is, since nothing reads these lines as HTML. JSON escapes a newline inside a string,
// so the bytes never hold one.
private func encodedLine(of value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}
