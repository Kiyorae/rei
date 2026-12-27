import AppKit
import ReiCore
import ReiProtocol

final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    private let environment: AppEnvironment
    private let detail: SettingsDetailController
    private let connection: ConnectionPreferencesController
    private let roles: PersonaPreferencesController
    private let initialDemoMode: Bool
    private let onDemoModeChange: ((Bool) -> Void)?
    private var isSaving = false

    init(
        environment: AppEnvironment, tab: ReiSettingsTab, isDemoMode: Bool = false,
        onDemoModeChange: ((Bool) -> Void)? = nil
    ) {
        self.environment = environment
        self.initialDemoMode = isDemoMode
        self.onDemoModeChange = onDemoModeChange
        connection = ConnectionPreferencesController(environment: environment, isDemoMode: isDemoMode)
        roles = PersonaPreferencesController(environment: environment)
        detail = SettingsDetailController(pages: [connection, roles, AboutViewController(environment: environment)])
        let initialSize = NSSize(width: 620, height: 720)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Settings"
        window.titleVisibility = .visible
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 540, height: 480)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .preference
        super.init(window: window)
        window.contentViewController = detail
        let toolbar = NSToolbar(identifier: "ReiPreferences")
        toolbar.displayMode = .iconAndLabel
        toolbar.delegate = self
        window.toolbar = toolbar
        detail.onCancel = { [weak self] in self?.cancel() }
        detail.onSave = { [weak self] in self?.save() }
        detail.onControlsChange = { [weak self] in self?.rebuildKeyLoop(recalculate: false) }
        connection.onVisibilityChange = { [weak self] in self?.rebuildKeyLoop(recalculate: false) }
        select(tab)
        window.setContentSize(initialSize)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(_ tab: ReiSettingsTab) {
        let page: SettingsPage = tab == .connection ? .connection : tab == .roles ? .personas : .about
        show(page)
    }

    private func show(_ page: SettingsPage) {
        window?.title = page.title
        window?.toolbar?.selectedItemIdentifier = page.identifier
        detail.select(page)
        rebuildKeyLoop()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + toolbarSelectableItemIdentifiers(toolbar) + [.flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPage.allCases.map(\.identifier)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let page = SettingsPage.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = page.title
        item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
        item.target = self
        item.action = #selector(choosePage(_:))
        return item
    }

    @objc private func choosePage(_ sender: NSToolbarItem) {
        guard let page = SettingsPage.allCases.first(where: { $0.identifier == sender.itemIdentifier }) else { return }
        show(page)
    }

    private func rebuildKeyLoop(recalculate: Bool = true) {
        guard let window else { return }
        if recalculate { window.recalculateKeyViewLoop() }
        let chain = detail.keyViewControls
        for (index, view) in chain.enumerated() {
            view.nextKeyView = chain[(index + 1) % chain.count]
        }
        window.initialFirstResponder = chain.first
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
            let demoMode = connection.isDemoMode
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
                    if demoMode != initialDemoMode {
                        onDemoModeChange?(demoMode)
                    }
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
        case .personas: "person.2"
        case .about: "info.circle"
        }
    }

    var identifier: NSToolbarItem.Identifier { .init("settings.\(self)") }
}

private final class SettingsDetailController: NSViewController {
    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onControlsChange: (() -> Void)?
    private(set) var selectedPage: SettingsPage?
    private let pages: [NSViewController]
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
        view = ConversationCanvas()
        cancel.bezelStyle = .push
        save.bezelStyle = .push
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
        status.maximumNumberOfLines = 1
        status.lineBreakMode = .byTruncatingTail
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = NativeUI.row([status, NativeUI.spacer(), cancel, save], spacing: 8)
        let separator = NSBox()
        separator.boxType = .separator
        for child in [pageContainer, separator, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            pageContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            pageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])
    }

    func select(_ page: SettingsPage) {
        loadViewIfNeeded()
        guard selectedPage != page else { return }
        let previous = selectedPage
        for child in children {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        let controller = pages[page.rawValue]
        addChild(controller)
        NativeUI.embed(controller.view, in: pageContainer)
        selectedPage = page
        save.title = page == .about ? "Done" : "Save"
        save.setAccessibilityLabel(page == .about ? "Done" : "Save Settings")
        cancel.isHidden = page == .about
        showStatus("")
        view.needsLayout = true
        if let previous {
            let style: PageTransition = page.rawValue > previous.rawValue ? .push : .pop
            PageTransition.animate(controller.view, style: style)
        }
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
enum SettingsForm {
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

    static func aligned(_ title: String, _ content: NSView) -> NSView {
        let name = label(title)
        name.alignment = .right
        let row = NativeUI.row([name, content], spacing: 10)
        name.widthAnchor.constraint(equalToConstant: 164).isActive = true
        return row
    }

    static func row(_ title: String, _ control: NSControl, description: String? = nil) -> NSView {
        control.font = .systemFont(ofSize: 13)
        control.setAccessibilityLabel(title)
        if let popup = control as? NSPopUpButton {
            popup.bezelStyle = .push
            popup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        }
        let line = NativeUI.row([control, NativeUI.spacer()], spacing: 0)
        let field = aligned(title, line)
        guard let description else { return field }
        return group([field, aligned("", supportingLabel(description, size: 11))], spacing: 3)
    }

    static func fieldRow(_ title: String, _ field: NSTextField, width: CGFloat = 240) -> NSView {
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row(title, field)
    }

    static func section(_ title: String, _ rows: [NSView]) -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        let heading = label(title, size: 12, weight: .semibold)
        return group([separator, heading] + rows, spacing: 7)
    }

    static func group(_ rows: [NSView], spacing: CGFloat = 9) -> NSStackView {
        let stack = NativeUI.column(rows, spacing: spacing)
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    static func page(_ sections: [NSView]) -> NSScrollView {
        let column = NativeUI.column(sections, spacing: 14)
        column.edgeInsets = NSEdgeInsets(top: 14, left: 24, bottom: 16, right: 24)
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
    private let reconnect = NSButton(checkboxWithTitle: "Reconnect automatically", target: nil, action: nil)
    private let reconnectDelay = NativeUI.field("Reconnect Delay")
    private let echo = NSButton(checkboxWithTitle: "Include bot-generated events", target: nil, action: nil)
    private let demoModeSwitch = NSButton(checkboxWithTitle: "Demo mode", target: nil, action: nil)
    private let initialDemoMode: Bool
    private let webhooks = NSTextView.scrollableTextView()
    private let endpoint = SettingsForm.supportingLabel("", size: 11)
    private var pathRow: NSView!
    private var resourceRow: NSView!
    private var webhookRow: NSView!
    private var reconnectRow: NSStackView!

    var protocolChoice: ProtocolChoice { selectedProtocol }
    var isDemoMode: Bool { demoModeSwitch.state == .on }

    init(environment: AppEnvironment, isDemoMode: Bool = false) {
        settings = environment.settings
        selectedProtocol = environment.selectedProtocol
        initialDemoMode = isDemoMode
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
        demoModeSwitch.state = initialDemoMode ? .on : .off
        echo.toolTip = "Including the bot’s own actions can create event loops."
        demoModeSwitch.toolTip = "Use an in-memory workspace with simulated conversations and events."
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
        webhooks.heightAnchor.constraint(equalToConstant: 56).isActive = true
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
            [
                SettingsForm.aligned("URLs", webhooks),
                SettingsForm.aligned("", SettingsForm.supportingLabel("Enter one URL per line.", size: 11)),
            ])
        reconnectRow = NativeUI.column(
            [
                SettingsForm.aligned("", reconnect),
                SettingsForm.fieldRow("Delay (seconds)", reconnectDelay, width: 80),
            ], spacing: 6)
        for child in reconnectRow.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: reconnectRow.widthAnchor).isActive = true
        }
        host.setAccessibilityLabel("Host")
        port.setAccessibilityLabel("Port")
        port.widthAnchor.constraint(equalToConstant: 76).isActive = true
        host.setContentHuggingPriority(.init(1), for: .horizontal)
        let hostPort = SettingsForm.aligned(
            "Host", NativeUI.row([host, SettingsForm.label("Port"), port], spacing: 8))
        let endpointBlock = SettingsForm.aligned("Endpoint", endpoint)
        let authHintRow = SettingsForm.aligned("", authHint)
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
                    appRow, callbackRow, verificationRow, encryptionRow, authHintRow,
                ]),
            SettingsForm.section(
                "Behavior",
                [
                    reconnectRow,
                    SettingsForm.aligned("", echo),
                    SettingsForm.aligned("", demoModeSwitch),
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
    private let avatar = AvatarImageView(name: "?", path: nil, size: 82)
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
            updateAvatar()
        }
        bot.onChange = { [weak self] index in
            guard let self else { return }
            botUserID = index > 0 ? users[index - 1].id : nil
        }
        let create = ActionButton("New Persona…", symbol: "person.badge.plus") { [weak self] in
            guard let self, let window = view.window else { return }
            PersonaForms.createUser(environment: environment, on: window)
        }
        create.bezelStyle = .push
        let portrait = NativeUI.row([NativeUI.spacer(), avatar, NativeUI.spacer()])
        avatar.centerXAnchor.constraint(equalTo: portrait.centerXAnchor).isActive = true
        view = SettingsForm.page([
            portrait,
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

    private func updateAvatar() {
        let user = users.first { $0.id == activeUserID }
        avatar.display(name: user?.displayName ?? "?", path: user?.avatar, group: false)
    }

    private func refresh() {
        users = environment.users
        updateAvatar()
        for (control, id) in [(sender, activeUserID), (bot, botUserID)] {
            control.removeAllItems()
            control.addItems(withTitles: ["Not Set"] + users.map { $0.displayName + " · " + $0.id })
            control.selectItem(at: users.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0)
        }
    }
}
