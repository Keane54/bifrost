"""Carry the modification times of the repo's files from one CI run to the next.

Usage: python3 -I scripts/ci_build_times.py save tests|apps
       python3 -I scripts/ci_build_times.py restore

CI keeps the builds of check.sh in two caches: the tests' (SwiftPM's in .build/pkg), saved as soon
as they're built so a run that's cancelled keeps them, and the apps' (Xcode's Debug build in
.build/xcode and its Release build in .build/xcode-release), saved at the end. But actions/checkout
gives every file the time of the checkout, and SwiftPM, the Swift driver and Xcode decide what to
rebuild mostly by modification time, so a restored build would compile everything again.

save runs just before the cache of a build saves. It writes .build/ci-build-times-<build>.json with
the time, git's blob hash, mode and modification time for each tracked file, and the number and
total size of the files in the build's folders.

restore runs once after both caches restore, and the two can come from different runs. A file gets
a saved time back only when git's hash for it is the same as it was for that build, so a changed
file keeps the newer time of the checkout and gets rebuilt. The other build has to agree on the
time, or be older than it, so it sees a file newer than itself and rebuilds that one. Without that,
a file that went back to what it was could look older than a build that never saw it. If a build's
folders don't match the saved count and size, for example after a cache miss, an entry with no
times or a restore that stopped part way, it deletes that build and the run makes it from scratch.
It also deletes the saved build plans, which only work on the machine that made them.
Neither command ever fails the run: anything unexpected deletes the build or the times and carries
on, so the worst case is a slow build, never a stale one.

It's for CI only. On a Mac with edits it would make a changed file look older than its build.
"""

import glob
import json
import os
import shutil
import subprocess
import sys
import time

BUILDS = {"tests": (".build/pkg",), "apps": (".build/xcode", ".build/xcode-release")}
# The index stores of Xcode and SwiftPM. Nothing in CI reads them and they're no input of any
# build step, so save deletes them rather than cache them.
INDEXES = {
    "tests": (".build/pkg/*/*/index",),
    "apps": (".build/xcode/Index.noindex", ".build/xcode-release/Index.noindex"),
}
# SwiftPM's saved build plans. They hold the full path of the Metal compiler, which macOS mounts in
# a folder with a random name on each machine, and SwiftPM uses a saved plan again as long as no
# file was added or removed. Without them it makes a new plan and still only builds what changed.
PLANS = ".build/pkg/out/Intermediates.noindex/XCBuildData/*.xcbuilddata"


def times_file(build):
    return f".build/ci-build-times-{build}.json"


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


def folder_summary(build):
    """Count the files and links in a build's folders and add up their sizes."""
    count = size = 0
    for folder in BUILDS[build]:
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


def build_from_scratch(build, reason):
    for path in (*BUILDS[build], times_file(build)):
        remove(path)
    print(f"{reason}, so the {build} build from scratch")


def save(build):
    for pattern in INDEXES[build]:
        for path in glob.glob(pattern):
            remove(path)
    if not tree_is_clean():
        remove(times_file(build))
        print(f"::warning::the checks changed tracked files, so the next run builds the {build}"
              " from scratch")
        return
    files = {}
    for path, key in tracked_files().items():
        files[path] = [key, os.lstat(path).st_mtime_ns]
    record = {"saved": time.time_ns(), "folders": folder_summary(build), "files": files}
    with open(times_file(build), "w", encoding="utf-8") as out:
        json.dump(record, out)
    print(f"saved the times of {len(files)} files for the {build}")


def restored_build(build):
    """Return what save wrote for a build, or None once a build it can't vouch for is gone."""
    if not os.path.exists(times_file(build)):
        if any(os.path.lexists(folder) for folder in BUILDS[build]):
            build_from_scratch(build, "the restored build has no times")
        else:
            print(f"no build to reuse, so the {build} build from scratch")
        return None
    with open(times_file(build), encoding="utf-8") as source:
        saved = json.load(source)
    if folder_summary(build) != saved["folders"]:
        build_from_scratch(build, "the restored build isn't complete")
        return None
    return saved


def time_for(path, key, builds):
    """Return the time a file gets back, or None to leave it the time of the checkout."""
    known = [build["files"].get(path) for build in builds]
    times = [entry[1] for entry in known if entry and entry[0] == key]
    if not times:
        return None
    newest = max(times)
    for build, entry in zip(builds, known):
        if entry != [key, newest] and newest <= build["saved"]:
            return None
    return newest


def restore():
    if not tree_is_clean():
        for build in BUILDS:
            build_from_scratch(build, "the work tree has changes")
        return
    builds = {}
    for build in BUILDS:
        saved = restored_build(build)
        if saved:
            builds[build] = saved
    for path in glob.glob(PLANS):
        remove(path)
    files = tracked_files()
    given = {}
    for path, key in files.items():
        mtime_ns = time_for(path, key, list(builds.values()))
        if mtime_ns is not None:
            given[path] = [key, mtime_ns]
            atime_ns = os.lstat(path).st_atime_ns
            os.utime(path, ns=(atime_ns, mtime_ns), follow_symlinks=False)
    for build, saved in builds.items():
        same = sum(saved["files"].get(path) == entry for path, entry in given.items())
        print(f"reusing the restored {build}, {same} of {len(files)} files are unchanged")


def main(args):
    commands = {("save", build): (save, (build,)) for build in BUILDS}
    commands["restore",] = (restore, ())
    if tuple(args) not in commands:
        print("usage: python3 -I scripts/ci_build_times.py save tests|apps, or restore",
              file=sys.stderr)
        return 2
    command, given = commands[tuple(args)]
    try:
        command(*given)
    except Exception as error:  # noqa: BLE001 - a cache problem must never fail the run
        try:
            for build in given or BUILDS:
                if command is save:
                    remove(times_file(build))
                else:
                    build_from_scratch(build, "the build cache couldn't be used")
        except OSError:
            pass
        print(f"::warning::ci_build_times.py {' '.join(args)}: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
