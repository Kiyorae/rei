import Foundation
import ReiCore
import ReiProtocol
import ReiTransport

extension BotAPI {
    func discord(_ request: HTTPRequest, _ path: [String]) async throws -> HTTPResponse {
        let method = request.method
        if path.first == "applications", path.count >= 3 { return try await discordCommands(request, path) }
        if method == "GET" {
            switch path {
            case ["gateway", "bot"]: return gatewayInfo()
            case ["users", "@me"]: return json(try await user(selfID))
            case ["users", "@me", "guilds"]:
                return json(
                    .array(
                        try await platform.store.groups(containing: selfID).map {
                            [
                                "id": .string($0.id), "name": .string($0.name), "icon": .null, "owner": false,
                                "permissions": "0", "features": [],
                            ]
                        }))
            default: break
            }
        }
        if path == ["users", "@me", "channels"], method == "POST" {
            guard let peer = try parameters(request)["recipient_id"]?.stringValue else { throw APIError.invalid }
            return json(try await discordChannel(chat(peer: peer, group: false)))
        }
        guard path.count >= 2 else { throw APIError.missing }
        if path[0] == "guilds", method == "GET" {
            _ = try await chat(peer: path[1], group: true)
            guard let group = try await platform.store.group(id: path[1]) else { throw APIError.missing }
            if path.count == 2 { return json(try await discordGuild(group)) }
            if path.dropFirst(2) == ["channels"] {
                return json([try await discordChannel(chat(peer: group.id, group: true))])
            }
            if path[2] == "members", path.count <= 4 {
                let members = try await platform.store.members(groupID: group.id)
                var values: [JSONValue] = []
                for member in members where path.count == 3 || member.userID == path[3] {
                    values.append(try await discordMember(member))
                }
                if path.count == 3 { return json(.array(values)) }
                guard let value = values.first else { throw APIError.missing }
                return json(value)
            }
        }
        if path[0] == "users", path.count == 2, method == "GET" { return json(try await user(path[1])) }
        guard path[0] == "channels" else { throw APIError.missing }
        let channel = try await chat(peer: path[1])
        if path.count == 2, method == "GET" { return json(try await discordChannel(channel)) }
        guard path.count >= 3, path[2] == "messages" else { throw APIError.missing }
        if path.count == 3 {
            if method == "POST" {
                let (body, uploads) = try await discordBody(request)
                var segments = try textSegments(body, key: "content") + uploads
                if let reference = body["message_reference"]?["message_id"]?.stringValue {
                    segments.insert(.reply(messageID: reference), at: 0)
                }
                return json(try await discordMessage(send(segments, in: channel)))
            }
            if method == "GET" {
                let limit = try pageLimit(request.query["limit"], defaultValue: 50)
                let before = try await cursorSequence(request.query["before"], in: channel)
                let after = try await cursorSequence(request.query["after"], in: channel)
                guard before == nil || after == nil else { throw APIError.invalid }
                var result: [JSONValue] = []
                let rows = try await platform.store.messagePage(
                    in: channel, after: after, before: before, descending: after == nil, limit: limit)
                for row in after == nil ? rows : rows.reversed() { result.append(try await discordMessage(row)) }
                return json(.array(result))
            }
        }
        guard path.count >= 4 else { throw APIError.missing }
        let existing = try await message(path[3], in: channel)
        if path.count == 4 {
            if method == "GET" { return json(try await discordMessage(existing)) }
            if method == "PATCH" {
                let body = try parameters(request)
                let attachments = existing.content.filter { $0.botAsset != nil }
                let edited = try await platform.editMessage(
                    id: existing.id, operatorID: selfID, content: textSegments(body, key: "content") + attachments)
                return json(try await discordMessage(edited))
            }
            if method == "DELETE" {
                _ = try await platform.recallMessage(id: existing.id, operatorID: selfID)
                return .empty(status: 204)
            }
        }
        if path.count == 7, path[4] == "reactions", path[6] == "@me", method == "PUT" || method == "DELETE" {
            try await platform.react(
                messageID: existing.id, userID: selfID, reaction: .init(kind: .emoji, value: path[5]),
                added: method == "PUT")
            return .empty(status: 204)
        }
        throw APIError.missing
    }

    func pageLimit(_ value: String?, defaultValue: Int) throws -> Int {
        guard let value else { return defaultValue }
        guard let count = Int(value), (1...100).contains(count) else { throw APIError.invalid }
        return count
    }

    func cursorSequence(_ id: String?, in chat: Chat) async throws -> Int64? {
        guard let id else { return nil }
        return try await message(id, in: chat).seq
    }

    func discordChannel(_ chat: Chat) async throws -> JSONValue {
        if chat.scene.isPrivate {
            return ["id": .string(chat.peerID), "type": 1, "recipients": [try await user(chat.peerID)]]
        }
        guard let group = try await platform.store.group(id: chat.peerID) else { throw APIError.missing }
        return [
            "id": .string(group.id), "type": 0, "guild_id": .string(group.id), "name": .string(group.name),
            "position": 0, "permission_overwrites": [],
        ]
    }

    func discordMember(_ member: GroupMember) async throws -> JSONValue {
        [
            "user": try await user(member.userID), "nick": .string(member.card), "roles": [],
            "joined_at": .string(member.joinedAt.ISO8601Format()), "deaf": false, "mute": .bool(member.isMuted),
            "flags": 0,
        ]
    }

    func discordGuild(_ group: Group) async throws -> JSONValue {
        let roster = try await platform.store.members(groupID: group.id)
        var members: [JSONValue] = []
        for member in roster { members.append(try await discordMember(member)) }
        let owner = roster.first { $0.role == .owner }?.userID ?? selfID
        let channel = try await discordChannel(Chat(scene: .group, peerID: group.id, selfID: selfID))
        return [
            "id": .string(group.id), "name": .string(group.name), "owner_id": .string(owner), "channels": [channel],
            "members": .array(members), "member_count": JSONValue(members.count),
            "joined_at": .string(group.createdAt.ISO8601Format()), "large": false, "unavailable": false, "icon": .null,
            "splash": .null, "afk_channel_id": .null, "afk_timeout": 300, "verification_level": 0,
            "default_message_notifications": 0, "explicit_content_filter": 0, "roles": [], "emojis": [], "features": [],
            "mfa_level": 0, "application_id": .null, "system_channel_id": .null, "system_channel_flags": 0,
            "rules_channel_id": .null, "max_presences": .null, "max_members": JSONValue(group.maxMemberCount),
            "vanity_url_code": .null, "description": .string(group.intro), "banner": .null, "premium_tier": 0,
            "premium_subscription_count": 0, "preferred_locale": "en-US", "public_updates_channel_id": .null,
            "nsfw_level": 0, "premium_progress_bar_enabled": false, "voice_states": [], "presences": [], "threads": [],
            "stage_instances": [], "guild_scheduled_events": [], "soundboard_sounds": [],
        ]
    }

    func discordMessage(_ message: Message) async throws -> JSONValue {
        var mentions: [JSONValue] = []
        for id in message.content.mentions.compactMap({ $0 }) {
            if let value = try? await user(id) { mentions.append(value) }
        }
        var attachments: [JSONValue] = []
        for asset in message.content.compactMap(\.botAsset) {
            let url = JSONValue.string(await media.url(for: asset))
            attachments.append([
                "id": .string("\(message.id)\(attachments.count)"), "filename": .string(asset.name),
                "content_type": .string(asset.mimeType ?? "application/octet-stream"),
                "size": JSONValue(asset.byteCount), "url": url, "proxy_url": url,
            ])
        }
        return .compactObject([
            "id": .string(message.id), "channel_id": .string(message.peerID),
            "guild_id": message.scene == .group ? .string(message.peerID) : nil,
            "author": try await user(message.senderID), "content": .string(wireText(message)),
            "timestamp": .string(message.time.ISO8601Format()),
            "edited_timestamp": message.editedAt.map { .string($0.ISO8601Format()) } ?? .null, "tts": false,
            "mention_everyone": .bool(message.content.mentions.contains(nil)), "mentions": .array(mentions),
            "mention_roles": [], "attachments": .array(attachments), "embeds": [], "pinned": false,
            "type": message.content.replyTarget == nil ? 0 : 19,
            "message_reference": message.content.replyTarget.map {
                ["message_id": .string($0), "channel_id": .string(message.peerID)]
            },
        ])
    }

    func wireText(_ message: Message) -> String {
        message.content.map { segment in
            switch segment {
            case .mention(let id): return id.map { "<@\($0)>" } ?? "@everyone"
            case .reply, .image, .video, .file, .record: return ""
            default: return segment.textPreview
            }
        }.joined()
    }

    func textSegments(_ body: JSONValue, key: String) throws -> [MessageSegment] {
        guard let content = body[key] else { return [] }
        guard case .string(let text) = content else { throw APIError.invalid }
        var result: [MessageSegment] = []
        var rest = text[...]
        while let match = rest.firstMatch(of: /<@!?(\d+)>/) {
            if match.range.lowerBound > rest.startIndex {
                result.append(.text(String(rest[..<match.range.lowerBound])))
            }
            result.append(.mention(userID: String(match.1)))
            rest = rest[match.range.upperBound...]
        }
        if !rest.isEmpty { result.append(.text(String(rest))) }
        return result
    }
}

extension MessageSegment {
    var botAsset: Asset? {
        switch self {
        case .image(let asset), .video(let asset), .record(let asset, _), .file(let asset): asset
        default: nil
        }
    }
}
