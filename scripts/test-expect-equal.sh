#!/bin/sh
# Self-test of expect_equal.py, which turns #expect(a == b) into expectEqual(a, b).
# Each line of the first list changes into the line across from it, and each line of the second
# list stays as it is. A second run changes nothing. With --build, a check on a line the build
# complains about goes back and the others stay changed, and a build that fails anywhere else puts
# every file back.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
    echo "FAIL: $1"
    exit 1
}

# Runs the script with the arguments. Sets out and code.
convert() {
    out=$(python3 -I "$here/expect_equal.py" "$@" 2>&1)
    code=$?
}

# What changes, as "before => after".
cat >"$tmp/changes" <<'SWIFT'
#expect(a == b) => expectEqual(a, b)
#expect(a.count == 3, "of \(a, 1) == \("x")") => expectEqual(a.count, 3, "of \(a, 1) == \("x")")
#expect(a == b, sourceLocation: here) => expectEqual(a, b, sourceLocation: here)
#expect(a == b, "why", sourceLocation: here) => expectEqual(a, b, "why", sourceLocation: here)
#expect(try a() == b()) => try expectEqual(a(), b())
#expect(await a.value == false) => await expectEqual(a.value, false)
#expect(try await a() == b) => try await expectEqual(a(), b)
#expect((try? a()) == b) => expectEqual((try? a()), b)
#expect(a?.b! == c ?? d) => expectEqual(a?.b!, c ?? d)
#expect(a as? Int == 1 + -2) => expectEqual(a as? Int, 1 + -2)
#expect(a.map(\.id) == ["==", "&&"]) => expectEqual(a.map(\.id), ["==", "&&"])
#expect(a.filter { $0 != 2 && $0 == 1 } == [1]) => expectEqual(a.filter { $0 != 2 && $0 == 1 }, [1])
#expect(!a == b) => expectEqual(!a, b)
#expect((a || b) == c) => expectEqual((a || b), c)
#expect(a == #"" == "# + "\"") => expectEqual(a, #"" == "# + "\"")
#expect(a.f { #expect($0 == 1); return true }) => #expect(a.f { expectEqual($0, 1); return true })
for a in b { #expect(a == 1) } => for a in b { expectEqual(a, 1) }
SWIFT
# What stays, as it may mean something else or isn't an ==.
cat >"$tmp/stays" <<'SWIFT'
#expect(a)
#expect(a != b)
#expect(a < b)
#expect(abs(a - b) <= 0.5)
#expect(a === b)
#expect(a == b && c == d)
#expect(a == b && c)
#expect(c || a == b)
#expect(a == b ? c : d)
#expect((a == b) == (c == d) == e)
#expect((a == b))
#expect(a == nil)
#expect(nil == a)
#expect(a == .none)
#expect((a, b) == (1, 2))
#expect(A.self == B.self)
#expect(try? a() == b)
#expect(a == b +- 0.1)
#expect(a == Pair<Int, Int>(1, 2))
#expect(a == /x"y/)
#expect(throws: Oops.self) { a == b }
#expect(throws: Oops.self, performing: { a == b })
#expect(a /* why */ == b)
try #require(a == b)
"#expect(a == b)"
// #expect(a == b)
SWIFT

{
    printf 'import AppKit\nimport Testing\n\nfunc checks() async throws {\n'
    sed 's/ => .*//; s/^/    /' "$tmp/changes"
    sed 's/^/    /' "$tmp/stays"
    printf '}\n'
} >"$tmp/Tests.swift"
cp "$tmp/Tests.swift" "$tmp/before.swift"
convert "$tmp/Tests.swift"
[ "$code" -eq 0 ] || fail "expected exit 0, got $code: $out"
# The layout is swift-format's and not looked at here, so white space doesn't count.
bare() { tr -d ' \n'; }
{
    printf 'import AppKit\nimport BifrostTestSupport\nimport Testing\n\n'
    printf 'func checks() async throws {\n'
    sed 's/.* => //' "$tmp/changes"
    cat "$tmp/stays"
    printf '}\n'
} >"$tmp/wanted.swift"
[ "$(bare <"$tmp/Tests.swift")" = "$(bare <"$tmp/wanted.swift")" ] ||
    fail "not what was wanted: $(diff "$tmp/wanted.swift" "$tmp/Tests.swift")"

cp "$tmp/Tests.swift" "$tmp/once.swift"
convert "$tmp/Tests.swift"
[ "$code" -eq 0 ] && cmp -s "$tmp/once.swift" "$tmp/Tests.swift" || fail "a second run changed it"

# An == at the start or the end of a line.
cat >"$tmp/Lines.swift" <<'SWIFT'
import Testing
let x = {
    #expect(
        a
            == b)
    #expect(
        a ==
            b)
}
SWIFT
convert "$tmp/Lines.swift"
lines="importBifrostTestSupportimportTestingletx={expectEqual(a,b)expectEqual(a,b)}"
[ "$(bare <"$tmp/Lines.swift")" = "$lines" ] ||
    fail "an == at the end of a line: $(cat "$tmp/Lines.swift")"

# A build that says no to the word odd, on whatever line it's by then, in colours and with a link to
# the documentation as Swift Build does.
mkdir "$tmp/kit"
cat >"$tmp/build" <<'SH'
#!/bin/sh
echo build >>"$1/builds"
esc=$(printf '\033')
grep -n 'expectEqual(odd' "$1"/kit/*.swift /dev/null |
    sed 's/\([^:]*\):\([0-9]*\):.*/\1:\2:9: @[1;31merror: @[1;39mconflicting arguments@[0;0m/' |
    sed 's/$/ [#@]8;;https:\/\/example.com\\Name]@]8;;\\]/' | sed "s/@/$esc/g" | grep . && exit 1
exit 0
SH
chmod +x "$tmp/build"
cat >"$tmp/kit/One.swift" <<'SWIFT'
import Testing
func one() {
    #expect(a == b)
    #expect(odd == b)
    #expect(c == d)
    #expect(odd == d)
}
SWIFT
convert "$tmp/kit" --build "$tmp/build" "$tmp"
[ "$code" -eq 0 ] || fail "a build that complains twice: expected exit 0, got $code: $out"
[ "$(grep -c 'expectEqual([ac],' "$tmp/kit/One.swift")" -eq 2 ] &&
    [ "$(grep -c '#expect(odd ==' "$tmp/kit/One.swift")" -eq 2 ] ||
    fail "a build that complains twice: $(cat "$tmp/kit/One.swift")"
[ "$(grep -c build "$tmp/builds")" -eq 2 ] || fail "not two builds"

printf 'import Testing\nfunc one() {\n    #expect(a == b)\n}\n' >"$tmp/kit/One.swift"
cp "$tmp/kit/One.swift" "$tmp/before.swift"
printf '#!/bin/sh\necho "%s:1:1: error: no such module"\nexit 1\n' "$tmp/kit/One.swift" \
    >"$tmp/build"
convert "$tmp/kit" --build "$tmp/build"
[ "$code" -eq 1 ] || fail "a build that fails elsewhere: expected exit 1, got $code"
cmp -s "$tmp/before.swift" "$tmp/kit/One.swift" || fail "a build that fails elsewhere: not put back"

convert "$tmp/nowhere"
[ "$code" -eq 2 ] || fail "a missing file: expected exit 2, got $code"

echo PASS
