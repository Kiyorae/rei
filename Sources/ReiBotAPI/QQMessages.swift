import Foundation
import ReiCore
import ReiTransport

extension BotAPI {
    func qqMessages(_ request: HTTPRequest, route: [String], chat: Chat, guild: Bool, direct: QQDirect? = nil)
        async throws -> HTTPResponse
    {
        guard route.first == "messages" else { throw APIError.missing }
        if route.count == 2 {
            switch request.method {
            case "GET":
                return json(try await qqMessage(message(route[1], in: chat), guild: guild, direct: direct))
            case "DELETE":
                if let hide = request.query["hidetip"], hide != "false" {
                    throw hide == "true" ? APIError.unsupported : .invalid
                }
                let existing = try await message(route[1], in: chat)
                _ = try await platform.recallMessage(id: existing.id, operatorID: selfID)
                return .empty(status: 200)
            default: throw APIError.missing
            }
        }
        guard route.count == 1, request.method == "POST" else { throw APIError.missing }
        let (body, image) = try qqBody(request, guild: guild)
        let fields: Set<String> = ["content", "markdown", "msg_id", "message_reference"]
        try body.qqOnly(fields.union(guild ? ["image"] : ["msg_type", "media", "msg_seq", "timestamp", "event_id"]))
        let eventID = try body["event_id"].map { _ in try body.qqString("event_id") }
        guard eventID == nil || body["msg_id"] == nil else { throw APIError.invalid }
        let sequence = try body["msg_seq"]?.qqInteger() ?? 1
        guard sequence > 0, body["msg_seq"] == nil || body["msg_id"] != nil else { throw APIError.invalid }
        let passive: Message?
        if body["msg_id"] != nil {
            let target = try await message(body.qqString("msg_id"), in: chat)
            guard target.senderID != selfID else { throw APIError.invalid }
            passive = target
        } else {
            passive = nil
        }
        var segments: [MessageSegment] = []
        if let reference = body["message_reference"] {
            try reference.qqOnly(["message_id", "ignore_get_message_error"])
            let id = try reference.qqString("message_id")
            let targetID = !guild && id.hasPrefix("REFIDX") ? String(id.dropFirst(6)) : id
            let ignoreMissing = try reference.qqBool("ignore_get_message_error")
            do {
                let target = try await message(targetID, in: chat)
                segments.append(.reply(messageID: target.id))
            } catch APIError.missing where ignoreMissing {}
        }
        if let content = body["content"] {
            guard case .string(let text) = content else { throw APIError.invalid }
            segments += Self.qqTextSegments(text, escaped: guild)
        }
        try await qqValidateMentions(segments, in: chat)
        let type = try body["msg_type"]?.qqInteger() ?? (guild && body["markdown"] != nil ? 2 : 0)
        switch type {
        case 0:
            guard body["media"] == nil, body["markdown"] == nil else { throw APIError.invalid }
        case 2:
            guard let markdown = body["markdown"], body["media"] == nil else { throw APIError.invalid }
            try markdown.qqOnly(["content"])
            segments.append(.text(try markdown.qqString("content")))
        case 7 where !guild:
            guard let media = body["media"], body["markdown"] == nil else { throw APIError.invalid }
            segments.append(try await qqMedia(media, in: chat))
        default: throw APIError.unsupported
        }
        if let image {
            guard body["image"] == nil else { throw APIError.invalid }
            segments.append(try await qqImage(image))
        } else if body["image"] != nil {
            segments.append(try await qqImage(url: body.qqString("image")))
        }
        if let passive {
            let lifetime: TimeInterval = !guild && chat.scene.isPrivate ? 3600 : 300
            let expires = passive.time.addingTimeInterval(lifetime)
            guard expires > .now else { throw APIError.invalid }
            if !guild, let failure = qqReserveReply(passive, sequence: sequence, expires: expires) { return failure }
        }
        let notices = qqNotices
        if let eventID { try notices.reserve(eventID, in: chat) }
        let stored: Message
        do { stored = try await send(segments, in: chat) } catch {
            if let eventID { notices.release(eventID) }
            if !guild, let passive { qqReleaseReply(passive, sequence: sequence) }
            throw error
        }
        if guild { return json(try await qqMessage(stored, guild: true, direct: direct)) }
        return json([
            "id": .string(stored.id), "timestamp": .string(stored.time.ISO8601Format()),
            "ext_info": ["ref_idx": .string("REFIDX" + stored.id)],
        ])
    }

    private func qqBody(_ request: HTTPRequest, guild: Bool) throws -> (JSONValue, UploadPart?) {
        guard guild, request.headers["Content-Type"]?.lowercased().hasPrefix("multipart/") == true else {
            return (try parameters(request), nil)
        }
        let structured: Set<String> = ["message_reference", "markdown", "embed", "ark", "keyboard"]
        var fields: [String: JSONValue] = [:]
        var image: UploadPart?
        for part in try UploadPart.parse(request) {
            guard fields[part.name] == nil else { throw APIError.invalid }
            if part.name == "file_image" {
                guard image == nil, !part.data.isEmpty else { throw APIError.invalid }
                image = part
            } else if structured.contains(part.name) {
                guard let object = try? JSONValue.decode(from: part.data), object.objectValue != nil else {
                    throw APIError.invalid
                }
                fields[part.name] = object[part.name] ?? object
            } else {
                guard let text = String(data: part.data, encoding: .utf8) else { throw APIError.invalid }
                fields[part.name] = .string(text)
            }
        }
        return (.object(fields), image)
    }

    private static func qqTextSegments(_ text: String, escaped: Bool) -> [MessageSegment] {
        let tokens = /<@!?([\w-]+)>|<qqbot-at-user id="([\w-]+)"\s*\/>|<qqbot-at-everyone\s*\/>|@everyone|<emoji:(\d+)>/
        var segments: [MessageSegment] = []
        var start = text.startIndex
        func appendText(_ slice: Substring) {
            guard !slice.isEmpty else { return }
            let value = String(slice)
            segments.append(
                .text(
                    escaped
                        ? value.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                            .replacingOccurrences(of: "&amp;", with: "&") : value))
        }
        for match in text.matches(of: tokens) {
            appendText(text[start..<match.range.lowerBound])
            if let face = match.3 {
                segments.append(.face(id: String(face), name: nil))
            } else if let user = match.1 ?? match.2, user != "all" {
                segments.append(.mention(userID: String(user)))
            } else {
                segments.append(.mention(userID: nil))
            }
            start = match.range.upperBound
        }
        appendText(text[start...])
        return segments
    }

    private func qqValidateMentions(_ content: [MessageSegment], in chat: Chat) async throws {
        for id in Set(content.mentions) {
            if chat.scene == .group {
                if let id { _ = try await qqMembership(id, in: chat.peerID) }
            } else if id != selfID && id != chat.peerID {
                throw APIError.invalid
            }
        }
    }

    private func qqWireText(_ message: Message, guild: Bool) -> JSONValue {
        let text = message.content.map { segment in
            switch segment {
            case .text(let text):
                return text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
            case .mention(let id): return id.map { "<@\($0)>" } ?? (guild ? "@everyone" : "<@all>")
            case .face(let id, _): return "<emoji:\(id)>"
            case .reply, .image, .video, .record, .file: return ""
            default: return segment.textPreview
            }
        }.joined()
        return .string(text)
    }

    private func qqMentions(_ message: Message, guild: Bool) async throws -> JSONValue {
        var result: [JSONValue] = []
        var seen: Set<String?> = []
        for id in message.content.mentions where seen.insert(id).inserted {
            guard let id else {
                if !guild { result.append(["scope": "all", "is_you": true, "username": "everyone"]) }
                continue
            }
            if message.scene == .group {
                guard try await platform.store.member(groupID: message.peerID, userID: id) != nil else { continue }
            } else if id != selfID && id != message.peerID {
                continue
            }
            let account = try await qqUser(id)
            if guild {
                result.append(account)
            } else {
                result.append([
                    "scope": "single", "id": .string(id), "member_openid": .string(id), "bot": account["bot"] ?? false,
                    "is_you": .bool(id == selfID), "username": account["username"] ?? "",
                ])
            }
        }
        return .array(result)
    }

    private func qqAuthor(_ message: Message) async throws -> JSONValue {
        var author = try await qqUser(message.senderID).objectValue ?? [:]
        if message.scene == .group {
            author["member_openid"] = .string(message.senderID)
            author["member_role"] = .string(
                try await platform.store.member(groupID: message.peerID, userID: message.senderID)?.role.rawValue
                    ?? "member")
        } else {
            author["user_openid"] = .string(message.senderID)
        }
        return .object(author)
    }

    func qqMessage(_ message: Message, guild: Bool = false, direct: QQDirect? = nil) async throws -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(message.id), "content": qqWireText(message, guild: guild),
            "timestamp": .string(message.time.ISO8601Format()), "attachments": await qqAttachments(message),
            "mentions": try await qqMentions(message, guild: guild),
        ]
        if guild {
            var address = message.peerID
            if message.scene.isPrivate {
                let destination = direct ?? QQDirect(chat: message.chat, sourceGuild: nil)
                address = try qqTicket(destination, purpose: "dm")
                fields["src_guild_id"] = destination.sourceGuild.map(JSONValue.string)
            } else if let member = try await platform.store.member(groupID: message.peerID, userID: message.senderID) {
                fields["member"] = try await qqMember(member, guild: true)
            }
            fields["guild_id"] = .string(address)
            fields["channel_id"] = .string(address)
            fields["author"] = try await qqUser(message.senderID)
            fields["mention_everyone"] = .bool(message.content.mentions.contains(nil))
            fields["seq_in_channel"] = .string(String(message.seq))
            fields["edited_timestamp"] = message.editedAt.map { .string($0.ISO8601Format()) }
            fields["message_reference"] = message.content.replyTarget.map { ["message_id": .string($0)] }
        } else {
            fields["author"] = try await qqAuthor(message)
            if message.scene == .group {
                fields["group_id"] = .string(message.peerID)
                fields["group_openid"] = .string(message.peerID)
            }
            let index = "REFIDX" + message.id
            fields["msg_idx"] = .string(index)
            var indices = [JSONValue.string("msg_idx=" + index)]
            if let id = message.content.replyTarget, let quoted = try await platform.store.message(id: id),
                !quoted.isRecalled, quoted.chat == message.chat
            {
                let reference = "REFIDX" + quoted.id
                indices.append(.string("ref_msg_idx=" + reference))
                fields["message_type"] = 103
                fields["msg_elements"] = [
                    [
                        "msg_idx": .string(reference), "content": qqWireText(quoted, guild: false),
                        "author": try await qqAuthor(quoted), "attachments": await qqAttachments(quoted),
                    ]
                ]
            }
            fields["message_scene"] = ["source": "default", "ext": .array(indices)]
        }
        return .object(fields)
    }
}
