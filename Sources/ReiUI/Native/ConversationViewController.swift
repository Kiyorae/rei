import AppKit
import ReiCore

final class ConversationViewController: NSViewController {
    private let environment: AppEnvironment
    private let showcase: ShowcaseSession?
    private let transcriptContainer = NSView()
    private let emptyState = ConversationEmptyView()
    private var emptyStateBottom: NSLayoutConstraint?
    private var transcript: TranscriptController?
    private var composer: ComposerViewController?
    private var displayedChat: Chat?
    private var pendingChat: Chat?
    private var loadingDelay: Task<Void, Never>?
    private let interactionShield = NSView()
    private var sessions: [ComposerDraftKey: ComposerSession] = [:]
    private var observation: ModelObservation?

    init(environment: AppEnvironment, showcase: ShowcaseSession?) {
        self.environment = environment
        self.showcase = showcase
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = ConversationCanvas()
        NativeUI.embed(transcriptContainer, in: view)
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        transcriptContainer.addSubview(emptyState)
        let emptyBottom = emptyState.bottomAnchor.constraint(equalTo: transcriptContainer.bottomAnchor)
        emptyStateBottom = emptyBottom
        NSLayoutConstraint.activate([
            emptyState.leadingAnchor.constraint(equalTo: transcriptContainer.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: transcriptContainer.trailingAnchor),
            emptyState.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            emptyBottom,
        ])
        emptyState.onNewGroup = { [weak self] in
            guard let self, let window = view.window else { return }
            PersonaForms.createGroup(environment: environment, on: window)
        }
        emptyState.onNewConversation = { [weak self] button in self?.showNewConversationMenu(from: button) }
        observation = ModelObservation { [weak self] in self?.refresh() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateOverlayClearance()
    }

    private func updateOverlayClearance() {
        let height: CGFloat
        if let composer {
            let frame = transcriptContainer.convert(composer.view.bounds, from: composer.view)
            height = max(0, frame.maxY - transcriptContainer.bounds.minY)
        } else {
            height = 0
        }
        transcript?.setOverlayHeights(top: view.safeAreaInsets.top, bottom: height)
        if emptyStateBottom?.constant != -height { emptyStateBottom?.constant = -height }
    }

    private func refresh() {
        let chat = environment.selectedChat
        // Keep the last rendered frame only while the new local query starts.
        // The composer switches immediately and the old transcript cannot receive clicks.
        if chat != pendingChat {
            loadingDelay?.cancel()
            pendingChat = chat
            if environment.isLoadingMessages, let chat {
                interactionShield.frame = transcriptContainer.bounds
                interactionShield.autoresizingMask = [.width, .height]
                transcriptContainer.addSubview(interactionShield)
                loadingDelay = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self, self.environment.selectedChat == chat else { return }
                    self.loadingDelay = nil
                    self.refresh()
                }
            } else {
                loadingDelay = nil
            }
        }
        if !environment.isLoadingMessages {
            loadingDelay?.cancel()
            loadingDelay = nil
        }
        if loadingDelay == nil {
            interactionShield.removeFromSuperview()
            refreshTranscript(chat)
        }
        refreshComposer(chat)
        updateOverlayClearance()
    }

    private func refreshTranscript(_ chat: Chat?) {
        if displayedChat != chat {
            displayedChat = chat
            transcript?.view.removeFromSuperview()
            transcript?.removeFromParent()
            transcript = nil
            if let chat {
                let controller = TranscriptController(
                    environment: environment, chat: chat, showcase: showcase,
                    reply: { [weak self] in self?.reply(to: $0, in: chat) },
                    reveal: { [weak environment] id in Task { await environment?.revealMessage(id: id, in: chat) } })
                addChild(controller)
                NativeUI.embed(controller.view, in: transcriptContainer)
                transcript = controller
                let menu = NSMenu()
                menu.addItem(ActionMenuItem("Clear Chat History…") { [weak self] in self?.clearHistory() })
                controller.tableView.menu = menu
            }
        }
        let showsEmptyState = chat == nil || environment.messages.isEmpty
        emptyState.isHidden = !showsEmptyState
        transcript?.view.isHidden = showsEmptyState
        if let chat {
            emptyState.display(
                title: environment.isLoadingMessages
                    ? "Loading conversation…" : "Say hello to \(environment.conversationTitle(for: chat))",
                detail: environment.isLoadingMessages
                    ? "Your messages will appear here." : "Every conversation starts with a message.",
                allowsNewConversation: false)
        } else {
            emptyState.display(
                title: "Start a conversation",
                detail: "",
                allowsNewConversation: true)
        }
        if chat != nil {
            transcript?.update(
                messages: environment.messages, isLoading: environment.isLoadingMessages,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                reveal: environment.messageReveal)
        }
    }

    private func refreshComposer(_ chat: Chat?) {
        if let chat {
            let key = ComposerDraftKey(chat: chat, senderID: environment.activeUserID)
            if composer?.session.key != key {
                if let previous = composer?.session, previous.draft.isEmpty {
                    sessions.removeValue(forKey: previous.key)
                }
                composer?.view.removeFromSuperview()
                composer?.removeFromParent()
                let session = sessions[key] ?? ComposerSession(key: key)
                sessions[key] = session
                let controller = ComposerViewController(environment: environment, session: session)
                addChild(controller)
                controller.onLayout = { [weak self] in self?.updateOverlayClearance() }
                controller.view.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(controller.view)
                let guide = view.safeAreaLayoutGuide
                controller.limitEditorHeight(to: guide.heightAnchor)
                let width = controller.view.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -48)
                // Fill available space without pushing the panes or the window around.
                width.priority = .init(450)
                NSLayoutConstraint.activate([
                    width,
                    controller.view.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -48),
                    controller.view.widthAnchor.constraint(lessThanOrEqualToConstant: 820),
                    controller.view.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
                    controller.view.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
                    controller.view.topAnchor.constraint(
                        greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
                ])
                composer = controller
            }
        } else {
            composer?.view.removeFromSuperview()
            composer?.removeFromParent()
            composer = nil
        }
    }

    private func showNewConversationMenu(from button: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for user in environment.users where environment.privateChat(with: user.id) != nil {
            menu.addItem(
                ActionMenuItem(user.displayName) { [environment] in environment.openPrivateChat(with: user.id) })
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(
            ActionMenuItem("New Persona…") { [weak self] in
                guard let self, let window = view.window else { return }
                PersonaForms.createUser(environment: environment, on: window)
            })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    private func reply(to message: Message, in chat: Chat) {
        guard !message.isRecalled, environment.canInteract(in: chat) else { return }
        let key = ComposerDraftKey(chat: chat, senderID: environment.activeUserID)
        let session = sessions[key] ?? ComposerSession(key: key)
        guard !session.draft.isSending else { return }
        sessions[key] = session
        session.draft.replyTo = message.id
        session.draft.focusRequest = UUID()
    }

    func clearHistory() {
        guard let chat = environment.selectedChat else { return }
        NativeUI.confirm(
            "Clear all messages in \(environment.conversationTitle(for: chat))?",
            detail: "This permanently deletes the saved messages. The conversation remains available.",
            button: "Clear Chat History", on: view.window
        ) { [environment, weak self] in
            Task { [environment, weak self] in
                do { try await environment.clearMessageHistory(in: chat) } catch {
                    NativeUI.error(error, on: self?.view.window)
                }
            }
        }
    }
}

private final class ConversationEmptyView: NSView {
    var onNewGroup: (() -> Void)?
    private lazy var newGroup = ActionButton("New Group", symbol: "person.2.fill") { [weak self] in
        self?.onNewGroup?()
    }
    private lazy var actions = NativeUI.row([newGroup, newConversation], spacing: 10)
    var onNewConversation: ((NSButton) -> Void)?
    private let symbol = ConversationArtwork()
    private let title = NativeUI.label("")
    private let detail = NativeUI.label("", secondary: true)
    private lazy var newConversation: ActionButton = ActionButton("New Chat", symbol: "square.and.pencil") {
        [weak self] in
        guard let self else { return }
        onNewConversation?(newConversation)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        title.font = .systemFont(ofSize: 26, weight: .bold)
        title.alignment = .center
        detail.font = .systemFont(ofSize: 13)
        detail.alignment = .center
        newGroup.bezelColor = .controlAccentColor
        newGroup.controlSize = .large
        newConversation.controlSize = .large
        let column = NativeUI.column([symbol, title, detail, actions], spacing: 16)
        column.alignment = .centerX
        column.setCustomSpacing(24, after: symbol)
        column.setCustomSpacing(24, after: detail)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -64),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            title.widthAnchor.constraint(equalTo: column.widthAnchor),
            detail.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        symbol.isHidden = newSize.height < (actions.isHidden ? 230 : 260)
        detail.isHidden = detail.stringValue.isEmpty || newSize.height < 112
        title.isHidden = newSize.height < 48
    }

    func display(title: String, detail: String, allowsNewConversation: Bool) {
        self.title.stringValue = title
        self.detail.stringValue = detail
        self.detail.isHidden = detail.isEmpty || bounds.height < 112
        actions.isHidden = !allowsNewConversation
    }
}
