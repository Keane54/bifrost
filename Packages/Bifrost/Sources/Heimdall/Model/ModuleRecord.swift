import BifrostFoundation
import BifrostSessions

// What Heimdall keeps for one module in heimdall.json: what the user allowed, the suggestion for
// its jobs that the user last allowed with llm-jobs, the model and daily cap they picked for its
// jobs in Settings (nil follows that suggestion, then the standard), how many jobs it started on
// jobDay, a yyyy-MM-dd date, the Slack channels they chose for slack-read and the hosts they
// last allowed with open-links.
package struct ModuleRecord: Codable, Sendable, Equatable {
    // The most channels a module can read.
    package static let mostChannels = 20

    package var grants: ModuleGrants
    package var suggests: JobSuggestion?
    package var model: ModelChoice?
    package var dailyCap: Int?
    package var jobDay: String?
    package var jobsToday: Int
    // Channel ids only, so no channel's name is ever on disk.
    package var channels: [String]
    // nil until the user allows open-links, and [] once they've allowed one that names no host,
    // so every link asks. A host here counts only while the manifest still names it.
    package var hosts: [String]?
    // The fields only a later Bifrost knows, which each save writes back.
    private(set) var unknown: UnknownFields

    package init(
        grants: ModuleGrants = ModuleGrants(), suggests: JobSuggestion? = nil,
        model: ModelChoice? = nil, dailyCap: Int? = nil, jobDay: String? = nil, jobsToday: Int = 0,
        channels: [String] = [], hosts: [String]? = nil
    ) {
        self.grants = grants
        self.suggests = suggests
        self.model = model
        self.dailyCap = dailyCap
        self.jobDay = jobDay
        self.jobsToday = jobsToday
        self.channels = channels
        self.hosts = hosts
        unknown = UnknownFields()
    }

    // The jobs it started on that day, so the count starts again from nothing on a new day.
    package func usedToday(_ day: String) -> Int {
        jobDay == day ? jobsToday : 0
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
        let channels: Set<String>
        let hosts: Set<String>
        // The daily cap its jobs run with, or nil while it isn't allowed any.
        let dailyCap: Int?

        // The permissions this has less of than the other did, and whether there's less of
        // anything at all, as an id only a later Bifrost knows can go too.
        func lost(since other: Reach) -> (permissions: Set<ModulePermission>, any: Bool) {
            var permissions = other.allowed.subtracting(allowed)
            if !other.channels.isSubset(of: channels) { permissions.insert(.slackRead) }
            if !other.hosts.isSubset(of: hosts) { permissions.insert(.openLinks) }
            if let dailyCap, let was = other.dailyCap, dailyCap < was { permissions.insert(.jobs) }
            return (permissions, !permissions.isEmpty || !other.unknown.isSubset(of: unknown))
        }
    }

    var reach: Reach {
        Reach(
            allowed: grants.allowed, unknown: grants.unknownAllowed, channels: Set(channels),
            hosts: Set(hosts ?? []), dailyCap: grants.allowed.contains(.jobs) ? cap : nil)
    }

    private var cap: Int {
        dailyCap ?? suggests?.dailyCap ?? CallLimits.standard.dailyCap
    }

    // Takes back what was allowed when nothing vouches for the record, so the module asks again.
    // The Allow that follows can only give what its ask shows, so the channels go too, as the ask
    // doesn't list them and the picker comes up when there are none. The hosts and the suggestion
    // can stay, as the ask shows the manifest's and the Allow puts those in their place, and so
    // can the picks for its jobs, which allowJobs sees to.
    mutating func withdraw() {
        grants.withdraw()
        channels = []
    }

    // What an Allow that gives llm-jobs afresh, or turns it back on, leaves of the picks made in
    // Settings, as it only gives the terms it showed: a cap above theirs goes, one at or below it
    // stays, and so does the model only when it's theirs.
    mutating func allowJobs(on terms: JobTerms) {
        if let dailyCap, dailyCap > terms.cap { self.dailyCap = nil }
        if model != terms.model { model = nil }
    }

    // The channels the user chose, as Heimdall keeps them: channel ids only, so never a direct or
    // a group message, each once, and the first 20 in the order given.
    package static func chosen(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        let valid = ids.filter { SlackIDs.isChannel($0) && seen.insert($0).inserted }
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
    private enum CodingKeys: String, CodingKey {
        case grants, suggests, model, dailyCap, jobDay, jobsToday, channels, hosts
    }

    private enum SuggestionKeys: String, CodingKey {
        case model, dailyCap
    }

    // Only grants that can't be read throw, so no other field can cost the user their answers. A
    // missing key gets its default, and a value this version can't use takes the strict end and
    // never the generous one: a cap past the range is the top of it, any other bad cap the bottom,
    // a count or its day that can't be read is a cap that's reached today, and channels or hosts
    // that can't be read are none. A channel or a host that Heimdall itself would never keep is
    // dropped, and so is any past the caps, so a hand-edited file can't widen what a module
    // reaches. A model this version doesn't know reads as nil, so at worst a Reload asks again.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // One with no JSON form can't be kept, and isn't worth the module's grants.
        unknown =
            (try? UnknownFields(from: decoder, known: CodingKeys.self)) ?? UnknownFields()
        grants = try container.decodeIfPresent(ModuleGrants.self, forKey: .grants) ?? ModuleGrants()
        suggests = Self.suggestion(in: container)
        model = Self.model(in: container, .model)
        dailyCap = Self.cap(in: container, .dailyCap)
        if let counted = Self.count(in: container) {
            (jobDay, jobsToday) = counted
        } else {
            (jobDay, jobsToday) = (JobsService.today(), JobsInAll.most)
        }
        channels = []
        if Self.holdsValue(container, .channels) {
            channels = Self.chosen(
                (try? container.decode([String].self, forKey: .channels)) ?? [])
        }
        hosts = nil
        if Self.holdsValue(container, .hosts) {
            hosts = Self.kept((try? container.decode([String].self, forKey: .hosts)) ?? [])
        }
    }

    // Every key goes out, with null for a choice the user hasn't made, and the unknown ones after.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(grants, forKey: .grants)
        try container.encode(suggests, forKey: .suggests)
        try container.encode(model, forKey: .model)
        try container.encode(dailyCap, forKey: .dailyCap)
        try container.encode(jobDay, forKey: .jobDay)
        try container.encode(jobsToday, forKey: .jobsToday)
        try container.encode(channels, forKey: .channels)
        try container.encode(hosts, forKey: .hosts)
        try unknown.encode(to: encoder)
    }

    // One that isn't an object is read as the lowest cap, as nil would be the standard one.
    private static func suggestion(in container: KeyedDecodingContainer<CodingKeys>)
        -> JobSuggestion?
    {
        guard holdsValue(container, .suggests) else { return nil }
        guard
            let fields = try? container.nestedContainer(
                keyedBy: SuggestionKeys.self, forKey: .suggests)
        else { return JobSuggestion(dailyCap: CallLimits.standard.dailyCapRange.lowerBound) }
        return JobSuggestion(model: model(in: fields, .model), dailyCap: cap(in: fields, .dailyCap))
    }

    private static func model<Key, Model: RawRepresentable<String>>(
        in container: KeyedDecodingContainer<Key>, _ key: Key
    ) -> Model? {
        (try? container.decode(String.self, forKey: key)).flatMap(Model.init(rawValue:))
    }

    private static func cap<Key>(in container: KeyedDecodingContainer<Key>, _ key: Key) -> Int? {
        guard holdsValue(container, key) else { return nil }
        let range = CallLimits.standard.dailyCapRange
        if let cap = try? container.decode(Int.self, forKey: key) {
            return min(max(cap, range.lowerBound), range.upperBound)
        }
        // A number too big for an Int is still one past the range.
        let number = try? container.decode(Double.self, forKey: key)
        return number.map { $0 > Double(range.upperBound) } == true
            ? range.upperBound : range.lowerBound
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
        if holdsValue(container, .jobDay) {
            guard let read = try? container.decode(String.self, forKey: .jobDay),
                JobsInAll.isDay(read)
            else { return nil }
            day = read
        }
        if holdsValue(container, .jobsToday) {
            guard let read = try? container.decode(Int.self, forKey: .jobsToday),
                (0...JobsInAll.most).contains(read)
            else { return nil }
            count = read
        }
        return (day, count)
    }

    // True when the key is there with something other than null.
    private static func holdsValue<Key>(_ container: KeyedDecodingContainer<Key>, _ key: Key)
        -> Bool
    {
        container.contains(key) && (try? container.decodeNil(forKey: key)) == false
    }
}
