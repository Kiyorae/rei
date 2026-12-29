import AppKit
import ReiLogging

final class AboutViewController: NSViewController {
    private static let supportingTextColor = NSColor(name: "ReiAboutSupportingText") { _ in
        NSColor.labelColor.withAlphaComponent(
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.9 : 0.66)
    }

    private let environment: AppEnvironment
    private var licenseWindow: NSWindowController?
    private var privacyWindow: NSWindowController?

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
        let links = [
            link("Project Homepage", "https://github.com/Kiyorae/rei"),
            link("AGPL-3.0", "https://www.gnu.org/licenses/agpl-3.0.html"),
        ]
        let title = SettingsForm.label("Rei for macOS", size: 20, weight: .bold)
        let versionLabel = supportingLabel(build.isEmpty ? version : "Version \(version) (\(build))")
        let description = supportingLabel(
            "A local protocol simulator and conversation workspace for developing and debugging chat bots.",
            style: .caption1)
        description.alignment = .center
        let header = NativeUI.column([logo, title, versionLabel, description, NativeUI.row(links)], spacing: 8)
        description.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
        header.alignment = .centerX
        var sections: [NSView] = [header]
        let crashReporting = NSButton(
            checkboxWithTitle: "Send diagnostics to Sentry", target: self, action: #selector(crashReportingChanged(_:)))
        crashReporting.state = SentryReporting.isEnabled ? .on : .off
        let privacyDetails = ActionButton("Privacy Details…", symbol: "hand.raised") { [weak self] in
            self?.showSentryPrivacyDetails()
        }
        privacyDetails.bezelStyle = .push
        privacyDetails.setAccessibilityLabel("View Sentry Privacy and Redaction Details")
        let toggleRow = NativeUI.row([crashReporting, NativeUI.spacer(), privacyDetails])
        toggleRow.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        var privacyRows: [NSView] = [toggleRow]
        for section in SentryPrivacyManifest.summarySections {
            privacyRows.append(privacySummaryRow(section))
        }
        let privacyCopy = SettingsForm.supportingLabel(SentryPrivacyManifest.footerNote, size: 11)
        sections.append(SettingsForm.section("Privacy", privacyRows, footer: privacyCopy))
        if let url = environment.store.fileURL {
            let row = NativeUI.row([
                NativeUI.label("Conversation data"), NativeUI.spacer(),
                ActionButton("Open Data Folder", symbol: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
            ])
            row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            sections.append(SettingsForm.section("Local Storage", [row]))
        } else {
            let row = NativeUI.row([
                supportingLabel("This workspace stores conversations in memory.", style: .caption1),
                NativeUI.spacer(),
            ])
            row.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
            sections.append(SettingsForm.section("Local Storage", [row]))
        }
        sections.append(
            SettingsForm.section(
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
            license.bezelStyle = .push
            license.setAccessibilityLabel("View " + component.name + " License")
            let title = NativeUI.label(component.title)
            title.font = .systemFont(ofSize: 13)
            let row = NativeUI.row([
                textColumn(
                    [
                        title,
                        supportingLabel(component.purpose, style: .caption1),
                        supportingLabel(component.license, style: .caption1),
                    ], spacing: 2),
                license,
            ])
            row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            return row
        }
        sections.append(SettingsForm.section("Components & Licenses", components))
        view = SettingsForm.page(sections)
    }

    @objc private func crashReportingChanged(_ sender: NSButton) {
        SentryReporting.isEnabled = sender.state == .on
    }

    private func link(_ title: String, _ url: String) -> NSView {
        let button = ActionButton(title, symbol: "arrow.up.right") { NSWorkspace.shared.open(URL(string: url)!) }
        button.bezelStyle = .push
        button.toolTip = url
        return button
    }

    private func supportingLabel(
        _ text: String, style: NSFont.TextStyle = .body
    ) -> NSTextField {
        let label = NativeUI.label(text, style: style)
        label.textColor = Self.supportingTextColor
        label.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        return label
    }

    private func documentationRow(_ title: String, _ url: String) -> NSView {
        let button = link("Open", url)
        button.setAccessibilityLabel("Open " + title + " Documentation")
        let row = NativeUI.row([NativeUI.label(title), NativeUI.spacer(), button])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        return row
    }

    private func textColumn(_ labels: [NSView], spacing: CGFloat = 8) -> NSView {
        let column = NativeUI.column(labels, spacing: spacing)
        column.setContentHuggingPriority(.init(1), for: .horizontal)
        column.setContentCompressionResistancePriority(.init(50), for: .horizontal)
        for label in labels {
            label.setContentCompressionResistancePriority(.init(50), for: .horizontal)
            label.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        return column
    }

    private func privacySummaryRow(_ section: SentryPrivacyManifest.Section) -> NSView {
        let heading = NativeUI.label(section.title)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        var labels: [NSView] = [heading]
        for item in section.items {
            labels.append(supportingLabel("• " + item, style: .caption1))
        }
        let row = NativeUI.row([textColumn(labels, spacing: 3)])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        return row
    }

    private func showSentryPrivacyDetails() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 560), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Sentry Privacy & Redaction Manifest"
        window.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        let editor = scroll.documentView as! NSTextView
        editor.string = SentryPrivacyManifest.formattedDocument
        editor.isEditable = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 18, height: 18)
        window.contentView = scroll
        window.center()
        privacyWindow = NSWindowController(window: window)
        privacyWindow?.showWindow(nil)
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
