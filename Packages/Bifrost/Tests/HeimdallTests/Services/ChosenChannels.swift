import Foundation

@testable import Heimdall

// slack-read's channels in the tests' example workspace, for a test that isn't about which
// workspace they're in. SlackWorkspacesTests has the ones that are.
extension HeimdallCore {
    func setChannels(_ ids: [String], module: String) {
        setChannels(ids, in: SlackFixtures.teamID, module: module)
    }

    // The channels kept for the module, whether or not Slack's connected, where channels(of:) has
    // only the ones in force.
    func kept(_ module: String) -> [String] { record(module).channels }
}

extension ModuleRecord {
    var channels: [String] {
        get { channels(in: SlackFixtures.teamID) }
        set { choose(newValue, in: SlackFixtures.teamID) }
    }
}

extension HeimdallDesk {
    func savePick(_ channels: [String], item: DeskItem.ID) {
        answerPick(PickedChannels(channels), item: item)
    }
}

extension PickedChannels {
    init(_ channels: [String]) {
        self.init(workspace: SlackFixtures.teamID, channels: channels)
    }
}
