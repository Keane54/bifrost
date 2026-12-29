// The words around each row of Settings: the line under it, the other words people use for the same
// thing, and the choices of its menu. The search reads all three.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLook

extension SettingsRow {
    // The line under the row when its own section gives none. The search finds a row by it too.
    package var addedHint: String? {
        switch self {
        case .general(let row):
            switch row {
            case .terminalApp: "Where \"Open in terminal\" opens a session."
            case .projectApp: "Where \"Open project\" opens the folder of a session."
            case .scale: "Text and controls in the main window."
            case .font: "The text of your chats and terminals."
            case .notifications: "When a session needs attention or has a new response."
            case .rowFlash: "For a new review request in the Reviews panel."
            case .escalation: "How long a new response waits before the sound plays."
            case .poll: "How often sessions are checked."
            case .introduction: "Takes you through the setup again. Your settings stay."
            case .overviewSize: "Compact shows only the signs."
            case .accountUsage, .animatedBackground, .displayMode, .layoutMode, .startAtLogin,
                .snap, .transparency, .redBoxSound, .overviewStyle, .overviewPosition:
                nil
            }
        case .reviews(let row):
            switch row {
            case .watch: "Checks your pull requests and review requests with your gh login."
            case .button: ReviewWindowText.settingHelp
            case .teamRequests: "Also shows a request that only names one of your teams."
            case .maxSessions: "Pull requests Huginn works on at once."
            case .pauseTime: "How long Snooze keeps a new review request quiet."
            case .pollInterval: "How often GitHub is checked."
            case .requestModel: "Works on your own pull requests."
            case .reviewModel: "Reviews other people's pull requests."
            case .ignore: "Pull requests from these repositories don't show in Bifrost."
            case .autoFix, .resolveConflicts, .pushMerges, .fixCI, .signedCommits, .aiCoAuthor,
                .ticketEdits, .folders, .identity, .savedCopies, .removeClones:
                nil
            }
        case .updates(.auto): "With this off, Bifrost doesn't check for updates or download any."
        case .dailyUpdate, .connections, .modules, .updates, .slash, .keys, .live, .skills,
            .explain:
            nil
        }
    }

    // The line under the row. A row whose section changes the line as things change, such as a
    // failed login item, has only its usual one here.
    @MainActor package var hint: String? {
        let own: String? =
            switch self {
            case .general(let row): GeneralSection.hint(row)
            case .reviews(let row):
                switch row {
                case .autoFix: ReviewsSection.autoFixHint
                case .resolveConflicts: ReviewsSection.resolveConflictsHint
                case .pushMerges: ReviewsSection.pushMergesHint
                case .fixCI: ReviewsSection.fixCIHint
                case .signedCommits: ReviewsSection.signedCommitsHint
                case .aiCoAuthor: ReviewsSection.aiCoAuthorHint
                case .ticketEdits: ReviewsRows.ticketEditsHint
                case .folders: ReviewsSection.foldersHint
                case .savedCopies: ReviewsSection.savedCopiesHint
                case .removeClones: ReviewsSection.removeClonesHint
                default: nil
                }
            case .dailyUpdate(let row):
                switch row {
                case .repos: DailyUpdateRows.reposHint
                case .emails: DailyUpdateRows.emailsHint
                case .doneStates: DailyUpdateRows.doneStatesHint
                case .source: DailyUpdateRows.sourceHint
                case .tools: DailyUpdateRows.toolsHint
                case .you: DailyUpdateRows.youHint
                case .deadline: DailyUpdateRows.deadlineHint
                case .format: DailyUpdateRows.formatHint
                case .examples: DailyUpdateRows.examplesHint(hasRepos: true)
                default: nil
                }
            case .modules(let row):
                switch row {
                case .installed: ModulesRows.installedHint
                case .developerMode: ModulesRows.developerModeHint
                case .slack: SlackRows.hint
                default: nil
                }
            case .connections(let row): row.hint
            case .slash: SlashSection.intro
            case .keys: KeyTableView.intro
            case .explain: ReviewsSection.explainHint
            case .updates, .live, .skills: nil
            }
        return own ?? addedHint
    }

    // Other words for the same thing, which only the search reads. They're the ones of the
    // prototype (user's design, 2026-12-23) with a few more, and they have the names it gives a
    // row, so a row is found by either name.
    package var words: String {
        switch self {
        case .general(let row): Self.words(row)
        case .reviews(let row): Self.words(row)
        case .dailyUpdate(let row): Self.words(row)
        case .connections(let row):
            switch row {
            case .dailyUpdate: "mcp server board notes background connection standup"
            case .ticketPreparation: "mcp server board read ticket edits connection"
            case .ticketChanges: "mcp server board write ticket edits connection permission"
            case .reviews: "mcp server huginn connection access"
            case .servers: "find servers connect sign in claude code tools"
            }
        case .modules(let row):
            switch row {
            case .slack:
                "connect account workspace channels messages sign in disconnect own app client id "
                    + "login"
            case .installed: "install add module extension github folder update remove uninstall"
            case .jobsInAll: "cap limit ai cost jobs in all quota"
            case .developerMode:
                "dev build load from folder create sideload debug reload sdk sample data"
            }
        case .updates(let row):
            switch row {
            case .auto: "upgrade version download"
            case .version: "bifrost about build"
            case .lastCheck: "updates"
            case .checkNow: "check now updates upgrade new version"
            case .releaseNotes: "what is new changelog changes"
            }
        case .slash: "menu compact clear context order quick favourite favorite prompts"
        case .keys: "keys shortcuts hotkeys bindings record"
        case .live: "plugin hooks install context cost model percent status version events"
        case .skills:
            "bifrost plugin install grill humanise hand over hand-over review commands listed "
                + "called by name"
        case .explain: "agent claude share send code consent permission always ask"
        }
    }

    private static func words(_ row: GeneralRow) -> String {
        switch row {
        case .terminalApp: "shell console default warp ghostty iterm open in terminal"
        case .projectApp: "open projects in editor ide default app code folder vs vscode zed"
        case .escalation: "waiting unread new response sound escalate alert reminder"
        case .rowFlash: "flash the row blink blinking pulse reviews pull request alert"
        case .notifications: "macos notifications banner alert tell me popup notify quiet finished"
        case .redBoxSound: "red box sound ping noise audio mute quiet silent alert notification"
        case .startAtLogin: "launch open boot startup automatically login item"
        case .accountUsage:
            "limit plan spend credits anthropic hud quota cost weekly tokens keychain"
        case .poll:
            "check sessions every poll interval refresh rate update often faster slower cpu"
        case .snap: "grid align magnet edges panels"
        case .transparency:
            "opacity see through see-through blur glass solid colour color background"
        case .animatedBackground:
            "motion movement animation colours colors power energy battery theme"
        case .scale:
            "interface size text bigger larger smaller tiny huge font size zoom read small big "
                + "everything ui"
        case .font:
            "text bigger larger smaller size typeface family monospace chat code letters pt menlo "
                + "monaco"
        case .displayMode: "full screen fullscreen maximise border title bar window"
        case .layoutMode: "arrange columns window mode view"
        case .overviewStyle: "overview sessions list groups cards look view layout"
        case .overviewPosition: "overview folder tabs strip edge right orientation"
        case .overviewSize: "overview folder tabs strip small narrow icons names"
        case .introduction: "setup set up welcome tour first run help onboarding guide"
        }
    }

    private static func words(_ row: ReviewsSettingsRow) -> String {
        // The four that work without a click share the words for that.
        let alone =
            "by itself automatic automation permission permissions consent trust allow autopilot "
            + "without asking review "
        // People look for the group by what they know.
        let huginn = "huginn agent claude "
        return switch row {
        case .watch: "reviews enable start follow turn on pull requests gh"
        case .autoFix:
            alone + "reply replies answer answers answering feedback reviewers respond "
                + "conversations resolve"
        case .resolveConflicts: alone + "conflict base branch rebase"
        case .pushMerges: alone + "conflicts merge push"
        case .fixCI:
            alone + "ci build broken tests checks actions pipeline red failed fails failing fixing "
                + "rerun re-run"
        case .signedCommits: "sign commits signed verified gpg signature signing key"
        case .aiCoAuthor: "attribution credit co-authored-by coauthor trailer commits"
        case .button: "reviews button side bar sidebar toolbar review window panel click"
        case .teamRequests: "group team reviews hide queue noise"
        case .maxSessions:
            huginn + "pull requests at a time parallel limit concurrent queue slow memory many"
        case .pauseTime: "pause for later hide remind quiet"
        case .pollInterval: "check every refresh rate often"
        case .requestModel: huginn + "your pull requests fable opus sonnet haiku ai my prs"
        case .reviewModel: huginn + "model for reviews fable opus sonnet haiku ai"
        case .ticketEdits:
            huginn + "proposal proposals board write tool jira tickets apply permission acceptance "
                + "criteria"
        case .folders:
            huginn + "rounds read access permission permissions path directory config sandbox"
        case .ignore: "hide mute block exclude skip repo repository repos"
        case .identity: "commit commits author name email address user.name user.email config"
        case .savedCopies:
            "unpushed lost work keep disk space storage worktree backup copies on this mac"
        case .removeClones: "clones delete clear disk space storage free cache clean up"
        }
    }

    private static func words(_ row: DailyUpdateRow) -> String {
        switch row {
        case .repos: "repo repository folder project git commits code evidence add remove"
        case .emails: "email address author commit commits git account"
        case .doneStates: "done finished closed released status column ticket board complete"
        case .source: "ticket board mcp server jira linear find servers issues connect tickets"
        case .tools: "ticket board mcp permission permissions allow"
        case .you: "name email user account assignee"
        case .mergedPrs: "merged pull requests github evidence git include"
        case .draftTime: "time start morning remind schedule clock when"
        case .deadline: "time due send by reminder late clock"
        case .days: "weekday weekdays weekend monday friday schedule"
        case .model: "fable opus sonnet haiku ai"
        case .examples:
            "example sample writing style voice tone sound like me template past personal wording "
                + "standup how you write suggest"
        case .format: "template headings writing style voice tone structure layout bold standup"
        case .areas:
            "channel channels team split separate project destination takes all other work"
        default: ""
        }
    }

    // The choices of the row's menu or buttons, as they show.
    @MainActor package var choices: [String] {
        switch self {
        case .general(let row):
            switch row {
            case .terminalApp: [GeneralSection.autoTerminal]
            case .projectApp: [GeneralSection.autoProject]
            case .displayMode: GeneralSection.displayChoices.map(\.text)
            case .layoutMode: GeneralSection.layoutChoices.map(\.text)
            case .overviewStyle: GeneralSection.styleChoices.map(\.text)
            case .overviewPosition: GeneralSection.positionChoices.map(\.text)
            case .overviewSize: GeneralSection.sizeChoices.map(\.text)
            case .font: GeneralSection.fontFamilies
            case .poll: Settings.pollChoices.map(GeneralSection.pollText)
            case .scale: CanvasMetrics.scaleChoices.map(GeneralSection.scaleText)
            case .transparency:
                ThemeTokens.transparencyChoices.map(GeneralSection.transparencyText)
            default: []
            }
        case .reviews(let row):
            switch row {
            case .pauseTime: ReviewsSection.pauseChoices.map(\.text)
            case .pollInterval: ReviewsSection.pollChoices.map(\.text)
            case .requestModel, .reviewModel: ReviewsSection.modelChoices.map(\.text)
            case .ticketEdits: BoardField.allCases.map(ReviewsRows.label)
            default: []
            }
        case .dailyUpdate(.model): ReviewsSection.modelChoices.map(\.text)
        default: []
        }
    }
}
