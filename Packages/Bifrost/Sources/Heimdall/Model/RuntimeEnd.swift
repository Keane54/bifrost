import BifrostFoundation
import BifrostModuleHostCore

// Why a module's host never got as far as running the module.
package enum StartFailure: Sendable, Equatable {
    // posix_spawn failed with this error number.
    case spawn(Int32)
    // The host said nothing in time, or ended before its hello.
    case noHello
    // The first line wasn't a hello.
    case badHello
    // The hello named a protocol this Bifrost doesn't speak.
    case protocolMismatch(Int)
    // A probe got through the sandbox, so the module never ran.
    case selfTest(SelfTestResult)
    // The host couldn't turn its sandbox on, or couldn't start JavaScriptCore.
    case sandbox
    case engine
    // module.js no longer matches the hash Load recorded.
    case codeChanged
    // module.js is over its cap, or its code line is over the host's.
    case codeTooLarge
}

// How a module's run ended. Only a stop is the module ending well, and every other end is one the
// panels explain.
package enum RuntimeEnd: Sendable, Equatable {
    case stopped
    // A batch was refused, so the host was killed with the last good tree still on screen.
    case paused(BatchRefusal)
    case failedToStart(StartFailure)
    case crashed(ChildExit)
    // The watchdog killed the host at this footprint.
    case overMemory(UInt64)
    case hung
    // It kept a processor core busy for too long.
    case busy
    // The host broke the protocol. The text is a short code for the log, not a text for people.
    case protocolFault(String)
}

extension RuntimeEnd {
    // How a host that ended by itself ended, from its exit. Before the hello only the sandbox and
    // the engine have codes of their own, so any other end there is a host that never got going.
    // After it, 73 means the host refused one of Bifrost's lines, and anything else is a crash,
    // exit 0 included, as the host only exits 0 once its stdin closes and Bifrost hadn't closed
    // it.
    package init(hostExit exit: ChildExit, afterHello: Bool) {
        switch exit {
        case .exited(HostExitCode.sandboxFailed.rawValue): self = .failedToStart(.sandbox)
        case .exited(HostExitCode.engineFailed.rawValue): self = .failedToStart(.engine)
        case _ where !afterHello: self = .failedToStart(.noHello)
        case .exited(HostExitCode.badLine.rawValue): self = .protocolFault("bad-line")
        default: self = .crashed(exit)
        }
    }
}

extension StartFailure {
    // A short code for the log, not a text for people.
    package var code: String {
        switch self {
        case .spawn(let error): "spawn-error \(error)"
        case .noHello: "no-hello"
        case .badHello: "bad-hello"
        case .protocolMismatch(let version): "protocol \(version)"
        case .selfTest(let probes):
            "self-test fds=\(probes.fds.rawValue) read=\(probes.read.rawValue) "
                + "socket=\(probes.socket.rawValue) spawn=\(probes.spawn.rawValue) "
                + "write=\(probes.write.rawValue) lookup=\(probes.lookup.rawValue)"
        case .sandbox: "sandbox"
        case .engine: "engine"
        case .codeChanged: "code-changed"
        case .codeTooLarge: "code-too-large"
        }
    }
}

extension RuntimeEnd {
    // The line the log gets when a run ends this way, which the hub puts after the module's id,
    // or nil for a stop, the one end that's the module ending well. It says more than the notice
    // does, such as the code or the exit, for whoever wrote the module. A name a refusal carries
    // from the module was cleaned and cut when it was made (shown(_:)), so nothing the module sent
    // reaches the log as it was.
    package var logLine: String? {
        switch self {
        case .paused(let refusal): Self.pausedLine(refusal.description)
        case .protocolFault(let code): Self.faultLine(code)
        case .failedToStart(let failure): Self.startLine(failure.code)
        case .crashed(.exited(let code)): Self.exitLine(code)
        case .crashed(.signalled(let signal)): Self.signalLine(signal)
        case .overMemory(let footprint): Self.memoryLine(megabytes: footprint / 1_048_576)
        case .hung: Self.hungLine
        case .busy: Self.busyLine
        case .stopped: nil
        }
    }

    // Every text here but busyLine was approved by the user on 2026-12-01.
    static func pausedLine(_ code: String) -> String {
        "Paused because Bifrost refused a change it sent: \(code)."
    }

    static func faultLine(_ code: String) -> String {
        "Stopped because of a protocol error: \(code)."
    }

    static func startLine(_ detail: String) -> String {
        "Couldn't start: \(detail)."
    }

    static func exitLine(_ code: Int32) -> String {
        "Stopped unexpectedly with exit code \(code)."
    }

    static func signalLine(_ signal: Int32) -> String {
        "Stopped unexpectedly with signal \(signal)."
    }

    // The footprint in whole MB, rounded down.
    static func memoryLine(megabytes: UInt64) -> String {
        "Stopped because it used \(megabytes) MB of memory."
    }

    static let hungLine = "Stopped because the module was not responding."
    static let busyLine = "Stopped because it kept a processor core busy for a minute."
}
