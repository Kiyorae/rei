import AppKit

final class AboutViewController: NSViewController {
    private static let supportingTextColor = NSColor(name: "ReiAboutSupportingText") { _ in
        NSColor.labelColor.withAlphaComponent(
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.9 : 0.66)
    }

    private let environment: AppEnvironment
    private var licenseWindow: NSWindowController?

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let logo = LogoSpinButton()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let appName = NativeUI.label("Rei for macOS")
        appName.font = .systemFont(ofSize: 17, weight: .semibold)
        let hero = NativeUI.row([
            logo,
            textColumn(
                [
                    appName,
                    supportingLabel("Version \(version) (\(build))"),
                    supportingLabel("AppKit · SwiftData", style: .caption1),
                    NativeUI.label(
                        "A local protocol simulator and conversation workspace for developing and debugging chat bots."),
                ], spacing: 3),
        ])
        let links = NativeUI.row([
            link("Project Homepage", "https://github.com/Kiyorae/rei"),
            link("AGPL-3.0", "https://www.gnu.org/licenses/agpl-3.0.html"), NativeUI.spacer(),
        ])
        let intro = NativeUI.column([hero, links], spacing: 10)
        for child in intro.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: intro.widthAnchor).isActive = true
        }
        var sections: [NSView] = [intro]
        if let url = environment.store.fileURL {
            sections.append(
                contentSection(
                    "Local Storage",
                    [
                        NativeUI.row([
                            NativeUI.label("Conversation data"), NativeUI.spacer(),
                            ActionButton("Open Data Folder", symbol: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            },
                        ])
                    ]))
        } else {
            sections.append(
                contentSection(
                    "Local Storage",
                    [
                        supportingLabel("This workspace stores conversations in memory.", style: .caption1)
                    ]))
        }
        sections.append(
            contentSection(
                "Protocol Documentation",
                [
                    documentationRow("OneBot V11", "https://11.onebot.dev/"),
                    documentationRow("OneBot V12", "https://12.onebot.dev/"),
                    documentationRow("Milky 1.3", "https://milky.ntqqrev.org/"),
                    documentationRow("QQ Official", "https://bot.q.qq.com/wiki/"),
                    documentationRow("Discord", "https://docs.discord.com/developers/intro"),
                    documentationRow("Feishu", "https://open.feishu.cn/document/"),
                ]))
        let components = ComponentAcknowledgement.bundled.map { component in
            let license = ActionButton("View License") { [weak self] in self?.showLicense(component) }
            license.setAccessibilityLabel("View " + component.name + " License")
            let title = NativeUI.label(component.title)
            title.font = .systemFont(ofSize: 13)
            return NativeUI.row([
                textColumn(
                    [
                        title,
                        supportingLabel(component.purpose, style: .caption1),
                        supportingLabel(component.license, style: .caption1),
                    ], spacing: 2),
                license,
            ])
        }
        sections.append(contentSection("Components & Licenses", components))
        let column = NativeUI.column(sections, spacing: 22)
        column.edgeInsets = NSEdgeInsets(top: 2, left: 24, bottom: 24, right: 24)
        for child in column.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -48).isActive = true
        }
        view = NativeUI.scroll(column)
    }

    private func link(_ title: String, _ url: String) -> NSView {
        let button = ActionButton(title, symbol: "arrow.up.right") { NSWorkspace.shared.open(URL(string: url)!) }
        button.toolTip = url
        return button
    }

    private func supportingLabel(
        _ text: String, style: NSFont.TextStyle = .body
    ) -> NSTextField {
        let label = NativeUI.label(text, style: style)
        label.textColor = Self.supportingTextColor
        return label
    }

    private func documentationRow(_ title: String, _ url: String) -> NSView {
        let button = link("Open", url)
        button.setAccessibilityLabel("Open " + title + " Documentation")
        return NativeUI.row([NativeUI.label(title), NativeUI.spacer(), button])
    }

    private func contentSection(_ title: String, _ rows: [NSView]) -> NSView {
        let heading = NativeUI.label(title)
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        let section = NativeUI.column([heading] + rows, spacing: 6)
        for row in [heading] + rows {
            row.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        }
        return section
    }

    private func textColumn(_ labels: [NSView], spacing: CGFloat = 8) -> NSView {
        let column = NativeUI.column(labels, spacing: spacing)
        column.setContentHuggingPriority(.init(1), for: .horizontal)
        column.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in labels { label.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return column
    }

    private func showLicense(_ component: ComponentAcknowledgement) {
        guard component.licenseURL.isFileURL else {
            NSWorkspace.shared.open(component.licenseURL)
            return
        }
        do {
            let text = try String(contentsOf: component.licenseURL, encoding: .utf8)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 560), styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false)
            window.title = component.title + " · License"
            window.isReleasedWhenClosed = false
            let scroll = NSTextView.scrollableTextView()
            let editor = scroll.documentView as! NSTextView
            editor.string = text
            editor.isEditable = false
            editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            editor.textContainerInset = NSSize(width: 18, height: 18)
            window.contentView = scroll
            window.center()
            licenseWindow = NSWindowController(window: window)
            licenseWindow?.showWindow(nil)
        } catch { NativeUI.error(error, on: view.window) }
    }
}
