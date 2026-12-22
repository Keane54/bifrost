import Foundation

// A module loaded in Developer mode: its manifest, the folder it came from, the SHA-256 of the
// module.js that Load or Reload read, which every start checks the file against again, whether
// Use sample data is on for it, and the SHA-256 of the sample-data.json that read found, nil for
// none, which tells a Reload whether the sample data a module in sample mode uses has changed.
package struct DevModule: Codable, Sendable, Equatable {
    package var manifest: ModuleManifest
    package var folder: String
    package var sha256: String
    package var sampleData: Bool
    package var sampleSha256: String?

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case manifest, folder, sha256, sampleData, sampleSha256
    }

    // The fields of an entry of dev-modules.json that this Bifrost knows.
    static let fields = Set(CodingKeys.allCases.map(\.stringValue))

    package init(
        manifest: ModuleManifest, folder: String, sha256: String, sampleData: Bool = false,
        sampleSha256: String? = nil
    ) {
        self.manifest = manifest
        self.folder = folder
        self.sha256 = sha256
        self.sampleData = sampleData
        self.sampleSha256 = sampleSha256
    }

    // An entry saved before sample data came in has no sampleData key, so it reads as off, and one
    // saved before publication records has no sampleSha256, so its first Reload in sample mode
    // restarts it.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        manifest = try container.decode(ModuleManifest.self, forKey: .manifest)
        folder = try container.decode(String.self, forKey: .folder)
        sha256 = try container.decode(String.self, forKey: .sha256)
        sampleData = try container.decodeIfPresent(Bool.self, forKey: .sampleData) ?? false
        sampleSha256 = try container.decodeIfPresent(String.self, forKey: .sampleSha256)
    }

    // The module as the hub and Heimdall's core run it. Its manifest is read afresh at each
    // Reload, so it has no manifest hash to hold a start to.
    package var entry: ModuleEntry {
        ModuleEntry(
            manifest: manifest, folder: folder, codeSha256: sha256, manifestSha256: nil,
            origin: .dev, sampleData: sampleData)
    }
}

// One build of a dev module as a read of its folder checked it: the manifest and module.js as
// ModuleFolder checks them, and the sample data as read, which a start in sample mode parses.
// verified is true when a publication record vouched for all three, and false for a legacy
// folder, whose sample data nothing ties to its code.
package struct DevBuild: Sendable {
    package let folder: String
    package let files: ModuleFiles
    // The sample file's bytes, nil when there's none, or why it couldn't be read.
    package let sample: Result<Data?, LoadRefusal>
    package let verified: Bool

    package var sampleSha256: String? {
        guard case .success(let data?) = sample else { return nil }
        return ModuleCode.sha256(of: data)
    }

    // The module this build loads as, with the switch off.
    package var module: DevModule {
        DevModule(
            manifest: files.manifest, folder: folder, sha256: files.codeSha256,
            sampleSha256: sampleSha256)
    }

    // True when the build is the one the entry runs: the same folder, code and manifest.
    package func isBuild(of entry: ModuleEntry) -> Bool {
        folder == entry.folder && files.codeSha256 == entry.codeSha256
            && files.manifest == entry.manifest
    }

    // The sample data a start in sample mode runs on, with DevFolder.sampleData's rules.
    package func sampleData(limits: CallLimits, install: InstallLimits = .standard)
        -> Result<SampleData, LoadRefusal>
    {
        switch sample {
        case .success(let data?):
            SampleData.parse(data, limits: limits, install: install).mapError { .sampleData($0) }
        case .success(nil): .failure(.sampleData(.missing))
        case .failure(let refusal): .failure(refusal)
        }
    }
}

// One read of a dev module's folder: what it reads as, and the build when it holds a whole one,
// a complete publication or a legacy module. Every file came through the one open folder.
package struct DevSnapshot: Sendable {
    package let state: PublicationState
    package let build: DevBuild?
}

// What a start read for a run, or why it can't run. An installed module's start reads only its
// code, and a dev module's reads its folder (DevFolder.start).
package enum StartRead: Sendable {
    // The code and, in sample mode, the sample data, with the build to keep when the read was a
    // complete publication of the entry's own build, and the refusal the row keeps showing when
    // the kept build runs in place of a whole build Bifrost refused.
    case run(
        ModuleCode, sample: Result<SampleData, LoadRefusal>?, keep: DevBuild?,
        standing: LoadRefusal? = nil)
    case refused(LoadRefusal)
    // The folder holds a whole build other than the one loaded, with nothing kept to run instead,
    // so the module says its code has changed, as a Reload puts right.
    case changed
}

// Loads a module from a folder on this Mac in Developer mode. ModuleFolder does every read, so a
// dev module meets the same rules as an installed one.
package enum DevFolder {
    // Reads the folder once, through one open folder: the publication record and the marker, then
    // the manifest, module.js and sample-data.json. A record that matches all three is a complete
    // publication, and its files are checked as a Load's are, held to the inventory when there's
    // one. A folder with neither record nor marker, before its files are read and after, is a
    // legacy module, read and checked as Bifrost always has, and one that gains either meanwhile
    // is a publication part way. Anything else holds no whole build: the marker, or a record that
    // doesn't match, is a publication part way, and a record Bifrost can't use is malformed or
    // unsupported, unless the marker says a writer is replacing it. A file the record names that's
    // over Bifrost's cap, with nothing else different, can't be hashed but is no publication part
    // way either, as the writer only ever renames whole files, so it's refused for its size as a
    // Load would be.
    @concurrent package static func read(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory?,
        install: InstallLimits = .standard
    ) async -> Result<DevSnapshot, LoadRefusal> {
        look(folder, limits: limits, inventory: inventory, install: install).flatMap { look in
            switch look.build {
            case nil: .success(DevSnapshot(state: look.state, build: nil))
            case .success(let build)?: .success(DevSnapshot(state: look.state, build: build))
            case .failure(let refusal)?: .failure(refusal)
            }
        }
    }

    // What one read of the folder found: what it reads as and, for a complete or legacy folder,
    // its build or why ModuleFolder's checks refused it, which a start needs apart from a folder
    // that couldn't be opened at all.
    struct Look: Sendable {
        let state: PublicationState
        let build: Result<DevBuild, LoadRefusal>?
    }

    static func look(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory?, install: InstallLimits
    ) -> Result<Look, LoadRefusal> {
        let path = ModuleFolder.path(of: folder)
        let descriptor: Int32
        do throws(LoadRefusal) {
            descriptor = try ModuleFolder.openFolder(path)
        } catch {
            return .failure(error)
        }
        defer { close(descriptor) }
        return .success(
            look(
                in: descriptor, path: path, limits: limits, inventory: inventory,
                install: install))
    }

    // afterManifest and betweenLooks are for the tests, which pause a read there to change the
    // folder under it.
    static func look(
        in folder: Int32, path: String, limits: ModuleLimits, inventory: HostInventory?,
        install: InstallLimits, afterManifest: () -> Void = {}, betweenLooks: () -> Void = {}
    ) -> Look {
        let record = readRecord(in: folder)
        let marked = isThere(PublicationRecord.markerName, in: folder)
        let manifest = readResult(
            ModuleFolder.manifestName, in: folder, limit: ModuleFolder.manifestBytes,
            missing: .noManifest, tooLarge: .manifest(.notJSON))
        afterManifest()
        let code = readResult(
            ModuleFolder.codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
            tooLarge: .codeTooLarge)
        let sample = readSample(in: folder, install: install)
        switch record {
        case .some(.success(let record)):
            switch matches(record, manifest: manifest, code: code, sample: sample) {
            case .same:
                return check(manifest, code, sample, path, limits, inventory, verified: true)
            case .overCap(let refusal) where !marked:
                return Look(state: .complete, build: .failure(refusal))
            case .different, .overCap:
                return Look(state: .incomplete, build: nil)
            }
        case .some(.failure(let state)):
            return Look(state: marked ? .incomplete : state, build: nil)
        case nil:
            if marked || changedUnder(folder, betweenLooks: betweenLooks) {
                return Look(state: .incomplete, build: nil)
            }
            return check(manifest, code, sample, path, limits, inventory, verified: false)
        }
    }

    // True when the marker or a record has turned up since the read looked for them. A legacy
    // folder has no record to hold its files against, so a first publication that starts while
    // the files are read, or even finishes, could have given the read some of each build. The
    // writer keeps its marker in from before it changes a file until its record's in, and never
    // takes a record away. The two looks happen at two moments, so the order matters: the marker
    // first, then the record. A writer that changed a file before the marker look had marked
    // already, so either its marker is still there or it has cleaned up, which it only does once
    // its record is in, and the record look finds that. The other way round, a writer that
    // commits and cleans up between the looks leaves neither for them to find.
    private static func changedUnder(_ folder: Int32, betweenLooks: () -> Void) -> Bool {
        let marked = isThere(PublicationRecord.markerName, in: folder)
        betweenLooks()
        return marked || readRecord(in: folder) != nil
    }

    // The manifest and module.js checked as a Load checks them, in the same order as
    // ModuleFolder.read, so a legacy folder is refused for what it always was.
    private static func check(
        _ manifest: Result<Data, LoadRefusal>, _ code: Result<Data, LoadRefusal>,
        _ sample: Result<Data?, LoadRefusal>, _ path: String, _ limits: ModuleLimits,
        _ inventory: HostInventory?, verified: Bool
    ) -> Look {
        let state: PublicationState = verified ? .complete : .legacy
        do throws(LoadRefusal) {
            let files = try ModuleFolder.check(
                manifest: manifest.get(), code: code.get(), limits: limits, inventory: inventory
            ).get()
            let build = DevBuild(folder: path, files: files, sample: sample, verified: verified)
            return Look(state: state, build: .success(build))
        } catch {
            return Look(state: state, build: .failure(error))
        }
    }

    // How the files compare with the record: all the same, one that isn't (or is missing, or is
    // there when the record has no sample data), or, with nothing else different, a file the
    // record names that's over Bifrost's cap, which can't be hashed and is the build's own fault.
    private enum Match {
        case same, different
        case overCap(LoadRefusal)
    }

    private static func matches(
        _ record: PublicationRecord, manifest: Result<Data, LoadRefusal>,
        code: Result<Data, LoadRefusal>, sample: Result<Data?, LoadRefusal>
    ) -> Match {
        let each = [
            match(manifest, record.manifestSha256, cap: .manifest(.notJSON)),
            match(code, record.codeSha256, cap: .codeTooLarge),
            sampleMatch(sample, record.sampleSha256),
        ]
        if each.contains(where: { if case .different = $0 { true } else { false } }) {
            return .different
        }
        for case .overCap(let refusal) in each { return .overCap(refusal) }
        return .same
    }

    private static func match(_ read: Result<Data, LoadRefusal>, _ hash: String, cap: LoadRefusal)
        -> Match
    {
        switch read {
        case .success(let data): ModuleCode.sha256(of: data) == hash ? .same : .different
        case .failure(let refusal): refusal == cap ? .overCap(cap) : .different
        }
    }

    private static func sampleMatch(_ read: Result<Data?, LoadRefusal>, _ hash: String?) -> Match {
        switch (read, hash) {
        case (.success(nil), nil): .same
        case (.success(let data?), let hash?):
            ModuleCode.sha256(of: data) == hash ? .same : .different
        case (.failure(.sampleData(.notJSON)), _?): .overCap(.sampleData(.notJSON))
        default: .different
        }
    }

    // The record, nil when there's none, or the state of one Bifrost can't use: too big, a link
    // or anything but a plain file reads as malformed. readFile says a file is missing with the
    // refusal it's given, so one it never throws otherwise marks it, here and in readSample.
    private static func readRecord(in folder: Int32)
        -> Result<PublicationRecord, PublicationState>?
    {
        do throws(LoadRefusal) {
            let data = try ModuleFolder.readFile(
                PublicationRecord.fileName, in: folder, limit: PublicationRecord.maxBytes,
                missing: .noManifest, tooLarge: .unreadable)
            return PublicationRecord.parse(data)
        } catch {
            return error == .noManifest ? nil : .failure(.malformed)
        }
    }

    // The sample file's bytes, nil when there's none, with DevFolder.sampleData's refusals: one
    // over the cap isn't JSON, and one Bifrost won't read is missing.
    private static func readSample(in folder: Int32, install: InstallLimits)
        -> Result<Data?, LoadRefusal>
    {
        do throws(LoadRefusal) {
            return .success(
                try ModuleFolder.readFile(
                    SampleData.fileName, in: folder, limit: install.sampleDataBytes,
                    missing: .noCode, tooLarge: .sampleData(.notJSON)))
        } catch {
            switch error {
            case .noCode: return .success(nil)
            case .sampleData(.notJSON): return .failure(error)
            default: return .failure(.sampleData(.missing))
            }
        }
    }

    private static func readResult(
        _ name: String, in folder: Int32, limit: Int, missing: LoadRefusal,
        tooLarge: LoadRefusal
    ) -> Result<Data, LoadRefusal> {
        do throws(LoadRefusal) {
            return .success(
                try ModuleFolder.readFile(
                    name, in: folder, limit: limit, missing: missing, tooLarge: tooLarge))
        } catch {
            return .failure(error)
        }
    }

    // True when anything at all has the name in the folder, a link included. A folder that can't
    // say counts as having it, so the doubt reads as unfinished rather than as a legacy module.
    private static func isThere(_ name: String, in folder: Int32) -> Bool {
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        return errno != ENOENT
    }

    // Reads and checks the folder's manifest and module.js, holds the manifest to the inventory,
    // and records the code's hash, for a folder that holds a whole build. One part way through a
    // publication, or with a record Bifrost can't use, is refused with what it reads as.
    @concurrent package static func load(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory
    ) async -> Result<DevModule, LoadRefusal> {
        await read(folder, limits: limits, inventory: inventory).flatMap { snapshot in
            guard let build = snapshot.build else { return .failure(.publication(snapshot.state)) }
            return .success(build.module)
        }
    }

    // What a start of a dev module runs, from one read of its folder, so a folder that has gone
    // or can't be read says so as it always has. A whole build of the entry's own code runs as
    // read, with its manifest too in sample mode, as the record ties the sample data to the
    // manifest, and a complete one is kept for later starts when its manifest is the entry's. A
    // legacy folder runs as Bifrost always has: its code has to be the entry's, or the module says
    // its code has changed, and the sample data is the file as it is now. Any other folder, a
    // publication part way, a different build or a whole build Bifrost refuses, runs the kept
    // build when there's one for the entry, so a start never waits on a build that's still being
    // written, and after a relaunch, with nothing kept, it's refused or says the code has changed.
    // The hub has checked the entry's requires before this, so it reads with no inventory, which
    // only says why a folder's manifest that a later SDK wrote is refused, as a Load would.
    @concurrent package static func start(
        _ entry: ModuleEntry, kept: DevBuild?, limits: ModuleLimits, callLimits: CallLimits,
        inventory: HostInventory,
        install: InstallLimits = .standard
    ) async -> StartRead {
        let folder = URL(filePath: entry.folder, directoryHint: .isDirectory)
        let look: Look
        switch Self.look(folder, limits: limits, inventory: nil, install: install) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let found): look = found
        }
        let run = { (build: DevBuild, keep: DevBuild?, standing: LoadRefusal?) -> StartRead in
            let sample = build.sampleData(limits: callLimits, install: install)
            return .run(
                ModuleCode(bytes: build.files.code, sha256: entry.codeSha256),
                sample: entry.sampleData ? sample : nil, keep: keep, standing: standing)
        }
        let kept = kept.flatMap { $0.isBuild(of: entry) ? $0 : nil }
        switch look.build {
        case .success(let build)?:
            let sameCode = build.files.codeSha256 == entry.codeSha256
            if !build.verified { return sameCode ? run(build, nil, nil) : .changed }
            let sameManifest = build.files.manifest == entry.manifest
            if sameCode, sameManifest || !entry.sampleData {
                return run(build, sameManifest ? build : nil, nil)
            }
            return kept.map { run($0, nil, nil) } ?? .changed
        case .failure(let found)?:
            let refusal =
                if case .later(let files) = found {
                    ModuleFolder.loadRefusal(of: .later(files.manifest), on: inventory) ?? found
                } else {
                    found
                }
            // A legacy folder's refusal stands, as it always has, while a whole build Bifrost
            // refuses leaves the kept build to run, with the refusal still on the row.
            guard look.state == .complete, let kept else { return .refused(refusal) }
            return run(kept, nil, refusal)
        case nil:
            // A publication part way puts itself right, so it leaves nothing on the row, and a
            // record Bifrost can't use stays there while the kept build runs.
            let refusal = LoadRefusal.publication(look.state)
            return kept.map { run($0, nil, look.state == .incomplete ? nil : refusal) }
                ?? .refused(refusal)
        }
    }

    // Reads and checks the sample-data.json in a dev module's folder for a start in sample mode,
    // with the rules of the module's other files: never through a link, nothing that isn't a
    // plain file, and never more than the cap read in. A folder that's gone or can't be opened
    // says so, as the read of module.js would, and a file Bifrost won't read is missing.
    @concurrent package static func sampleData(
        in path: String, limits: CallLimits, install: InstallLimits = .standard
    ) async -> Result<SampleData, LoadRefusal> {
        let folder: Int32
        do throws(LoadRefusal) {
            folder = try ModuleFolder.openFolder(path)
        } catch {
            return .failure(error)
        }
        defer { close(folder) }
        return readSample(in: folder, install: install).flatMap { data in
            guard let data else { return .failure(.sampleData(.missing)) }
            return SampleData.parse(data, limits: limits, install: install).mapError {
                .sampleData($0)
            }
        }
    }

    // The folders of these that have gone, as a start would find them. A folder that's there but
    // can't be read doesn't count, as a start says something else about that.
    @concurrent package static func gone(_ folders: [String]) async -> Set<String> {
        var gone: Set<String> = []
        for path in folders {
            do throws(LoadRefusal) {
                close(try ModuleFolder.openFolder(path))
            } catch {
                if error == .folderGone { gone.insert(path) }
            }
        }
        return gone
    }
}
