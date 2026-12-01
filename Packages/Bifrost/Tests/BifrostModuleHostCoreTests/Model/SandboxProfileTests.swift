import Foundation
import Testing

@testable import BifrostModuleHostCore

// The profile the module host gives sandbox_init. The host can't run under the package tests,
// because sandbox_init fails inside the test sandbox, so these read the profile's rules instead
// and the check app proves them on a real host.

// The forms of a profile, with the comments taken out and each run of whitespace made one space,
// so a rule reads the same however the profile lays it out. The forms are found by counting
// brackets, and the profile has none inside its strings, so a bracket that ever turns up in one
// breaks the pin below rather than slipping past it.
private struct ProfileForms {
    // The forms at the top of the profile, in order.
    var topLevel: [String] = []
    // Every allow form at any depth, so a rule inside an if or any other form still counts.
    var allows: [String] = []

    init(_ text: String) {
        let code = Array(
            text.split(separator: "\n").map { line in line.prefix { $0 != ";" } }
                .joined(separator: "\n"))
        var starts: [Int] = []
        for (index, character) in code.enumerated() {
            if character == "(" { starts.append(index) }
            guard character == ")", let start = starts.popLast() else { continue }
            let form = code[start...index].split(whereSeparator: \.isWhitespace)
                .map { String($0) }.joined(separator: " ")
            if starts.isEmpty { topLevel.append(form) }
            if form.hasPrefix("(allow ") { allows.append(form) }
        }
    }

    // The operations of every allow rule. In SBPL the operations come straight after "allow" and
    // before the first filter, so "(allow file-read* (literal "/x"))" gives file-read*.
    var allowedOperations: [String] {
        allows.flatMap { rule in
            rule.dropFirst("(allow".count).prefix { $0 != "(" && $0 != ")" }
                .split(whereSeparator: \.isWhitespace).map { String($0) }
        }
    }
}

private let profile = ProfileForms(SandboxProfile.text)

// A socket of any kind counts as network, as well as the network operations themselves.
private func allowsNetwork(_ forms: ProfileForms) -> Bool {
    forms.allowedOperations.contains { $0.hasPrefix("network") || $0 == "system-socket" }
}

private func allowsProcessStart(_ forms: ProfileForms) -> Bool {
    forms.allowedOperations.contains {
        $0.hasPrefix("process-exec") || $0.hasPrefix("process-fork") || $0 == "process*"
    }
}

// The whole allow set, pinned. hw.pagesize_compat is in it because JavaScriptCore traps without
// it, and nothing in it writes a file.
private let pinnedAllowRules = [
    """
    (allow file-read* (subpath "/System/Library/Frameworks") \
    (subpath "/System/Library/PrivateFrameworks") (subpath "/usr/lib") \
    (subpath "/usr/share/icu") (subpath "/usr/share/locale"))
    """,
    """
    (allow file-read* (literal "/private/etc/localtime") (subpath "/usr/share/zoneinfo") \
    (subpath "/usr/share/zoneinfo.default") (subpath "/private/var/db/timezone"))
    """,
    #"(allow file-read-metadata (literal "/etc") (literal "/var"))"#,
    #"(allow file-read* (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/null"))"#,
    """
    (allow sysctl-read (sysctl-name "hw.activecpu") (sysctl-name "hw.byteorder") \
    (sysctl-name "hw.cpufamily") (sysctl-name "hw.memsize") (sysctl-name "hw.ncpu") \
    (sysctl-name "hw.pagesize_compat") (sysctl-name "hw.physicalcpu_max") \
    (sysctl-name "kern.hostname") (sysctl-name "kern.osrelease") \
    (sysctl-name "kern.secure_kernel") (sysctl-name "kern.version") \
    (sysctl-name "sysctl.proc_cputype") (sysctl-name-prefix "hw.optional.") \
    (sysctl-name-prefix "hw.perflevel."))
    """,
    """
    (allow mach-lookup (global-name "com.apple.logd") \
    (global-name "com.apple.system.opendirectoryd.libinfo"))
    """,
    "(allow process-info-pidinfo (target self))",
    "(allow signal (target self))",
]

// Every form at the top of the profile, so an if, an import or any other new form breaks it too.
private let pinnedForms = ["(version 1)", "(deny default)"] + pinnedAllowRules

@Suite("Sandbox profile")
struct SandboxProfileTests {
    // The list of operations can't be empty either, or the two tests below would pass on a
    // profile the parse got wrong.
    @Test func theProfileDeniesByDefault() {
        #expect(SandboxProfile.text.contains("(version 1)"))
        #expect(SandboxProfile.text.contains("(deny default)"))
        #expect(!profile.allowedOperations.isEmpty)
        #expect(!profile.allowedOperations.contains("default"))
    }

    @Test func theProfileAllowsNoNetwork() {
        #expect(!allowsNetwork(profile))
    }

    @Test func theProfileAllowsNoProcessStart() {
        #expect(!allowsProcessStart(profile))
    }

    // Every form is pinned, and every allow at any depth, so a rule added, dropped or widened,
    // nested in another form or pulled in by an import, is always a change to this test as well.
    @Test func theAllowRulesAreExactlyThese() {
        #expect(profile.topLevel == pinnedForms)
        #expect(profile.allows == pinnedAllowRules)
        #expect(profile.allows.contains { $0.contains(#"(sysctl-name "hw.pagesize_compat")"#) })
        #expect(!profile.allowedOperations.contains { $0.hasPrefix("file-write") || $0 == "file*" })
    }

    // The parse on made-up profiles, as the real one has neither case: an allow inside an if, and
    // an import, both break the pin, and the guards still see an allow inside another form.
    @Test func aNestedRuleOrAnImportBreaksThePin() {
        let nested = ProfileForms(
            SandboxProfile.text + "\n"
                + #"(if (param "DEV") (allow network-outbound) (allow process-exec))"#)
        #expect(nested.topLevel != pinnedForms)
        #expect(nested.allows != pinnedAllowRules)
        #expect(allowsNetwork(nested))
        #expect(allowsProcessStart(nested))
        let imported = ProfileForms(SandboxProfile.text + "\n" + #"(import "system.sb")"#)
        #expect(imported.topLevel != pinnedForms)
    }
}
