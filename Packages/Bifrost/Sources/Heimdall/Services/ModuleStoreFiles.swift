import BifrostFoundation
import Foundation

// What the files of Heimdall's stores have in common (dev-modules.json, heimdall.json and each
// module's storage.json): the decode keeps the top-level fields a later app wrote, so a save
// writes them back, and tells the open what it dropped and which later version it read.
protocol ModuleStoreFile: Codable, Sendable {
    // The entries the decode dropped, for the log.
    var dropped: [String] { get }
    // The version of a file a later app wrote, a number above 1, or nil.
    var laterVersion: Double? { get }
}

// What dev-modules.json or installed.json opened as, which says whether an id it doesn't name is
// free, as Heimdall keeps what the user allowed and what a module stored by the id alone.
enum ModuleListState {
    // The list names every module it held, or there was no file.
    case whole
    // The file had something in it that isn't a list, and the next save goes over it. Any id could
    // have been in it, so a module that takes one asks afresh, and what the id stored stays.
    case lost
    // Bifrost never saves over the file, so nothing may take an id until it can be read.
    case closed

    // listed is true when the list decoded.
    init(saves: Bool, listed: Bool, file: URL) {
        var info = stat()
        let missing = lstat(file.path(percentEncoded: false), &info) != 0 && errno == ENOENT
        self = !saves ? .closed : listed || missing ? .whole : .lost
    }
}

// The open and the folder rules those files share, from docs/behaviour/stores.md. Each call
// works on the current thread, so a caller runs it off the main actor.
enum ModuleStoreFiles {
    // The version of installed.json, dev-modules.json, heimdall.json and storage.json, which is
    // never raised: an older Bifrost opens a later one empty, and saves over all but
    // installed.json. A field can be added instead, as the older one keeps it.
    static let version = 1

    // Reads the file. A missing file opens with the default and a save works, one that doesn't
    // parse is copied to <file>.unreadable before the first save over it, and one of a later
    // version is copied to <name>.v<version>.backup.json beside it. What the decode dropped goes
    // to the log on one line. The saves write the text in the form given.
    static func open<File: ModuleStoreFile>(
        _ file: URL, default fallback: File, what: String, form: JSONForm = .pretty,
        log: any StoreLog, steps: WriteSteps
    ) -> FileSaver.Opened<File> {
        let folder = file.deletingLastPathComponent()
        let name = file.deletingPathExtension().lastPathComponent
        let opened = FileSaver.openNow(
            file, default: fallback, what: what, form: form,
            backup: { stored in
                stored.laterVersion.map {
                    folder.appending(path: backupName(name, version: $0))
                        .path(percentEncoded: false)
                }
            }, steps: steps, log: log)
        if !opened.value.dropped.isEmpty {
            log.record(
                .defaulted(file: file.path(percentEncoded: false), keys: opened.value.dropped))
        }
        return opened
    }

    // Makes the file's folder private before the read. If that fails, the value still opens but
    // isn't saved, so the file never lands in a folder others can list.
    static func openPrivate<File: ModuleStoreFile>(
        _ file: URL, default fallback: File, what: String, log: any StoreLog, steps: WriteSteps
    ) -> FileSaver.Opened<File> {
        var failure: FileError?
        do throws(FileError) {
            try makePrivate(file.deletingLastPathComponent())
        } catch {
            failure = error
        }
        var opened = open(file, default: fallback, what: what, log: log, steps: steps)
        if let failure {
            log.record(.saveFailed(what: what, error: failure))
            opened.saver = nil
        }
        return opened
    }

    // Makes the folder with mode 0700, or sets an older one back to it, as the process mask can
    // take bits away at the create.
    static func makePrivate(_ folder: URL) throws(FileError) {
        let path = folder.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw FileError(error, call: .createFolder, path: path)
        }
        if chmod(path, 0o700) != 0 { throw .system(.setPermissions, path: path, code: errno) }
    }

    // True when a stored manifest still passes Load's checks, so a file edited by hand, or one
    // saved before the checks moved on, can't bring in a module Load would refuse. The one
    // exception is a side bar name, which waits for the module's next update or Reload
    // (ModuleManifest.read), and one that asks for a permission this Bifrost doesn't know passes,
    // as the start is what refuses it. The dev modules store and the installed modules store both
    // check each entry with it.
    static func passesLoad(_ manifest: ModuleManifest) -> Bool {
        guard let data = try? JSONEncoder().encode(manifest) else { return false }
        return ModuleManifest.read(data, stored: true) == .success(.manifest(manifest))
    }

    // The version is shown without ".0" when it's a whole number, as settings.json's copy is.
    private static func backupName(_ name: String, version: Double) -> String {
        let text = Int(exactly: version).map(String.init) ?? version.description
        return "\(name).v\(text).backup.json"
    }
}
