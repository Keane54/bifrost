// The lines of the Event log about a copy of a PR that moved away or stayed
// (docs/behaviour/reviews.md, "Moving a copy away"). A copy in the Trash has no row, so its line is
// the only word of it: it gives the exact name and the files that git status doesn't show.
import Foundation

package enum CopyTexts {
    // "the Trash as owner-repo-7-20261222-163214-394, where git still works in it"
    static func trash(_ name: String) -> String {
        "the Trash as \(name), where git still works in it"
    }

    // One more sentence for the files in the copy that git ignores, or nothing.
    static func ignored(_ paths: [String]) -> String {
        paths.isEmpty ? "" : " It has files that git ignores: \(names(paths))."
    }

    // Why a copy stays: "with 2 changes that aren't on GitHub: a.swift, b.swift".
    static func work(_ work: CopyWork) -> String {
        switch work {
        case .files(let files):
            let one = files.count == 1
            return "with \(one ? "1 change that isn't" : "\(files.count) changes that aren't") on "
                + "GitHub: \(names(files))"
        case .commit: return "because it has a commit that isn't on GitHub"
        case .ownRequest: return "because a change you asked for hasn't gone to GitHub yet"
        case .unreadable: return "because git can't read it"
        }
    }

    // Why a copy that looked clean stays.
    static let taken = "because something else took its place"
    static func refused(_ reason: String) -> String {
        "because it couldn't move it to the Trash (\(reason))"
    }

    // One more sentence for the files that aren't Bifrost's in the input folder.
    static func input(_ folder: String) -> String {
        " There are other files in \(place(folder))."
    }

    // The first three names.
    private static func names(_ paths: [String]) -> String {
        paths.prefix(3).joined(separator: ", ") + (paths.count > 3 ? ", and more" : "")
    }

    // The path with ~ for the home of the user.
    static func place(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    // A round needed a new copy while the old one was still in its place.
    static func replaced(_ pr: PRKey, trash name: String, ignored paths: [String]) -> String {
        "Reviews: Bifrost needed a new copy of \(pr.text), so it moved the old one to "
            + "\(trash(name)).\(ignored(paths))"
    }

    static func replaced(_ pr: PRKey, kept path: String, _ work: CopyWork?) -> String {
        let why = work.map { ", \(self.work($0))" } ?? ""
        return "Reviews: Bifrost needed a new copy of \(pr.text). The old one is in "
            + "\(place(path))\(why)."
    }

    // A folder in the place of the copy that Bifrost didn't make, or whose record is broken.
    static func foreign(_ pr: PRKey, _ path: String) -> String {
        "Reviews: the folder of Bifrost's copy of \(pr.text) wasn't a copy it knows, so it's now "
            + "in \(place(path))."
    }

    // Bifrost stopped in the middle of a move, and this is where the copy is.
    static func finished(_ pr: PRKey, _ found: CopyMove.Finished) -> String {
        switch found {
        case .aside(let path):
            "Reviews: Bifrost stopped while it moved its copy of \(pr.text), which is now in "
                + "\(place(path))."
        case .trashed(let name):
            "Reviews: Bifrost stopped while it moved its copy of \(pr.text) to the Trash. Look for "
                + "\(name) there."
        }
    }
}
