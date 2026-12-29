// The icon of a session in the Watchlist and in Selected Item: the app that shows it, or a glyph
// for its kind.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostSessions
import Observation

// The icon of the app that shows a session (SessionHolder), and the name of the app for the
// tooltip.
package struct AppIcon: Equatable, Sendable {
    package var image: NSImage
    package var name: String

    package init(image: NSImage, name: String) {
        self.image = image
        self.name = name
    }
}

// What the icon of a session shows.
package struct SessionIconLook: Equatable {
    package enum Glyph: Equatable {
        // The Bifrost mark: a parked session of either kind, or an owned session while no icon
        // of an app is known.
        case mark
        // The terminal glyph: an external session with no icon of its terminal app.
        case terminal
        // The icon of the app that shows the session, in its own colours: Bifrost, or the
        // terminal app.
        case app(NSImage)
    }

    package var glyph: Glyph
    // The colour of the mark and of the terminal glyph.
    package var colour: TokenColour
    // The tooltip: the kind of the session, or the name of the app of its icon.
    package var title: String

    // appIcon is the icon of the app that shows the row (SessionIconRules.holder), when the row
    // has such an app and its icon is known. A parked row always shows the mark.
    package init(row: SessionRow, appIcon: AppIcon?) {
        let kind = SessionIconRules.iconKind(row)
        let app = appIcon.map { Glyph.app($0.image) }
        switch kind {
        case .parked: glyph = .mark
        case .owned: glyph = app ?? .mark
        case .external: glyph = app ?? .terminal
        }
        colour = kind == .parked ? ThemeTokens.parked : ThemeTokens.textDim
        if case .app = glyph, let appIcon {
            title = appIcon.name
        } else {
            title = Self.titles[kind] ?? ""
        }
    }

    private static let titles: [IconKind: String] = [
        .owned: "Owned session", .external: "External session", .parked: "Parked session",
    ]
}

// The icon of one session: a square of side size. The glyph is 2/3 of the side, and the icon of a
// terminal app 7/8.
@MainActor
package final class SessionIconView: NSView {
    // The glyph. A template image takes the colour of the look.
    package let glyphView = NSImageView()
    package private(set) var look: SessionIconLook?

    override package init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        glyphView.imageScaling = .scaleProportionallyUpOrDown
        glyphView.imageAlignment = .alignCenter
        glyphView.isEditable = false
        glyphView.refusesFirstResponder = true
        glyphView.setAccessibilityElement(false)
        addSubview(glyphView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // A click goes through the icon to the row.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    package func show(_ look: SessionIconLook) {
        guard look != self.look else { return }
        self.look = look
        switch look.glyph {
        case .mark:
            glyphView.image = Icons.image(.hexagon)
            glyphView.contentTintColor = look.colour.nsColor
        case .terminal:
            glyphView.image = Icons.image(.squareTerminal)
            glyphView.contentTintColor = look.colour.nsColor
        case .app(let image):
            glyphView.image = image
            glyphView.contentTintColor = nil
        }
        TooltipController.shared.attach(look.title, to: self, side: .top)
        // VoiceOver reads the icon as an image with the text of its tooltip.
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(look.title)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let isApp: Bool
        if case .app = look?.glyph { isApp = true } else { isApp = false }
        // The icon of an app fills 7/8 of the side, and a glyph 2/3 (rounded to whole points).
        let glyph = (isApp ? side * 7 / 8 : side * 2 / 3).rounded()
        glyphView.frame = NSRect(
            x: (bounds.width - glyph) / 2, y: (bounds.height - glyph) / 2, width: glyph,
            height: glyph)
    }

}

// The icons of the apps that show the sessions (SessionHolder). Bifrost has the icon of the
// running app, so the development app shows its own icon. A terminal app has the icon of its
// bundle, with one lookup for each bundle: the first ask for an app starts one lookup on the
// blocking executor. Until the lookup ends, and for an app that has no icon, the ask gives nil and
// the row shows its glyph. The icons are observable: a table that asked during its observation
// shows the icon when the lookup ends.
@MainActor
@Observable
package final class SessionAppIcons {
    // The name of the app in the tooltip of the Bifrost icon.
    package static let bifrostName = "Bifrost"

    private var icons: [String: NSImage] = [:]
    // The bundles with a lookup that ran or runs.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private let lookup: @Sendable (String) -> NSImage?
    @ObservationIgnored private let bifrost: @MainActor () -> NSImage?

    // lookup gives the icon of the app bundle at a path (TerminalApp.bundle), and bifrost gives
    // the icon of the running app. A test gives fakes, so no test asks Launch Services.
    package init(
        lookup: @escaping @Sendable (String) -> NSImage? = SessionAppIcons.bundleIcon,
        bifrost: @escaping @MainActor () -> NSImage? = {
            NSApplication.shared.applicationIconImage
        }
    ) {
        self.lookup = lookup
        self.bifrost = bifrost
    }

    // The icon of the app that shows a session, or nil: no app, or an icon that is not known.
    package func icon(_ holder: SessionHolder?) -> AppIcon? {
        switch holder {
        case nil: nil
        case .bifrost: bifrost().map { AppIcon(image: $0, name: Self.bifrostName) }
        case .terminal(let app): icon(app).map { AppIcon(image: $0, name: app.name) }
        }
    }

    // The icon of the terminal app, or nil while its lookup runs and for an app with no icon.
    package func icon(_ app: TerminalApp) -> NSImage? {
        if let icon = icons[app.bundle] { return icon }
        guard !asked.contains(app.bundle) else { return nil }
        asked.insert(app.bundle)
        let bundle = app.bundle
        let lookup = lookup
        Task { [weak self] in
            let icon = await BlockingExecutor.run { lookup(bundle) }
            if let icon { self?.icons[bundle] = icon }
        }
        return nil
    }

    // The icon of the app bundle at the path, for example /Applications/Warp.app. nil when the
    // path is not a folder that ends in ".app": the icon of a missing file is a generic icon.
    nonisolated package static func bundleIcon(_ path: String) -> NSImage? {
        var isFolder: ObjCBool = false
        guard path.hasSuffix(".app"),
            FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
            isFolder.boolValue
        else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }
}
