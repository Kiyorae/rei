import Foundation
import ReiCore
import ReiMCP
import ReiProtocol

extension AppEnvironment: ReiMCPWorkspace {
    public func mcpStatusSnapshot() -> ReiMCPStatusSnapshot {
        ReiMCPStatusSnapshot(
            selectedProtocol: selectedProtocol.rawValue,
            activeProtocol: activeProtocolChoice?.rawValue,
            transportMode: settings.transport.rawValue,
            activeTransportMode: activeTransportMode?.rawValue,
            sessionState: sessionState.displayName,
            isConnectedOrReady: canSubmitMessages && sessionState.isActive,
            configuredHost: settings.host,
            configuredPort: settings.port,
            configuredPath: settings.path,
            activeUserID: activeUserID,
            botUserID: botUserID,
            activeBotUserID: activeBotUserID,
            selectedChat: selectedChat.map(ReiMCPStatusSnapshot.ChatDescriptor.init(chat:)),
            lastError: lastError,
            personaCount: users.count,
            groupCount: groups.count,
            conversationCount: conversations.count,
            rawEventCount: traffic.count
        )
    }

    public func mcpConnect() async -> ReiMCPStatusSnapshot {
        _ = await connect()
        return mcpStatusSnapshot()
    }

    public func mcpDisconnect() async -> ReiMCPStatusSnapshot {
        await disconnect()
        return mcpStatusSnapshot()
    }

    public func mcpListPersonas() -> [ReiMCPPersonaSummary] {
        users.map(makePersonaSummary)
    }

    public func mcpCreatePersona(name: String, nickname: String, sex: User.Sex) async throws -> ReiMCPPersonaSummary {
        let user = User(name: name, nickname: nickname, sex: sex)
        try await performThrowing(.createPersona) {
            try await self.store.save(user)
        }
        if !users.contains(where: { $0.id == user.id }) {
            users.append(user)
        }
        return makePersonaSummary(user)
    }

    public func mcpSetActivePersona(userID: User.ID) async throws -> ReiMCPPersonaSummary {
        let user = try await resolveUser(id: userID, roleDescription: "Persona")
        setActiveUser(userID)
        return makePersonaSummary(user)
    }

    public func mcpListConversations() -> [ReiMCPConversationSummary] {
        let formatter = ISO8601DateFormatter()
        var seen = Set<Chat>()
        var result: [ReiMCPConversationSummary] = []

        for summary in conversations {
            seen.insert(summary.chat)
            result.append(
                ReiMCPConversationSummary(
                    scene: summary.chat.scene.rawValue,
                    peerID: summary.chat.peerID,
                    selfID: summary.chat.selfID,
                    title: mcpConversationTitle(for: summary.chat),
                    lastMessagePreview: conversationPreview(for: summary),
                    lastMessageTime: formatter.string(from: summary.lastMessage.time),
                    isSelected: selectedChat == summary.chat
                )
            )
        }

        if let botUserID {
            for group in groups {
                let chat = Chat(scene: .group, peerID: group.id, selfID: botUserID)
                guard !seen.contains(chat) else { continue }
                seen.insert(chat)
                result.append(
                    ReiMCPConversationSummary(
                        scene: chat.scene.rawValue,
                        peerID: chat.peerID,
                        selfID: chat.selfID,
                        title: group.name,
                        lastMessagePreview: nil,
                        lastMessageTime: nil,
                        isSelected: selectedChat == chat
                    )
                )
            }

            for friendship in friendships {
                let chat = Chat(scene: .friend, peerID: friendship.friendID, selfID: botUserID)
                guard !seen.contains(chat) else { continue }
                seen.insert(chat)
                result.append(
                    ReiMCPConversationSummary(
                        scene: chat.scene.rawValue,
                        peerID: chat.peerID,
                        selfID: chat.selfID,
                        title: mcpConversationTitle(for: chat),
                        lastMessagePreview: nil,
                        lastMessageTime: nil,
                        isSelected: selectedChat == chat
                    )
                )
            }
        }

        return result
    }

    public func mcpCreateGroup(name: String, ownerID: User.ID?) async throws -> ReiMCPConversationSummary {
        guard let botID = botUserID else {
            throw ReiMCPWorkspaceError.operationFailed("Select a bot account first")
        }
        let resolvedOwnerID = ownerID ?? activeUserID
        guard let resolvedOwnerID else {
            throw ReiMCPWorkspaceError.operationFailed("Select or specify an owner persona first")
        }
        _ = try await resolveUser(id: resolvedOwnerID, roleDescription: "Owner persona")

        let created = try await performThrowing(.createGroup) {
            try await self.store.createGroup(
                name: name,
                owner: .existing(resolvedOwnerID),
                bot: .existing(botID)
            )
        }
        if botUserID != created.botID {
            await setBotUser(created.botID)
        }
        setActiveUser(created.ownerID)
        let chat = Chat(scene: .group, peerID: created.group.id, selfID: created.botID)
        selectChat(chat)
        return ReiMCPConversationSummary(
            scene: chat.scene.rawValue,
            peerID: chat.peerID,
            selfID: chat.selfID,
            title: created.group.name,
            lastMessagePreview: nil,
            lastMessageTime: nil,
            isSelected: selectedChat == chat
        )
    }

    public func mcpSendMessage(
        scene: ChatScene?,
        peerID: String?,
        senderID: User.ID?,
        text: String,
        replyToMessageID: Message.ID?,
        mentions: [String]?
    ) async throws -> ReiMCPMessageItem {
        let resolvedSenderID = senderID ?? activeUserID
        guard let resolvedSenderID else {
            throw ReiMCPWorkspaceError.operationFailed("Select or specify a sending persona first")
        }
        _ = try await resolveUser(id: resolvedSenderID, roleDescription: "Sender persona")

        let chat = try resolveChat(scene: scene, peerID: peerID, senderID: resolvedSenderID)

        var segments: [MessageSegment] = []
        if let replyToMessageID, !replyToMessageID.isEmpty {
            segments.append(.reply(messageID: replyToMessageID))
        }
        if let mentions {
            for target in mentions {
                let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased() == "all" {
                    segments.append(.mention(userID: nil))
                } else if !trimmed.isEmpty {
                    segments.append(.mention(userID: trimmed))
                }
            }
        }
        if !text.isEmpty {
            segments.append(.text(text))
        }
        guard !segments.isEmpty else {
            throw ReiMCPWorkspaceError.invalidParameter("Message content cannot be empty")
        }

        do {
            let stored = try await sendReturningMessage(content: segments, in: chat, as: resolvedSenderID)
            return makeMessageItem(stored, in: chat)
        } catch let error as ReiMCPWorkspaceError {
            throw error
        } catch {
            throw ReiMCPWorkspaceError.operationFailed(lastError ?? error.localizedDescription)
        }
    }

    public func mcpGetMessages(
        scene: ChatScene?,
        peerID: String?,
        limit: Int
    ) async throws -> (chat: Chat, messages: [ReiMCPMessageItem]) {
        let chat = try resolveChat(scene: scene, peerID: peerID, senderID: activeUserID)
        let history = try await store.messages(in: chat, limit: limit)
        let items = history.map { makeMessageItem($0, in: chat) }
        return (chat, items)
    }

    public func mcpGetRawEvents(
        direction: String?,
        limit: Int,
        contains: String?
    ) -> [ReiMCPRawEventItem] {
        let formatter = ISO8601DateFormatter()
        let query = contains?.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        var results: [ReiMCPRawEventItem] = []
        results.reserveCapacity(min(limit, traffic.count))

        for entry in traffic {
            let entryDirection = Self.directionString(entry.direction)
            if let direction, entryDirection != direction {
                continue
            }
            if let query, !query.isEmpty {
                let summaryMatches = entry.summary.localizedCaseInsensitiveContains(query)
                if !summaryMatches {
                    let payloadText =
                        (try? encoder.encode(entry.payload))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    guard payloadText.localizedCaseInsensitiveContains(query) else { continue }
                }
            }
            results.append(
                ReiMCPRawEventItem(
                    id: entry.id,
                    direction: entryDirection,
                    timestamp: formatter.string(from: entry.timestamp),
                    summary: entry.summary,
                    payload: entry.payload
                )
            )
            if results.count >= limit { break }
        }
        return results
    }

    // MARK: - Helpers

    private func resolveUser(id: User.ID, roleDescription: String) async throws -> User {
        if let cached = users.first(where: { $0.id == id }) {
            return cached
        }
        if let stored = try await store.user(id: id) {
            if !users.contains(where: { $0.id == stored.id }) {
                users.append(stored)
            }
            return stored
        }
        throw ReiMCPWorkspaceError.notFound("\(roleDescription) not found: \(id)")
    }

    private func resolveChat(scene: ChatScene?, peerID: String?, senderID: User.ID?) throws -> Chat {
        if scene == nil, peerID == nil {
            guard let selectedChat else {
                throw ReiMCPWorkspaceError.invalidParameter(
                    "No conversation is selected; provide both scene and peer_id"
                )
            }
            return selectedChat
        }
        guard let scene, let peerID, !peerID.isEmpty else {
            throw ReiMCPWorkspaceError.invalidParameter("Provide both scene and peer_id together")
        }
        guard let botUserID else {
            throw ReiMCPWorkspaceError.operationFailed("Select a bot account first")
        }
        // Private chats are persisted under (peerID: humanCounterpart, selfID: botUserID).
        // When an agent speaks as a human persona and passes the bot's ID as peer_id,
        // normalize to the counterpart key rather than failing with selfID == peerID.
        let normalizedPeerID: String
        if scene.isPrivate, peerID == botUserID, let senderID, senderID != botUserID {
            normalizedPeerID = senderID
        } else {
            normalizedPeerID = peerID
        }
        return Chat(scene: scene, peerID: normalizedPeerID, selfID: botUserID)
    }

    private func mcpConversationTitle(for chat: Chat) -> String {
        if chat.scene == .group {
            return groups.first { $0.id == chat.peerID }?.name ?? chat.peerID
        }
        return users.first { $0.id == chat.peerID }?.displayName ?? chat.peerID
    }

    private func makePersonaSummary(_ user: User) -> ReiMCPPersonaSummary {
        ReiMCPPersonaSummary(
            id: user.id,
            name: user.name,
            nickname: user.nickname,
            displayName: user.displayName,
            sex: user.sex.rawValue,
            isActiveSender: activeUserID == user.id,
            isBotAccount: botUserID == user.id,
            isFriend: isFriend(user.id)
        )
    }

    private func makeMessageItem(_ message: Message, in chat: Chat) -> ReiMCPMessageItem {
        let formatter = ISO8601DateFormatter()
        return ReiMCPMessageItem(
            id: message.id,
            seq: message.seq,
            scene: message.scene.rawValue,
            peerID: message.peerID,
            selfID: message.selfID,
            senderID: message.senderID,
            senderName: displayName(for: message.senderID, in: chat),
            timestamp: formatter.string(from: message.time),
            isRecalled: message.isRecalled,
            text: message.content.plainText,
            segments: message.content
        )
    }

    private static func directionString(_ direction: TrafficEntry.Direction) -> String {
        switch direction {
        case .inboundCall: return "inbound_call"
        case .outboundEvent: return "outbound_event"
        case .reply: return "reply"
        }
    }
}
