import Foundation
import ReiCore
import ReiProtocol

extension BotAPI {
    public func encode(event: DomainEvent) async -> [OutboundFrame] {
        guard event.selfID == selfID else { return [] }
        do {
            let fields: (String, JSONValue)?
            switch kind {
            case .qqOfficial: fields = try await qqEvent(event)
            case .discord: fields = try await discordEvent(event)
            case .feishu: fields = try await feishuEvent(event)
            }
            guard let (name, data) = fields else { return [] }
            if kind == .qqOfficial { qqRememberNotice(event, name: name) }
            let payload: JSONValue
            if kind == .feishu {
                payload = [
                    "schema": "2.0",
                    "header": [
                        "event_id": .string(event.id), "event_type": .string(name),
                        "create_time": .string(String(Int64(event.time.timeIntervalSince1970 * 1000))),
                        "app_id": .string(appID), "tenant_key": "rei",
                    ], "event": data,
                ]
            } else {
                payload = ["t": .string(name), "d": data, "id": .string(event.id)]
            }
            let frame = OutboundFrame(payload: payload, eventName: name)
            bufferDisconnected(frame)
            return [frame]
        } catch { return [] }
    }

    private func qqEvent(_ event: DomainEvent) async throws -> (String, JSONValue)? {
        switch event.payload {
        case .message(let message):
            if settings.qqGuildEvents {
                let name =
                    message.scene.isPrivate
                    ? "DIRECT_MESSAGE_CREATE"
                    : (message.content.mentions.contains(selfID) ? "AT_MESSAGE_CREATE" : "MESSAGE_CREATE")
                return (name, try await qqMessage(message, guild: true))
            }
            let name = message.scene.isPrivate ? "C2C_MESSAGE_CREATE" : "GROUP_AT_MESSAGE_CREATE"
            return (name, try await qqMessage(message))
        case .messageRecalled(let recall) where settings.qqGuildEvents:
            guard let original = try await platform.store.message(id: recall.messageID) else { return nil }
            return (
                recall.scene.isPrivate ? "DIRECT_MESSAGE_DELETE" : "MESSAGE_DELETE",
                ["message": try await qqMessage(original, guild: true), "op_user": try await user(recall.operatorID)]
            )
        case .friendAdded(let peer), .friendRemoved(let peer):
            let name: String
            if case .friendAdded = event.payload { name = "FRIEND_ADD" } else { name = "FRIEND_DEL" }
            return (name, ["openid": .string(peer), "timestamp": JSONValue(Int(event.time.timeIntervalSince1970))])
        case .groupMemberAdded(let member), .groupMemberRemoved(let member):
            let joined: Bool
            if case .groupMemberAdded = event.payload { joined = true } else { joined = false }
            if !settings.qqGuildEvents, member.userID == selfID {
                return (
                    joined ? "GROUP_ADD_ROBOT" : "GROUP_DEL_ROBOT",
                    [
                        "group_openid": .string(member.groupID), "op_member_openid": .string(member.operatorID),
                        "timestamp": JSONValue(Int(event.time.timeIntervalSince1970)),
                    ]
                )
            }
            if !settings.qqGuildEvents {
                return (
                    joined ? "GROUP_MEMBER_ADD" : "GROUP_MEMBER_REMOVE",
                    [
                        "group_openid": .string(member.groupID), "member_openid": .string(member.userID),
                        "timestamp": .string(event.time.ISO8601Format()),
                    ]
                )
            }
            return (
                joined ? "GUILD_MEMBER_ADD" : "GUILD_MEMBER_REMOVE",
                [
                    "guild_id": .string(member.groupID), "user": try await user(member.userID),
                    "op_user_id": .string(member.operatorID), "joined_at": .string(event.time.ISO8601Format()),
                    "roles": [],
                ]
            )
        default: return nil
        }
    }

    private func discordEvent(_ event: DomainEvent) async throws -> (String, JSONValue)? {
        switch event.payload {
        case .message(let message):
            if let interaction = try await commandInteraction(message) { return ("INTERACTION_CREATE", interaction) }
            return ("MESSAGE_CREATE", try await discordMessage(message))
        case .messageEdited(let message): return ("MESSAGE_UPDATE", try await discordMessage(message))
        case .messageRecalled(let recalled):
            return (
                "MESSAGE_DELETE",
                .compactObject([
                    "id": .string(recalled.messageID), "channel_id": .string(recalled.peerID),
                    "guild_id": recalled.scene == .group ? .string(recalled.peerID) : nil,
                ])
            )
        case .messageReaction(let change):
            return (
                change.added ? "MESSAGE_REACTION_ADD" : "MESSAGE_REACTION_REMOVE",
                .compactObject([
                    "message_id": .string(change.messageID), "channel_id": .string(change.peerID),
                    "guild_id": change.scene == .group ? .string(change.peerID) : nil,
                    "user_id": .string(change.userID), "emoji": ["id": .null, "name": .string(change.reaction.value)],
                    "burst": false, "type": 0,
                ])
            )
        case .groupMemberRemoved(let member):
            return (
                "GUILD_MEMBER_REMOVE", ["guild_id": .string(member.groupID), "user": try await user(member.userID)]
            )
        case .groupMemberAdded(let change):
            guard let member = try await platform.store.member(groupID: change.groupID, userID: change.userID) else {
                return nil
            }
            var fields = try await discordMember(member).objectValue ?? [:]
            fields["guild_id"] = .string(change.groupID)
            return ("GUILD_MEMBER_ADD", .object(fields))
        case .groupNameChanged(let id, _, _):
            guard let group = try await platform.store.group(id: id) else { return nil }
            return ("GUILD_UPDATE", try await discordGuild(group))
        default: return nil
        }
    }

    private func feishuEvent(_ event: DomainEvent) async throws -> (String, JSONValue)? {
        switch event.payload {
        case .message(let message):
            let rest = try await feishuMessage(message)
            let sender: JSONValue = [
                "sender_id": feishuIdentity(message.senderID),
                "sender_type": message.senderID == selfID ? "app" : "user", "tenant_key": "rei",
            ]
            let wire = JSONValue.compactObject([
                "chat_id": rest["chat_id"], "message_id": rest["message_id"], "parent_id": rest["parent_id"],
                "root_id": rest["root_id"], "thread_id": rest["thread_id"],
                "message_type": rest["msg_type"], "chat_type": message.scene.isPrivate ? "p2p" : "group",
                "content": rest["body"]?["content"], "create_time": rest["create_time"],
                "update_time": rest["update_time"], "mentions": rest["mentions"],
            ])
            return ("im.message.receive_v1", ["message": wire, "sender": sender])
        case .messageRecalled(let recalled):
            return (
                "im.message.recalled_v1",
                [
                    "message_id": .string("om_" + recalled.messageID),
                    "chat_id": .string((recalled.scene.isPrivate ? "oc_p2p_" : "oc_") + recalled.peerID),
                    "recall_time": .string(String(Int64(event.time.timeIntervalSince1970 * 1000))),
                    "recall_type": "message_owner",
                ]
            )
        case .messageReaction(let change):
            return (
                change.added ? "im.message.reaction.created_v1" : "im.message.reaction.deleted_v1",
                [
                    "message_id": .string("om_" + change.messageID),
                    "reaction_type": ["emoji_type": .string(change.reaction.value)],
                    "user_id": feishuIdentity(change.userID), "operator_type": "user",
                    "action_time": .string(String(Int64(event.time.timeIntervalSince1970 * 1000))),
                ]
            )
        case .groupMemberAdded(let member), .groupMemberRemoved(let member):
            let name: String
            if case .groupMemberAdded = event.payload {
                name = "im.chat.member.user.added_v1"
            } else {
                name = "im.chat.member.user.deleted_v1"
            }
            return (
                name,
                [
                    "chat_id": .string("oc_" + member.groupID), "operator_id": feishuIdentity(member.operatorID),
                    "users": [["user_id": feishuIdentity(member.userID)]],
                ]
            )
        default: return nil
        }
    }
}
