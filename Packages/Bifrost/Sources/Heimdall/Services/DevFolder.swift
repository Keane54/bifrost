import Foundation

// A module loaded in Developer mode: its manifest, the folder it came from, the SHA-256 of the
// module.js that Load or Reload read, which every start checks the file against again, and
// whether Use sample data is on for it.
package struct DevModule: Codable, Sendable, Equatable {
    package var manifest: ModuleManifest
    package var folder: String
    package var sha256: String
    package var sampleData: Bool

    private enum CodingKeys: String, CodingKey {
        case manifest, folder, sha256, sampleData
    }

    package init(
        manifest: ModuleManifest, folder: String, sha256: String, sampleData: Bool = false
    ) {
        self.manifest = manifest
        self.folder = folder
        self.sha256 = sha256
        self.sampleData = sampleData
    }

    // An entry saved before sample data came in has no sampleData key, so it reads as off.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        manifest = try container.decode(ModuleManifest.self, forKey: .manifest)
        folder = try container.decode(String.self, forKey: .folder)
        sha256 = try container.decode(String.self, forKey: .sha256)
        sampleData = try container.decodeIfPresent(Bool.self, forKey: .sampleData) ?? false
    }

    // The module as the hub and Heimdall's core run it. Its manifest is read afresh at each
    // Reload, so it has no manifest hash to hold a start to.
    package var entry: ModuleEntry {
        ModuleEntry(
            manifest: manifest, folder: folder, codeSha256: sha256, manifestSha256: nil,
            origin: .dev, sampleData: sampleData)
    }
}

// Loads a module from a folder on this Mac in Developer mode. ModuleFolder does every read, so a
// dev module meets the same rules as an installed one.
package enum DevFolder {
    // Reads and checks the folder's manifest and module.js, holds the manifest to the inventory,
    // and records the code's hash.
    @concurrent package static func load(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory
    ) async -> Result<DevModule, LoadRefusal> {
        let path = ModuleFolder.path(of: folder)
        return await ModuleFolder.read(folder, limits: limits, inventory: inventory).map {
            DevModule(manifest: $0.manifest, folder: path, sha256: $0.codeSha256)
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
        let data: Data
        do throws(LoadRefusal) {
            data = try ModuleFolder.readFile(
                SampleData.fileName, in: folder, limit: install.sampleDataBytes,
                missing: .sampleData(.missing), tooLarge: .sampleData(.notJSON))
        } catch {
            return .failure(error == .sampleData(.notJSON) ? error : .sampleData(.missing))
        }
        return SampleData.parse(data, limits: limits, install: install).mapError {
            .sampleData($0)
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
