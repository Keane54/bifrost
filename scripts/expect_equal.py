"""Turn #expect(a == b) into expectEqual(a, b) where the two surely mean the same.

Usage: python3 -I scripts/expect_equal.py <file or folder>... [--build <command...>]

expectEqual (BifrostTestSupport) is a plain function, so it costs far less to compile than the
macro. A check is only changed when its condition is one == and nothing looser: not !=, && or a
?:, not a comparison with nil, .none, a tuple or a type, not a try? over the whole of it, and
nothing this script can't read. A try or an await in front of the condition covers both sides, so
it moves in front of the call. A message and a sourceLocation: go along as they are.

Only the compiler knows whether two sides have one type. With --build the script runs the command,
which has to compile the files, puts back each check that the compiler complains about, and builds
again until it's happy. If the build fails anywhere else, or you stop it, every file goes back to
how it was.

Run it again whenever you like. It only looks at the #expect checks that are left, and a file with
nothing to change isn't written.
"""

import os
import re
import subprocess
import sys

SUPPORT = "BifrostTestSupport"
# The function itself and its tests, which can't use it to prove it.
LEFT_ALONE = ("ExpectEqual.swift", "ExpectEqualTests.swift")
# The style of the Swift files here, for the lines that change.
STYLE = (
    '{"version": 1, "lineLength": 100, "indentation": {"spaces": 4}, '
    '"respectsExistingLineBreaks": true, "lineBreakBeforeEachArgument": false}'
)
MOST_BUILDS = 12

CLOSING = {"(": ")", "[": "]", "{": "}"}
OPERATOR = "/=-+!*%<>&|^~?"
# The operators that bind tighter than ==, so a side of it can hold them.
TIGHTER = {"+", "-", "*", "/", "%", "&+", "&-", "&*", "&", "|", "^", "<<", ">>", "??", "...", "..<"}
STRING = re.compile(r'#*"')
ERROR = re.compile(r"^(/.+?\.swift):(\d+):\d+: error: (.*)$", re.M)
# Swift Build colours what the compiler says and links to its documentation, wherever it writes to.
COLOURS = re.compile(r"\x1b\[[0-9;]*m|\x1b\]8;;.*?(?:\x1b\\|\x07)")


class Unreadable(Exception):
    """A check that the script leaves alone, with the reason."""


def skip_string(text, start):
    """The index after the string literal at start, and whether it had an end."""
    hashes = STRING.match(text, start).end() - start - 1
    quote = '"""' if text.startswith('"""', start + hashes) else '"'
    end, escape = quote + "#" * hashes, "\\" + "#" * hashes
    at = start + hashes + len(quote)
    while at < len(text):
        if text.startswith(end, at):
            return at + len(end), True
        if text.startswith(escape, at):
            at += len(escape)
            if text.startswith("(", at):
                at, closed = skip_brackets(text, at)
                if not closed:
                    return at, False
            else:
                at += 1
        elif text[at] == "\n" and len(quote) == 1:
            return at, False
        else:
            at += 1
    return at, False


def skip_comment(text, start):
    """The index after the comment at start. Block comments nest."""
    if text.startswith("//", start):
        end = text.find("\n", start)
        return len(text) if end < 0 else end
    depth, at = 0, start
    while at < len(text):
        if text.startswith("/*", at):
            depth, at = depth + 1, at + 2
        elif text.startswith("*/", at):
            depth, at = depth - 1, at + 2
            if depth == 0:
                return at
        else:
            at += 1
    return at


def is_comment(text, at):
    return text.startswith(("//", "/*"), at)


def skip_brackets(text, start):
    """The index after the bracket that closes the one at start, and whether there's one."""
    waiting, at = [], start
    while at < len(text):
        char = text[at]
        if STRING.match(text, at):
            at, closed = skip_string(text, at)
            if not closed:
                return at, False
            continue
        if is_comment(text, at):
            at = skip_comment(text, at)
            continue
        if text.startswith("#/", at) or slash_opens_regex(text, at):
            return at, False
        if char in CLOSING:
            waiting.append(CLOSING[char])
        elif char in ")]}":
            if waiting.pop() != char:
                return at, False
            if not waiting:
                return at + 1, True
        at += 1
    return at, False


def slash_opens_regex(text, at):
    """Whether the slash may start a /regex/, whose quotes and brackets mean nothing."""
    if text[at] != "/" or text[at + 1 : at + 2].isspace():
        return False
    before = text[:at].rstrip(" \n")[-1:]
    return before in "([{,=:?!&|" or (text[at - 1].isspace() and before in ">")


def arguments(text, start, end):
    """The spans of the arguments between the brackets, and the operators outside any bracket.

    Each operator is (text, start, whether it stands between two values).
    """
    spans, operators, first, at = [], [], start, start
    while at < end:
        char = text[at]
        if STRING.match(text, at):
            at = skip_string(text, at)[0]
        elif is_comment(text, at):
            raise Unreadable("a comment inside")
        elif char in CLOSING:
            at = skip_brackets(text, at)[0]
        elif char == ",":
            spans.append((first, at))
            first = at = at + 1
        elif char in OPERATOR or text.startswith("..", at):
            stop = at
            while text[stop] in OPERATOR + "." and stop < end:
                stop += 1
            spaced = text[at - 1].isspace() or at == first
            # A ? or a ! right after a value unwraps it, and what follows is an operator or a
            # member of its own.
            if char in "?!" and not spaced and text[at : at + 2] not in ("??", "!="):
                at += 1
                continue
            infix = spaced == text[stop].isspace() and at != first
            operators.append((text[at:stop], at, infix))
            at = stop
        else:
            at += 1
    if text[first:end].strip():
        spans.append((first, end))
    return spans, operators


def trimmed(text, span):
    start, end = span
    while start < end and text[start].isspace():
        start += 1
    while end > start and text[end - 1].isspace():
        end -= 1
    return start, end


def refuse_side(side):
    """Raises for a side of the == that a plain function may read in another way."""
    if re.match(r"\(*nil\b", side):
        raise Unreadable("compares with nil")
    if side.startswith(".none"):
        raise Unreadable("compares with .none")
    if side.endswith(".self"):
        raise Unreadable("compares types")
    if side.startswith("("):
        end, _ = skip_brackets(side, 0)
        if end == len(side) and len(arguments(side, 1, end - 1)[0]) > 1:
            raise Unreadable("compares tuples")


def edits_of(text, start):
    """The changes for the #expect at start, as (from, to, new text).

    Raises Unreadable when it has to stay.
    """
    opening = start + len("#expect")
    end, closed = skip_brackets(text, opening)
    if not closed:
        raise Unreadable("can't be read to its end")
    if re.match(r"[ \t]*\{", text[end:]):
        raise Unreadable("has a closure after it")
    if re.search(r"\b(try|await|try[?!])\s*$", text[:start]):
        raise Unreadable("has a try or an await in front")
    spans, operators = arguments(text, opening + 1, end - 1)
    if not spans:
        raise Unreadable("has no condition")
    labels = [re.match(r"\s*(\w+)\s*:", text[a:b]) for a, b in spans]
    names = [label.group(1) if label else None for label in labels]
    if names[0] or any(name not in (None, "sourceLocation") for name in names):
        raise Unreadable("isn't a plain condition")
    if len(spans) > 3 or names[1:].count(None) > 1 or None in names[2:]:
        raise Unreadable("has more than a condition, a message and a place")

    condition = spans[0]
    mine = [each for each in operators if each[1] < condition[1]]
    between = [each for each in mine if each[2]]
    equals = [each for each in between if each[0] == "=="]
    if not equals:
        raise Unreadable("isn't an ==")
    others = [name for name, _, _ in between if name != "==" and name not in TIGHTER]
    if len(equals) > 1 or others:
        raise Unreadable("has more than one ==, or an operator like && or <")
    if any(name not in ("-", "!", "+", "...", "..<") for name, _, infix in mine if not infix):
        raise Unreadable("has an operator the script doesn't know")

    at = equals[0][1]
    left, right = trimmed(text, (condition[0], at)), trimmed(text, (at + 2, condition[1]))
    if left[0] == left[1] or right[0] == right[1]:
        raise Unreadable("isn't a whole ==")
    # A try or an await covers all that stands after it, so in front of the call it covers the
    # same two sides.
    effects = re.match(r"(?:(?:try|await)\s+)*", text[left[0] : left[1]]).group(0)
    if re.match(r"try[?!]", text[left[0] + len(effects) :]):
        raise Unreadable("has a try? or a try! over the whole of it")
    value = text[left[0] + len(effects) : left[1]]
    refuse_side(value)
    refuse_side(text[slice(*right)])
    if re.match(r"(consume|copy|borrow|each|any|some|unsafe)\s", value):
        raise Unreadable("starts with a word the script doesn't know")

    before, after = text[left[1] : at], text[at + 2 : right[0]]
    space = before if "\n" in before else after
    call = " ".join(effects.split() + ["expectEqual"])
    return end, [
        (start, opening, call),
        (left[0], left[0] + len(effects), ""),
        (left[1], right[0], "," + (space or " ")),
    ]


def checks_of(text):
    """Each #expect( in the code: (start, end, changes) or (start, None, why it stays)."""
    found, at = [], 0
    while at < len(text):
        if STRING.match(text, at):
            at = skip_string(text, at)[0]
        elif is_comment(text, at):
            at = skip_comment(text, at)
        elif text.startswith("#expect(", at):
            try:
                end, edits = edits_of(text, at)
                found.append((at, end, edits))
            except Unreadable as reason:
                found.append((at, None, str(reason)))
            # Only past the name, as a check can hold a closure with checks of its own.
            at += len("#expect")
        else:
            at += 1
    return found


class File:
    """A file with its text as it was and the checks that are still to change."""

    def __init__(self, path):
        self.path = path
        with open(path, encoding="utf-8", newline="") as handle:
            self.was = handle.read()
        checks = checks_of(self.was)
        self.changes = [(start, end, edits) for start, end, edits in checks if end is not None]
        self.stay = [(self.line(start), why) for start, end, why in checks if end is None]
        self.lines = []

    def line(self, at):
        return self.was.count("\n", 0, at) + 1

    def render(self):
        """The new text. Remembers which lines each changed check is on by then."""
        if not self.changes:
            self.lines = []
            return self.was
        edits = [(*edit, None) for _, _, each in self.changes for edit in each]
        edits += self.import_edit()
        text, at, moved = [], 0, []
        size = 0
        for start, end, new, _ in sorted(edits, key=lambda edit: edit[:2]):
            text += [self.was[at:start], new]
            size += start - at + len(new)
            moved.append((end, size - end))
            at = end
        text = "".join(text) + self.was[at:]
        spots = []
        for start, end, _ in self.changes:
            shift = lambda spot: next((by for to, by in reversed(moved) if to <= spot), 0)
            spots.append((start + shift(start), end + shift(end)))
        self.lines = [
            (text.count("\n", 0, start) + 1, text.count("\n", 0, end) + 1)
            for start, end in spots
        ]
        return text

    def import_edit(self):
        """The import of the test support, in its place in the first list of imports."""
        if re.search(rf"^(?:@testable )?import {SUPPORT}$", self.was, re.M):
            return []
        plain = list(re.finditer(r"^import (\S+)\n", self.was, re.M))
        after = [each for each in plain if each.group(1) > SUPPORT]
        at = after[0].start() if after else plain[-1].end() if plain else 0
        return [(at, at, f"import {SUPPORT}\n", None)]

    def put_back(self, line):
        """Drops the change on the line, and says whether there was one."""
        at = [i for i, (first, last) in enumerate(self.lines) if first <= line <= last]
        if not at:
            return False
        # The innermost one, when a check holds others.
        index = max(at, key=lambda i: self.lines[i][0])
        start, _, _ = self.changes.pop(index)
        self.lines.pop(index)
        self.stay.append((self.line(start), "doesn't compile as expectEqual"))
        return True

    def write(self, text):
        with open(self.path, encoding="utf-8", newline="") as handle:
            if handle.read() == text:
                return
        with open(self.path, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)


def tidied(path, text, lines):
    """The text with the changed lines laid out by Xcode's swift-format, in the style of the repo.

    A layout only moves white space and may add a comma at the end of a list. Should anything else
    differ, or the tool not run, the text stays as it is.
    """
    words = [word for first, last in lines for word in ("--lines", f"{first}:{last}")]
    try:
        run = subprocess.run(
            ["xcrun", "swift-format", "format", "--configuration", STYLE, *words,
             "--assume-filename", path],
            input=text.encode(), capture_output=True)
    except OSError:
        return text
    new = run.stdout.decode()
    bare = lambda each: re.sub(r"[\s,]", "", each)
    return new if run.returncode == 0 and bare(new) == bare(text) else text


def swift_files(roots):
    for root in roots:
        if os.path.isfile(root):
            yield root
            continue
        for folder, names, files in os.walk(root):
            names[:] = sorted(name for name in names if name != ".build")
            for name in sorted(files):
                if name.endswith(".swift") and name not in LEFT_ALONE:
                    yield os.path.join(folder, name)


def build_until_happy(files, command):
    """Builds, puts back what doesn't compile and builds again. Gives an error, or None."""
    paths = {os.path.realpath(each.path): each for each in files}
    for number in range(1, MOST_BUILDS + 1):
        print(f"build {number}", flush=True)
        run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if run.returncode == 0:
            return None
        output = COLOURS.sub("", run.stdout.decode("utf-8", "replace"))
        errors = sorted({(m[1], int(m[2]), m[3]) for m in ERROR.finditer(output)})
        # All the lines first, as putting one back moves the ones below it.
        touched, elsewhere = {}, []
        for path, line, message in errors:
            file = paths.get(os.path.realpath(path))
            spots = file.lines if file else []
            if any(first <= line <= last for first, last in spots):
                touched.setdefault(file, set()).add(line)
            else:
                elsewhere.append(f"{path}:{line}: {message}")
        if not touched:
            tail = "\n".join(elsewhere) or output[-3000:]
            return f"the build fails on something that isn't a changed check:\n{tail}"
        for file, lines in touched.items():
            for line in lines:
                file.put_back(line)
            file.write(file.render())
    return f"it still doesn't build after {MOST_BUILDS} goes"


def main(words):
    command = None
    if "--build" in words:
        split = words.index("--build")
        words, command = words[:split], words[split + 1 :]
    if not words or command == [] or any(not os.path.exists(word) for word in words):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    everything = [File(path) for path in swift_files(words)]
    files = [each for each in everything if each.changes]
    problem, done = None, False
    try:
        for file in files:
            file.write(file.render())
        if command and files:
            problem = build_until_happy(files, command)
        if not problem:
            for file in files:
                file.write(tidied(file.path, file.render(), file.lines))
        done = problem is None
    finally:
        if not done:
            for file in files:
                file.write(file.was)
    if problem:
        print(f"nothing changed, as {problem}", file=sys.stderr)
        return 1

    reasons = {}
    for file in everything:
        for line, why in sorted(file.stay):
            reasons.setdefault(why, []).append(f"{file.path}:{line}")
    changed = sum(len(file.changes) for file in files)
    print(f"{changed} checks in {sum(bool(f.changes) for f in files)} files use expectEqual now")
    for why, places in sorted(reasons.items(), key=lambda item: -len(item[1])):
        print(f"{len(places)} stay: {why}")
        if "compile" in why or "read" in why or "know" in why:
            print("".join(f"  {place}\n" for place in places), end="")
    if not command and changed:
        print("build the tests now, as only the compiler knows whether both sides have one type")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
