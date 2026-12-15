import BifrostFoundation
import Foundation

// slack.json in the support folder: the workspace Bifrost is connected to and the user's own
// Slack app's client ID, and never a token, which only the keychain holds. Only a build with the
// module host has one. It's written whole each time with mode 0600 (JSONFile), and read and
// written off the main actor. A file that's missing, doesn't parse or has a connection that isn't
// Slack's reads as no connection, so Bifrost never reads the keychain for it.
struct SlackConnectionFile: Codable, Equatable, Sendable {
    var connection: SlackConnection?
    var ownClientID: String?
    var version = 1

    init(connection: SlackConnection? = nil, ownClientID: String? = nil) {
        self.connection = connection
        self.ownClientID = ownClientID
    }

    private enum CodingKeys: String, CodingKey {
        case connection, ownClientID, version
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connection = (try? container.decodeIfPresent(SlackConnection.self, forKey: .connection))
            ?? nil
        // A client ID Bifrost wouldn't take from the field, or Bifrost's own, reads as none.
        let own = (try? container.decodeIfPresent(String.self, forKey: .ownClientID)) ?? nil
        ownClientID = own.flatMap(SlackApp.own).flatMap { $0.isOwn ? $0.clientID : nil }
    }

    // Every key is written, an empty one as null.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(connection, forKey: .connection)
        try container.encode(ownClientID, forKey: .ownClientID)
        try container.encode(version, forKey: .version)
    }

    static func url(in support: URL) -> URL { support.appending(path: "slack.json") }

    @concurrent static func read(from support: URL) async -> SlackConnectionFile {
        guard let data = try? JSONFile.read(url(in: support)),
            let file = try? JSONDecoder().decode(SlackConnectionFile.self, from: data)
        else { return SlackConnectionFile() }
        return file
    }

    // False when the write failed, which leaves the old file as it was.
    @concurrent static func write(_ file: SlackConnectionFile, to support: URL) async -> Bool {
        do {
            try JSONFile.write(JSONFile.encode(file), to: url(in: support))
            return true
        } catch {
            return false
        }
    }
}
