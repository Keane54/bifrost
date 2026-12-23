#!/usr/bin/env python3
"""Makes random histories of pull requests, to try "Since last review" on.

  histories.py <folder> <first seed> <how many>
  histories.py <folder> seeds             the ones in seeds.txt, which went wrong once

Each seed is one history, always the same one with the same commit IDs. It's a branch, or a branch
on top of another, with commits, merges, rebases, squashes and changes of target before and after a
review. No two edits ever touch the same line, and each says whose it is, so nobody can argue about
what the author changed. README.md says how the Swift tests read the folder.

It needs git and no network, and it reads no git config of yours.
"""
import json
import os
import random
import subprocess
import sys
import tempfile

GIT = os.environ.get("GIT", "/usr/bin/git")
HERE = os.path.dirname(os.path.abspath(__file__))
FILES, SLOTS = 3, 60


class Clash(Exception):
    """Two edits met while the history was made, so there's no telling whose is whose."""


class Numbers:
    """Python promises the same bits for a seed, but not that choice and shuffle use them the same
    way for good. These are written out for that reason."""

    def __init__(self, seed):
        self.source = random.Random(seed)

    def below(self, count):
        bits = count.bit_length()
        number = self.source.getrandbits(bits)
        while number >= count:
            number = self.source.getrandbits(bits)
        return number

    def between(self, low, high):
        return low + self.below(high - low + 1)

    def choice(self, items):
        return items[self.below(len(items))]

    def shuffle(self, items):
        for i in reversed(range(1, len(items))):
            j = self.below(i + 1)
            items[i], items[j] = items[j], items[i]


class Repo:
    """A bare repository in a temporary folder."""

    def __init__(self, folder):
        self.folder, self.ticks, self.lines, self.blobs = folder, 0, {}, {}
        who = {"NAME": "t", "EMAIL": "t@example.invalid"}
        self.env = {"PATH": "/usr/bin:/bin", "HOME": folder, "LC_ALL": "C"}
        self.env |= {"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
        for role in ("AUTHOR", "COMMITTER"):
            self.env |= {f"GIT_{role}_{key}": value for key, value in who.items()}
        self.git("init", "-q", "--bare", "--template=", "--object-format=sha1", ".")

    def git(self, *args, text=None, ok=(0,), env=None):
        done = subprocess.run(
            [GIT, "-c", "merge.directoryRenames=false", "-C", self.folder, *args], input=text,
            capture_output=True, text=True, env=self.env | (env or {}))
        if done.returncode not in ok:
            raise RuntimeError(f"git {args[0]}: {done.stderr[:300]}")
        return done

    def commit(self, tree, *parents):
        # A minute apart in the order they're made, so the IDs are the same on every Mac.
        self.ticks += 1
        at = f"{1767225600 + 60 * self.ticks} +0000"
        parents = [arg for parent in parents for arg in ("-p", parent)]
        dates = {"GIT_AUTHOR_DATE": at, "GIT_COMMITTER_DATE": at}
        return self.git(
            "commit-tree", *parents, "-m", str(self.ticks), tree, env=dates).stdout.strip()

    def tree(self, files):
        entries = []
        for index, lines in enumerate(files):
            text = "\n".join(lines) + "\n"
            if text not in self.blobs:
                blob = self.git("hash-object", "-w", "--stdin", text=text).stdout.strip()
                self.blobs[text] = blob
            entries.append(f"100644 blob {self.blobs[text]}\tf{index}\n")
        return self.git("mktree", text="".join(entries)).stdout.strip()

    def read(self, commit):
        if commit not in self.lines:
            self.lines[commit] = [
                self.git("cat-file", "blob", f"{commit}:f{index}").stdout.split("\n")[:-1]
                for index in range(FILES)]
        return [list(lines) for lines in self.lines[commit]]

    def edits(self, commit):
        return {line for lines in self.read(commit) for line in lines if line[0] == "!"}

    def merged(self, *args):
        """The tree of a merge that has no conflict."""
        done = self.git("merge-tree", "--write-tree", "--no-messages", *args, ok=(0, 1))
        if done.returncode:
            raise Clash
        return done.stdout.strip()

    def bases(self, one, other):
        return self.git("merge-base", "--all", one, other).stdout.split()

    def has(self, commit, descendant):
        args = ("merge-base", "--is-ancestor", commit, descendant)
        return self.git(*args, ok=(0, 1)).returncode == 0


class History:
    """One pull request (child), on a stack when its target is another one (parent)."""

    def __init__(self, repo, seed):
        self.repo, self.numbers, self.count = repo, Numbers(seed), 0
        self.stacked, self.target, self.landed = (seed - 1) % 4 != 0, "main", False
        repo.ticks = 0
        # Three lines for each place, and an edit takes the middle one.
        self.free = [(file, slot) for file in range(FILES) for slot in range(SLOTS)]
        self.numbers.shuffle(self.free)
        root = repo.commit(repo.tree(
            [[f"{f}.{s} {part}" for s in range(SLOTS) for part in "abc"] for f in range(FILES)]))
        self.tips = {"main": root, "parent": root, "child": root}
        # The commits that a rebase replays.
        self.own = {"parent": [], "child": []}
        self.make()

    def make(self):
        numbers = self.numbers
        for _ in range(numbers.between(0, 2)):
            self.edit("main")
        if self.stacked:
            self.target = "parent"
            self.merge("parent", "main")
            for _ in range(numbers.between(1, 2)):
                self.edit("parent")
        self.tips["child"] = self.tips[self.target]
        self.edit("child")
        self.log = [self.step() for _ in range(numbers.between(0, 3))]
        self.reviewed, self.reviewed_target = self.tips["child"], self.target
        self.target_then = self.tips[self.target]
        self.bases_then = self.repo.bases(self.reviewed, self.target_then)
        self.log += ["review"] + [self.step() for _ in range(numbers.between(1, 6))]
        self.head, self.tip, self.before = self.tips["child"], self.tips[self.target], None
        if numbers.source.random() < 0.25 and not self.repo.has(self.head, self.tip):
            self.land()

    def land(self):
        """The pull request goes in, and before is the target from just before that."""
        tree = self.repo.merged(self.tip, self.head)
        how = self.numbers.choice(["merged", "squashed"])
        self.before = self.tip
        parents = [self.head] if how == "merged" else []
        self.tip = self.repo.commit(tree, self.before, *parents)
        self.log.append(how)

    def edit(self, who):
        file, slot = self.free.pop()
        self.count += 1
        files = self.repo.read(self.tips[who])
        files[file][slot * 3 + 1] = f"!{who} {self.count} {file}.{slot}"
        self.tips[who] = self.repo.commit(self.repo.tree(files), self.tips[who])
        if who != "main":
            self.own[who].append(self.tips[who])

    def merge(self, who, other):
        if self.repo.has(self.tips[other], self.tips[who]):
            return
        tree = self.repo.merged(self.tips[who], self.tips[other])
        self.tips[who] = self.repo.commit(tree, self.tips[who], self.tips[other])

    def rebase(self, who, onto, drop=False):
        at, kept = self.tips[onto], []
        for commit in self.own[who][1:] if drop and self.own[who] else self.own[who]:
            parent = self.repo.git("rev-parse", commit + "^").stdout.strip()
            at = self.repo.commit(self.repo.merged("--merge-base=" + parent, at, commit), at)
            kept.append(at)
        self.own[who], self.tips[who] = kept, at

    def step(self):
        kinds = ["main", "child", "child", "child takes main"]
        if not self.stacked:
            kinds += ["child rebased", "child drops one", "main"]
        elif self.landed:
            kinds += ["child rebased", "child drops one"]
        else:
            kinds += [
                "parent", "parent takes main", "child takes parent", "parent rebased",
                "child rebased", "parent squashed", "parent merged", "target changed"]
        kind = self.numbers.choice(kinds)
        if kind in self.tips:
            self.edit(kind)
        elif " takes " in kind:
            self.merge(*kind.split(" takes "))
        elif kind == "parent rebased":
            self.rebase("parent", "main")
        elif kind.startswith("child"):
            self.rebase("child", self.target, drop=kind == "child drops one")
        elif kind == "target changed":
            self.target = "main"
        else:
            if kind == "parent squashed":
                tree = self.repo.merged(self.tips["main"], self.tips["parent"])
                self.tips["main"] = self.repo.commit(tree, self.tips["main"])
            else:
                self.merge("main", "parent")
            self.landed, self.target = True, "main"
        return kind

    def answer(self, name):
        """What has to be true of the answer, by whose each edit is."""
        reviewed, head = self.repo.edits(self.reviewed), self.repo.edits(self.head)
        bases = self.repo.bases(self.head, self.before or self.tip)

        def files(edits, authors):
            mine = {edit for edit in edits if edit.startswith("!child") == authors}
            return sorted({"f" + edit.split(" ")[2].split(".")[0] for edit in mine})

        # Somebody else's work that the diff has now and hadn't at the review.
        others = (head - self.repo.edits(bases[0])) - (
            reviewed - self.repo.edits(self.bases_then[0]))
        one = len(bases) == 1 and len(self.bases_then) == 1
        commits = {
            "reviewed": self.reviewed, "head": self.head, "target": self.tip,
            **{f"merge-base-then-{i + 1}": base for i, base in enumerate(self.bases_then)}}
        if self.before:
            commits["main-before"] = self.before
        return {
            "name": name, "what": ", ".join(self.log),
            "seen": {
                "commit": "reviewed", "base": self.reviewed_target,
                "mergeBases": [name for name in commits if name.startswith("merge-base")]},
            "now": {
                "head": "head", "base": self.target, "tip": "target",
                "merged": "main-before" if self.before else None},
            "authorChanged": files(reviewed ^ head, True),
            "othersNew": files(others, False) if one else [],
            "commits": commits}


def seeds():
    with open(os.path.join(HERE, "seeds.txt"), encoding="utf-8") as lines:
        return [int(n) for line in lines if line[0] != "#" for n in line.split()]


def write(folder, numbers):
    made = 0
    for seed in numbers:
        with tempfile.TemporaryDirectory() as place:
            repo = Repo(place)
            try:
                history = History(repo, seed)
            except Clash:
                continue
            name = f"random-{seed}"
            answer = history.answer(name)
            for ref, commit in answer["commits"].items():
                repo.git("update-ref", f"refs/fixture/{ref}", commit)
            text = repo.git(
                "fast-export", "--use-done-feature", "--show-original-ids",
                *[f"refs/fixture/{ref}" for ref in answer["commits"]]).stdout
            with open(os.path.join(folder, name + ".fi"), "w", encoding="utf-8") as file:
                file.write(text)
            with open(os.path.join(folder, name + ".json"), "w", encoding="utf-8") as file:
                json.dump(answer, file, indent=2)
            made += 1
    print(f"{made} histories in {folder}")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[2] == "seeds":
        chosen = seeds()
    elif len(sys.argv) == 4:
        chosen = range(int(sys.argv[2]), int(sys.argv[2]) + int(sys.argv[3]))
    else:
        sys.exit(__doc__)
    os.makedirs(sys.argv[1], exist_ok=True)
    write(sys.argv[1], chosen)
