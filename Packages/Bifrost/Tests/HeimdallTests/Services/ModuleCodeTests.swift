import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

@Suite("module code")
struct ModuleCodeTests {
    @Test func theHashIsLowerCaseHex() {
        expectEqual(
            ModuleCode.sha256(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
