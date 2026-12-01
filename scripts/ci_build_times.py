"""Carry the modification times of the repo's files from one CI run to the next.

Usage: python3 -I scripts/ci_build_times.py save|restore

CI keeps the builds of check.sh in its cache (SwiftPM's in .build/pkg, Xcode's Debug build in
.build/xcode and its Release build in .build/xcode-release), but actions/checkout gives every
file the time of the checkout, and SwiftPM, the Swift driver and Xcode decide what to rebuild
mostly by modification time, so a restored build would compile everything again.

save runs at the end of a passing run, just before the cache saves. It writes
.build/ci-build-times.json with git's blob hash, mode and modification time for each tracked
file, and the number and total size of the files in the build folders.

restore runs after the cache restores. A file gets its saved time back only when git's hash for
it is the same as it was for the saved build, so a changed file keeps the newer time of the
checkout and gets rebuilt. If the build folders don't match the saved count and size, for example
after a cache miss, an entry with no times or a restore that stopped part way, it deletes them and
the run builds from scratch. Neither command ever fails the run: anything unexpected deletes the
build or the times and carries on, so the worst case is a slow build, never a stale one.

It's for CI only. On a Mac with edits it would make a changed file look older than its build.
"""

import glob
import json
import os
import shutil
import subprocess
import sys

BUILD_FOLDERS = (".build/pkg", ".build/xcode", ".build/xcode-release")
TIMES = ".build/ci-build-times.json"
# The index stores of Xcode and SwiftPM. Nothing in CI reads them and they're no input of any
# build step, so save deletes them rather than cache them.
INDEXES = (
    ".build/xcode/Index.noindex", ".build/xcode-release/Index.noindex", ".build/pkg/*/*/index",
)


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, check=True).stdout


def tree_is_clean():
    return git("status", "--porcelain", "--untracked-files=no") == b""


def tracked_files():
    """Map each tracked path to its mode and blob hash from git's index."""
    files = {}
    for record in git("ls-files", "--stage", "-z").split(b"\0"):
        if not record:
            continue
        meta, path = record.split(b"\t", 1)
        mode, blob, _stage = meta.decode().split(" ")
        # A submodule (mode 160000) is a commit, not a file in this tree.
        if mode != "160000":
            files[os.fsdecode(path)] = f"{mode} {blob}"
    return files


def folder_summary():
    """Count the files and links in the build folders and add up their sizes."""
    count = size = 0
    for folder in BUILD_FOLDERS:
        for parent, folders, files in os.walk(folder):
            links = [name for name in folders if os.path.islink(os.path.join(parent, name))]
            for name in files + links:
                count += 1
                size += os.lstat(os.path.join(parent, name)).st_size
    return {"files": count, "bytes": size}


def remove(path):
    if os.path.islink(path) or os.path.isfile(path):
        os.remove(path)
    elif os.path.isdir(path):
        shutil.rmtree(path)


def build_from_scratch(reason):
    for path in (*BUILD_FOLDERS, TIMES):
        remove(path)
    print(f"{reason}, so the run builds from scratch")


def save():
    for pattern in INDEXES:
        for path in glob.glob(pattern):
            remove(path)
    if not tree_is_clean():
        remove(TIMES)
        print("::warning::the checks changed tracked files, so the next run builds from scratch")
        return
    files = {}
    for path, key in tracked_files().items():
        files[path] = [key, os.lstat(path).st_mtime_ns]
    with open(TIMES, "w", encoding="utf-8") as out:
        json.dump({"folders": folder_summary(), "files": files}, out)
    print(f"saved the times of {len(files)} files")


def restore():
    if not os.path.exists(TIMES):
        if any(os.path.lexists(folder) for folder in BUILD_FOLDERS):
            build_from_scratch("the restored build has no times")
        else:
            print("no build to reuse, so the run builds from scratch")
        return
    if not tree_is_clean():
        build_from_scratch("the work tree has changes")
        return
    with open(TIMES, encoding="utf-8") as source:
        saved = json.load(source)
    if folder_summary() != saved["folders"]:
        build_from_scratch("the restored build isn't complete")
        return
    files = tracked_files()
    matched = 0
    for path, (key, mtime_ns) in saved["files"].items():
        if files.get(path) == key:
            atime_ns = os.lstat(path).st_atime_ns
            os.utime(path, ns=(atime_ns, mtime_ns), follow_symlinks=False)
            matched += 1
    print(f"reusing the restored build, {matched} of {len(files)} files are unchanged")


def main(args):
    if args not in (["save"], ["restore"]):
        print("usage: python3 -I scripts/ci_build_times.py save|restore", file=sys.stderr)
        return 2
    try:
        if args == ["save"]:
            save()
        else:
            restore()
    except Exception as error:  # noqa: BLE001 - a cache problem must never fail the run
        try:
            if args == ["save"]:
                remove(TIMES)
            else:
                build_from_scratch("the build cache couldn't be used")
        except OSError:
            pass
        print(f"::warning::ci_build_times.py {args[0]}: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
