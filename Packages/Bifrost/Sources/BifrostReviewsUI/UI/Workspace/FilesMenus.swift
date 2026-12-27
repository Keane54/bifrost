// The two menus in the bar of Files: the one of the comparison, and View
// (docs/behaviour/review-window.md, "Files"). They're the Mac's own, as only those say which key
// does the same, and they're made when you open them, so nothing in them can be old.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

@MainActor
enum FilesMenu {
    // What you compare with and what's left in each, then the commits, the two versions, and what
    // there is to do with all of it.
    static func comparison(_ page: ReviewPage) -> NSMenu {
        let (files, menu) = (page.files, NSMenu.made())
        func scope(_ scope: ReviewScope, _ name: String, isOn: Bool, canGo: Bool = true) {
            let item = NSMenuItem.running(name, isOn: canGo, key: isOn ? nil : .sinceReview) {
                files.load(scope)
            }
            item.state = isOn ? .on : .off
            // There's no comparison to name when there's only one.
            let left = files.leftLines.first { $0.scope == scope || $0.scope == nil }
            item.badge = left.map { NSMenuItemBadge(string: $0.text) }
            menu.addItem(item)
        }
        if files.canChoose {
            scope(
                .sinceReview, FilesText.sinceReview, isOn: files.isSince,
                canGo: files.canCompareWithReview)
        }
        scope(.all, FilesText.allChanges, isOn: !files.isSince)
        commits(page, in: menu)
        if let versions = files.commits {
            let item = NSMenuItem(title: versions, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.toolTip = "The versions that are compared"
            menu.addItem(.separator())
            menu.addItem(item)
        }
        let count = page.walk.stops.count
        // Everything the filter shows. Without one that would be the whole pull request.
        let open =
            files.filter.isEmpty ? 0 : files.rows.rows.count { $0.counts && $0.viewed != .yes }
        guard open > 0 || count > 0 else { return menu }
        menu.addItem(.separator())
        if count > 0 {
            menu.addItem(
                .running("Next conversation or finding (\(count))", key: .nextStop) {
                    page.goToStop(1)
                })
        }
        if open > 0 {
            menu.addItem(
                .running(open == 1 ? "Mark 1 file as viewed" : "Mark \(open) files as viewed") {
                    files.markViewed(files.rows.rows.map(\.path))
                })
        }
        return menu
    }

    // The oldest first, as you'd read them.
    private static func commits(_ page: ReviewPage, in menu: NSMenu) {
        let list = page.steps.list
        guard !list.isEmpty else { return }
        func item(_ commit: NewCommit) -> NSMenuItem {
            let title = shortened(withoutHiddenCharacters(commit.title), to: 60)
            let isNext = commit.id == page.steps.neighbour(1)?.id
            let item = NSMenuItem.running(title, key: isNext ? .nextCommit : nil) {
                page.show(commit: commit)
            }
            item.toolTip = "\(commit.title)\n"
                + CommitText.about(commit, now: page.now, zone: page.zone)
            return item
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "New commits (\(list.count))"))
        for commit in list.prefix(CommitSteps.mostListed) { menu.addItem(item(commit)) }
        let rest = list.dropFirst(CommitSteps.mostListed)
        guard !rest.isEmpty else { return }
        let more = NSMenuItem(title: "More (\(rest.count))", action: nil, keyEquivalent: "")
        let own = NSMenu.made()
        for commit in rest { own.addItem(item(commit)) }
        more.submenu = own
        menu.addItem(more)
    }

    // A commit has the layout and Only the code. The rest is about the files of the comparison.
    static func view(_ page: ReviewPage) -> NSMenu {
        let (files, menu) = (page.files, NSMenu.made())
        func choice(
            _ title: String, isOn: Bool, key: ReviewCommand? = nil,
            _ run: @escaping @MainActor () -> Void
        ) {
            let item = NSMenuItem.running(title, key: key, run)
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        let isSide = files.choices.sideBySide
        // The key goes to the other one.
        choice("One column", isOn: !isSide, key: isSide ? .sideBySide : nil) {
            files.choices.sideBySide = false
        }
        choice("Side by side", isOn: isSide, key: isSide ? nil : .sideBySide) {
            files.choices.sideBySide = true
        }
        menu.addItem(.separator())
        if !page.steps.isOpen {
            choice("Hide viewed files", isOn: files.hidesViewed, key: .hideViewed) {
                files.hidesViewed.toggle()
            }
            menu.addItem(.separator())
            choice("Reading order", isOn: !files.choices.byPath) { files.choices.byPath = false }
            choice("By path", isOn: files.choices.byPath) { files.choices.byPath = true }
            menu.addItem(.separator())
            choice("File list", isOn: page.showsFileList, key: .fileList) { page.toggleFiles() }
        }
        choice("Only the code", isOn: page.showsOnlyCode, key: .codeOnly) { page.toggleOnlyCode() }
        return menu
    }

    private static func shortened(_ text: String, to most: Int) -> String {
        text.count > most ? text.prefix(most - 1) + "\u{2026}" : text
    }
}

extension NSMenu {
    fileprivate static func made() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }
}

extension NSMenuItem {
    // With the key that does the same in the window, which only acts in here while it's open.
    @MainActor
    fileprivate static func running(
        _ title: String, isOn: Bool = true, key: ReviewCommand?,
        _ run: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem.running(title, isOn: isOn, run)
        if let key = key?.key {
            item.keyEquivalent = String(key)
            item.keyEquivalentModifierMask = []
        }
        return item
    }
}

// MARK: - Their buttons

// A part of the bar that opens a menu at the press, as the Mac's own do.
struct MenuPart<Label: View>: View {
    let title: String
    var says: String?
    var tip: String?
    let menu: () -> NSMenu
    // Whether the pointer is on it.
    @ViewBuilder let label: (Bool) -> Label
    @State private var isLit = false

    var body: some View {
        label(isLit).accessibilityHidden(true)
            .overlay { Opener(part: self, isLit: $isLit) }
    }

    private struct Opener: NSViewRepresentable {
        let part: MenuPart
        @Binding var isLit: Bool

        func makeNSView(context: Context) -> MenuOpener { MenuOpener() }

        func updateNSView(_ view: MenuOpener, context: Context) {
            view.menuToOpen = part.menu
            view.onHover = { isLit = $0 }
            view.toolTip = part.tip ?? part.title
            // For VoiceOver the button is its cell.
            view.cell?.setAccessibilityLabel(part.title)
            view.cell?.setAccessibilityValue(part.says)
        }

        func sizeThatFits(
            _ size: ProposedViewSize, nsView: MenuOpener, context: Context
        ) -> CGSize? { size.replacingUnspecifiedDimensions() }
    }
}

// It takes the press and the keyboard, and draws nothing.
final class MenuOpener: NSButton {
    var menuToOpen: () -> NSMenu = { NSMenu() }
    var onHover: (Bool) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        isTransparent = true
        target = self
        action = #selector(opened)
        sendAction(on: .leftMouseDown)
        cell?.setAccessibilityRole(.menuButton)
        addHoverArea(.activeInKeyWindow)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    @objc private func opened() {
        menuToOpen().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
        onHover(false)
    }
}

// View, in the bar of Files and of a commit.
struct ViewMenu: View {
    let page: ReviewPage

    var body: some View {
        MenuPart(title: "View", menu: { FilesMenu.view(page) }) { isLit in
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle((isLit ? SoftLook.strong : SoftLook.second).color)
                .frame(width: 24, height: 24)
                .background(isLit ? Look.hover.color : .clear)
        }
        .fixedSize()
    }
}
