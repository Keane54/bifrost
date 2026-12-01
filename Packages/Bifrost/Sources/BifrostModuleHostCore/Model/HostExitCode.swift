// How the module host ends. It writes nothing on the way out, so the parent tells the cases apart
// by the exit code alone. A bad line covers every line the host won't take: too long, too deep,
// not JSON, a type it doesn't know, a second code line or one too many lines queued.
package enum HostExitCode: Int32, Sendable {
    case inputClosed = 0
    case sandboxFailed = 71
    case selfTestFailed = 72
    case badLine = 73
    case engineFailed = 74
}
