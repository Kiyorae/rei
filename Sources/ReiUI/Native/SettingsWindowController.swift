import AppKit
import ReiCore
import ReiProtocol

final class SettingsWindowController: NSWindowController {
    private let environment: AppEnvironment
    private let sidebar = SettingsSidebarController()
    private let detail: SettingsDetailController
    private let connection: ConnectionPreferencesController
    private let roles: PersonaPreferencesController
    private var isSaving = false

    init(environment: AppEnvironment, tab: ReiSettingsTab) {
        self.environment = environment
        connection = ConnectionPreferencesController(environment: environment)
        roles = PersonaPreferencesController(environment: environment)
        detail = SettingsDetailController(pages: [connection, roles, AboutViewController(environment: environment)])
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Settings"
        window.titleVisibility = .visible
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 780, height: 560)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        super.init(window: window)
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = "settings.native.split"
        let navigation = NSSplitViewItem(sidebarWithViewController: sidebar)
        navigation.minimumThickness = 200
        navigation.maximumThickness = 320
        navigation.holdingPriority = NativeUI.paneHoldingPriority
        navigation.canCollapse = false
        navigation.allowsFullHeightLayout = true
        split.addSplitViewItem(navigation)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 480
        split.addSplitViewItem(detailItem)
        window.contentViewController = split
        sidebar.onSelectionChange = { [weak self] page in
            self?.detail.select(page)
            self?.rebuildKeyLoop(recalculate: false)
        }
        detail.onCancel = { [weak self] in self?.cancel() }
        detail.onSave = { [weak self] in self?.save() }
        detail.onControlsChange = { [weak self] in self?.rebuildKeyLoop(recalculate: false) }
        connection.onVisibilityChange = { [weak self] in self?.rebuildKeyLoop(recalculate: false) }
        select(tab)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(_ tab: ReiSettingsTab) {
        let page: SettingsPage = tab == .connection ? .connection : tab == .roles ? .personas : .about
        sidebar.select(page)
        detail.select(page)
        rebuildKeyLoop()
    }

    private func rebuildKeyLoop(recalculate: Bool = true) {
        guard let window else { return }
        if recalculate { window.recalculateKeyViewLoop() }
        let chain: [NSView] = [sidebar.keyView] + detail.keyViewControls
        guard chain.count > 1 else { return }
        for (index, view) in chain.enumerated() {
            view.nextKeyView = chain[(index + 1) % chain.count]
        }
        if window.initialFirstResponder == nil {
            window.initialFirstResponder = sidebar.keyView
        }
    }

    private func save() {
        if detail.selectedPage == .about {
            cancel()
            return
        }
        guard !isSaving else { return }
        do {
            let settings = try connection.validatedSettings()
            let protocolChoice = connection.protocolChoice
            let activeUser = roles.activeUserID
            let botUser = roles.botUserID
            isSaving = true
            detail.setSaving(true)
            detail.showStatus("Saving…")
            Task {
                defer {
                    isSaving = false
                    detail.setSaving(false)
                }
                environment.settings = settings
                environment.selectedProtocol = protocolChoice
                if let user = activeUser, user != environment.activeUserID { environment.setActiveUser(user) }
                var changed = true
                if let user = botUser, user != environment.botUserID {
                    changed = await environment.setBotUser(user)
                }
                if changed && environment.saveSettings() {
                    close()
                } else {
                    detail.showStatus(environment.lastError ?? "Unable to save settings", isError: true)
                }
            }
        } catch {
            detail.showStatus(error.localizedDescription, isError: true)
        }
    }

    private func cancel() {
        guard !isSaving else { return }
        close()
    }
}

private enum SettingsPage: Int, CaseIterable {
    case connection, personas, about

    var title: String {
        switch self {
        case .connection: "Connection"
        case .personas: "Personas"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .connection: "network"
        case .personas: "person.crop.circle"
        case .about: "info.circle"
        }
    }

    var summary: String {
        switch self {
        case .connection: "Choose a protocol and configure how your bot connects to Rei."
        case .personas: "Choose the identities used for your messages and your bot."
        case .about: "App information, local storage, and open source acknowledgements."
        }
    }
}

private final class SettingsSidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelectionChange: ((SettingsPage) -> Void)?
    private let table = NSTableView()

    var keyView: NSView {
        loadViewIfNeeded()
        return table
    }

    override func loadView() {
        // The split item supplies the native sidebar material, matching the
        // full-height workspace sidebar.
        view = NSView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settingsPage"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 3)
        table.backgroundColor = .clear
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Settings Pages")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])
        table.reloadData()
    }

    func select(_ page: SettingsPage) {
        loadViewIfNeeded()
        table.selectRowIndexes(IndexSet(integer: page.rawValue), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { SettingsPage.allCases.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarTableRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = SettingsPage(rawValue: row) else { return nil }
        let cell = NSTableCellView()
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
        image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        image.contentTintColor = .secondaryLabelColor
        let title = SettingsForm.label(page.title, size: 13)
        cell.imageView = image
        cell.textField = title
        for child in [image, title] {
            child.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(child)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 9),
            title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let page = SettingsPage(rawValue: table.selectedRow) else { return }
        onSelectionChange?(page)
    }
}

private final class SettingsDetailController: NSViewController {
    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onControlsChange: (() -> Void)?
    private(set) var selectedPage: SettingsPage?
    private let pages: [NSViewController]
    private let heading = SettingsForm.label("", size: 20, weight: .semibold)
    private let summary = SettingsForm.supportingLabel("", size: 12)
    private let status = SettingsForm.label("", size: 11)
    private let pageContainer = NSView()
    private let cancel = ActionButton("Cancel") {}
    private let save = ActionButton("Save") {}

    init(pages: [NSViewController]) {
        self.pages = pages
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        cancel.onAction = { [weak self] in self?.onCancel?() }
        cancel.toolTip = "Discard changes"
        cancel.setAccessibilityLabel("Cancel Settings")
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = []
        save.onAction = { [weak self] in self?.onSave?() }
        save.toolTip = "Save settings"
        save.setAccessibilityLabel("Save Settings")
        summary.maximumNumberOfLines = 2
        status.maximumNumberOfLines = 1
        status.lineBreakMode = .byTruncatingTail
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NativeUI.column([heading, summary], spacing: 5)
        let footer = NativeUI.row([status, NativeUI.spacer(), cancel, save], spacing: 8)
        let separator = NSBox()
        separator.boxType = .separator
        for child in [header, pageContainer, separator, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            pageContainer.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            pageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -2),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
            heading.widthAnchor.constraint(equalTo: header.widthAnchor),
            summary.widthAnchor.constraint(equalTo: header.widthAnchor),
        ])
    }

    func select(_ page: SettingsPage) {
        loadViewIfNeeded()
        guard selectedPage != page else { return }
        for child in children {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        let controller = pages[page.rawValue]
        addChild(controller)
        NativeUI.embed(controller.view, in: pageContainer)
        selectedPage = page
        heading.stringValue = page.title
        summary.stringValue = page.summary
        save.title = page == .about ? "Done" : "Save"
        save.setAccessibilityLabel(page == .about ? "Done" : "Save Settings")
        cancel.isHidden = page == .about
        showStatus("")
        view.needsLayout = true
    }

    func showStatus(_ message: String, isError: Bool = false) {
        status.stringValue = isError && !message.isEmpty ? "Error: \(message)" : message
        status.textColor = .labelColor
        status.toolTip = isError ? message : nil
    }

    func setSaving(_ saving: Bool) {
        save.isEnabled = !saving
        cancel.isEnabled = !saving
        view.needsLayout = true
        onControlsChange?()
    }

    var keyViewControls: [NSView] {
        loadViewIfNeeded()
        return interactiveControls(in: view)
    }

    private func interactiveControls(in root: NSView) -> [NSView] {
        var controls: [NSView] = []
        func visit(_ view: NSView) {
            if view.isHiddenOrHasHiddenAncestor || view.alphaValue <= 0 { return }
            if let textView = view as? NSTextView {
                if textView.isEditable, textView.isSelectable, textView.acceptsFirstResponder {
                    controls.append(textView)
                }
                return
            }
            if let control = view as? NSControl {
                if isInteractive(control) { controls.append(control) }
                return
            }
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                visit(document)
                return
            }
            if let stack = view as? NSStackView {
                for child in stack.arrangedSubviews { visit(child) }
                return
            }
            for child in view.subviews { visit(child) }
        }
        visit(root)
        return controls
    }

    private func isInteractive(_ control: NSControl) -> Bool {
        guard control.isEnabled else { return false }
        if let text = control as? NSTextField { return text.isEditable && text.acceptsFirstResponder }
        return control is NSSwitch || control is NSPopUpButton || control is NSButton
    }
}

@MainActor
private enum SettingsForm {
    static let supportingTextColor = NSColor(name: "ReiSettingsSupportingText") { _ in
        NSColor.labelColor.withAlphaComponent(
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.9 : 0.66)
    }

    static func label(_ value: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = .labelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func supportingLabel(
        _ value: String, size: CGFloat = 13, weight: NSFont.Weight = .regular
    ) -> NSTextField {
        let label = label(value, size: size, weight: weight)
        label.textColor = supportingTextColor
        return label
    }

    static func row(_ title: String, _ control: NSControl, description: String? = nil) -> NSView {
        let name = label(title)
        let caption = NativeUI.column([name], spacing: 3)
        if let description { caption.addArrangedSubview(supportingLabel(description, size: 11)) }
        for child in caption.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: caption.widthAnchor).isActive = true
        }
        control.font = .systemFont(ofSize: 13)
        control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        control.setAccessibilityLabel(title)
        let row = NativeUI.row([caption, control], spacing: 16)
        row.edgeInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        NSLayoutConstraint.activate([
            control.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.55),
            control.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        return row
    }

    static func fieldRow(_ title: String, _ field: NSTextField, width: CGFloat = 220) -> NSView {
        let preferredWidth = field.widthAnchor.constraint(equalToConstant: width)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
        let row = row(title, field)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }

    static func compactField(_ title: String, _ field: NSTextField, width: CGFloat? = nil) -> NSView {
        let caption = label(title, size: 11)
        let column = NativeUI.column([caption, field], spacing: 4)
        for child in column.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        if let width {
            column.widthAnchor.constraint(equalToConstant: width).isActive = true
            column.setContentHuggingPriority(.required, for: .horizontal)
        } else {
            column.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        return column
    }

    static func section(_ title: String, _ rows: [NSView]) -> NSView {
        let heading = label(title, size: 11, weight: .semibold)
        let content = NativeUI.column(rows, spacing: 6)
        for row in rows { row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        let section = NativeUI.column([heading, content], spacing: 6)
        heading.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    static func group(_ rows: [NSView]) -> NSView {
        let content = NativeUI.column(rows, spacing: 6)
        for row in rows { row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        return content
    }

    static func page(_ sections: [NSView]) -> NSScrollView {
        let column = NativeUI.column(sections, spacing: 22)
        column.edgeInsets = NSEdgeInsets(top: 2, left: 24, bottom: 24, right: 24)
        for section in sections {
            section.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -48).isActive = true
        }
        return NativeUI.scroll(column)
    }
}

private final class ConnectionPreferencesController: NSViewController, NSTextFieldDelegate, NSTextViewDelegate {
    var onVisibilityChange: (() -> Void)?
    private var settings: ConnectionSettings
    private var selectedProtocol: ProtocolChoice
    private let protocols = ChoiceButton(ProtocolChoice.allCases.map(\.shortDisplayName))
    private let transport = ChoiceButton([])
    private let qqChats = ChoiceButton(["Groups and C2C", "Guild Channels and DMs"])
    private var qqRow: NSView!
    private let host = NativeUI.field("Host")
    private let port = NativeUI.field("Port")
    private let path = NativeUI.field("Path")
    private let resourceHost = NativeUI.field("Resource Host")
    private let token = NSSecureTextField()
    private let applicationID = NativeUI.field("Bot persona ID")
    private let callback = NativeUI.field("http://127.0.0.1:8080/")
    private let verification = NSSecureTextField()
    private let encryption = NSSecureTextField()
    private let authHint = SettingsForm.supportingLabel("", size: 11)
    private var appRow: NSView!
    private var callbackRow: NSView!
    private var verificationRow: NSView!
    private var encryptionRow: NSView!
    private let reconnect = NSSwitch()
    private let reconnectDelay = NativeUI.field("Reconnect Delay")
    private let echo = NSSwitch()
    private let webhooks = NSTextView.scrollableTextView()
    private let endpoint = SettingsForm.supportingLabel("", size: 11)
    private var pathRow: NSView!
    private var resourceRow: NSView!
    private var webhookRow: NSView!
    private var reconnectRow: NSStackView!

    var protocolChoice: ProtocolChoice { selectedProtocol }

    init(environment: AppEnvironment) {
        settings = environment.settings
        selectedProtocol = environment.selectedProtocol
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        host.stringValue = settings.host
        port.stringValue = String(settings.port)
        path.stringValue = settings.path
        resourceHost.stringValue = settings.resourceHost
        token.stringValue = settings.accessToken
        applicationID.stringValue = settings.applicationID
        qqChats.selectItem(at: settings.qqGuildEvents ? 1 : 0)
        callback.stringValue = settings.callbackURL
        verification.stringValue = settings.verificationToken
        encryption.stringValue = settings.encryptKey
        token.placeholderString = "Access Token"
        token.setAccessibilityLabel("Access Token")
        token.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reconnect.state = settings.autoReconnect ? .on : .off
        reconnectDelay.stringValue = String(Int(settings.reconnectInterval))
        echo.state = settings.postSelfEvents ? .on : .off
        reconnect.controlSize = .small
        echo.controlSize = .small
        endpoint.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        endpoint.isSelectable = true
        endpoint.isEditable = false
        endpoint.isBezeled = false
        endpoint.drawsBackground = false
        endpoint.maximumNumberOfLines = 0
        endpoint.lineBreakMode = .byWordWrapping
        endpoint.setAccessibilityLabel("Connection Endpoint")
        let text = webhooks.documentView as! NSTextView
        text.isRichText = false
        text.string = settings.milkyWebhookURLs.joined(separator: "\n")
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.setAccessibilityLabel("WebHook URLs, one per line")
        text.delegate = self
        webhooks.borderType = .bezelBorder
        webhooks.heightAnchor.constraint(equalToConstant: 90).isActive = true
        protocols.selectItem(at: ProtocolChoice.allCases.firstIndex(of: selectedProtocol) ?? 0)
        protocols.onChange = { [weak self] index in
            guard let self else { return }
            selectedProtocol = ProtocolChoice.allCases[index]
            updateTransport()
        }
        transport.onChange = { [weak self] index in
            guard let self else { return }
            settings.transport = selectedProtocol.supportedTransports[index]
            updateTransport()
        }
        for field in [host, port, path, resourceHost, reconnectDelay, applicationID, callback, verification, token] {
            field.delegate = self
        }
        appRow = SettingsForm.fieldRow("Application ID", applicationID)
        qqRow = SettingsForm.row(
            "Conversation Events", qqChats,
            description: "Choose which QQ event family represents activity in the workspace.")
        callbackRow = SettingsForm.fieldRow("Event Callback URL", callback)
        verificationRow = SettingsForm.fieldRow("Verification Token", verification)
        encryptionRow = SettingsForm.fieldRow("Encrypt Key", encryption)
        pathRow = SettingsForm.fieldRow("Path", path)
        resourceRow = SettingsForm.section("Resources", [SettingsForm.fieldRow("Resource Host", resourceHost)])
        webhookRow = SettingsForm.section(
            "Event WebHooks",
            [SettingsForm.supportingLabel("Deliver events to these URLs, one per line.", size: 11), webhooks])
        reconnectRow = NativeUI.column(
            [
                SettingsForm.row(
                    "Reconnect Automatically", reconnect, description: "Reconnect if the connection is interrupted."),
                SettingsForm.fieldRow("Delay (seconds)", reconnectDelay, width: 80),
            ], spacing: 6)
        for child in reconnectRow.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: reconnectRow.widthAnchor).isActive = true
        }
        let hostPort = NativeUI.row(
            [
                SettingsForm.compactField("Host", host),
                SettingsForm.compactField("Port", port, width: 84),
            ], spacing: 12)
        let endpointBlock = NativeUI.column(
            [SettingsForm.label("Endpoint", size: 11), endpoint], spacing: 4)
        for child in endpointBlock.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: endpointBlock.widthAnchor).isActive = true
        }
        view = SettingsForm.page([
            SettingsForm.group([
                SettingsForm.row("Protocol", protocols),
                SettingsForm.row("Connection Mode", transport),
                qqRow,
            ]),
            SettingsForm.section(
                "Address",
                [hostPort, pathRow, endpointBlock]),
            resourceRow, webhookRow,
            SettingsForm.section(
                "Authentication",
                [
                    SettingsForm.fieldRow("Access Token", token),
                    appRow, callbackRow, verificationRow, encryptionRow, authHint,
                ]),
            SettingsForm.section(
                "Behavior",
                [
                    reconnectRow,
                    SettingsForm.row(
                        "Echo Bot-Generated Events", echo,
                        description: "Include the bot's own actions in events. This can create event loops."),
                ]),
        ])
        updateTransport()
    }

    func controlTextDidChange(_ notification: Notification) { updateEndpoint() }
    func textDidChange(_ notification: Notification) { updateEndpoint() }

    private func updateTransport() {
        let modes = selectedProtocol.supportedTransports
        if !modes.contains(settings.transport) { settings.transport = modes[0] }
        transport.removeAllItems()
        transport.addItems(
            withTitles: modes.map { mode in
                switch mode {
                case .webSocketServer: "WebSocket Server"
                case .webSocketClient: "WebSocket Client"
                case .milkyService: "Milky Service"
                case .botAPI: "Local API and Gateway"
                }
            })
        transport.selectItem(at: modes.firstIndex(of: settings.transport) ?? 0)
        transport.toolTip = settings.transport.displayName
        if settings.transport == .webSocketClient {
            path.stringValue = selectedProtocol.resolvingWebSocketClientPath(path.stringValue)
        }
        pathRow.isHidden = settings.transport != .webSocketClient
        resourceRow.isHidden = settings.transport == .milkyService || settings.transport == .botAPI
        let hasCallback = selectedProtocol == .qqOfficial || selectedProtocol == .feishu
        appRow.isHidden = settings.transport != .botAPI
        qqRow.isHidden = selectedProtocol != .qqOfficial
        callbackRow.isHidden = !hasCallback
        verificationRow.isHidden = selectedProtocol != .feishu
        encryptionRow.isHidden = selectedProtocol != .feishu
        switch selectedProtocol {
        case .discord:
            authHint.stringValue =
                "Use a local bot token in Rei and your client. The application ID defaults to the bot persona ID."
        case .qqOfficial, .feishu:
            authHint.stringValue =
                "Enter a local app secret as the access token. The application ID defaults to the bot persona ID. Leave the callback URL empty to use the gateway alone."
        default:
            authHint.stringValue =
                "An empty token disables authentication. Use a token when accepting connections beyond this Mac."
        }
        webhookRow.isHidden = selectedProtocol != .milky
        reconnectRow.isHidden = settings.transport != .webSocketClient
        onVisibilityChange?()
        updateEndpoint()
    }

    private func updateEndpoint() {
        let value: ConnectionSettings
        do { value = try previewSettings() } catch {
            endpoint.stringValue = error.localizedDescription
            return
        }
        if value.transport == .milkyService {
            endpoint.stringValue =
                "API: http://\(value.host):\(value.port)/api/\nEvents: \(value.eventStreamURL?.absoluteString ?? "")"
        } else if value.transport == .botAPI {
            var address = URLComponents()
            address.scheme = "http"
            address.host = value.host
            address.port = Int(value.port)
            address.path = selectedProtocol == .discord ? "/api/v10" : ""
            endpoint.stringValue = "API base: " + (address.string ?? "Invalid address")
        } else {
            endpoint.stringValue =
                value.webSocketURL(defaultPath: selectedProtocol.webSocketClientDefaultPath ?? "/")?.absoluteString
                ?? "Invalid endpoint"
        }
    }

    private func parsedPort() throws -> UInt16 {
        let value = port.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt16(value), number > 0
        else { throw NativeActionError(message: "Port must be a decimal integer between 1 and 65535") }
        return number
    }

    private func previewSettings() throws -> ConnectionSettings {
        var result = settings
        result.port = try parsedPort()
        result.host = host.stringValue
        result.path = path.stringValue
        return result
    }

    func validatedSettings() throws -> ConnectionSettings {
        loadViewIfNeeded()
        var result = settings
        result.port = try parsedPort()
        result.host = host.stringValue
        result.path = path.stringValue
        result.resourceHost = resourceHost.stringValue
        result.accessToken = token.stringValue
        result.applicationID = applicationID.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.callbackURL = callback.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.verificationToken = verification.stringValue
        result.encryptKey = encryption.stringValue
        result.qqGuildEvents = qqChats.indexOfSelectedItem == 1
        if result.transport == .botAPI {
            guard !result.accessToken.isEmpty else {
                throw NativeActionError(message: "Enter a local bot token or app secret.")
            }
            if selectedProtocol != .discord, !result.callbackURL.isEmpty {
                guard ConnectionSettings.webhookEndpoint(for: result.callbackURL) != nil else {
                    throw NativeActionError(message: "Enter an absolute HTTP or HTTPS callback URL.")
                }
                if selectedProtocol == .feishu, result.verificationToken.isEmpty, result.encryptKey.isEmpty {
                    throw NativeActionError(message: "Enter a verification token or encrypt key for Feishu callbacks.")
                }
            }
        }
        result.autoReconnect = reconnect.state == .on
        guard let delay = Double(reconnectDelay.stringValue), delay >= 1, delay <= 60 else {
            throw NativeActionError(message: "Reconnect delay must be between 1 and 60 seconds")
        }
        result.reconnectInterval = delay
        result.postSelfEvents = echo.state == .on
        result.milkyWebhookURLs = (webhooks.documentView as! NSTextView).string.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        if selectedProtocol == .milky, result.milkyWebhookEndpoints == nil {
            throw NativeActionError(message: "WebHook destinations must be absolute HTTP or HTTPS URLs")
        }
        return result
    }
}

private final class PersonaPreferencesController: NSViewController {
    private let environment: AppEnvironment
    private let sender = ChoiceButton([])
    private let bot = ChoiceButton([])
    private var users: [User] = []
    private(set) var activeUserID: User.ID?
    private(set) var botUserID: User.ID?
    private var observation: ModelObservation?

    init(environment: AppEnvironment) {
        self.environment = environment
        activeUserID = environment.activeUserID
        botUserID = environment.botUserID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        sender.onChange = { [weak self] index in
            guard let self else { return }
            activeUserID = index > 0 ? users[index - 1].id : nil
        }
        bot.onChange = { [weak self] index in
            guard let self else { return }
            botUserID = index > 0 ? users[index - 1].id : nil
        }
        let create = ActionButton("New Persona…", symbol: "person.badge.plus") { [weak self] in
            guard let self, let window = view.window else { return }
            PersonaForms.createUser(environment: environment, on: window)
        }
        view = SettingsForm.page([
            SettingsForm.section(
                "Identity Assignment",
                [
                    SettingsForm.row(
                        "Sending Identity", sender, description: "The identity used for your messages and actions."),
                    SettingsForm.row("Bot Account", bot, description: "The account represented by the bot framework."),
                ]),
            SettingsForm.section(
                "Manage Personas",
                [
                    SettingsForm.row(
                        "Local Identities", create,
                        description: "Create a local identity for conversations and events.")
                ]),
        ])
        observation = ModelObservation { [weak self] in self?.refresh() }
    }

    private func refresh() {
        users = environment.users
        for (control, id) in [(sender, activeUserID), (bot, botUserID)] {
            control.removeAllItems()
            control.addItems(withTitles: ["Not Set"] + users.map { $0.displayName + " · " + $0.id })
            control.selectItem(at: users.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0)
        }
    }
}
