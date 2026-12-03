import BifrostSessions

// What Heimdall keeps for one module in heimdall.json: what the user allowed, the suggestion for
// its jobs that the user last allowed with llm-jobs, the model and daily cap they picked for its
// jobs in Settings (nil follows that suggestion, then the standard), and how many jobs it started
// on jobDay, a yyyy-MM-dd date.
package struct ModuleRecord: Codable, Sendable, Equatable {
    package var grants: ModuleGrants
    package var suggests: JobSuggestion?
    package var model: ModelChoice?
    package var dailyCap: Int?
    package var jobDay: String?
    package var jobsToday: Int

    package init(
        grants: ModuleGrants = ModuleGrants(), suggests: JobSuggestion? = nil,
        model: ModelChoice? = nil, dailyCap: Int? = nil, jobDay: String? = nil, jobsToday: Int = 0
    ) {
        self.grants = grants
        self.suggests = suggests
        self.model = model
        self.dailyCap = dailyCap
        self.jobDay = jobDay
        self.jobsToday = jobsToday
    }

    // The jobs it started on that day, so the count starts again from nothing on a new day.
    package func usedToday(_ day: String) -> Int {
        jobDay == day ? jobsToday : 0
    }

    // What the manifest asks for that the user hasn't answered yet, in the order the approval
    // lists them: the permissions they haven't allowed or removed, and llm-jobs again while they
    // allow it and the manifest now suggests a higher daily cap or another model than the ones
    // they allowed, as the same grant would then spend more.
    package func unapproved(in manifest: ModuleManifest, standardCap: Int) -> [ModulePermission] {
        var asks = grants.unapproved(in: manifest)
        let asked = JobTerms(manifest.suggests, standardCap: standardCap)
        if grants.has(.jobs, in: manifest),
            asked.raises(JobTerms(suggests, standardCap: standardCap))
        {
            asks = (asks + [.jobs]).sorted()
        }
        return asks
    }
}

extension ModuleRecord {
    private enum CodingKeys: String, CodingKey {
        case grants, suggests, model, dailyCap, jobDay, jobsToday
    }

    private enum SuggestionKeys: String, CodingKey {
        case model, dailyCap
    }

    // A missing key gets its default. A model this version doesn't know, from a later Bifrost,
    // reads as nil rather than losing the module's grants, as an unknown permission does, so at
    // worst a Reload asks again. Any other value of the wrong type, a cap Settings wouldn't take
    // or a count below 0 throws, so the store drops the entry on its own.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        grants = try container.decodeIfPresent(ModuleGrants.self, forKey: .grants) ?? ModuleGrants()
        suggests = try Self.suggestion(in: container)
        model = try container.decodeIfPresent(String.self, forKey: .model)
            .flatMap(ModelChoice.init(rawValue:))
        dailyCap = try container.decodeIfPresent(Int.self, forKey: .dailyCap)
        jobDay = try container.decodeIfPresent(String.self, forKey: .jobDay)
        jobsToday = try container.decodeIfPresent(Int.self, forKey: .jobsToday) ?? 0
        if let dailyCap, !CallLimits.standard.dailyCapRange.contains(dailyCap) {
            throw DecodingError.dataCorruptedError(
                forKey: .dailyCap, in: container, debugDescription: "The cap is out of range.")
        }
        if jobsToday < 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .jobsToday, in: container, debugDescription: "The count is below 0.")
        }
    }

    // Every key goes out, with null for a choice the user hasn't made.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(grants, forKey: .grants)
        try container.encode(suggests, forKey: .suggests)
        try container.encode(model, forKey: .model)
        try container.encode(dailyCap, forKey: .dailyCap)
        try container.encode(jobDay, forKey: .jobDay)
        try container.encode(jobsToday, forKey: .jobsToday)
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
