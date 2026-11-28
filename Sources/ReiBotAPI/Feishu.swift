import Foundation
import ReiCore
import ReiTransport

extension BotAPI {
    func feishu(_ request: HTTPRequest, _ path: [String]) async throws -> HTTPResponse {
        if path == ["bot", "v3", "info"], request.method == "GET" {
            let account = try await user(selfID)
            let avatarURL = await media.baseURL + "/bot/avatar.svg"
            return json([
                "code": 0, "msg": "ok",
                "bot": [
                    "activate_status": 2, "app_name": account["username"] ?? "Rei", "avatar_url": .string(avatarURL),
                    "ip_white_list": [], "open_id": .string("ou_" + selfID),
                ],
            ])
        }
        guard path.starts(with: ["im", "v1"]), path.count >= 3 else { throw APIError.missing }
        if path[2] == "files" || path[2] == "images" {
            return try await feishuAssetRequest(request, path: path)
        }
        if path[2] == "chats", request.method == "GET" {
            return try await feishuChatRequest(request, path: path)
        }
        guard path[2] == "messages" else { throw APIError.missing }
        if path.count == 3 {
            if request.method == "GET" { return try await feishuHistory(request) }
            guard request.method == "POST" else { throw APIError.missing }
            let body = try parameters(request)
            let target = try await feishuRecipient(body, type: request.query["receive_id_type"])
            return try await feishuSend(feishuDraft(body), in: target)
        }
        let existing = try await message(unprefix(path[3], "om_"))
        if path.count == 4 {
            switch request.method {
            case "GET":
                let type = try FeishuUserIDType(request.query["user_id_type"])
                return ok(["items": [try await feishuRESTMessage(existing, userIDType: type)]])
            case "PUT":
                let body = try parameters(request)
                guard case .string(let type) = body["msg_type"], ["text", "post"].contains(type),
                    ["text", "post"].contains(try await feishuWireContent(existing).type)
                else { throw APIError.invalid }
                let draft = try await feishuDraft(body)
                let edited = try await platform.editMessage(
                    id: existing.id, operatorID: selfID, content: draft.segments, formatting: draft.formatting())
                return ok(try await feishuRESTMessage(edited))
            case "DELETE":
                _ = try await platform.recallMessage(id: existing.id, operatorID: selfID)
                return ok([:])
            default: throw APIError.missing
            }
        }
        switch (path[4], request.method, path.count) {
        case ("reply", "POST", 5):
            let body = try parameters(request)
            let draft = try await feishuDraft(body)
            let requestedThread = try feishuReplyInThread(body)
            let indexedThread = existing.threadRootID != nil
            let rootWithReplies = try await platform.store.threadRootExists(rootID: existing.id, in: existing.chat)
            if requestedThread || indexedThread || rootWithReplies {
                let sent = try await feishuThreadReply(draft, replyingTo: existing)
                return ok(try await feishuRESTMessage(sent))
            }
            return try await feishuSend(draft, in: existing.chat, replyingTo: existing.id)
        case ("forward", "POST", 5):
            let target = try await feishuRecipient(parameters(request), type: request.query["receive_id_type"])
            let draft = FeishuDraft(
                segments: existing.content.filter { !$0.isFeishuReply }, layout: try feishuLayout(existing))
            return try await feishuSend(draft, in: target)
        case ("resources", "GET", 6):
            return try await feishuMessageResource(existing, key: path[5], type: request.query["type"])
        case ("reactions", _, _):
            return try await feishuReactions(request, path: path, message: existing)
        default: throw APIError.missing
        }
    }

    private func feishuSend(_ draft: FeishuDraft, in chat: Chat, replyingTo parent: String? = nil) async throws
        -> HTTPResponse
    {
        let references: [MessageSegment] = parent.map { [.reply(messageID: $0)] } ?? []
        let sent = try await send(references + draft.segments, in: chat, formatting: draft.formatting())
        return ok(try await feishuRESTMessage(sent))
    }

    private func feishuReplyInThread(_ body: JSONValue) throws -> Bool {
        guard let value = body["reply_in_thread"] else { return false }
        guard let threaded = value.boolValue else { throw APIError.invalid }
        return threaded
    }

    private func feishuRecipient(_ body: JSONValue, type: String?) async throws -> Chat {
        guard case .string(let id) = body["receive_id"], !id.isEmpty else { throw APIError.invalid }
        switch type {
        case "chat_id": return try await feishuChat(id)
        case "open_id": return try await chat(peer: unprefix(id, "ou_"), group: false)
        case "union_id": return try await chat(peer: unprefix(id, "on_"), group: false)
        case "user_id": return try await chat(peer: id, group: false)
        default: throw APIError.invalid
        }
    }

    func feishuIdentity(_ id: String) -> JSONValue {
        ["open_id": .string("ou_" + id), "user_id": .string(id), "union_id": .string("on_" + id)]
    }

    private func unprefix(_ value: String, _ prefix: String) throws -> String {
        guard value.hasPrefix(prefix), value.count > prefix.count else { throw APIError.invalid }
        return String(value.dropFirst(prefix.count))
    }

    func feishuChat(_ id: String) async throws -> Chat {
        if id.hasPrefix("oc_p2p_") { return try await chat(peer: unprefix(id, "oc_p2p_"), group: false) }
        return try await chat(peer: unprefix(id, "oc_"), group: true)
    }

    private func feishuReactions(_ request: HTTPRequest, path: [String], message: Message) async throws -> HTTPResponse
    {
        switch (request.method, path.count) {
        case ("POST", 5):
            guard case .string(let emoji) = try parameters(request)["reaction_type"]?["emoji_type"], !emoji.isEmpty
            else { throw APIError.invalid }
            try await platform.react(
                messageID: message.id, userID: selfID, reaction: .init(kind: .emoji, value: emoji), added: true)
            return ok(feishuReaction(emoji, userID: selfID))
        case ("DELETE", 6):
            guard
                let reaction = message.reactions.first(where: {
                    $0.userIDs.contains(selfID)
                        && feishuReaction($0.reaction.value, userID: selfID)["reaction_id"] == .string(path[5])
                })
            else { throw APIError.missing }
            try await platform.react(messageID: message.id, userID: selfID, reaction: reaction.reaction, added: false)
            return ok(feishuReaction(reaction.reaction.value, userID: selfID))
        case ("GET", 5):
            let filter = request.query["reaction_type"]
            let idType = try FeishuUserIDType(request.query["user_id_type"])
            let items = message.reactions.filter { filter == nil || $0.reaction.value == filter }.flatMap { entry in
                entry.userIDs.sorted().map { feishuReaction(entry.reaction.value, userID: $0, type: idType) }
            }
            return try feishuPage(items, request: request)
        default: throw APIError.missing
        }
    }

    private func feishuReaction(_ emoji: String, userID: String, type: FeishuUserIDType = .openID) -> JSONValue {
        let reactionID = userID + "_" + Data(emoji.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return [
            "reaction_id": .string(reactionID), "reaction_type": ["emoji_type": .string(emoji)],
            "operator": [
                "operator_id": userID == selfID ? .string(appID) : type.wireID(userID),
                "operator_type": userID == selfID ? "app" : "user",
            ],
        ]
    }

    func feishuMessage(_ message: Message) async throws -> JSONValue {
        try await feishuMessageFields(message, event: true, userIDType: .openID)
    }

    func feishuRESTMessage(_ message: Message, userIDType: FeishuUserIDType = .openID) async throws -> JSONValue {
        try await feishuMessageFields(message, event: false, userIDType: userIDType)
    }

    private func feishuMessageFields(_ message: Message, event: Bool, userIDType: FeishuUserIDType) async throws
        -> JSONValue
    {
        let wire = try await feishuWireContent(message)
        let timestamp = JSONValue.string(String(Int64(message.time.timeIntervalSince1970 * 1000)))
        let updateTime =
            message.editedAt.map { JSONValue.string(String(Int64($0.timeIntervalSince1970 * 1000))) } ?? timestamp
        let isApp = message.senderID == selfID
        var names: [String: String] = [:]
        var mentions: [JSONValue] = []
        for mention in wire.mentions {
            if names[mention.id] == nil {
                names[mention.id] = try await platform.store.user(id: mention.id)?.displayName ?? mention.id
            }
            mentions.append(
                .compactObject([
                    "key": .string(mention.key), "id": event ? feishuIdentity(mention.id) : .string("ou_" + mention.id),
                    "id_type": event ? nil : "open_id", "name": names[mention.id].map(JSONValue.string),
                    "tenant_key": "rei",
                ]))
        }
        let parent = message.content.replyTarget
        let threadID = try await feishuThreadID(for: message)
        var root: String?
        if parent != nil {
            if let threadRootID = message.threadRootID {
                root = threadRootID
            } else {
                root = try await feishuRoot(of: message)
            }
        }
        return .compactObject([
            "message_id": .string("om_" + message.id),
            "chat_id": .string((message.scene.isPrivate ? "oc_p2p_" : "oc_") + message.peerID),
            "msg_type": .string(wire.type), "body": ["content": .string(try wire.body.jsonText())],
            "parent_id": parent.map { .string("om_" + $0) }, "root_id": root.map { .string("om_" + $0) },
            "thread_id": threadID.map { .string($0) },
            "create_time": timestamp, "update_time": updateTime, "deleted": .bool(message.isRecalled),
            "updated": .bool(message.editedAt != nil),
            "sender": .compactObject([
                "id": isApp ? .string(appID) : userIDType.wireID(message.senderID),
                "id_type": isApp ? "app_id" : .string(userIDType.rawValue),
                "open_bot_id": isApp ? .string("ou_" + selfID) : nil, "sender_type": isApp ? "app" : "user",
                "tenant_key": "rei",
            ]), "mentions": .array(mentions),
        ])
    }

    private func feishuRoot(of message: Message) async throws -> String? {
        var seen: Set<String> = [message.id]
        var root: String?
        var next = message.content.replyTarget
        while let id = next, seen.insert(id).inserted, let parent = try await platform.store.message(id: id),
            parent.chat == message.chat
        {
            root = id
            next = parent.content.replyTarget
        }
        return root
    }
}

enum FeishuUserIDType: String {
    case openID = "open_id"
    case userID = "user_id"
    case unionID = "union_id"

    init(_ value: String?) throws {
        guard let type = Self(rawValue: value ?? "open_id") else { throw APIError.invalid }
        self = type
    }

    func wireID(_ id: String) -> JSONValue {
        switch self {
        case .openID: .string("ou_" + id)
        case .userID: .string(id)
        case .unionID: .string("on_" + id)
        }
    }
}

extension MessageSegment {
    var isFeishuReply: Bool {
        if case .reply = self { return true }
        return false
    }
}
