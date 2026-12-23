import BifrostModuleHostCore
import Foundation

// What a dev module's folder reads as under the publication contract the SDK's writer keeps
// (modules/framework/src/build/publish.ts). The writer puts bifrost-publication.json in last, so a
// folder whose files match it is one build, and it writes .bifrost-publishing before it touches
// anything else, so a folder it's still writing never reads as a module an older SDK built.
package enum PublicationState: Error, Sendable, Equatable {
    // The record matches every file: one build, whole.
    case complete
    // No record and no marker: a module an older SDK built, or one made by hand, read as Bifrost
    // always has.
    case legacy
    // The marker is there, or the record doesn't match the files: a publication part way, which
    // the record's rename at its end puts right.
    case incomplete
    // A record that's truncated, isn't JSON, or hasn't the record's fields.
    case malformed
    // A record of a format this Bifrost doesn't read, from a newer SDK. It never falls back to
    // the legacy reading, which would drop the guarantee without saying so.
    case unsupported(Int)

    // The state as one fixed word, for the log.
    package var word: String {
        switch self {
        case .complete: "complete"
        case .legacy: "legacy"
        case .incomplete: "incomplete"
        case .malformed: "malformed"
        case .unsupported: "unsupported"
        }
    }
}

// bifrost-publication.json: the SHA-256 of each file of one build, nil for a sample file the build
// hasn't got. Format 1 is {"format":1,"files":{"module.js":"<sha256>",
// "bifrost-module.json":"<sha256>","sample-data.json":"<sha256>" or null}}. A later SDK may add
// a key to either object within format 1, which this ignores, and it only raises the format when
// an older Bifrost mustn't trust the files.
package struct PublicationRecord: Sendable, Equatable {
    package static let fileName = "bifrost-publication.json"
    // The writer's in-progress marker.
    package static let markerName = ".bifrost-publishing"
    package static let format = 1
    // A record is a few hundred bytes today. These leave a later SDK room to add to it, and stop a
    // huge or a deep file being read in.
    package static let maxBytes = 16_384
    package static let nesting = 8

    package let codeSha256: String
    package let manifestSha256: String
    package let sampleSha256: String?

    package init(codeSha256: String, manifestSha256: String, sampleSha256: String?) {
        self.codeSha256 = codeSha256
        self.manifestSha256 = manifestSha256
        self.sampleSha256 = sampleSha256
    }

    // Reads a record, or says why it can't be used: unsupported for a whole-number format other
    // than 1, whatever else the file holds, and malformed for one without a hash for each of the
    // two files, and for the sample data or null.
    package static func parse(_ data: Data) -> Result<PublicationRecord, PublicationState> {
        guard data.count <= maxBytes, JSONNesting.isWithin(data, depth: nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value, case .number(let number)? = fields["format"],
            let format = Int(exactly: number)
        else { return .failure(.malformed) }
        guard format == Self.format else { return .failure(.unsupported(format)) }
        guard case .object(let files)? = fields["files"],
            let code = hash(files[ModuleFolder.codeName]),
            let manifest = hash(files[ModuleFolder.manifestName])
        else { return .failure(.malformed) }
        let sample: String?
        switch files[SampleData.fileName] {
        case .null?: sample = nil
        case let given?:
            guard let hash = hash(given) else { return .failure(.malformed) }
            sample = hash
        case nil: return .failure(.malformed)
        }
        return .success(
            PublicationRecord(codeSha256: code, manifestSha256: manifest, sampleSha256: sample))
    }

    // A SHA-256 as the writer gives it: 64 lower-case hex digits.
    private static func hash(_ value: WireValue?) -> String? {
        guard case .string(let text)? = value, text.utf8.count == 64,
            text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return text
    }
}
