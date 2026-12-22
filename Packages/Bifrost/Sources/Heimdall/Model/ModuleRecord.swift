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

        // The permissions this has less of than the other did, and whether there's less of
        // anything at all, as an id only a later Bifrost knows can go too.
        func lost(since other: Reach) -> (permissions: Set<ModulePermission>, any: Bool) {
            var permissions = other.allowed.subtracting(allowed)
            if !other.channels.isSubset(of: channels) { permissions.insert(.slackRead) }
            if !other.hosts.isSubset(of: hosts) { permissions.insert(.openLinks) }
            return (permissions, !permissions.isEmpty || !other.unknown.isSubset(of: unknown))
        }
    }

    var reach: Reach {
        Reach(
            allowed: grants.allowed, unknown: grants.unknownAllowed, channels: Set(channels),
            hosts: Set(hosts ?? []))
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

    // What an Allow that gives llm-jobs afresh leaves of the picks made in Settings, as it only
    // gives the terms it showed: a cap above theirs goes, one at or below it stays, and so does
    // the model only when it's theirs.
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

    // A missing key gets its default. A model this version doesn't know, from a later Bifrost,
    // reads as nil rather than losing the module's grants, as an unknown permission does, so at
    // worst a Reload asks again. A channel or a host that Heimdall itself would never keep is
    // dropped, and so is any past the caps, so a hand-edited file can't widen what a module
    // reaches. Any other value of the wrong type, a cap Settings wouldn't take or a count below 0
    // throws, so the store drops the entry on its own.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // One with no JSON form can't be kept, and isn't worth the module's grants.
        unknown =
            (try? UnknownFields(from: decoder, known: CodingKeys.self)) ?? UnknownFields()
        grants = try container.decodeIfPresent(ModuleGrants.self, forKey: .grants) ?? ModuleGrants()
        suggests = try Self.suggestion(in: container)
        model = try container.decodeIfPresent(String.self, forKey: .model)
            .flatMap(ModelChoice.init(rawValue:))
        dailyCap = try container.decodeIfPresent(Int.self, forKey: .dailyCap)
        jobDay = try container.decodeIfPresent(String.self, forKey: .jobDay)
        jobsToday = try container.decodeIfPresent(Int.self, forKey: .jobsToday) ?? 0
        channels = Self.chosen(
            try container.decodeIfPresent([String].self, forKey: .channels) ?? [])
        hosts = try container.decodeIfPresent([String].self, forKey: .hosts).map(Self.kept)
        if let dailyCap, !CallLimits.standard.dailyCapRange.contains(dailyCap) {
            throw DecodingError.dataCorruptedError(
                forKey: .dailyCap, in: container, debugDescription: "The cap is out of range.")
        }
        if jobsToday < 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .jobsToday, in: container, debugDescription: "The count is below 0.")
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

    private static func suggestion(in container: KeyedDecodingContainer<CodingKeys>) throws
        -> JobSuggestion?
    {
        guard container.contains(.suggests) else { return nil }
        if try container.decodeNil(forKey: .suggests) { return nil }
        let fields = try container.nestedContainer(keyedBy: SuggestionKeys.self, forKey: .suggests)
        let model = try fields.decodeIfPresent(String.self, forKey: .model)
            .flatMap(ModelChoice.init(rawValue:))
        let cap = try fields.decodeIfPresent(Int.self, forKey: .dailyCap)
        if let cap, !CallLimits.standard.dailyCapRange.contains(cap) {
            throw DecodingError.dataCorruptedError(
                forKey: .dailyCap, in: fields, debugDescription: "The cap is out of range.")
        }
        return JobSuggestion(model: model, dailyCap: cap)
    }
}
