import AppKit
import ReiCore
import ReiProtocol

private struct SidebarItem: Identifiable, Equatable {
    let id: String
    var title: String
    var detail = ""
    var chat: Chat?
    var request: PendingRequest?
    var avatar: String?
    var timestamp: Date?
    var isHeader = false
    var isCurrent = false
}

private final class SidebarSectionView: NSView {
    init(title: String, count: String) {
        super.init(frame: .zero)
        let heading = NativeUI.label(title, secondary: true)
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        let countLabel = NativeUI.label(count, secondary: true)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        let row = NativeUI.row([heading, NativeUI.spacer(), countLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SidebarConversationRow: NSTableCellView {
    static let rowID = NSUserInterfaceItemIdentifier("SidebarConversation")
    private let titleLabel = NativeUI.label("")
    private let previewLabel = NativeUI.label("", style: .caption1, secondary: true)
    private let timeLabel = NativeUI.label("", style: .caption1, secondary: true)
    private let avatar = AvatarImageView(name: "", path: nil, size: 40)
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        redrawOnSystemColorChange()
        identifier = Self.rowID
        for label in [titleLabel, previewLabel, timeLabel] {
            label.isSelectable = false
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        textField = titleLabel
        timeLabel.font = .systemFont(ofSize: 10)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let headline = NativeUI.row([titleLabel, timeLabel], spacing: 4)
        previewLabel.font = .systemFont(ofSize: 12)
        previewLabel.maximumNumberOfLines = 2
        previewLabel.cell?.wraps = true
        previewLabel.lineBreakMode = .byWordWrapping
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NativeUI.column([headline, previewLabel], spacing: 3)
        headline.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        previewLabel.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        let row = NativeUI.row([avatar, labels], spacing: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    // Let the table handle the entire row, including the preview and timestamp.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var isCurrent = false

    override var allowsVibrancy: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered && !isCurrent else { return }
        let rect = bounds.insetBy(dx: 2, dy: 1)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
    }

    func display(_ item: SidebarItem) {
        isCurrent = item.isCurrent
        needsDisplay = true
        titleLabel.font = .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .medium)
        titleLabel.stringValue = item.title
        previewLabel.stringValue = item.detail
        timeLabel.stringValue =
            item.timestamp.map { date in
                if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
                return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
            } ?? ""
        timeLabel.isHidden = item.timestamp == nil
        avatar.display(name: item.title, path: item.avatar, group: item.chat?.scene == .group)
        setAccessibilityLabel(item.title + ". " + item.detail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class SidebarViewController: NSViewController {
    private let environment: AppEnvironment
    private let showcase: ShowcaseSession?
    private let search = SearchField("Search")
    private let connection = ActionButton("Not Connected", action: {})
    private let connectionIndicator = NSImageView()
    private let identity = ActionButton("Sending Identity", action: {})
    private let identityDetail = NativeUI.label("", style: .caption1, secondary: true)
    private let avatarContainer = NSView()
    private var displayedUser: User?
    private let emptyTitle = NativeUI.label("No conversations yet", secondary: true)
    private let emptyDetail = NativeUI.label("Try a different name or ID.", style: .caption1, secondary: true)
    private lazy var emptyState = NativeUI.column([emptyTitle, emptyDetail], spacing: 6)
    private lazy var list = ItemListController<SidebarItem> { table, item in
        if item.isHeader { return SidebarSectionView(title: item.title, count: item.detail) }
        let row =
            table.makeView(withIdentifier: SidebarConversationRow.rowID, owner: nil) as? SidebarConversationRow
            ?? SidebarConversationRow()
        row.display(item)
        return row
    }
    private var query = ""
    private var observation: ModelObservation?
    private let selectionIndicator = SpringSelectionIndicator(showAccentBar: false)
    private var highlightedChatID: String?
    var createUser: (() -> Void)?
    var addFriend: (() -> Void)?
    var createGroup: (() -> Void)?
    var showSettings: (() -> Void)?
    var onSelectChat: ((Chat) -> Void)?
    var inspect: ((Chat, ConversationInspectorSection) -> Void)?

    init(environment: AppEnvironment, showcase: ShowcaseSession?) {
        self.environment = environment
        self.showcase = showcase
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        // Let the split item supply the system glass without layering a
        // second window-background material over its native light response.
        view = NSView()
        search.controlSize = .large
        search.font = .systemFont(ofSize: 14)
        search.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        search.onChange = { [weak self] query in
            self?.query = query
            self?.refresh()
        }
        identity.onAction = { [weak self] in self?.showIdentityMenu() }
        identity.isBordered = false
        identity.alignment = .left
        identity.font = .systemFont(ofSize: 13, weight: .semibold)
        identity.setAccessibilityLabel("Switch Sending Identity")
        identity.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        identity.setContentHuggingPriority(.defaultLow, for: .horizontal)
        identityDetail.font = .systemFont(ofSize: 11)
        identityDetail.maximumNumberOfLines = 1
        identityDetail.lineBreakMode = .byTruncatingTail
        avatarContainer.widthAnchor.constraint(equalToConstant: 36).isActive = true
        avatarContainer.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let accountMenu = ActionButton("", symbol: "chevron.up.chevron.down") { [weak self] in
            self?.showIdentityMenu()
        }
        accountMenu.isBordered = false
        accountMenu.imagePosition = .imageOnly
        accountMenu.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        accountMenu.contentTintColor = .secondaryLabelColor
        accountMenu.setAccessibilityLabel("Account Menu")
        accountMenu.widthAnchor.constraint(equalToConstant: 24).isActive = true
        accountMenu.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let identityLabels = NativeUI.column([identity, identityDetail], spacing: 1)
        identity.widthAnchor.constraint(equalTo: identityLabels.widthAnchor).isActive = true
        identityDetail.widthAnchor.constraint(equalTo: identityLabels.widthAnchor).isActive = true
        let userStatus = NativeUI.row([avatarContainer, identityLabels, accountMenu], spacing: 10)
        userStatus.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 4)
        userStatus.setContentHuggingPriority(.init(1), for: .horizontal)
        userStatus.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        userStatus.setAccessibilityLabel("Current User")

        connection.onAction = { [weak self] in self?.toggleConnection() }
        connection.isBordered = false
        connection.alignment = .left
        connection.font = .systemFont(ofSize: 11, weight: .medium)
        connection.contentTintColor = .secondaryLabelColor
        connection.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        connectionIndicator.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        connectionIndicator.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
        NSLayoutConstraint.activate([
            connectionIndicator.widthAnchor.constraint(equalToConstant: 8),
            connectionIndicator.heightAnchor.constraint(equalToConstant: 8),
        ])
        let settingsButton = ActionButton("", symbol: "gearshape") { [weak self] in
            self?.showSettings?()
        }
        settingsButton.isBordered = false
        settingsButton.imagePosition = .imageOnly
        settingsButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = "Settings (⌘,)"
        settingsButton.setAccessibilityLabel("Open Settings")
        NSLayoutConstraint.activate([
            settingsButton.widthAnchor.constraint(equalToConstant: 24),
            settingsButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        let connectionStatus = NativeUI.row(
            [connectionIndicator, connection, NativeUI.spacer(), settingsButton], spacing: 6)
        let separator = NSBox()
        separator.boxType = .separator
        let footer = NativeUI.column([separator, connectionStatus], spacing: 8)
        for child in footer.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        }
        addChild(list)
        let column = NativeUI.column([search, userStatus, list.view, footer], spacing: 8)
        column.alignment = .centerX
        column.setCustomSpacing(10, after: search)
        column.setCustomSpacing(6, after: userStatus)
        column.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 10, right: 0)
        NativeUI.embed(column, in: view, respectingSafeArea: true)
        for child in column.arrangedSubviews {
            let inset: CGFloat = child === list.view ? 0 : -24
            child.widthAnchor.constraint(equalTo: column.widthAnchor, constant: inset).isActive = true
        }
        list.view.setContentHuggingPriority(.init(1), for: .vertical)
        list.tableView.style = .sourceList
        list.tableView.selectionHighlightStyle = .none
        list.tableView.intercellSpacing = NSSize(width: 0, height: 2)
        list.tableView.setAccessibilityLabel("Conversations")
        list.onSelectionApplied = { [weak self] in self?.updateSelectionIndicator() }
        list.tableView.addSubview(selectionIndicator, positioned: .below, relativeTo: nil)
        list.rowHeight = { $0.isHeader ? 28 : 66 }
        list.allowsSelection = { !$0.isHeader && $0.chat != nil }
        list.onSelect = { [weak self] item in
            self?.updateSelectionIndicator()
            guard let chat = item?.chat else { return }
            self?.environment.selectChat(chat)
            self?.onSelectChat?(chat)
        }
        list.menuForItem = { [weak self] item in self?.menu(for: item) ?? NSMenu() }
        emptyTitle.font = .systemFont(ofSize: 13, weight: .medium)
        emptyTitle.alignment = .center
        emptyDetail.alignment = .center
        emptyDetail.font = .systemFont(ofSize: 12)
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        list.view.addSubview(emptyState)
        NSLayoutConstraint.activate([
            emptyState.leadingAnchor.constraint(equalTo: list.view.leadingAnchor, constant: 8),
            emptyState.trailingAnchor.constraint(equalTo: list.view.trailingAnchor, constant: -8),
            emptyState.topAnchor.constraint(equalTo: list.view.topAnchor, constant: 24),
            emptyTitle.widthAnchor.constraint(equalTo: emptyState.widthAnchor),
            emptyDetail.widthAnchor.constraint(equalTo: emptyState.widthAnchor),
        ])
        observation = ModelObservation { [weak self] in self?.refresh() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateSelectionIndicator()
    }

    private func updateSelectionIndicator() {
        let index = list.tableView.selectedRow
        guard let selectedID = list.selectedID else {
            selectionIndicator.hide()
            highlightedChatID = nil
            return
        }
        let target = list.tableView.frameOfCell(atColumn: 0, row: index).insetBy(dx: 2, dy: 1)
        guard !target.isEmpty else { return }
        if selectionIndicator.superview !== list.tableView {
            list.tableView.addSubview(selectionIndicator, positioned: .below, relativeTo: nil)
        }
        let changed = highlightedChatID != nil && highlightedChatID != selectedID
        highlightedChatID = selectedID
        selectionIndicator.move(to: target, animated: changed)
    }

    private func refresh() {
        var entries: [SidebarItem] = []
        let requests = environment.pendingRequests.filter {
            query.isEmpty || $0.comment.localizedCaseInsensitiveContains(query)
                || environment.displayName(for: $0.requesterID, in: nil).localizedCaseInsensitiveContains(query)
        }
        if !requests.isEmpty {
            entries.append(
                SidebarItem(id: "requests", title: "Requests", detail: String(requests.count), isHeader: true))
            entries += requests.map {
                SidebarItem(
                    id: "request:" + $0.id, title: environment.displayName(for: $0.requesterID, in: nil),
                    detail: $0.comment, request: $0)
            }
        }
        var chats = environment.conversations.map(\.chat)
        if let bot = environment.botUserID {
            for group in environment.groups {
                let chat = Chat(scene: .group, peerID: group.id, selfID: bot)
                if !chats.contains(chat) { chats.append(chat) }
            }
            for user in environment.users {
                if let chat = environment.privateChat(with: user.id), !chats.contains(chat) { chats.append(chat) }
            }
        }
        chats = chats.filter {
            query.isEmpty || environment.conversationTitle(for: $0).localizedCaseInsensitiveContains(query)
                || $0.peerID.localizedCaseInsensitiveContains(query)
        }
        for pinned in [true, false] {
            let values = chats.filter { environment.isPinned($0) == pinned }
            guard !values.isEmpty else { continue }
            entries.append(
                SidebarItem(
                    id: pinned ? "pinned" : "conversations", title: pinned ? "Pinned" : "Conversations",
                    detail: String(values.count), isHeader: true)
            )
            entries += values.map { chat in
                let summary = environment.conversations.first { $0.chat == chat }
                return SidebarItem(
                    id: chat.id, title: environment.conversationTitle(for: chat),
                    detail: summary.map(environment.conversationPreview) ?? "No messages yet", chat: chat,
                    avatar: environment.conversationAvatar(for: chat), timestamp: summary?.lastMessage.time,
                    isCurrent: chat == environment.selectedChat)
            }
        }
        list.update(entries, selection: environment.selectedChat?.id)
        emptyState.isHidden = !entries.isEmpty
        emptyTitle.stringValue = query.isEmpty ? "No conversations yet" : "No results"
        emptyDetail.isHidden = query.isEmpty
        let user = environment.users.first { $0.id == environment.activeUserID }
        identity.title = user?.displayName ?? "Choose a Persona"
        identity.toolTip = user?.sign
        var status = user.map { [environment.botUserID == $0.id ? "Bot" : "Persona", $0.id] } ?? ["No active identity"]
        if let user, let chat = environment.selectedChat, chat.scene == .group,
            let role = environment.role(of: user.id, in: chat.peerID)
        {
            status.append(role.rawValue.capitalized)
        }
        identityDetail.stringValue = status.joined(separator: " · ")
        if displayedUser != user || avatarContainer.subviews.isEmpty {
            displayedUser = user
            for child in avatarContainer.subviews { child.removeFromSuperview() }
            NativeUI.embed(
                AvatarImageView(name: user?.displayName ?? "No active identity", path: user?.avatar, size: 36),
                in: avatarContainer)
        }
        if let showcase {
            connection.title =
                showcase.connection.isActive
                ? "Milky · " + (showcase.connection.roundTripTime.map(Self.duration) ?? "Connected")
                : "Milky · Not Connected"
            connection.toolTip = showcase.connection.errorMessage ?? "Local Milky demo client"
        } else {
            let protocolName = (environment.activeProtocolChoice ?? environment.selectedProtocol).shortDisplayName
            var status = environment.sessionState.displayName
            if case .measured(let duration) = environment.roundTripTimeState { status = Self.duration(duration) }
            connection.title = protocolName + " · " + status
            connection.toolTip = "Connect or disconnect (⇧⌘K)"
        }
        connectionIndicator.contentTintColor =
            (showcase?.connection.isActive ?? environment.sessionState.isActive) ? .systemGreen : .secondaryLabelColor
    }

    func toggleConnection() {
        Task {
            if let showcase {
                await showcase.connection.toggle()
            } else if environment.sessionState.isActive {
                await environment.disconnect()
            } else {
                await environment.connect()
            }
        }
    }

    private func showIdentityMenu() {
        let menu = NSMenu()
        let heading = NSMenuItem(title: "Sending Identity", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        for user in environment.users {
            let item = ActionMenuItem(user.displayName) { [environment] in environment.setActiveUser(user.id) }
            item.state = user.id == environment.activeUserID ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let persona = ActionMenuItem("New Persona…") { [weak self] in self?.createUser?() }
        persona.image = NSImage(systemSymbolName: "person.badge.plus", accessibilityDescription: nil)
        menu.addItem(persona)
        let settings = ActionMenuItem("Settings…") { [weak self] in self?.showSettings?() }
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: identity.bounds.maxY), in: identity)
    }

    private static func duration(_ value: Duration) -> String {
        let parts = value.components
        let milliseconds = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        return "\(Int(milliseconds.rounded())) ms"
    }

    func showNewMenu(relativeTo anchor: NSView? = nil) {
        let menu = NSMenu()
        let persona = ActionMenuItem("New Persona…") { [weak self] in self?.createUser?() }
        persona.image = NSImage(systemSymbolName: "person.badge.plus", accessibilityDescription: nil)
        menu.addItem(persona)
        let friend = ActionMenuItem("Add Friend…") { [weak self] in self?.addFriend?() }
        friend.image = NSImage(systemSymbolName: "person.crop.circle.badge.plus", accessibilityDescription: nil)
        menu.addItem(friend)
        let group = ActionMenuItem("New Group…") { [weak self] in self?.createGroup?() }
        group.image = NSImage(systemSymbolName: "person.2", accessibilityDescription: nil)
        menu.addItem(group)
        if let anchor {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.width - 35, y: view.bounds.height - 35), in: view)
        }
    }

    private func menu(for item: SidebarItem) -> NSMenu {
        let menu = NSMenu()
        if let request = item.request {
            menu.addItem(
                ActionMenuItem("Accept") { [environment] in
                    Task { await environment.resolveRequest(request, approve: true) }
                })
            menu.addItem(
                ActionMenuItem("Decline") { [environment] in
                    Task { await environment.resolveRequest(request, approve: false) }
                })
        }
        guard let chat = item.chat else { return menu }
        menu.addItem(ActionMenuItem("Open Conversation") { [environment] in environment.selectChat(chat) })
        menu.addItem(ActionMenuItem("Conversation Details") { [weak self] in self?.inspect?(chat, .overview) })
        menu.addItem(ActionMenuItem("Shared Content") { [weak self] in self?.inspect?(chat, .files) })
        menu.addItem(ActionMenuItem("Conversation Settings") { [weak self] in self?.inspect?(chat, .settings) })
        menu.addItem(ActionMenuItem("Copy ID") { NativeUI.copy(chat.peerID) })
        if environment.effectiveProtocol == .milky {
            let pinned = environment.isPinned(chat)
            menu.addItem(
                ActionMenuItem(pinned ? "Unpin Conversation" : "Pin Conversation") { [environment] in
                    Task { await environment.setPinned(!pinned, in: chat) }
                })
        }
        if chat.scene == .group {
            menu.addItem(
                ActionMenuItem("Delete Group Chat…") { [weak self] in
                    guard let self else { return }
                    NativeUI.confirm(
                        "Delete \(item.title)?", detail: "This deletes the group, membership and saved history.",
                        button: "Delete Group", on: view.window
                    ) {
                        Task {
                            do { try await self.environment.deleteGroup(chat.peerID) } catch {
                                NativeUI.error(error, on: self.view.window)
                            }
                        }
                    }
                })
        } else if environment.isFriend(chat.peerID) {
            menu.addItem(
                ActionMenuItem("Remove Friend…") { [weak self] in
                    guard let self else { return }
                    NativeUI.confirm(
                        "Remove \(item.title)?",
                        detail: "This removes the friendship. The local persona remains available.",
                        button: "Remove Friend", on: view.window
                    ) {
                        Task {
                            do { try await self.environment.removeFriend(chat.peerID) } catch {
                                NativeUI.error(error, on: self.view.window)
                            }
                        }
                    }
                })
        }
        return menu
    }
}
