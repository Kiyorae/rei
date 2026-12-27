import AppKit
import QuartzCore
import ReiCore

private final class ChatBubble: WorkspaceDrawingView {
    let outgoing: Bool
    let solid: Bool
    var showsTail = true { didSet { needsDisplay = true } }

    init(outgoing: Bool, solid: Bool) {
        self.outgoing = outgoing
        self.solid = solid
        super.init(frame: .zero)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill =
            solid
            ? NSColor(srgbRed: 0.02, green: 0.42, blue: 0.91, alpha: 1)
            : outgoing ? WorkspaceStyle.tint(0.18) : NSColor(white: dark ? 0.23 : 0.91, alpha: 1)
        fill.setFill()
        let width = bounds.width
        let body = NSRect(x: outgoing ? 0 : 6, y: 0, width: max(0, width - 6), height: bounds.height)
        let radius = min(17, body.height / 2, body.width / 2)
        NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).fill()
        guard showsTail else { return }
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: outgoing ? width - x : x, y: y)
        }
        let tail = NSBezierPath()
        tail.move(to: point(6, 17))
        tail.curve(to: point(0, 1), controlPoint1: point(6, 8), controlPoint2: point(5, 4))
        tail.curve(to: point(17, 6), controlPoint1: point(6, 1), controlPoint2: point(12, 2))
        tail.line(to: point(17, 17))
        tail.close()
        tail.fill()
    }
}

final class MessageBubbleRow: NSView {
    var onSizeChange: (() -> Void)?
    private var presentation: TranscriptRowContent?
    private var renderedContent: [MessageSegment]?
    private var renderedID: Message.ID?
    private var renderedRecalled = false
    private var renderedOutgoing = false
    private let heading = NativeUI.label("", style: .caption1, secondary: true)
    private let reactions = NativeUI.row([])
    private weak var bubble: ChatBubble?
    private weak var senderAvatar: AvatarImageView?
    private var topSpacing: NSLayoutConstraint?
    private var bottomSpacing: NSLayoutConstraint?
    private var observation: ModelObservation?
    private var reactionMessageID: Message.ID?
    private var displayedReactions: [MessageReaction] = []

    func display(_ presentation: TranscriptRowContent) {
        self.presentation = presentation
        if observation == nil {
            observation = ModelObservation { [weak self] in self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        guard let presentation else { return }
        let message = presentation.message
        let environment = presentation.environment
        let outgoing = message.senderID == environment.activeUserID
        let name = environment.displayName(for: message.senderID, in: presentation.chat)
        let role = message.scene == .group ? environment.role(of: message.senderID, in: message.peerID) : nil
        heading.stringValue =
            name + "  " + message.time.formatted(date: .omitted, time: .shortened)
            + (role == .owner ? "  Owner" : role == .admin ? "  Admin" : "")
            + (message.editedAt == nil ? "" : "  Edited")
        toolTip = heading.stringValue
        heading.isHidden = (outgoing || message.scene != .group || !presentation.startsGroup) && message.editedAt == nil
        if renderedID != message.id || renderedContent != message.content || renderedRecalled != message.isRecalled
            || renderedOutgoing != outgoing
        {
            renderedID = message.id
            renderedContent = message.content
            renderedRecalled = message.isRecalled
            renderedOutgoing = outgoing
            rebuild(presentation, name: name, outgoing: outgoing)
        }
        bubble?.showsTail = presentation.endsGroup
        senderAvatar?.alphaValue = presentation.endsGroup ? 1 : 0
        topSpacing?.constant = presentation.startsGroup ? 4 : 1
        bottomSpacing?.constant = presentation.endsGroup ? -4 : -1
        let reactionButtons: [NSView] =
            environment.supportsReactions(in: presentation.chat) && !message.isRecalled
            ? message.reactions.map { item in
                let selected = environment.activeUserID.map(item.userIDs.contains) ?? false
                let button = ActionButton("\(ReactionChoice.label(for: item.reaction)) \(item.userIDs.count)") {
                    Task { await environment.setReaction(item.reaction, on: message, added: !selected) }
                }
                button.bezelStyle = .inline
                button.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
                button.isEnabled = environment.canInteract(in: presentation.chat)
                button.toolTip = item.userIDs.sorted().map { environment.displayName(for: $0, in: presentation.chat) }
                    .joined(separator: ", ")
                return button
            } : []
        NativeUI.replace(reactions, with: reactionButtons)
        reactions.isHidden = reactionButtons.isEmpty
        if reactionMessageID == message.id, displayedReactions != message.reactions,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        {
            reactions.wantsLayer = true
            let transition = CATransition()
            transition.type = .push
            transition.subtype = .fromTop
            transition.duration = NativeUI.Motion.entrance.duration
            transition.timingFunction = NativeUI.Motion.entrance.curve
            reactions.layer?.add(transition, forKey: "reactionCount")
        }
        reactionMessageID = message.id
        displayedReactions = message.reactions
        menu = actions(for: presentation)
    }

    private func rebuild(_ presentation: TranscriptRowContent, name: String, outgoing: Bool) {
        for view in subviews { view.removeFromSuperview() }
        let message = presentation.message
        let environment = presentation.environment
        // Rich blocks have their own semantic colors and need a neutral surface.
        let solid =
            outgoing && !message.isRecalled
            && message.content.allSatisfy { segment in
                switch segment {
                case .text(let text): !text.contains("://") && !text.contains("```") && !text.contains("](")
                case .mention, .face: true
                default: false
                }
            }
        let content: NSView
        if message.isRecalled {
            content = NativeUI.label(
                "Message recalled by "
                    + environment.displayName(for: message.recalledBy ?? message.senderID, in: presentation.chat),
                style: .callout, secondary: true)
        } else {
            let segments = MessageSegmentsContentView(
                message.content, environment: environment, chat: presentation.chat, reveal: presentation.reveal,
                onBlue: solid)
            segments.onSizeChange = { [weak self] in self?.onSizeChange?() }
            content = segments
        }
        let bubble = ChatBubble(outgoing: outgoing, solid: solid)
        self.bubble = bubble
        bubble.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        bubble.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: outgoing ? 13 : 19),
            content.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: outgoing ? -19 : -13),
            content.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 7),
            content.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -7),
        ])
        heading.font = .systemFont(ofSize: 11, weight: .regular)
        heading.maximumNumberOfLines = 1
        heading.lineBreakMode = .byTruncatingTail
        heading.alignment = outgoing ? .right : .left
        heading.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let column = NativeUI.column([heading, bubble, reactions], spacing: 4)
        column.alignment = outgoing ? .trailing : .leading
        column.setCustomSpacing(5, after: bubble)
        column.widthAnchor.constraint(lessThanOrEqualToConstant: 640).isActive = true
        bubble.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        heading.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true

        let spacer = NativeUI.spacer()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        var items = outgoing ? [spacer, column] : [column, spacer]
        let row = NativeUI.row([], spacing: 4)
        if !outgoing && message.scene == .group {
            let avatar = AvatarImageView(
                name: name, path: environment.users.first { $0.id == message.senderID }?.avatar, size: 28)
            senderAvatar = avatar
            items.insert(avatar, at: 0)
        }
        for item in items { row.addArrangedSubview(item) }
        row.alignment = .bottom
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let readingWidth = row.widthAnchor.constraint(equalTo: widthAnchor, constant: -48)
        readingWidth.priority = .init(450)
        let top = row.topAnchor.constraint(equalTo: topAnchor)
        let bottom = row.bottomAnchor.constraint(equalTo: bottomAnchor)
        topSpacing = top
        bottomSpacing = bottom
        NSLayoutConstraint.activate([
            readingWidth,
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            row.widthAnchor.constraint(lessThanOrEqualToConstant: 820),
            top, bottom,
        ])
    }

    private func showReactions() {
        guard let presentation else { return }
        let menu = NSMenu()
        for choice in ReactionChoice.common {
            menu.addItem(
                ActionMenuItem(choice.symbol + " " + choice.name) {
                    Task {
                        await presentation.environment.setReaction(
                            choice.reaction, on: presentation.message, added: true)
                    }
                })
        }
        menu.addItem(
            ActionMenuItem("Other Expression…") { [weak self] in
                guard let self, let window else { return }
                let kind = ChoiceButton(["QQ Face", "Emoji"])
                let identifier = NativeUI.field("Expression ID")
                FormSheetController(
                    title: "Add Reaction",
                    fields: [NativeUI.labeled("Type", kind), NativeUI.labeled("Expression ID", identifier)],
                    submit: "Add"
                ) {
                    let value = identifier.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
                    await presentation.environment.setReaction(
                        Reaction(kind: kind.indexOfSelectedItem == 0 ? .face : .emoji, value: value),
                        on: presentation.message, added: true)
                }.present(on: window)
            })
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
    }

    private func actions(for presentation: TranscriptRowContent) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let message = presentation.message
        let environment = presentation.environment
        let chat = presentation.chat
        if !message.isRecalled {
            let reply = ActionMenuItem("Reply") { presentation.reply(message) }
            reply.isEnabled = environment.canInteract(in: chat)
            menu.addItem(reply)
            if environment.canEditText(message) {
                menu.addItem(
                    ActionMenuItem("Edit Message…") { [weak self] in
                        guard let window = self?.window else { return }
                        let scroll = NSTextView.scrollableTextView()
                        guard let editor = scroll.documentView as? NSTextView else { return }
                        editor.isRichText = false
                        editor.string = message.content.plainText
                        editor.font = .preferredFont(forTextStyle: .body)
                        editor.setAccessibilityLabel("Message text")
                        scroll.borderType = .bezelBorder
                        scroll.heightAnchor.constraint(equalToConstant: 96).isActive = true
                        FormSheetController(title: "Edit Message", fields: [scroll], submit: "Save") {
                            try await environment.editText(message, text: editor.string)
                        }.present(on: window)
                        editor.window?.makeFirstResponder(editor)
                    })
            }
            if environment.supportsReactions(in: chat) {
                menu.addItem(ActionMenuItem("Add Reaction…") { [weak self] in self?.showReactions() })
            }
            menu.addItem(ActionMenuItem("Copy Text") { NativeUI.copy(message.content.plainText) })
        }
        menu.addItem(ActionMenuItem("Copy Message ID") { NativeUI.copy(message.id) })
        if environment.supportsNudges(in: chat) {
            menu.addItem(
                ActionMenuItem("Nudge Sender") { Task { await environment.nudge(message.senderID, in: chat) } })
        }
        if chat.scene == .group, environment.botUserID == chat.selfID,
            environment.users.contains(where: { $0.id == message.senderID }),
            environment.privateChat(with: message.senderID) != nil
        {
            menu.addItem(ActionMenuItem("Start Conversation") { environment.openPrivateChat(with: message.senderID) })
            if !environment.isFriend(message.senderID) {
                menu.addItem(
                    ActionMenuItem("Add Friend") {
                        Task {
                            do { try await environment.addFriend(message.senderID) } catch {
                                environment.lastError = error.localizedDescription
                            }
                        }
                    })
            }
        }
        if environment.canRecall(message) {
            menu.addItem(.separator())
            menu.addItem(
                ActionMenuItem("Recall Message…") { [weak self] in
                    NativeUI.confirm(
                        "Recall this message?",
                        detail: "The message will be marked as recalled for everyone in this conversation.",
                        button: "Recall Message", on: self?.window
                    ) {
                        Task { await environment.recall(message) }
                    }
                })
        }
        return menu
    }
}
