import BifrostFoundation

extension ModulePermission {
    // Where the permission's settings are in a module's record, or nil when being on or off is all
    // there is to it. This is the one place that says so: reading and writing them, dropping them
    // with the permission, taking them back and seeing that a module may do less than before all go
    // through it, so a new permission doesn't compile until somebody has answered here.
    var setting: (any SettingPlace)? {
        switch self {
        case .jobs: PlaceOf(\.jobs)
        case .slackRead: PlaceOf(\.slack)
        case .openLinks: PlaceOf(\.links)
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto, .discuss: nil
        }
    }
}

// What Heimdall keeps for one module in heimdall.json: what the user allowed, the settings of each
// permission, and how many jobs it started on jobDay, a yyyy-MM-dd date, which is a count and not
// something the user allowed.
package struct ModuleRecord: Codable, Sendable, Equatable {
    // The most channels a module can read in a workspace.
    package static let mostChannels = 20

    package var grants: ModuleGrants
    var settings: PermissionSettings
    package var jobDay: String?
    package var jobsToday: Int
    // The fields only a later Bifrost knows, which each save writes back.
    private(set) var unknown: UnknownFields

    package init(
        grants: ModuleGrants = ModuleGrants(), suggests: JobSuggestion? = nil,
        model: ModelChoice? = nil, dailyCap: Int? = nil, jobDay: String? = nil, jobsToday: Int = 0,
        channels: [String: [String]] = [:], hosts: [String]? = nil
    ) {
        self.grants = grants
        settings = PermissionSettings()
        self.jobDay = jobDay
        self.jobsToday = jobsToday
        unknown = UnknownFields()
        self.suggests = suggests
        self.model = model
        self.dailyCap = dailyCap
        for (workspace, ids) in channels { choose(ids, in: workspace) }
        self.hosts = hosts
    }

    // llm-jobs' settings (JobSettings).
    package var suggests: JobSuggestion? {
        get { settings.jobs.suggests }
        set { settings.jobs.suggests = newValue }
    }

    package var model: ModelChoice? {
        get { settings.jobs.model }
        set { settings.jobs.model = newValue }
    }

    package var dailyCap: Int? {
        get { settings.jobs.dailyCap }
        set { settings.jobs.dailyCap = newValue }
    }

    // slack-read's channels in one workspace (ChannelSettings), by its team's id, and none when
    // there's no workspace to go by. There's no way to ask for them without saying which.
    package func channels(in workspace: String?) -> [String] {
        workspace.flatMap { settings.slack.workspaces[$0] } ?? []
    }

    package mutating func choose(_ channels: [String], in workspace: String) {
        settings.slack.choose(channels, in: workspace)
    }

    // The channels kept in any workspace, which says nothing about what may be read now.
    package var keepsChannels: Bool { !settings.slack.workspaces.isEmpty }

    func keeps(_ channel: String) -> Bool {
        settings.slack.workspaces.values.contains { $0.contains(channel) }
    }

    // open-links' hosts (HostSettings).
    package var hosts: [String]? {
        get { settings.links.hosts }
        set { settings.links.hosts = newValue }
    }

    // The jobs it started on that day, so the count starts again from nothing on a new day.
    package func usedToday(_ day: String) -> Int {
        jobDay.map { JobsInAll.isSame($0, as: day) } == true ? jobsToday : 0
    }

    // Counts one more, the first of a new day starting the count again.
    mutating func countJob(on day: String) {
        let used = usedToday(day)
        if used == 0 { jobDay = day }
        jobsToday = used + 1
    }

    // What the manifest asks for that the user hasn't answered yet, in the order the approval
    // lists them: the permissions they haven't allowed or removed, llm-jobs again while they
    // allow it and the manifest now suggests a higher daily cap or another model than the ones
    // they allowed, as the same grant would then spend more, and open-links again while they
    // allow it and the manifest names a host they haven't allowed, as the same grant would then
    // open more without asking.
    package func unapproved(in manifest: ModuleManifest, standardCap: Int) -> [ModulePermission] {
        var asks = grants.unapproved(in: manifest)
        let asked = JobTerms(manifest.suggests, standardCap: standardCap)
        if grants.has(.jobs, in: manifest),
            asked.raises(JobTerms(suggests, standardCap: standardCap))
        {
            asks.append(.jobs)
        }
        let allowed = Set(hosts ?? [])
        if grants.has(.openLinks, in: manifest),
            (manifest.linkHosts ?? []).contains(where: { !allowed.contains($0) })
        {
            asks.append(.openLinks)
        }
        return asks.sorted()
    }

    // The hosts whose links open straight away, or nil while open-links isn't granted: the ones
    // the manifest names now that the user has allowed, in the manifest's order. A host the
    // manifest dropped since doesn't count, and nor does one it added that's waiting for an
    // Allow.
    package func allowedHosts(in manifest: ModuleManifest) -> [String]? {
        guard grants.has(.openLinks, in: manifest) else { return nil }
        let allowed = Set(hosts ?? [])
        return (manifest.linkHosts ?? []).filter(allowed.contains)
    }

    // The part of the record that says what the module may do.
    struct Reach: Equatable {
        let allowed: Set<ModulePermission>
        let unknown: Set<String>
        let settings: [ModulePermission: SettingReach]

        // The permissions this has less of than the other did, and whether there's less of
        // anything at all, as an id only a later Bifrost knows can go too.
        func lost(since other: Reach) -> (permissions: Set<ModulePermission>, any: Bool) {
            var permissions = other.allowed.subtracting(allowed)
            for (permission, was) in other.settings
            where (settings[permission] ?? SettingReach()).isLess(than: was) {
                permissions.insert(permission)
            }
            return (permissions, !permissions.isEmpty || !other.unknown.isSubset(of: unknown))
        }
    }

    var reach: Reach {
        Reach(
            allowed: grants.allowed, unknown: grants.unknownAllowed,
            settings: settings.reach(on: grants.allowed))
    }

    // Takes back what was allowed when nothing vouches for the record, so the module asks again,
    // and the settings with it, as the Allow that follows can only give what its ask shows.
    mutating func withdraw() {
        grants.withdraw()
        settings.withdraw()
    }

    // True while there's something in the record that withdraw would take back, so it needs a stamp
    // to vouch for it. A module with everything turned off still does when it keeps channels, hosts
    // or job terms, as turning the permission back on gives those again.
    var needsStamp: Bool {
        var bare = self
        bare.withdraw()
        return bare != self
    }

    // Drops the settings of every permission the user no longer has an answer about, which an
    // Allow leaves behind when its manifest doesn't ask for one any more.
    mutating func dropUnansweredSettings() {
        settings.keep(only: grants.answered)
    }

    // What an Allow leaves of the settings of the permissions it gives afresh, or turns back on, as
    // it only gives what its ask showed. For llm-jobs that's the terms: a cap picked in Settings
    // that's above theirs goes, one at or below it stays, and so does the model only when it's
    // theirs.
    mutating func allowAfresh(_ permissions: Set<ModulePermission>, on terms: JobTerms) {
        settings.allowAfresh(permissions)
        guard permissions.contains(.jobs) else { return }
        if let dailyCap, dailyCap > terms.cap { self.dailyCap = nil }
        if model != terms.model { model = nil }
    }

    // The channels the user chose, as Heimdall keeps them: channel ids only, so never a direct or
    // a group message, each once, and the first 20 in the order given.
    package static func chosen(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        let valid = ids.filter { SlackEligibility.mayRead($0) && seen.insert($0).inserted }
        return Array(valid.prefix(mostChannels))
    }

    // The hosts a record can hold: the patterns a manifest could name, each once, 10 at most.
    static func kept(_ hosts: [String]) -> [String] {
        var seen: Set<String> = []
        let valid = hosts.filter { LinkHost.parse($0) != nil && seen.insert($0).inserted }
        return Array(valid.prefix(LinkHost.most))
    }
}

extension ModuleRecord {
    // The last five are where Bifrost Dev builds wrote the settings before they had a key of their
    // own. They're read (PermissionSettings) and never written, so they're known here only to keep
    // them out of the unknown fields.
    private enum CodingKeys: String, CodingKey {
        case grants, settings, jobDay, jobsToday
        case suggests, model, dailyCap, channels, hosts
    }

    // Only grants that can't be read throw, so no other field can cost the user their answers. A
    // missing key gets its default, and a value this version can't use takes the strict end and
    // never the generous one: a count or its day that can't be read is a cap that's reached today,
    // and each permission's settings say what theirs is. What Heimdall itself would never keep is
    // dropped, so a hand-edited file can't widen what a module reaches.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // One with no JSON form can't be kept, and isn't worth the module's grants.
        unknown =
            (try? UnknownFields(from: decoder, known: CodingKeys.self)) ?? UnknownFields()
        grants = try container.decodeIfPresent(ModuleGrants.self, forKey: .grants) ?? ModuleGrants()
        settings = PermissionSettings(
            in: container, .settings, loose: decoder, answered: grants.answered)
        if let counted = Self.count(in: container) {
            (jobDay, jobsToday) = counted
        } else {
            (jobDay, jobsToday) = (JobsService.today(), JobsInAll.most)
        }
    }

    // Every key goes out, with null for a choice the user hasn't made, and the unknown ones after.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(grants, forKey: .grants)
        var entries = container.nestedContainer(keyedBy: DynamicKey.self, forKey: .settings)
        try settings.encode(to: &entries, answered: grants.answered)
        try container.encode(jobDay, forKey: .jobDay)
        try container.encode(jobsToday, forKey: .jobsToday)
        try unknown.encode(to: encoder)
    }

    // True when the record holds a count or a day for it that can't be read.
    static func hasUnreadableCount(_ decoder: any Decoder) -> Bool {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return false }
        return count(in: container) == nil
    }

    // The JSON of a record with this one's count in it, and everything else as it was.
    func countWritten(into json: JSONValue) -> JSONValue {
        guard case .object(var fields) = json else { return json }
        fields[CodingKeys.jobDay.rawValue] = jobDay.map(JSONValue.string) ?? .null
        fields[CodingKeys.jobsToday.rawValue] = .int(jobsToday)
        return .object(fields)
    }

    // The day and its count, or nil when either can't be read.
    private static func count(in container: KeyedDecodingContainer<CodingKeys>)
        -> (day: String?, count: Int)?
    {
        var (day, count): (String?, Int) = (nil, 0)
        if container.holdsValue(.jobDay) {
            guard let read = try? container.decode(String.self, forKey: .jobDay),
                JobsInAll.isDay(read)
            else { return nil }
            day = read
        }
        if container.holdsValue(.jobsToday) {
            guard let read = try? container.decode(Int.self, forKey: .jobsToday),
                (0...JobsInAll.most).contains(read)
            else { return nil }
            count = read
        }
        return (day, count)
    }
}

extension KeyedDecodingContainer {
    // True when the key is there with something other than null.
    func holdsValue(_ key: Key) -> Bool {
        contains(key) && (try? decodeNil(forKey: key)) == false
    }
}
