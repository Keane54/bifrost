import BifrostModuleHostCore
import Testing

@testable import Heimdall

// The arg primitives that match a key or an enum value byte for byte, where String's == would take
// a Kelvin sign (U+212A) for the K it's canonically equivalent to.
@Suite("Call args")
struct CallArgsTests {
    @Test func aKelvinSignKeyIsntTheKeyWithAK() {
        // String's == takes the look-alike, so the checks after it mean something.
        #expect("\u{212A}ey" == "Key")
        #expect(exactFields(.object(["\u{212A}ey": .null]), ["Key"]) == nil)
        #expect(exactFields(.object(["Key": .null]), ["Key"]) == ["Key": .null])
        #expect(sampleFields(.object(["\u{212A}ey": .null]), ["Key"]) == nil)
        #expect(sampleFields(.object(["Key": .null]), ["Key"]) == ["Key": .null])
    }

    @Test func aKelvinSignIsntAnEnumsK() {
        #expect("\u{212A}" == "K")
        #expect(wireString(.string("\u{212A}"), in: ["K"]) == nil)
        #expect(wireString(.string("K"), in: ["K"]) == "K")
    }
}
