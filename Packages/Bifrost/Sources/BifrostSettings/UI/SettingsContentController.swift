// The right side of the Settings window: the title, Back when a link led here, and the page or the
// results of a search (SettingsResultsView). A page that has shown stays there, hidden, so its
// scroll place and what's typed in it are as you left them when you come back.
import AppKit
import BifrostFoundation
import BifrostLook
import SwiftUI

@MainActor
final class SettingsContentController: NSViewController {
    private let model: SettingsModel
    let strip = SettingsTitleStrip()
    let back = SettingsRowButton(.back)
    private lazy var backHeight = back.heightAnchor.constraint(
        equalToConstant: SettingsLook.backHeight)
    let results: NSHostingView<SettingsResultsView>
    private let body = NSView()
    private(set) var pages: [SettingsPage: NSHostingView<SettingsPageView>] = [:]
    private var said = ""

    init(model: SettingsModel) {
        self.model = model
        results = NSHostingView(rootView: SettingsResultsView(model: model))
        results.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        back.target = self
        back.action = #selector(goBack)
        // A stack closes the gap when Back isn't there.
        let stack = NSStackView(views: [strip, back, body])
        stack.orientation = .vertical
        stack.spacing = 0
        body.setContentHuggingPriority(.init(1), for: .vertical)
        body.fill(with: results)
        let root = SettingsSurface(Look.page)
        root.fill(with: stack)
        for part in [strip, back, body] {
            part.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        strip.heightAnchor.constraint(equalToConstant: SettingsLook.titleHeight).isActive = true
        backHeight.isActive = true
        view = root
    }

    func show(
        _ page: SettingsPage, results found: [SettingsEntry]?, query: String, back title: String?,
        style: PanelStyle
    ) {
        loadViewIfNeeded()
        let isSearch = !query.trimmed().isEmpty
        strip.title.stringValue =
            found.map {
                isSearch ? SettingsFinder.titleText($0.count) : SettingsNavigator.changesTitle
            } ?? page.title
        strip.title.font = Fonts.look(.heading, metrics: style.metrics)
        back.font = Fonts.look(.name, metrics: style.metrics)
        backHeight.constant = style.points(SettingsLook.backHeight)
        back.isHidden = title == nil
        back.title = title ?? ""
        back.setAccessibilityLabel(title.map { "Back to \($0)" })
        results.isHidden = found == nil
        // The button of the list has said how many there are.
        announce(isSearch ? SettingsFinder.countText(found, query) : "")
        // The page is made even when a search shows, as a result can lead into it at once.
        let shown = pages[page] ?? makePage(page)
        for (_, host) in pages { host.isHidden = found != nil || host !== shown }
        if page == .sessions {
            model.live.readOnce(.live)
            model.live.readOnce(.skills)
        }
    }

    private func makePage(_ page: SettingsPage) -> NSHostingView<SettingsPageView> {
        let host = NSHostingView(rootView: SettingsPageView(model: model, page: page))
        host.sizingOptions = []
        body.fill(with: host)
        pages[page] = host
        return host
    }

    // Each text once, for a screen reader.
    private func announce(_ text: String) {
        guard text != said else { return }
        said = text
        if !text.isEmpty { model.announce(text) }
    }

    @objc private func goBack() { model.navigator.back() }
}
