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

    private enum CodingKeys: String, CodingKey {
        case manifest, folder, sha256, sampleData, sampleSha256
    }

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
    // complete publication of the entry's own build.
    case run(ModuleCode, sample: Result<SampleData, LoadRefusal>?, keep: DevBuild?)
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
    // one. A folder with neither record nor marker is a legacy module, read and checked as Bifrost
    // always has. Anything else holds no whole build: the marker, or a record that doesn't match,
    // is a publication part way, and a record Bifrost can't use is malformed or unsupported, unless
    // the marker says a writer is replacing it.
    @concurrent package static func read(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory?,
        install: InstallLimits = .standard
    ) async -> Result<DevSnapshot, LoadRefusal> {
        let path = ModuleFolder.path(of: folder)
        let descriptor: Int32
        do throws(LoadRefusal) {
            descriptor = try ModuleFolder.openFolder(path)
        } catch {
            return .failure(error)
        }
        defer { close(descriptor) }
        return read(
            in: descriptor, path: path, limits: limits, inventory: inventory, install: install)
    }

    static func read(
        in folder: Int32, path: String, limits: ModuleLimits, inventory: HostInventory?,
        install: InstallLimits
    ) -> Result<DevSnapshot, LoadRefusal> {
        let record = readRecord(in: folder)
        let marked = isThere(PublicationRecord.markerName, in: folder)
        let manifest = readResult(
            ModuleFolder.manifestName, in: folder, limit: ModuleFolder.manifestBytes,
            missing: .noManifest, tooLarge: .manifest(.notJSON))
        let code = readResult(
            ModuleFolder.codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
            tooLarge: .codeTooLarge)
        let sample = readSample(in: folder, install: install)
        let waiting = { (state: PublicationState) in
            Result<DevSnapshot, LoadRefusal>.success(DevSnapshot(state: state, build: nil))
        }
        switch record {
        case .some(.success(let record)):
            guard matches(record, manifest: manifest, code: code, sample: sample) else {
                return waiting(.incomplete)
            }
            return check(manifest, code, sample, path, limits, inventory, verified: true)
        case .some(.failure(let state)):
            return waiting(marked ? .incomplete : state)
        case nil:
            if marked { return waiting(.incomplete) }
            return check(manifest, code, sample, path, limits, inventory, verified: false)
        }
    }

    // The manifest and module.js checked as a Load checks them, in the same order as
    // ModuleFolder.read, so a legacy folder is refused for what it always was.
    private static func check(
        _ manifest: Result<Data, LoadRefusal>, _ code: Result<Data, LoadRefusal>,
        _ sample: Result<Data?, LoadRefusal>, _ path: String, _ limits: ModuleLimits,
        _ inventory: HostInventory?, verified: Bool
    ) -> Result<DevSnapshot, LoadRefusal> {
        let state: PublicationState = verified ? .complete : .legacy
        do throws(LoadRefusal) {
            let files = try ModuleFolder.check(
                manifest: manifest.get(), code: code.get(), limits: limits, inventory: inventory
            ).get()
            let build = DevBuild(folder: path, files: files, sample: sample, verified: verified)
            return .success(DevSnapshot(state: state, build: build))
        } catch {
            return .failure(error)
        }
    }

    // True when each file is there with the hash the record gives, and the sample file is missing
    // when the record has none.
    private static func matches(
        _ record: PublicationRecord, manifest: Result<Data, LoadRefusal>,
        code: Result<Data, LoadRefusal>, sample: Result<Data?, LoadRefusal>
    ) -> Bool {
        guard case .success(let manifest) = manifest, case .success(let code) = code,
            case .success(let sample) = sample,
            ModuleCode.sha256(of: manifest) == record.manifestSha256,
            ModuleCode.sha256(of: code) == record.codeSha256
        else { return false }
        return sample.map { ModuleCode.sha256(of: $0) } == record.sampleSha256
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
    // publication part way or a different build, runs the kept build when there's one for the
    // entry, so a start never waits on a build that's still being written, and after a relaunch,
    // with nothing kept, it's refused or says the code has changed. The hub has checked the entry's
    // requires before this, so it reads with no inventory.
    @concurrent package static func start(
        _ entry: ModuleEntry, kept: DevBuild?, limits: ModuleLimits, callLimits: CallLimits,
        install: InstallLimits = .standard
    ) async -> StartRead {
        let folder = URL(filePath: entry.folder, directoryHint: .isDirectory)
        let snapshot: DevSnapshot
        switch await read(folder, limits: limits, inventory: nil, install: install) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let read): snapshot = read
        }
        let run = { (build: DevBuild, keep: DevBuild?) -> StartRead in
            let sample = build.sampleData(limits: callLimits, install: install)
            return .run(
                ModuleCode(bytes: build.files.code, sha256: entry.codeSha256),
                sample: entry.sampleData ? sample : nil, keep: keep)
        }
        if let build = snapshot.build {
            let sameCode = build.files.codeSha256 == entry.codeSha256
            if !build.verified { return sameCode ? run(build, nil) : .changed }
            let sameManifest = build.files.manifest == entry.manifest
            if sameCode, sameManifest || !entry.sampleData {
                return run(build, sameManifest ? build : nil)
            }
        }
        if let kept, kept.isBuild(of: entry) { return run(kept, nil) }
        return snapshot.build == nil ? .refused(.publication(snapshot.state)) : .changed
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
