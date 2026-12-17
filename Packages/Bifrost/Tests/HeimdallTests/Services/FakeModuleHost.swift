import BifrostModuleHostCore
import BifrostTestSupport
import Foundation

@testable import Heimdall

// A stand-in for the module host that speaks the current protocol, as the test sandbox can't run
// the real one. It's a perl script in the test's folder: it writes its pid to a started marker,
// checks its descriptors the way the host's self-test does, says hello, then records every line it
// reads to received.jsonl, answers pings, and runs afterCode (perl) once the code line arrives,
// which it knows by its type, as the line's sorted keys end with it. A
// ping is answered before it's recorded, so once a test sees it its pong is on the way. The static
// helpers give the perl for the usual afterCode steps.
struct FakeModuleHost {
    let folder: TemporaryFolder
    let path: String

    init(
        in folder: TemporaryFolder, protocol version: Int = HostReply.protocolVersion,
        selfTestPassed: Bool = true, sendsHello: Bool = true, answersPings: Bool = true,
        afterCode: String
    ) throws {
        self.folder = folder
        path = folder.appending("fake-module-host")
        let hello =
            #"{"protocol":\#(version),"selfTest":{"fds":"' . $fds . '","lookup":"denied","#
            + #""read":"\#(selfTestPassed ? "denied" : "allowed")","#
            + #""socket":"denied","spawn":"denied","write":"denied"},"type":"hello"}"#
        let script = #"""
            #!/usr/bin/perl
            use strict;
            use warnings;

            my $folder = \#(Self.quoted(folder.path));

            # The descriptors go first, before this script opens any of its own. /dev/fd lists the
            # open ones, its own listing aside, and perl may still hold the script itself. A stat
            # through /dev/fd gives the device of /dev, so the script is matched on its inode, size
            # and modification time instead.
            my $fds = 'closed';
            my @script = stat($0);
            opendir(my $list, '/dev/fd') or die "/dev/fd: $!";
            my $own = fileno($list);
            for my $fd (grep { /^\d+$/ && $_ >= 3 && $_ != $own } readdir($list)) {
                my @info = stat("/dev/fd/$fd");
                next unless @info;
                next if @script && $info[1] == $script[1] && $info[7] == $script[7]
                    && $info[9] == $script[9];
                $fds = 'open';
            }
            closedir($list);

            open(my $started, '>', "$folder/started") or die "started: $!";
            print $started "$$\n";
            close($started);

            $| = 1;
            print '\#(hello)', "\n" if \#(sendsHello ? 1 : 0);

            open(my $received, '>>', "$folder/received.jsonl") or die "received: $!";
            select((select($received), $| = 1)[0]);
            my $ran = 0;
            while (my $line = <STDIN>) {
                if (\#(answersPings ? 1 : 0) && $line =~ /^\{"id":(\d+),"type":"ping"\}$/) {
                    print "{\"id\":$1,\"type\":\"pong\"}\n";
                }
                print $received $line;
                if (!$ran && $line =~ /,"type":"code"\}$/) {
                    $ran = 1;
            \#(afterCode)
                }
            }
            exit 0;

            """#
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    // True once the fake has started.
    var started: Bool { fileExists(folder.appending("started")) }

    // The pid the fake wrote at its start, which stays readable after the runtime has let go of
    // the host.
    func pid() throws -> pid_t? {
        guard let data = FileManager.default.contents(atPath: folder.appending("started")) else {
            return nil
        }
        return pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
    }

    // Every whole line the fake has read, in order, without its LF.
    func received() throws -> [String] {
        fileLines("received.jsonl")
    }

    // Every whole line that reached the child of handOver(first:then:).
    func late() -> [String] {
        fileLines("late.jsonl")
    }

    private func fileLines(_ file: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: folder.appending(file)) else {
            return []
        }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        // The last piece is a line still being written, or empty after the last LF.
        lines.removeLast()
        return lines
    }

    // True once the code line has arrived.
    var hasCode: Bool { (try? received().first.map(Self.isCodeLine)) == true }

    // True for a code line, whatever it carries, as its sorted keys end with its type.
    static func isCodeLine(_ line: String) -> Bool {
        line.hasPrefix("{") && line.hasSuffix(#","type":"code"}"#)
    }

    // The code line Heimdall sends for the source, in the locale and time zone the rigs use, with
    // this build's inventory unless a test plays a Bifrost from before it.
    static func codeLine(_ source: String, inventory: HostInventory? = .current) -> String {
        let load = CodeLoad(
            source: source, locale: "en-GB", timeZone: "Europe/London", inventory: inventory?.wire)
        let line = try? HostMessage.code(load).encoded()
        return line.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: afterCode steps

    // Prints each line with its LF.
    static func lines(_ lines: [String]) -> String {
        raw(lines.map { $0 + "\n" }.joined(), newline: false)
    }

    // Stops reading for good, so nothing more is recorded or answered.
    static let hang = "sleep 3600 while 1;"

    static func crash(signal: Int32, stderr: String) -> String {
        "print STDERR \(quoted(stderr)); kill \(signal), $$; sleep 3600 while 1;"
    }

    // Holds that much memory, then says so in a log line.
    static func allocate(megabytes: Int) -> String {
        "our $held = 'x' x (\(megabytes) * 1048576); "
            + raw(#"{"text":"allocated","type":"log"}"#, newline: true)
    }

    static func exit(_ code: Int32) -> String {
        "exit \(code);"
    }

    // Prints the text as it is, with or without an LF after it.
    static func raw(_ text: String, newline: Bool) -> String {
        "print STDOUT \(quoted(text))\(newline ? #", "\n""# : "");"
    }

    // Waits, for at most a minute, until the test makes a file of that name in the folder.
    static func waitForFile(_ name: String) -> String {
        "for (1 .. 600) { last if -e \"$folder/\(name)\"; select(undef, undef, undef, 0.1); }"
    }

    // Reads and records lines, answering pings, until one holds the text, as a module waits for
    // the answer to an earlier call before it makes the next one.
    static func waitForLine(_ text: String) -> String {
        #"""
        while (my $next = <STDIN>) {
            if ($next =~ /^\{"id":(\d+),"type":"ping"\}$/) {
                print "{\"id\":$1,\"type\":\"pong\"}\n";
            }
            print $received $next;
            last if index($next, \#(quoted(text))) >= 0;
        }
        """#
    }

    // Hands stdin and stdout to a child of the fake, then ends the fake, so the runtime goes on
    // reading after its host has gone. The child prints first and records whatever reaches its
    // stdin to late.jsonl. Once the test makes a file called go, it prints then, records for about
    // half a second more and ends.
    static func handOver(first: [String], then: [String]) -> String {
        """
        if (fork() == 0) {
            require IO::Select;
            \(Self.lines(first))
            open(my $late, '>>', "$folder/late.jsonl") or die "late: $!";
            select((select($late), $| = 1)[0]);
            my $input = IO::Select->new(\\*STDIN);
            my $after = -1;
            for (1 .. 600) {
                if ($after < 0 && -e "$folder/go") {
                    \(Self.lines(then))
                    $after = 5;
                }
                last if $after == 0;
                $after-- if $after > 0;
                next unless $input->can_read(0.1);
                my $line = <STDIN>;
                last unless defined $line;
                print $late $line;
            }
            exit 0;
        }
        exit 0;
        """
    }

    // A log line, which the runtime hands to its log.
    static func logLine(_ text: String) -> String {
        #"{"text":"\#(text)","type":"log"}"#
    }

    // A perl string that holds the text as it is: in single quotes only a backslash and a quote
    // need escaping.
    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
