import BifrostFoundation
import BifrostSessions

// What a permission may reach besides being on or off, such as slack-read's channels, which
// heimdall.json keeps under the permission's id. Which permission has which is for
// ModulePermission.setting to say, in ModuleRecord.swift.
protocol PermissionSetting: Codable, Sendable, Equatable {
    associatedtype Keys: CodingKey & CaseIterable

    // The fields only a later Bifrost knows, which each save writes back while the permission has
    // an answer, as one of them could narrow it.
    var unknown: UnknownFields { get set }

    // What a permission starts with, before the user has chosen anything.
    init()

    // What it lets the module reach while the permission is on or off, which is how the store sees
    // that a change leaves the module less than it had. Every one of Keys has a say in it, or
    // everyFieldOfASettingIsInItsReachOrSaysWhyNot says why it doesn't.
    func reach(on: Bool) -> SettingReach

    // What's left of it when no answer of the user's stands behind it. Only something that can make
    // a later Allow give less, and never more, may stay.
    var withdrawn: Self { get }

    // What's left of it once an Allow gives the permission afresh, or turns it back on.
    var allowedAfresh: Self { get }
}

extension PermissionSetting {
    var withdrawn: Self { Self() }

    // A field only a later Bifrost knows can't be in this one's ask, so the Allow doesn't give it.
    var allowedAfresh: Self {
        var left = self
        left.unknown = UnknownFields()
        return left
    }
}

// How far a permission's settings let a module go: the channels, hosts, model or other targets
// they name, and a number that's a limit, or nil while there's nothing to limit.
struct SettingReach: Sendable, Equatable {
    var targets: Set<String> = []
    var cap: Int?

    func isLess(than other: SettingReach) -> Bool {
        if !other.targets.isSubset(of: targets) { return true }
        guard let cap, let was = other.cap else { return false }
        return cap < was
    }
}

// MARK: The settings there are

// llm-jobs: the manifest's suggestion as the user last allowed it, and the model and the daily cap
// they picked in Settings, where nil follows that suggestion, then the standard.
struct JobSettings: PermissionSetting {
    enum Keys: String, CodingKey, CaseIterable { case suggests, model, dailyCap }
    private enum SuggestionKeys: String, CodingKey { case model, dailyCap }

    var suggests: JobSuggestion?
    var model: ModelChoice?
    var dailyCap: Int?
    var unknown = UnknownFields()

    init() {}

    // A cap past the range is the top of it, and any other bad one the bottom, so an entry or a
    // suggestion that can't be read at all gives the lowest cap, as nil would be the standard one.
    // A model this version doesn't know reads as nil, so at worst a Reload asks again.
    init(from decoder: any Decoder) {
        guard let fields = try? decoder.container(keyedBy: Keys.self) else {
            dailyCap = Self.lowestCap
            return
        }
        model = Self.model(in: fields, .model)
        dailyCap = Self.cap(in: fields, .dailyCap)
        guard fields.holdsValue(.suggests) else { return }
        let asked = try? fields.nestedContainer(keyedBy: SuggestionKeys.self, forKey: .suggests)
        suggests =
            asked.map {
                JobSuggestion(
                    model: Self.model(in: $0, .model), dailyCap: Self.cap(in: $0, .dailyCap))
            } ?? JobSuggestion(dailyCap: Self.lowestCap)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(suggests, forKey: .suggests)
        try fields.encode(model, forKey: .model)
        try fields.encode(dailyCap, forKey: .dailyCap)
        try unknown.encode(to: encoder)
    }

    var cap: Int { dailyCap ?? suggests?.dailyCap ?? CallLimits.standard.dailyCap }

    // The model its jobs run on.
    private var runsOn: ModelChoice { model ?? suggests?.model?.choice ?? .standard }

    // The model is a target, so any change of it counts as leaving the module less than it had. A
    // model costs what it costs whichever way it changes, as JobTerms.raises has it.
    func reach(on: Bool) -> SettingReach {
        on ? SettingReach(targets: [runsOn.rawValue], cap: cap) : SettingReach()
    }

    // The cap the user picked, as an Allow drops one that's higher than its ask shows
    // (ModuleRecord.allowAfresh).
    var withdrawn: JobSettings {
        var left = JobSettings()
        left.dailyCap = dailyCap
        return left
    }

    private static var lowestCap: Int { CallLimits.standard.dailyCapRange.lowerBound }

    private static func model<Key, Model: RawRepresentable<String>>(
        in fields: KeyedDecodingContainer<Key>, _ key: Key
    ) -> Model? {
        (try? fields.decode(String.self, forKey: key)).flatMap(Model.init(rawValue:))
    }

    private static func cap<Key>(in fields: KeyedDecodingContainer<Key>, _ key: Key) -> Int? {
        guard fields.holdsValue(key) else { return nil }
        let range = CallLimits.standard.dailyCapRange
        if let cap = try? fields.decode(Int.self, forKey: key) {
            return min(max(cap, range.lowerBound), range.upperBound)
        }
        // A number too big for an Int is still one past the range.
        let number = try? fields.decode(Double.self, forKey: key)
        return number.map { $0 > Double(range.upperBound) } == true
            ? range.upperBound : range.lowerBound
    }
}

// slack-read: the channels the user chose in each Slack workspace, by its team's id, as ids only,
// so no name is ever on disk. A channel's id only names one within its workspace, so a list never
// goes without it, and only the list of the workspace Bifrost is connected to is ever in force
// (HeimdallCore.channels).
struct ChannelSettings: PermissionSetting {
    // Bifrost Dev builds wrote channels, with no workspace. Nothing says whose those were, so they
    // read as none and are never written, and the key is only known here to keep it out of the
    // unknown fields.
    enum Keys: String, CodingKey, CaseIterable { case workspaces, channels }

    // Never an empty list, as the last channel unticked takes its workspace's entry with it.
    fileprivate(set) var workspaces: [String: [String]] = [:]
    var unknown = UnknownFields()

    init() {}

    // A list that can't be read is none and leaves the others be, and a workspace or a channel
    // Heimdall would never keep is dropped.
    init(from decoder: any Decoder) {
        let fields = try? decoder.container(keyedBy: Keys.self)
        let lists = try? fields?.decode([String: Lenient<[String]>].self, forKey: .workspaces)
        for (workspace, list) in lists ?? [:] { choose(list.decoded ?? [], in: workspace) }
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(workspaces, forKey: .workspaces)
        try unknown.encode(to: encoder)
    }

    mutating func choose(_ ids: [String], in workspace: String) {
        guard SlackIDs.isTeam(workspace) else { return }
        let kept = ModuleRecord.chosen(ids)
        workspaces[workspace] = kept.isEmpty ? nil : kept
    }

    // Each channel counts with its workspace, as the same id in two of them is two channels. All
    // of them count, whichever Bifrost is connected to and while slack-read is off too, as a
    // reconnect or turning it back on reads the same ones.
    func reach(on: Bool) -> SettingReach {
        SettingReach(
            targets: Set(workspaces.flatMap { team, ids in ids.map { "\(team)/\($0)" } }))
    }

    // Turning it back on keeps the channels, and the ask doesn't list them, so when a later Bifrost
    // had something to say about them they go with it and the user chooses again.
    var allowedAfresh: ChannelSettings { unknown == UnknownFields() ? self : ChannelSettings() }
}

// open-links: the hosts the user last allowed with it, or nil until they've allowed it, and [] once
// they've allowed one that names no host, so every link asks. A host here counts only while the
// manifest still names it.
struct HostSettings: PermissionSetting {
    enum Keys: String, CodingKey, CaseIterable { case hosts }

    var hosts: [String]?
    var unknown = UnknownFields()

    init() {}

    // Hosts that can't be read are none, and never nil, and one Heimdall would never keep is
    // dropped.
    init(from decoder: any Decoder) {
        let fields = try? decoder.container(keyedBy: Keys.self)
        if let fields, !fields.holdsValue(.hosts) { return }
        hosts = ModuleRecord.kept((try? fields?.decode([String].self, forKey: .hosts)) ?? [])
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(hosts, forKey: .hosts)
        try unknown.encode(to: encoder)
    }

    func reach(on: Bool) -> SettingReach { SettingReach(targets: Set(hosts ?? [])) }
}

// MARK: A record's settings

// Where one permission's settings are among a record's, which is all the rules below need to know
// of them.
protocol SettingPlace {
    func reach(in settings: PermissionSettings, on: Bool) -> SettingReach
    func clear(_ settings: inout PermissionSettings)
    func withdraw(_ settings: inout PermissionSettings)
    func allowAfresh(_ settings: inout PermissionSettings)
    func holdsAnything(in settings: PermissionSettings) -> Bool
    func read(into settings: inout PermissionSettings, from decoder: any Decoder)
    func write(
        _ settings: PermissionSettings, to entries: inout KeyedEncodingContainer<DynamicKey>,
        _ key: DynamicKey) throws
}

struct PlaceOf<Setting: PermissionSetting>: SettingPlace {
    let path: WritableKeyPath<PermissionSettings, Setting>

    init(_ path: WritableKeyPath<PermissionSettings, Setting>) {
        self.path = path
    }

    func reach(in settings: PermissionSettings, on: Bool) -> SettingReach {
        settings[keyPath: path].reach(on: on)
    }

    func clear(_ settings: inout PermissionSettings) {
        settings[keyPath: path] = Setting()
    }

    func withdraw(_ settings: inout PermissionSettings) {
        settings[keyPath: path] = settings[keyPath: path].withdrawn
    }

    func allowAfresh(_ settings: inout PermissionSettings) {
        settings[keyPath: path] = settings[keyPath: path].allowedAfresh
    }

    func holdsAnything(in settings: PermissionSettings) -> Bool {
        settings[keyPath: path] != Setting()
    }

    // The settings never throw, and a field with no JSON form can't be kept.
    func read(into settings: inout PermissionSettings, from decoder: any Decoder) {
        guard var read = try? Setting(from: decoder) else { return }
        read.unknown =
            (try? UnknownFields(from: decoder, known: Setting.Keys.self)) ?? UnknownFields()
        settings[keyPath: path] = read
    }

    func write(
        _ settings: PermissionSettings, to entries: inout KeyedEncodingContainer<DynamicKey>,
        _ key: DynamicKey
    ) throws {
        try entries.encode(settings[keyPath: path], forKey: key)
    }
}

// The settings of a module's permissions, each of which goes with its permission: it's kept while
// the permission is on or turned off, and dropped once the user has no answer about it. That holds
// for a permission only a later Bifrost has, so its settings can never outlive its grant here and
// come back with an Allow that didn't show them.
struct PermissionSettings: Sendable, Equatable {
    var jobs = JobSettings()
    var slack = ChannelSettings()
    var links = HostSettings()
    // The entries of permissions that have no settings here, by id and as they came: the ones only
    // a later Bifrost has, or has given settings.
    private var others: [String: JSONValue] = [:]

    init() {}

    // Drops what belongs to a permission that isn't in answered, the ids the user has an answer
    // about, once an Allow of a version that no longer asks for it has gone through.
    mutating func keep(only answered: Set<String>) {
        for permission in ModulePermission.allCases where !answered.contains(permission.rawValue) {
            permission.setting?.clear(&self)
        }
        others = others.filter { answered.contains($0.key) }
    }

    // Takes back everything but what can only make the next Allow give less, as nothing vouches for
    // the record. That goes for a permission that's off too, as the file may be older than the last
    // thing the user took away.
    mutating func withdraw() {
        for permission in ModulePermission.allCases { permission.setting?.withdraw(&self) }
        others = [:]
    }

    // Drops what the ask couldn't show of the permissions an Allow gives afresh or turns back on,
    // which is what a later Bifrost keeps for them, and all of it for a permission with no settings
    // here. While a permission stands those stay, as they could be what narrows it.
    mutating func allowAfresh(_ permissions: Set<ModulePermission>) {
        for permission in permissions {
            permission.setting?.allowAfresh(&self)
            others[permission.rawValue] = nil
        }
    }

    func reach(on: Set<ModulePermission>) -> [ModulePermission: SettingReach] {
        var reach: [ModulePermission: SettingReach] = [:]
        for permission in ModulePermission.allCases {
            reach[permission] = permission.setting?.reach(in: self, on: on.contains(permission))
        }
        return reach
    }
}

extension PermissionSettings {
    // The settings of a record, from the entries under key. An entry that can't be read, null among
    // them, takes the strict end, and when that's all of them, so does each permission with an
    // answer. What nobody has answered for reads as withdrawn.
    init<Key>(
        in record: KeyedDecodingContainer<Key>, _ key: Key, loose: any Decoder,
        answered: Set<String>
    ) {
        var whole: (any Decoder)?
        if record.contains(key) { whole = try? record.superDecoder(forKey: key) }
        let entries = try? whole?.container(keyedBy: DynamicKey.self)
        for permission in ModulePermission.allCases {
            guard let whole, let place = permission.setting else { continue }
            let id = DynamicKey(stringValue: permission.rawValue)
            if let entries {
                guard entries.contains(id), let entry = try? entries.superDecoder(forKey: id)
                else { continue }
                place.read(into: &self, from: entry)
            } else if answered.contains(permission.rawValue) {
                place.read(into: &self, from: whole)
            }
        }
        for id in entries?.allKeys ?? []
        where answered.contains(id.stringValue)
            && ModulePermission(rawValue: id.stringValue)?.setting == nil
        {
            others[id.stringValue] = try? entries?.jsonValue(forKey: id)
        }
        readLoose(loose, besideEntries: whole != nil)
        for permission in ModulePermission.allCases
        where !answered.contains(permission.rawValue) {
            permission.setting?.withdraw(&self)
        }
    }

    // Bifrost Dev builds from before the entries wrote these settings loose on the record, under
    // the same names. In a record with no entries they're the settings. Beside entries, one of
    // those builds wrote them last without seeing the entries, so each setting is the narrower of
    // the two and neither brings back what the user took away in the other.
    private mutating func readLoose(_ record: any Decoder, besideEntries: Bool) {
        if let loose = Self.loose(JobSettings.self, in: record) {
            if !besideEntries { jobs = loose }
            if loose.cap < jobs.cap { jobs.dailyCap = loose.cap }
        }
        // Loose channels never named their workspace, so they're none, and the narrower of none and
        // anything is none.
        let fields = try? record.container(keyedBy: ChannelSettings.Keys.self)
        if fields?.contains(.channels) == true {
            slack.workspaces = [:]
        }
        if let loose = Self.loose(HostSettings.self, in: record) {
            if !besideEntries { links = loose }
            links.hosts = loose.hosts.flatMap { kept in links.hosts?.filter(kept.contains) }
        }
    }

    private static func loose<Setting: PermissionSetting>(
        _: Setting.Type, in record: any Decoder
    ) -> Setting? {
        guard let fields = try? record.container(keyedBy: Setting.Keys.self),
            Setting.Keys.allCases.contains(where: fields.contains)
        else { return nil }
        return try? Setting(from: record)
    }

    // One entry for each permission with an answer that has settings, and for a cap that's outlived
    // its answer.
    func encode(
        to entries: inout KeyedEncodingContainer<DynamicKey>, answered: Set<String>
    ) throws {
        for permission in ModulePermission.allCases {
            guard let place = permission.setting else { continue }
            var written = self
            if !answered.contains(permission.rawValue) {
                place.withdraw(&written)
                guard place.holdsAnything(in: written) else { continue }
            }
            try place.write(written, to: &entries, DynamicKey(stringValue: permission.rawValue))
        }
        for (id, value) in others where answered.contains(id) {
            try entries.encode(value, forKey: DynamicKey(stringValue: id))
        }
    }
}
