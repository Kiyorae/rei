import AppKit
import ReiCore

/// Stacks the conversation transcript and the conversation details view in a single
/// detail pane so the workspace never compresses into a 3-column sandwich.
final class DetailStackController: NSViewController {
    let conversation: ConversationViewController
    let inspector: InspectorViewController
    private(set) var isInspectorVisible = false
    var onVisibilityChange: ((Bool) -> Void)?

    init(conversation: ConversationViewController, inspector: InspectorViewController) {
        self.conversation = conversation
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
        addChild(conversation)
        addChild(inspector)
        NativeUI.embed(conversation.view, in: view)
        NativeUI.embed(inspector.view, in: view)
        inspector.view.wantsLayer = true
        conversation.view.wantsLayer = true
        applyVisibility(animated: false)
    }

    func setInspectorVisible(_ visible: Bool, animated: Bool = true) {
        loadViewIfNeeded()
        guard isInspectorVisible != visible else { return }
        isInspectorVisible = visible
        applyVisibility(animated: animated)
        onVisibilityChange?(visible)
    }

    private func applyVisibility(animated: Bool) {
        let shouldAnimate =
            animated && NSApp.currentEvent?.type != .keyDown
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isInspectorVisible {
            inspector.view.isHidden = false
            inspector.view.alphaValue = 1
            conversation.view.isHidden = true
            if shouldAnimate { PageTransition.animate(inspector.view, style: .push) }
        } else {
            conversation.view.isHidden = false
            conversation.view.alphaValue = 1
            inspector.view.isHidden = true
            if shouldAnimate { PageTransition.animate(conversation.view, style: .pop) }
        }
    }
}

final class WorkspaceViewController: NSSplitViewController {
    let sidebar: SidebarViewController
    let conversation: ConversationViewController
    let inspector: InspectorViewController
    let detailStack: DetailStackController
    let events: TrafficViewController
    let workbench = NSSplitViewController()
    let sidebarItem: NSSplitViewItem
    let eventsItem: NSSplitViewItem
    var onEventsVisibilityChange: ((Bool) -> Void)?
    var onNavigationChange: (() -> Void)?
    private let preferencesPrefix: String
    private var eventsVisibilityObservation: NSKeyValueObservation?

    var isEventsVisible: Bool { !eventsItem.isCollapsed }
    var isInspectorVisible: Bool { detailStack.isInspectorVisible }
    var canNavigateBack: Bool { isInspectorVisible }

    init(environment: AppEnvironment, showcase: ShowcaseSession?) {
        sidebar = SidebarViewController(environment: environment, showcase: showcase)
        conversation = ConversationViewController(environment: environment, showcase: showcase)
        inspector = InspectorViewController(environment: environment)
        detailStack = DetailStackController(conversation: conversation, inspector: inspector)
        events = TrafficViewController(environment: environment)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        eventsItem = NSSplitViewItem(viewController: events)
        preferencesPrefix = showcase == nil ? "workspace.native" : "showcase.native"
        super.init(nibName: nil, bundle: nil)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.autosaveName = preferencesPrefix + ".sidebarSplit"
        sidebarItem.minimumThickness = 230
        sidebarItem.maximumThickness = 400
        sidebarItem.preferredThicknessFraction = 0.22
        sidebarItem.holdingPriority = NativeUI.paneHoldingPriority
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true

        workbench.splitView.isVertical = false
        workbench.splitView.dividerStyle = .thin
        workbench.splitView.autosaveName = preferencesPrefix + ".eventsSplit"
        let detailItem = NSSplitViewItem(viewController: detailStack)
        detailItem.minimumThickness = 320
        eventsItem.minimumThickness = 200
        eventsItem.preferredThicknessFraction = 0.34
        eventsItem.holdingPriority = NativeUI.paneHoldingPriority
        eventsItem.canCollapse = true
        eventsItem.canCollapseFromWindowResize = false
        eventsItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        workbench.addSplitViewItem(detailItem)
        workbench.addSplitViewItem(eventsItem)

        let workbenchItem = NSSplitViewItem(viewController: workbench)
        workbenchItem.minimumThickness = 400
        addSplitViewItem(sidebarItem)
        addSplitViewItem(workbenchItem)
        restorePaneVisibility()
        events.onClose = { [weak self] in self?.setEventsVisible(false) }
        eventsVisibilityObservation = eventsItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                UserDefaults.standard.set(self.isEventsVisible, forKey: self.preferencesPrefix + ".events")
                self.onEventsVisibilityChange?(self.isEventsVisible)
            }
        }
        detailStack.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            UserDefaults.standard.set(visible, forKey: self.preferencesPrefix + ".inspector")
            self.onNavigationChange?()
        }
        inspector.onSectionChange = { [weak self] _ in
            self?.onNavigationChange?()
        }
        sidebar.onSelectChat = { [weak self] _ in
            guard let self, self.isInspectorVisible else { return }
            self.setInspectorVisible(false)
        }
        sidebar.inspect = { [weak self] chat, section in
            self?.showInspector(chat: chat, section: section, environment: environment)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func restorePaneVisibility() {
        sidebarItem.isCollapsed =
            UserDefaults.standard.object(forKey: preferencesPrefix + ".sidebar") as? Bool == false
        let inspectorSaved =
            UserDefaults.standard.object(forKey: preferencesPrefix + ".inspector") as? Bool == true
        detailStack.setInspectorVisible(inspectorSaved, animated: false)
        eventsItem.isCollapsed =
            UserDefaults.standard.object(forKey: preferencesPrefix + ".events") as? Bool != true
    }

    private func setPane(_ item: NSSplitViewItem, visible: Bool) {
        guard item.isCollapsed == visible else { return }
        if NSApp.currentEvent?.type == .keyDown || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            item.isCollapsed = !visible
        } else {
            NativeUI.animate(.movement) { item.animator().isCollapsed = !visible }
        }
    }

    func toggleSidebarPane() {
        setPane(sidebarItem, visible: sidebarItem.isCollapsed)
        UserDefaults.standard.set(!sidebarItem.isCollapsed, forKey: preferencesPrefix + ".sidebar")
    }

    func toggleInspectorPane() {
        if isInspectorVisible {
            setInspectorVisible(false)
        } else {
            inspector.show(section: .overview)
            setInspectorVisible(true)
        }
    }

    func setInspectorVisible(_ visible: Bool) {
        detailStack.setInspectorVisible(visible)
    }

    func navigateBack() {
        guard isInspectorVisible else { return }
        if inspector.popSection() {
            onNavigationChange?()
        } else {
            setInspectorVisible(false)
        }
    }

    func toggleEventsPane() { setEventsVisible(!isEventsVisible) }

    func setEventsVisible(_ visible: Bool) {
        setPane(eventsItem, visible: visible)
    }

    private func showInspector(chat: Chat, section: ConversationInspectorSection, environment: AppEnvironment) {
        environment.selectChat(chat)
        inspector.show(section: section)
        setInspectorVisible(true)
    }
}

final class InspectorViewController: NSViewController {
    private let environment: AppEnvironment
    private let container = NSView()
    private let emptyState = NativeUI.column(spacing: 12)
    private var details: ConversationDetailsController?
    private var displayedChat: Chat?
    private(set) var section: ConversationInspectorSection = .overview
    private var observation: ModelObservation?
    var onSectionChange: ((ConversationInspectorSection) -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = ConversationCanvas()
        NativeUI.embed(container, in: view, respectingSafeArea: true)
        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 32, weight: .light)
        symbol.contentTintColor = .tertiaryLabelColor
        let heading = NativeUI.label("Conversation Details", style: .headline)
        let explanation = NativeUI.label(
            "Select a conversation to inspect its people, files, and settings.", secondary: true)
        explanation.alignment = .center
        for child in [symbol, heading, explanation] { emptyState.addArrangedSubview(child) }
        emptyState.alignment = .centerX
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyState)
        NSLayoutConstraint.activate([
            emptyState.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -24),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -48),
            explanation.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        observation = ModelObservation { [weak self] in self?.refresh() }
    }

    func show(section: ConversationInspectorSection) {
        self.section = section
        loadViewIfNeeded()
        details?.section = section
        refresh()
        onSectionChange?(section)
    }

    /// Pops from a detail sub-section back to `.overview`. Returns `true` if popped,
    /// or `false` if already at `.overview`.
    @discardableResult
    func popSection() -> Bool {
        guard section != .overview else { return false }
        section = .overview
        details?.section = .overview
        onSectionChange?(.overview)
        return true
    }

    private func refresh() {
        if environment.selectedChat != displayedChat {
            displayedChat = environment.selectedChat
            details?.view.removeFromSuperview()
            details?.removeFromParent()
            details = nil
            if let chat = displayedChat {
                let controller = ConversationDetailsController(environment: environment, chat: chat, section: section)
                controller.onSectionChange = { [weak self] updated in
                    self?.section = updated
                    self?.onSectionChange?(updated)
                }
                addChild(controller)
                NativeUI.embed(controller.view, in: container)
                details = controller
            }
        }
        details?.section = section
        emptyState.isHidden = details != nil
    }
}

/// The toolbar supplies the glass. Only the backing tint changes on hover.
final class ContactToolbarView: NSView {
    private let tint = ConversationCanvas()

    init(avatar: NSImageView, title: NSTextField) {
        super.init(frame: .zero)
        tint.wantsLayer = true
        tint.layer?.cornerRadius = 17
        tint.layer?.masksToBounds = true
        tint.alphaValue = 0
        NativeUI.embed(tint, in: self)
        let row = NativeUI.row([avatar, title], spacing: 7)
        row.edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 8)
        NativeUI.embed(row, in: self)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseEntered(with event: NSEvent) {
        NativeUI.animate(.hover) { tint.animator().alphaValue = 0.62 }
    }

    override func mouseExited(with event: NSEvent) {
        NativeUI.animate(.hover) { tint.animator().alphaValue = 0 }
    }
}

final class WorkspaceWindowController: NSWindowController, NSToolbarDelegate, NSMenuDelegate {
    let workspace: WorkspaceViewController
    let environment: AppEnvironment
    let showcase: ShowcaseSession?
    private var settingsController: SettingsWindowController?
    private let contactAvatar = AvatarImageView(name: "Rei", path: nil, size: 30)
    private let contactTitle = NativeUI.label("Rei")
    private weak var backButton: NSButton?
    private weak var copyIDButton: NSButton?
    private weak var eventsButton: NSButton?
    private weak var inspectorButton: NSButton?
    private var copiedReset: Task<Void, Never>?
    private var currentPeerID: String?
    private var observation: ModelObservation?
    private var displayedError: String?

    init(environment: AppEnvironment, showcase: ShowcaseSession?) {
        self.environment = environment
        self.showcase = showcase
        workspace = WorkspaceViewController(environment: environment, showcase: showcase)
        let window = NSWindow(contentViewController: workspace)
        window.styleMask.insert(.fullSizeContentView)
        window.title = "Rei"
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.setContentSize(NSSize(width: 1240, height: 800))
        window.minSize = NSSize(width: 860, height: 600)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.setFrameAutosaveName(showcase == nil ? "ReiMainWindow" : "ReiShowcaseWindow")
        super.init(window: window)
        let toolbar = NSToolbar(identifier: "Workspace")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [.init("contact")]
        window.toolbar = toolbar
        workspace.onEventsVisibilityChange = { [weak self] _ in self?.updateToolbarState() }
        workspace.onNavigationChange = { [weak self] in self?.updateToolbarState() }
        // Restoring window geometry can also restore the split view's saved layout.
        workspace.restorePaneVisibility()
        updateToolbarState()
        workspace.sidebar.createUser = { [weak self] in self?.createUser() }
        workspace.sidebar.addFriend = { [weak self] in self?.addFriend() }
        workspace.sidebar.createGroup = { [weak self] in self?.createGroup() }
        workspace.sidebar.showSettings = { [weak self] in self?.showSettings() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(sheetDidEnd), name: NSWindow.didEndSheetNotification, object: window)
        observation = ModelObservation { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refresh() {
        updateToolbarState()
        showcase?.selectedChatChanged(environment.selectedChat)
        if let error = environment.lastError, displayedError == nil, let window, window.attachedSheet == nil {
            displayedError = error
            let alert = NSAlert(error: NativeActionError(message: error))
            alert.beginSheetModal(for: window) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if environment.lastError == error { environment.lastError = nil }
                    displayedError = nil
                    refresh()
                }
            }
        }
    }

    @objc private func sheetDidEnd(_ notification: Notification) { refresh() }

    private func copyPeerID() {
        guard let id = currentPeerID else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(id, forType: .string) else { return }
        copiedReset?.cancel()
        copyIDButton?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        copiedReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.copyIDButton?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        }
    }

    func showSettings(_ tab: ReiSettingsTab = .connection) {
        if settingsController?.window?.isVisible != true {
            settingsController = SettingsWindowController(environment: environment, tab: tab)
        }
        settingsController?.select(tab)
        settingsController?.showWindow(nil)
    }

    func createUser() { if let window { PersonaForms.createUser(environment: environment, on: window) } }
    func createGroup() { if let window { PersonaForms.createGroup(environment: environment, on: window) } }
    func addFriend() {
        if let window { UserSelectionController(environment: environment, purpose: .friend).present(on: window) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var identifiers: [NSToolbarItem.Identifier] = [
            .init("sidebar"), .init("new"), .sidebarTrackingSeparator,
            .init("back"), .flexibleSpace, .init("contact"), .flexibleSpace,
        ]
        if showcase != nil { identifiers.append(.init("demo")) }
        identifiers += [.init("copyID"), .init("events"), .init("inspector")]
        return identifiers
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        switch identifier.rawValue {
        case "sidebar":
            item.label = "Toggle Sidebar"
            item.view = ActionButton("", symbol: "sidebar.leading") { [weak self] in
                self?.workspace.toggleSidebarPane()
            }
        case "new":
            item.label = "New Persona, Friend or Group"
            let button = ActionButton("", symbol: "square.and.pencil") {}
            button.onAction = { [weak self, weak button] in
                self?.workspace.sidebar.showNewMenu(relativeTo: button)
            }
            item.view = button
        case "back":
            item.label = "Back"
            item.isNavigational = true
            let button = ActionButton("", symbol: "chevron.left") { [weak self] in
                self?.workspace.navigateBack()
            }
            backButton = button
            item.view = button
        case "contact":
            item.label = "Conversation"
            item.visibilityPriority = .high
            contactTitle.font = .systemFont(ofSize: 13, weight: .semibold)
            contactTitle.maximumNumberOfLines = 1
            contactTitle.lineBreakMode = .byTruncatingTail
            contactTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            contactTitle.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
            item.view = ContactToolbarView(avatar: contactAvatar, title: contactTitle)
        case "copyID":
            item.label = "Copy Peer ID"
            let button = ActionButton("", symbol: "doc.on.doc") { [weak self] in
                self?.copyPeerID()
            }
            copyIDButton = button
            item.view = button
        case "inspector":
            item.label = "Conversation Details"
            let button = ActionButton("", symbol: "info.circle") { [weak self] in
                self?.workspace.toggleInspectorPane()
            }
            button.setButtonType(.pushOnPushOff)
            inspectorButton = button
            item.view = button
        case "events":
            item.label = "Toggle Events"
            let button = ActionButton("", symbol: "rectangle.bottomthird.inset.filled") { [weak self] in
                self?.workspace.toggleEventsPane()
            }
            button.setButtonType(.pushOnPushOff)
            eventsButton = button
            item.view = button
        case "demo":
            let demo = NSMenuToolbarItem(itemIdentifier: identifier)
            demo.label = "Demo"
            demo.title = "Demo"
            demo.toolTip = "Demo playback controls"
            demo.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Demo")
            demo.menu = NSMenu(title: "Demo")
            demo.menu.autoenablesItems = false
            demo.menu.delegate = self
            menuNeedsUpdate(demo.menu)
            return demo
        default: return nil
        }
        if let button = item.view as? NSButton {
            button.isBordered = false
            button.imagePosition = button.title.isEmpty ? .imageOnly : .imageLeading
            button.setAccessibilityLabel(item.label)
            button.toolTip = item.label
        }
        updateToolbarState()
        return item
    }

    private func updateToolbarState() {
        let eventsVisible = workspace.isEventsVisible
        eventsButton?.state = eventsVisible ? .on : .off
        eventsButton?.toolTip = eventsVisible ? "Hide Events" : "Show Events"

        let inspectorVisible = workspace.isInspectorVisible
        inspectorButton?.state = inspectorVisible ? .on : .off
        inspectorButton?.toolTip = inspectorVisible ? "Back to Conversation" : "Show Conversation Details"

        backButton?.isEnabled = workspace.canNavigateBack
        backButton?.contentTintColor = workspace.canNavigateBack ? .labelColor : .tertiaryLabelColor
        backButton?.toolTip =
            workspace.inspector.section == .overview ? "Back to Conversation" : "Back to Details"

        let chat = environment.selectedChat
        let chatTitle = chat.map { environment.conversationTitle(for: $0) } ?? "Rei"
        contactTitle.stringValue =
            inspectorVisible && workspace.inspector.section != .overview
            ? workspace.inspector.section.rawValue : chatTitle
        contactTitle.toolTip = chatTitle
        contactAvatar.isHidden = chat == nil
        if let chat {
            contactAvatar.display(
                name: chatTitle, path: environment.conversationAvatar(for: chat), group: chat.scene == .group)
            if inspectorVisible {
                window?.title =
                    workspace.inspector.section == .overview ? chatTitle : workspace.inspector.section.rawValue
                window?.subtitle =
                    workspace.inspector.section == .overview ? "Details · \(chat.peerID)" : chatTitle
            } else {
                window?.title = chatTitle
                window?.subtitle = chat.peerID
            }
            if currentPeerID != chat.peerID {
                currentPeerID = chat.peerID
                copiedReset?.cancel()
                copyIDButton?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            }
            copyIDButton?.isEnabled = true
            copyIDButton?.toolTip = "Copy peer ID " + chat.peerID
        } else {
            currentPeerID = nil
            window?.title = "Rei"
            window?.subtitle = ""
            copyIDButton?.isEnabled = false
            copyIDButton?.toolTip = "Copy Peer ID"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let showcase else { return }
        let state = NSMenuItem(
            title: showcase.isPlaying ? "Demo Playing · Every 4 Seconds" : "Demo Paused", action: nil, keyEquivalent: ""
        )
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(
            ActionMenuItem(showcase.isPlaying ? "Pause Demo" : "Resume Demo") {
                if !showcase.isPlaying { showcase.resumeFollowing() }
                showcase.isPlaying.toggle()
            })
        let follow = ActionMenuItem("Auto-follow") {
            if showcase.isFollowing {
                showcase.isFollowing = false
                showcase.isPlaying = false
            } else {
                showcase.resumeFollowing()
            }
        }
        follow.state = showcase.isFollowing ? .on : .off
        menu.addItem(follow)
        if let error = showcase.errorMessage ?? showcase.connection.errorMessage {
            let item = menu.addItem(withTitle: error, action: nil, keyEquivalent: "")
            item.isEnabled = false
        }
    }
}
