import CryptoKit
import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("QQ Official chat contracts", .timeLimit(.minutes(1)))
struct QQOfficialExtendedTests {
    @Test("Discovery and member lookup stay within the bot's guilds")
    func membership() async throws {
        let fixture = try await Fixture()
        let channels = try await fixture.call("GET", "/guilds/studio/channels")
        #expect(channels.value[0]?["id"] == "studio")
        #expect(channels.value[0]?["guild_id"] == "studio")
        #expect(try await fixture.call("GET", "/channels/studio").value == channels.value[0])
        #expect(try await fixture.call("GET", "/users/@me/guilds").value.arrayValue?.count == 1)
        let page = try await fixture.call("GET", "/guilds/studio/members", query: ["limit": "1.0", "after": "bot"])
        #expect(page.value.arrayValue?.count == 1)
        #expect(page.value[0]?["user"]?["id"] == "member")
        let member = try await fixture.call("GET", "/guilds/studio/members/member").value
        #expect(member["nick"] == "Studio Member")
        #expect(member["roles"] == ["1"])
        #expect(member["user"]?["bot"] == false)
        #expect(
            try await fixture.call("GET", "/channels/studio/members/member/permissions").value["permissions"] == "5")
        let admin = try await fixture.call("GET", "/channels/studio/roles/2/permissions").value
        #expect(admin == ["channel_id": "studio", "role_id": "2", "permissions": "7"])
        let owners = try await fixture.call("GET", "/guilds/studio/roles/4/members").value
        #expect(owners["data"]?[0]?["user"]?["id"] == "owner")
        #expect(owners["next"] == "0")
        #expect(
            try await fixture.call("GET", "/guilds/studio/roles/1/members", query: ["limit": "1"]).value["next"] == "1")
        let modern = try await fixture.call("GET", "/v2/groups/studio/members/member").value
        #expect(modern["member_openid"] == "member")
        #expect(modern["member_role"] == "member")
        #expect(modern["joined_at"] == member["joined_at"])
        #expect(try await fixture.call("GET", "/v2/groups/studio/members").value["members"]?.arrayValue?.count == 3)
        let legacy = try await fixture.call("POST", "/v2/groups/studio/members", body: ["limit": 1, "start_index": 1])
            .value
        #expect(legacy["members"]?[0]?["member_openid"] == "member")
        #expect(legacy["members"]?[0]?["join_timestamp"] == member["joined_at"])
        #expect(legacy["next_index"] == 2)
        #expect(try await fixture.call("GET", "/v2/groups/studio/info").value["group_member_num"] == 3)
        for route in [
            "/guilds/private/members", "/guilds/private/channels", "/channels/private/members/outsider/permissions",
            "/v2/groups/private/members/outsider",
        ] {
            #expect(try await fixture.call("GET", route).status == 403)
        }
        for route in [
            "/guilds/studio/members/outsider", "/v2/groups/studio/members/outsider",
            "/channels/studio/members/outsider/permissions", "/guilds/missing",
        ] {
            #expect(try await fixture.call("GET", route).status == 404)
        }
        #expect(try await fixture.call("GET", "/guilds/studio/members", query: ["limit": "0"]).status == 400)
    }

    @Test("Guild moderation uses the platform's hierarchy and never partially performs unsupported requests")
    func moderation() async throws {
        let fixture = try await Fixture()
        let guild = "/guilds/studio"
        let person = guild + "/members/member"
        let group = "/v2/groups/studio"
        #expect(
            try await fixture.call(
                "PATCH", person + "/mute", body: ["mute_seconds": "120", "mute_end_timestamp": "None"]
            ).status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member")?.isMuted == true)
        #expect(
            try await fixture.call("GET", "/channels/studio/members/member/permissions").value["permissions"] == "1")
        #expect(
            try await fixture.call("GET", group + "/restrict_chat_setting").value["members"]?[0]?["member_openid"]
                == "member")
        #expect(
            try await fixture.call(
                "POST", group + "/restrict_chat_setting", body: ["members": [["member_openid": "member", "op": "del"]]]
            ).status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member")?.isMuted == false)
        let until = Date.now.addingTimeInterval(120)
        #expect(
            try await fixture.call(
                "PATCH", person + "/mute",
                body: ["mute_seconds": "None", "mute_end_timestamp": .string(String(Int(until.timeIntervalSince1970)))]
            ).status == 204)
        let storedUntil = try #require(try await fixture.store.member(groupID: "studio", userID: "member")?.mutedUntil)
        #expect(abs(storedUntil.timeIntervalSince(until)) < 2)
        #expect(try await fixture.call("PATCH", person + "/mute", body: ["mute_seconds": "0"]).status == 204)
        #expect(
            try await fixture.call("PATCH", guild + "/members/owner/mute", body: ["mute_seconds": "15"]).status == 403)
        #expect(try await fixture.call("PATCH", person + "/mute", body: ["mute_seconds": "-1"]).status == 400)
        #expect(try await fixture.call("PATCH", guild + "/mute", body: ["mute_seconds": "60"]).status == 204)
        #expect(try await fixture.store.group(id: "studio")?.wholeMuted == false)
        #expect(try await fixture.store.isGroupEffectivelyMuted(groupID: "studio") == true)
        await #expect(throws: PlatformError.self) {
            _ = try await fixture.platform.sendMessage(
                scene: .group, peerID: "studio", senderID: "member", selfID: "bot",
                content: [.text("blocked by the whole-group mute")])
        }
        _ = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "bot", selfID: "bot", content: [.text("admin speaks")])
        _ = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "owner", selfID: "bot", content: [.text("owner speaks")])
        #expect(
            try await fixture.call("GET", group + "/restrict_chat_setting").value["global_rule"]?["mode"] == "always")
        #expect(try await fixture.call("PATCH", guild + "/mute", body: ["mute_seconds": "0"]).status == 204)
        #expect(try await fixture.store.isGroupEffectivelyMuted(groupID: "studio") == false)
        _ = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "member", selfID: "bot", content: [.text("unmuted")])
        #expect(try await fixture.call("PUT", person + "/roles/2").status == 403)
        #expect(try await fixture.call("DELETE", person, body: ["delete_history_msg_days": 3]).status == 501)
        #expect(
            try await fixture.call(
                "POST", group + "/batch_remove_members", body: ["member_openids": ["member", "owner"]]
            ).status == 403)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member") != nil)
        #expect(try await fixture.call("DELETE", guild + "/members/bot").status == 403)
        #expect(try await fixture.call("DELETE", guild + "/members/owner").status == 403)
        #expect(try await fixture.call("DELETE", person, body: ["add_blacklist": true]).status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member") == nil)
        #expect(
            try await fixture.store.groupBlacklist(groupID: "studio", operatorID: "bot", after: nil, limit: 10)
                .map(\.user.id) == ["member"])
        #expect(try await fixture.call("GET", person).status == 404)
        #expect(try await fixture.call("DELETE", person).status == 404)
    }

    @Test("Timed whole-group mutes expire, block ordinary members, and require administration")
    func timedWholeMute() async throws {
        let fixture = try await Fixture()
        let guild = "/guilds/studio"
        let group = "/v2/groups/studio"
        #expect(try await fixture.call("PATCH", guild + "/mute", body: ["mute_seconds": "60"]).status == 204)
        guard case .timed(_, let end) = try await fixture.store.groupMutePolicy(groupID: "studio") else {
            Issue.record("Expected a timed whole-group mute")
            return
        }
        #expect(abs(end.timeIntervalSinceNow - 60) < 3)
        #expect(
            try await fixture.store.isGroupEffectivelyMuted(groupID: "studio", at: end.addingTimeInterval(1)) == false)
        let settings = try await fixture.call("GET", group + "/restrict_chat_setting").value
        #expect(settings["global_rule"]?["mode"] == "always")
        #expect(settings["global_rule"]?["schedule_rules"]?.arrayValue?.isEmpty == true)
        #expect(
            try await fixture.call("PATCH", guild + "/mute", body: ["mute_seconds": "0"]).status == 204)
        #expect(try await fixture.store.groupMutePolicy(groupID: "studio") == .off)

        let until = Date.now.addingTimeInterval(90)
        let mute: JSONValue = [
            "members": [["member_openid": "member", "op": "add", "mute_expire_at": .string(until.ISO8601Format())]]
        ]
        #expect(try await fixture.call("POST", group + "/restrict_chat_setting", body: mute).status == 204)
        let storedUntil = try #require(try await fixture.store.member(groupID: "studio", userID: "member")?.mutedUntil)
        #expect(abs(storedUntil.timeIntervalSince(until)) < 2)
        let muted = try await fixture.call("GET", group + "/restrict_chat_setting").value["members"]
        #expect(muted?[0]?["member_openid"] == "member")
        #expect(muted?[0]?["mute_expire_at"] != nil)

        let ordinary = try await Fixture(botRole: .member)
        #expect(try await ordinary.call("PATCH", "/guilds/studio/mute", body: ["mute_seconds": "60"]).status == 403)
        #expect(
            try await ordinary.call(
                "POST", "/v2/groups/studio/restrict_chat_setting",
                body: [
                    "members": [
                        ["member_openid": "member", "op": "del"]
                    ]
                ]
            ).status == 403)
        #expect(
            try await ordinary.call(
                "POST", "/v2/groups/studio/batch_remove_members", body: ["member_openids": ["member"]]
            ).status == 403)
        #expect(
            try await ordinary.call(
                "POST", "/v2/groups/studio/member_blacklist",
                body: ["op": "add", "member_openids": ["member"]]
            ).status == 403)
        #expect(try await ordinary.call("GET", "/v2/groups/studio/join_request_list").status == 403)
        #expect(
            try await ordinary.call(
                "POST", "/v2/groups/studio/approval_join_request/member", body: ["op": "approve"]
            ).status == 403)

        let owner = try await Fixture(botRole: .owner)
        #expect(try await owner.call("PATCH", "/guilds/studio/mute", body: ["mute_seconds": "60"]).status == 204)
        #expect(
            try await owner.call("PATCH", "/guilds/studio/members/owner/mute", body: ["mute_seconds": "15"]).status
                == 204)
    }

    @Test("Persisted blacklist entries block direct adds, invitations, and join approvals")
    func blacklist() async throws {
        let fixture = try await Fixture()
        let group = "/v2/groups/studio"
        let blacklist = group + "/member_blacklist"
        let removed = try await fixture.call(
            "POST", group + "/batch_remove_members",
            body: ["member_openids": ["member"], "add_to_member_blacklist": true])
        #expect(removed.status == 200)
        #expect(removed.value["add_to_member_blacklist_fail_openids"]?.arrayValue?.isEmpty == true)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member") == nil)
        let first = try await fixture.call("GET", blacklist).value
        #expect(first["users"]?[0]?["member_openid"] == "member")
        #expect(first["users"]?[0]?["username"] == "Member")
        #expect(first["users"]?[0]?["bot"] == false)
        #expect(first["next_cursor"] == nil)
        await #expect(throws: PlatformError.self) {
            _ = try await fixture.platform.addMember(groupID: "studio", userID: "member", operatorID: "owner")
        }
        await #expect(throws: PlatformError.self) {
            _ = try await fixture.platform.requestJoinGroup(
                groupID: "studio", requesterID: "member", targetBotID: "bot")
        }
        await #expect(throws: PlatformError.self) {
            _ = try await fixture.platform.inviteToGroup(
                groupID: "studio", inviterID: "owner", inviteeID: "member")
        }

        try await fixture.store.save(User(id: "pending", name: "Pending"))
        let request = try await fixture.platform.requestJoinGroup(
            groupID: "studio", requesterID: "pending", targetBotID: "bot")
        let pending = try await fixture.call("GET", group + "/join_request_list").value
        #expect(pending["list"]?[0]?["member_openid"] == "pending")
        #expect(pending["list"]?[0]?["join_request_id"] == .string(request.id))
        #expect(pending["list"]?[0]?["apply_source"] == "self_apply")
        #expect(pending["list"]?[0]?["bot"] == false)
        #expect(pending["next_cursor"] == "")

        #expect(
            try await fixture.call("POST", blacklist, body: ["op": "add", "member_openids": ["pending"]]).status
                == 200)
        let page = try await fixture.call("GET", blacklist, query: ["limit": "1"]).value
        #expect(page["users"]?.arrayValue?.count == 1)
        #expect(page["next_cursor"] == "member")
        let next = try await fixture.call("GET", blacklist, query: ["limit": "1", "cursor": "member"]).value
        #expect(next["users"]?[0]?["member_openid"] == "pending")
        #expect(next["next_cursor"] == nil)

        #expect(
            try await fixture.call(
                "POST", group + "/approval_join_request/pending",
                body: ["op": "approve", "join_request_id": .string(request.id)]
            ).status == 403)
        #expect(try await fixture.store.member(groupID: "studio", userID: "pending") == nil)
        #expect(try await fixture.store.request(flag: request.flag)?.resolution == nil)

        #expect(
            try await fixture.call("POST", blacklist, body: ["op": "del", "member_openids": ["pending"]]).status
                == 200)
        #expect(
            try await fixture.call(
                "POST", group + "/approval_join_request/pending",
                body: ["op": "approve", "join_request_id": .string(request.id)]
            ).status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "pending") != nil)
        #expect(
            try await fixture.call("GET", group + "/join_request_list").value["list"]?.arrayValue?.isEmpty == true)

        try await fixture.store.save(User(id: "declined", name: "Declined"))
        let decline = try await fixture.platform.requestJoinGroup(
            groupID: "studio", requesterID: "declined", targetBotID: "bot")
        #expect(
            try await fixture.call(
                "POST", group + "/approval_join_request/declined",
                body: [
                    "op": "decline", "join_request_id": .string(decline.id), "reject_reason": "no",
                    "add_to_member_blacklist": true,
                ]
            ).status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "declined") == nil)
        #expect(
            try await fixture.store.groupBlacklist(groupID: "studio", operatorID: "bot", after: nil, limit: 10)
                .map(\.user.id).contains("declined"))
    }

    @Test("Only the owner can change the built-in administrator role")
    func roles() async throws {
        let fixture = try await Fixture(botRole: .owner)
        let role = "/guilds/studio/members/member/roles/"
        #expect(try await fixture.call("PUT", role + "2").status == 204)
        #expect(try await fixture.call("GET", "/guilds/studio/members/member").value["roles"] == ["2"])
        #expect(try await fixture.call("PUT", role + "5", body: ["channel": ["id": "studio"]]).status == 501)
        #expect(try await fixture.call("DELETE", role + "2").status == 204)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member")?.role == .member)
        #expect(
            try await fixture.call(
                "POST", "/v2/groups/studio/batch_remove_members", body: ["member_openids": ["member"]]
            ).status == 200)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member") == nil)
    }

    @Test("Bad credentials and application IDs fail before accessing a channel")
    func authentication() async throws {
        let fixture = try await Fixture()
        for auth in ["", "Bot secret", "QQBot incorrect"] {
            let reply = try await fixture.call(
                "POST", "/channels/studio/messages", body: ["content": "not sent"], auth: auth)
            #expect(reply.status == 401)
            #expect(reply.value["code"] == 401)
            #expect(reply.value["message"]?.stringValue?.isEmpty == false)
        }
        #expect(try await fixture.call("GET", "/guilds/studio/members", app: "wrong-app").status == 401)
        #expect(
            try await fixture.call(
                "POST", "/app/getAppAccessToken", body: ["appId": "app", "clientSecret": "incorrect"]
            ).status == 401)
        #expect(
            try await fixture.call("POST", "/channels/studio/messages", raw: Data("{}".utf8), type: "text/plain").status
                == 415)
        #expect(try await fixture.store.messages(in: fixture.studio).isEmpty)
    }

    @Test("Guild channel messages escape literal text, resolve mentions and scope quoted messages")
    func guildMessages() async throws {
        let fixture = try await Fixture()
        let route = "/channels/studio/messages"
        let original = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "member", selfID: "bot", content: [.text("previous")])
        let reply = try await fixture.call(
            "POST", route,
            body: [
                "content": "&lt;@bot&gt; &amp; <@!member> @everyone <emoji:14>", "msg_id": .string(original.id),
                "message_reference": ["message_id": .string(original.id)],
            ]
        ).value
        let id = try #require(reply["id"]?.stringValue)
        #expect(
            try await fixture.store.message(id: id)?.content == [
                .reply(messageID: original.id), .text("<@bot> & "), .mention(userID: "member"), .text(" "),
                .mention(userID: nil), .text(" "), .face(id: "14", name: nil),
            ])
        #expect(reply["content"] == "&lt;@bot&gt; &amp; <@member> @everyone <emoji:14>")
        #expect(reply["mention_everyone"] == true)
        #expect(reply["mentions"]?[0]?["username"] == "Member")
        #expect(reply["member"]?["roles"] == ["2"])
        #expect(reply["author"]?["member_openid"] == nil)
        #expect(
            try await fixture.call("GET", route + "/" + id).value["message_reference"]?["message_id"]
                == .string(original.id))
        let direct = try await fixture.platform.sendMessage(
            scene: .friend, peerID: "member", senderID: "member", selfID: "bot", content: [.text("private")])
        #expect(try await fixture.call("GET", route + "/" + direct.id).status == 404)
        #expect(
            try await fixture.call("POST", route, body: ["content": "wrong chat", "msg_id": .string(direct.id)]).status
                == 404)
        #expect(
            try await fixture.call(
                "POST", route, body: ["content": "wrong chat", "message_reference": ["message_id": .string(direct.id)]]
            ).status == 404)
        #expect(try await fixture.call("POST", route, body: ["content": "<@outsider>"]).status == 404)
        #expect(
            try await fixture.call("POST", route, body: ["content": "not just text", "keyboard": [:]]).status == 501)
        #expect(try await fixture.call("POST", route, body: ["content": "x", "message_reference": [:]]).status == 400)
        let ignored = try await fixture.call(
            "POST", route,
            body: [
                "content": "standalone",
                "message_reference": ["message_id": "missing", "ignore_get_message_error": true],
            ])
        #expect(ignored.status == 200)
        #expect(ignored.value["message_reference"] == nil)
        #expect(try await fixture.call("DELETE", route + "/" + id).status == 200)
        #expect(try await fixture.call("GET", route + "/" + id).status == 404)
    }

    @Test("Creating and replying to guild DMs checks the source membership and private conversation")
    func guildDirectMessages() async throws {
        let fixture = try await Fixture(guildEvents: true)
        let create = "/users/@me/dms"
        #expect(
            try await fixture.call("POST", create, body: ["recipient_id": "outsider", "source_guild_id": "studio"])
                .status == 404)
        #expect(
            try await fixture.call("POST", create, body: ["recipient_id": "outsider", "source_guild_id": "private"])
                .status == 403)
        #expect(
            try await fixture.call("POST", "/dms/outsider/messages", body: ["content": "no direct session"]).status
                == 404)
        let opened = try await fixture.call(
            "POST", create, body: ["recipient_id": "member", "source_guild_id": "studio"]
        ).value
        let guild = try #require(opened["guild_id"]?.stringValue)
        let channel = try #require(opened["channel_id"]?.stringValue)
        let route = "/dms/\(guild)/messages"
        let sent = try await fixture.call("POST", route, body: ["markdown": ["content": "**direct**"]]).value
        let id = try #require(sent["id"]?.stringValue)
        #expect(sent["guild_id"] == opened["guild_id"])
        #expect(sent["src_guild_id"] == "studio")
        #expect(sent["channel_id"] == opened["channel_id"])
        #expect(try await fixture.store.message(id: id)?.chat == Chat(scene: .temp, peerID: "member", selfID: "bot"))
        #expect(try await fixture.call("GET", "/channels/\(channel)/messages/\(id)").value["content"] == "**direct**")
        #expect(try await fixture.call("DELETE", "/v2/users/member/messages/\(id)").status == 404)
        let incoming = try await fixture.platform.sendMessage(
            scene: .friend, peerID: "outsider", senderID: "outsider", selfID: "bot", content: [.text("incoming direct")]
        )
        let event = try #require(
            await fixture.api.encode(event: DomainEvent(selfID: "bot", payload: .message(incoming))).first)
        #expect(event.eventName == "DIRECT_MESSAGE_CREATE")
        let eventGuild = try #require(event.payload["d"]?["guild_id"]?.stringValue)
        let passive = try await fixture.call(
            "POST", "/dms/\(eventGuild)/messages", body: ["content": "heard", "msg_id": .string(incoming.id)])
        #expect(passive.status == 200)
        #expect(passive.value["message_reference"] == nil)
        #expect(try await fixture.call("DELETE", "/dms/\(eventGuild)/messages/\(incoming.id)").status == 403)
        #expect(try await fixture.call("DELETE", route + "/" + id).status == 200)
        try await fixture.platform.removeMember(groupID: "studio", userID: "member", operatorID: "bot")
        #expect(try await fixture.call("POST", route, body: ["content": "no longer a member"]).status == 404)
    }

    @Test("C2C and group v2 sends distinguish passive replies from quoted messages", arguments: [false, true])
    func v2Messages(group: Bool) async throws {
        let fixture = try await Fixture()
        let route = group ? "/v2/groups/studio/messages" : "/v2/users/member/messages"
        let original = try await fixture.platform.sendMessage(
            scene: group ? .group : .friend, peerID: group ? "studio" : "member", senderID: "member", selfID: "bot",
            content: [.text("source")])
        let passive = try await fixture.call(
            "POST", route,
            body: ["msg_type": 0, "msg_seq": 1, "msg_id": .string(original.id), "content": "plain &lt; value"]
        ).value
        let id = try #require(passive["id"]?.stringValue)
        #expect(try await fixture.store.message(id: id)?.content == [.text("plain &lt; value")])
        let index = try #require(passive["ext_info"]?["ref_idx"]?.stringValue)
        #expect(index.hasPrefix("REFIDX"))
        let reference = try await fixture.call(
            "POST", route,
            body: [
                "content": "<qqbot-at-user id=\"member\" /> answer",
                "message_reference": ["message_id": .string(index)],
            ]
        ).value
        let referencedID = try #require(reference["id"]?.stringValue)
        let referenced = try #require(try await fixture.store.message(id: referencedID))
        #expect(referenced.content == [.reply(messageID: id), .mention(userID: "member"), .text(" answer")])
        let event = try #require(
            await fixture.api.encode(event: DomainEvent(selfID: "bot", payload: .message(referenced))).first)
        let data = try #require(event.payload["d"])
        #expect(event.eventName == (group ? "GROUP_AT_MESSAGE_CREATE" : "C2C_MESSAGE_CREATE"))
        #expect(data["author"]?[group ? "member_openid" : "user_openid"] == "bot")
        #expect(data["group_openid"] == (group ? .string("studio") : nil))
        #expect(data["message_type"] == 103)
        #expect(data["message_scene"]?["ext"]?.arrayValue?.contains(.string("ref_msg_idx=" + index)) == true)
        #expect(data["msg_elements"]?[0]?["msg_idx"] == .string(index))
        #expect(data["msg_elements"]?[0]?["content"] == "plain &amp;lt; value")
        #expect(data["msg_elements"]?[0]?["author"]?["bot"] == true)
        #expect(data["mentions"]?[0]?["scope"] == "single")
        #expect(data["mentions"]?[0]?["member_openid"] == "member")
        #expect(
            try await fixture.call(
                "POST", "/v2/users/outsider/messages",
                body: ["content": "cross-chat", "message_reference": ["message_id": .string(index)]]
            ).status == 404)
        #expect(
            try await fixture.call("POST", route, body: ["msg_type": 3, "content": "do not discard my card"]).status
                == 501)
        #expect(
            try await fixture.call("POST", route, body: ["msg_type": "wrong", "content": "not sent"]).status == 400)
        #expect(try await fixture.call("DELETE", route + "/" + id).status == 200)
        #expect(try await fixture.call("DELETE", route + "/" + id).status == 404)
    }

    @Test("Repeated passive sends reserve one sequence and release it when the platform refuses the send")
    func passiveRetries() async throws {
        let fixture = try await Fixture()
        let route = "/v2/groups/studio/messages"
        let original = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "member", selfID: "bot", content: [.text("ping")])
        let body: JSONValue = ["msg_id": .string(original.id), "content": "reply"]
        try await fixture.platform.muteMember(groupID: "studio", userID: "bot", operatorID: "owner", duration: 120)
        #expect(try await fixture.call("POST", route, body: body).status == 403)
        try await fixture.platform.muteMember(groupID: "studio", userID: "bot", operatorID: "owner", duration: 0)
        async let first = fixture.call("POST", route, body: body)
        async let retry = fixture.call("POST", route, body: body)
        let results = try await [first.status, retry.status].sorted()
        #expect(results == [200, 400])
        for sequence in 2...5 {
            let reply = try await fixture.call(
                "POST", route,
                body: ["msg_id": .string(original.id), "msg_seq": JSONValue(sequence), "content": "next"])
            #expect(reply.status == 200)
        }
        let extra = try await fixture.call(
            "POST", route, body: ["msg_id": .string(original.id), "msg_seq": 6, "content": "over limit"])
        #expect(extra.status == 429)
        #expect(extra.value["code"] == 22_009)
        var old = original
        old.time = .now.addingTimeInterval(-301)
        try await fixture.store.save(old)
        #expect(try await fixture.call("POST", route, body: body).status == 400)
        #expect(try await fixture.store.messages(in: fixture.studio).count == 6)
    }

    @Test("Media tickets can be reused within C2C or group chat and preserve the upload metadata")
    func media() async throws {
        let fixture = try await Fixture()
        let peer = "/v2/users/member"
        let group = "/v2/groups/studio"
        let bytes = Data("report".utf8)
        let upload: JSONValue = [
            "file_type": 4, "file_data": .string(bytes.base64EncodedString()), "file_name": "/private/work/report.txt",
            "srv_send_msg": false,
        ]
        let file = try await fixture.call("POST", peer + "/files", body: upload).value
        let ticket = try #require(file["file_info"]?.stringValue)
        let hash = try #require(file["file_uuid"]?.stringValue)
        #expect(ticket != hash)
        #expect(file["ttl"] == 3600)
        #expect(try await fixture.store.messages(in: fixture.friend).isEmpty)
        let content: JSONValue = ["msg_type": 7, "media": ["file_info": .string(ticket)], "content": "caption"]
        #expect(try await fixture.call("POST", group + "/messages", body: content).status == 403)
        #expect(try await fixture.call("POST", "/v2/users/outsider/messages", body: content).status == 200)
        #expect(
            try await fixture.call(
                "POST", peer + "/messages", body: ["msg_type": 7, "media": ["file_info": .string(hash)]]
            ).status == 400)
        let immediate = try await fixture.call(
            "POST", group + "/files",
            body: [
                "file_type": 4, "file_data": .string(bytes.base64EncodedString()), "file_name": "renamed.txt",
                "srv_send_msg": true,
            ]
        ).value
        #expect(try await fixture.store.message(id: try #require(immediate["id"]?.stringValue))?.chat == fixture.studio)
        let reply = try await fixture.call("POST", peer + "/messages", body: content).value
        let replyID = try #require(reply["id"]?.stringValue)
        let stored = try #require(try await fixture.store.message(id: replyID))
        guard case .file(let asset) = stored.content.last else {
            Issue.record("Expected a file segment")
            return
        }
        #expect(stored.content.first == .text("caption"))
        #expect(asset.name == "report.txt")
        let wire = try await fixture.api.qqMessage(stored)
        let attachment = try #require(wire["attachments"]?[0])
        #expect(attachment["size"] == JSONValue(bytes.count))
        #expect(attachment["filename"] == "report.txt")
        let address = try #require(attachment["url"]?.stringValue)
        let token = try #require(URLComponents(string: address)?.queryItems?.first?.value)
        #expect(await fixture.api.resource(id: hash, token: token)?.data == bytes)
        #expect(
            try await fixture.call(
                "POST", group + "/files", body: ["file_type": 4, "url": .string(address), "srv_send_msg": false]
            ).status == 200)
        #expect(
            try await fixture.call(
                "POST", peer + "/files", body: ["file_type": 4, "url": .string(address + "invalid")]
            ).status == 403)
        for path in ["file:///not-a-resource", "/not-a-resource", "data:text/plain,hi"] {
            #expect(
                try await fixture.call("POST", peer + "/files", body: ["file_type": 4, "url": .string(path)]).status
                    == 400)
        }
        #expect(
            try await fixture.call("POST", peer + "/files", body: ["file_type": 4, "file_data": "!!!"]).status == 400)
        #expect(try await fixture.call("POST", peer + "/files", body: ["upload_id": "not-staged"]).status == 404)
    }

    @Test("HTTP media uploads read bytes without forwarding credentials, cookies, or redirects")
    func mediaURL() async throws {
        let fixture = try await Fixture()
        let server = HTTPServer(port: 0) { request in
            guard request.method == "GET", request.headers["Authorization"] == nil, request.headers["Cookie"] == nil
            else { return .empty(status: 403) }
            switch request.path {
            case "/sample.mp4":
                return HTTPResponse(headers: [("Content-Type", "video/mp4")], body: Data("video bytes".utf8))
            case "/moved": return HTTPResponse(status: 302, headers: [("Location", "/sample.mp4")])
            default: return .empty(status: 404)
            }
        }
        try await server.start()
        defer { server.stop() }
        let origin = "http://127.0.0.1:\(try #require(server.listeningPort))"
        let route = "/v2/groups/studio/files"
        let result = try await fixture.call(
            "POST", route, body: ["file_type": 2, "url": .string(origin + "/sample.mp4"), "srv_send_msg": true])
        let id = try #require(result.value["id"]?.stringValue)
        guard case .video(let asset) = try await fixture.store.message(id: id)?.content.first else {
            Issue.record("Expected a video segment")
            return
        }
        #expect(asset.name == "sample.mp4")
        #expect(asset.mimeType == "video/mp4")
        #expect(asset.byteCount == 11)
        for path in ["/missing", "/moved"] {
            #expect(
                try await fixture.call(
                    "POST", route, body: ["file_type": 2, "url": .string(origin + path), "srv_send_msg": true]
                ).status == 400)
        }
        #expect(try await fixture.store.messages(in: fixture.studio).count == 1)
    }

    @Test("Guild multipart accepts NoneBot's wrapped reference and returns a signed image URL")
    func multipart() async throws {
        let fixture = try await Fixture()
        let ping = try await fixture.platform.sendMessage(
            scene: .group, peerID: "studio", senderID: "member", selfID: "bot", content: [.text("ping")])
        let bytes = try #require(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/rO8AAAAASUVORK5CYII="))
        let prefix =
            "--form\r\nContent-Disposition: form-data; name=\"file_image\"; filename=\"file_image\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        let reference =
            "\r\n--form\r\nContent-Disposition: form-data; name=\"message_reference\"; filename=\"message_reference\"\r\nContent-Type: application/json\r\n\r\n"
        let type = "multipart/form-data; boundary=form"
        let route = "/channels/studio/messages"
        let data = Data(prefix.utf8) + bytes + Data(reference.utf8)
        let body = data + Data("{\"message_reference\":{\"message_id\":\"\(ping.id)\"}}\r\n--form--\r\n".utf8)
        let message = try await fixture.call("POST", route, raw: body, type: type).value
        let asset = try #require(message["attachments"]?[0])
        #expect(message["message_reference"]?["message_id"] == .string(ping.id))
        #expect(asset["content_type"] == "image/png")
        #expect(asset["width"] == 1)
        #expect(asset["height"] == 1)
        let sent = try await fixture.call("POST", route, body: ["image": try #require(asset["url"])])
        #expect(sent.value["attachments"]?[0]?["size"] == JSONValue(bytes.count))
        #expect(
            try await fixture.call("POST", route, raw: data + Data("bad-json\r\n--form--\r\n".utf8), type: type).status
                == 400)
        #expect(
            try await fixture.call(
                "POST", route, body: ["content": "must not ignore image", "image": "file:///not-a-resource"]
            ).status == 400)
        #expect(
            try await fixture.call(
                "POST", "/channels/studio/files",
                body: ["file_type": 1, "file_data": .string(bytes.base64EncodedString())]
            ).status == 404)
    }

    @Test("Chunked uploads scope every phase, verify checksums, and finalize once", arguments: [false, true])
    func chunks(group: Bool) async throws {
        let fixture = try await Fixture()
        let otherApp = try await Fixture(applicationID: "another-app")
        let base = group ? "/v2/groups/studio" : "/v2/users/member"
        let foreign = group ? "/v2/groups/second" : "/v2/users/outsider"
        try await fixture.store.save(Group(id: "second", name: "Second"))
        try await fixture.store.save(GroupMember(groupID: "second", userID: "bot"))
        let first = Data(repeating: 0x77, count: QQUploadPlan.blockSize)
        let last = Data("last".utf8)
        let data = first + last
        let prepared = try await fixture.call("POST", base + "/upload_prepare", body: uploadMetadata(data)).value
        let id = try #require(prepared["upload_id"])
        let parts = try #require(prepared["parts"]?.arrayValue)
        #expect(prepared["block_size"] == JSONValue(first.count))
        #expect(parts.map { $0["index"] } == [1, 2])
        let finish: JSONValue = ["upload_id": id, "srv_send_msg": true]
        #expect(try await fixture.call("POST", base + "/files", body: finish).status == 400)
        for position in parts.indices.reversed() {
            let bytes = position == 0 ? first : last
            let url = try #require(parts[position]["presigned_url"]?.stringValue.flatMap(URLComponents.init(string:)))
            let token = try #require(url.queryItems?.first?.value)
            #expect(url.host == "127.0.0.1")
            let part: JSONValue = [
                "upload_id": id, "part_index": JSONValue(position + 1), "block_size": JSONValue(bytes.count),
                "md5": .string(Self.hex(Insecure.MD5.hash(data: bytes))),
            ]
            #expect(try await fixture.call("POST", base + "/upload_part_finish", body: part).status == 400)
            #expect(try await fixture.putPart(token, bytes: Data()).status == 400)
            #expect(try await otherApp.putPart(token, bytes: bytes).status == 403)
            #expect(try await fixture.putPart("invalid", bytes: bytes).status == 403)
            #expect(try await fixture.putPart(token, bytes: bytes).status == 200)
            var bad = try #require(part.objectValue)
            bad["md5"] = .string(String(repeating: "0", count: 32))
            #expect(try await fixture.call("POST", base + "/upload_part_finish", body: .object(bad)).status == 400)
            #expect(try await fixture.call("POST", foreign + "/upload_part_finish", body: part).status == 404)
            #expect(try await fixture.call("POST", base + "/upload_part_finish", body: part).status == 200)
            #expect(try await fixture.call("POST", base + "/upload_part_finish", body: part).status == 200)
            #expect(try await fixture.putPart(token, bytes: bytes).status == 200)
            #expect(try await fixture.putPart(token, bytes: Data(repeating: 0x78, count: bytes.count)).status == 400)
        }
        #expect(try await fixture.call("POST", foreign + "/files", body: finish).status == 404)
        #expect(try await otherApp.call("POST", base + "/files", body: finish).status == 404)
        let result = try await fixture.call("POST", base + "/files", body: finish)
        #expect(result.status == 200)
        #expect(try await fixture.call("POST", base + "/files", body: finish).value == result.value)
        let sent = try await fixture.store.messages(in: group ? fixture.studio : fixture.friend)
        #expect(sent.count == 1)
        guard case .file(let asset) = sent.first?.content.first else {
            Issue.record("Expected the assembled file")
            return
        }
        #expect(asset.name == "demo.bin")
        #expect(asset.id == Self.hex(SHA256.hash(data: data)))
        #expect(await fixture.api.media.data(for: asset.id) == data)
    }

    @Test("Staging expires and enforces declared size, capacity, and all three digests")
    func uploadLimits() async throws {
        let fixture = try await Fixture()
        let base = "/v2/users/member"
        let bytes = Data("chunk".utf8)
        let metadata = try #require(uploadMetadata(bytes).objectValue)
        for key in ["md5", "sha1", "md5_10m"] {
            var wrong = metadata
            wrong[key] = .string(String(repeating: "0", count: key == "sha1" ? 40 : 32))
            let plan = try await fixture.call("POST", base + "/upload_prepare", body: .object(wrong)).value
            let id = try #require(plan["upload_id"])
            let url = try #require(
                plan["parts"]?[0]?["presigned_url"]?.stringValue.flatMap(URLComponents.init(string:)))
            #expect(try await fixture.putPart(try #require(url.queryItems?.first?.value), bytes: bytes).status == 200)
            #expect(
                try await fixture.call(
                    "POST", base + "/upload_part_finish",
                    body: ["upload_id": id, "part_index": 1, "block_size": 5, "md5": try #require(metadata["md5"])]
                ).status == 200)
            #expect(try await fixture.call("POST", base + "/files", body: ["upload_id": id]).status == 400)
            #expect(try await fixture.call("POST", base + "/files", body: ["upload_id": id]).status == 404)
        }
        #expect(try await fixture.store.asset(id: Self.hex(SHA256.hash(data: bytes))) == nil)
        var large = metadata
        large["file_size"] = JSONValue(HTTPServer.maxBodyBytes + 1)
        #expect(try await fixture.call("POST", base + "/upload_prepare", body: .object(large)).status == 400)
        large["file_size"] = JSONValue(HTTPServer.maxBodyBytes)
        let held = try await fixture.call("POST", base + "/upload_prepare", body: .object(large)).value
        #expect(try await fixture.call("POST", base + "/upload_prepare", body: .object(large)).status == 200)
        #expect(try await fixture.call("POST", base + "/upload_prepare", body: .object(metadata)).status == 429)
        await fixture.api.qqUploads.purge(at: .now.addingTimeInterval(QQUploadPlan.lifetime + 1))
        let old = try #require(held["upload_id"])
        #expect(try await fixture.call("POST", base + "/files", body: ["upload_id": old]).status == 404)
        #expect(try await fixture.call("POST", base + "/upload_prepare", body: .object(metadata)).status == 200)
    }

    @Test("Only an emitted compatible notice grants an event-only reply in the original app and chat")
    func noticeReplies() async throws {
        let fixture = try await Fixture()
        let other = try await Fixture(applicationID: "other")
        let friend = DomainEvent(selfID: "bot", payload: .friendAdded(userID: "member"))
        let body: JSONValue = ["content": "welcome", "event_id": .string(friend.id)]
        let peer = "/v2/users/member/messages"
        #expect(try await fixture.call("POST", peer, body: body).status == 404)
        let encoded = try #require(await fixture.api.encode(event: friend).first)
        #expect(encoded.eventName == "FRIEND_ADD")
        #expect(encoded.payload["id"] == .string(friend.id))
        #expect(try await fixture.call("POST", "/v2/users/outsider/messages", body: body).status == 404)
        #expect(try await fixture.call("POST", "/v2/groups/studio/messages", body: body).status == 404)
        #expect(try await other.call("POST", peer, body: body).status == 404)
        #expect(
            try await fixture.call(
                "POST", peer, body: ["event_id": .string(friend.id), "msg_id": "another", "content": "invalid"]
            ).status == 400)
        #expect(try await fixture.call("POST", peer, body: body).status == 200)
        #expect(try await fixture.store.messages(in: fixture.friend).first?.content == [.text("welcome")])
        _ = await fixture.api.encode(event: friend)
        #expect(try await fixture.call("POST", peer, body: body).status == 400)
        for (name, user) in [("GROUP_ADD_ROBOT", "bot"), ("GROUP_MEMBER_ADD", "member")] {
            let joined = DomainEvent(
                selfID: "bot",
                payload: .groupMemberAdded(
                    .init(groupID: "studio", userID: user, operatorID: "owner", reason: .invited)))
            if name == "GROUP_ADD_ROBOT" {
                let frame = try #require(await fixture.api.encode(event: joined).first)
                #expect(frame.eventName == name)
            } else {
                await fixture.api.qqRememberNotice(joined, name: name)
            }
            let reply: JSONValue = ["event_id": .string(joined.id), "content": "joined"]
            try await fixture.platform.muteMember(groupID: "studio", userID: "bot", operatorID: "owner", duration: 120)
            #expect(try await fixture.call("POST", "/v2/groups/studio/messages", body: reply).status == 403)
            try await fixture.platform.muteMember(groupID: "studio", userID: "bot", operatorID: "owner", duration: 0)
            #expect(try await fixture.call("POST", "/v2/groups/studio/messages", body: reply).status == 200)
        }
        for invalid in [
            DomainEvent(time: .now.addingTimeInterval(-301), selfID: "bot", payload: .friendAdded(userID: "member")),
            DomainEvent(selfID: "other", payload: friend.payload),
            DomainEvent(selfID: "bot", payload: .friendRemoved(userID: "member")),
        ] {
            await fixture.api.qqRememberNotice(invalid, name: "FRIEND_ADD")
            #expect(
                try await fixture.call("POST", peer, body: ["event_id": .string(invalid.id), "content": "invalid"])
                    .status == 404)
        }
        let next = DomainEvent(selfID: "bot", payload: friend.payload)
        await fixture.api.qqRememberNotice(next, name: "FRIEND_ADD")
        await fixture.api.qqResetTransientState()
        #expect(
            try await fixture.call("POST", peer, body: ["event_id": .string(next.id), "content": "expired"]).status
                == 404)
    }

    @Test(
        "NoneBot's QQ adapter drives moderation, blacklists, and join approvals",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil))
    func nativeModeration() async throws {
        let fixture = try await Fixture()
        try await fixture.store.save(User(id: "pending", name: "Pending"))
        try await fixture.store.save(User(id: "1001", name: "Numeric"))
        try await fixture.store.save(GroupMember(groupID: "studio", userID: "1001"))
        _ = try await fixture.platform.requestJoinGroup(
            groupID: "studio", requesterID: "pending", targetBotID: "bot")
        let server = HTTPServer(port: 0) { request in await fixture.api.response(to: request) }
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.listeningPort)
        await fixture.api.configureResourceEndpoint(host: "127.0.0.1", port: port)
        let script = try #require(Self.interopScript("qq_moderation.py"))
        let process = Process()
        process.executableURL = URL(
            fileURLWithPath: try #require(ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"]))
        process.arguments = [script.path, "http://127.0.0.1:\(port)"]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(30)
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!process.isRunning)
        let failure = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0, "\(failure)")
        try #require(process.terminationStatus == 0)
        #expect(try await fixture.store.isGroupEffectivelyMuted(groupID: "studio") == false)
        #expect(try await fixture.store.member(groupID: "studio", userID: "member")?.isMuted == false)
        #expect(try await fixture.store.member(groupID: "studio", userID: "1001") == nil)
        #expect(try await fixture.store.member(groupID: "studio", userID: "pending") != nil)
        #expect(
            try await fixture.store.groupBlacklist(groupID: "studio", operatorID: "bot", after: nil, limit: 10)
                .map(\.user.id) == ["1001", "member"])
    }

    @Test(
        "NoneBot's native large-file sender uploads C2C and group files and replies to a friend notice",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil))
    func nativeChunkAndNotice() async throws {
        let fixture = try await Fixture()
        let server = HTTPServer(port: 0) { request in await fixture.api.response(to: request) }
        try await server.start()
        defer { server.stop() }
        let port = try #require(server.listeningPort)
        await fixture.api.configureResourceEndpoint(host: "127.0.0.1", port: port)
        let event = DomainEvent(selfID: "bot", payload: .friendAdded(userID: "member"))
        let frame = try #require(await fixture.api.encode(event: event).first)
        let script = #"""
            import asyncio, json, sys, nonebot
            from nonebot.adapters.qq import Adapter, Bot, MessageSegment
            from nonebot.adapters.qq.config import BotInfo
            from nonebot.adapters.qq.models import Dispatch

            origin, envelope = sys.argv[1:]
            nonebot.init(driver="~none+~aiohttp", log_level="ERROR", qq_api_base=origin,
                         qq_auth_base=origin + "/app/getAppAccessToken")
            adapter = Adapter(nonebot.get_driver())
            bot = Bot(adapter, "bot", BotInfo(id="app", secret="secret"))
            packet = json.loads(envelope)
            notice = adapter.payload_to_event(Dispatch(opcode=0, type=packet["t"], id=packet["id"], data=packet["d"]))
            async def check():
                assert (await bot.send(notice, "welcome from NoneBot")).id
                data = b"a" * (10 * 1024 * 1024) + b"tail"
                upload = MessageSegment.file_file(data, file_name="native.bin")
                assert (await bot.send_to_group("studio", upload)).id
                assert (await bot.send_to_c2c("member", upload)).id
            asyncio.run(asyncio.wait_for(check(), timeout=25))
            """#
        let process = Process()
        process.executableURL = URL(
            fileURLWithPath: try #require(ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"]))
        process.arguments = ["-c", script, "http://127.0.0.1:\(port)", try frame.payload.jsonText()]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(30)
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!process.isRunning)
        try #require(process.terminationStatus == 0)
        for chat in [fixture.friend, fixture.studio] {
            let messages = try await fixture.store.messages(in: chat)
            let files = messages.flatMap(\.content).compactMap(\.botAsset)
            #expect(files.map(\.name) == ["native.bin"])
            #expect(files.first?.byteCount == 10 * 1024 * 1024 + 4)
            if chat == fixture.friend { #expect(messages.contains { $0.content == [.text("welcome from NoneBot")] }) }
        }
    }

    private func uploadMetadata(_ bytes: Data) -> JSONValue {
        [
            "file_name": "demo.bin", "file_size": JSONValue(bytes.count), "file_type": 4,
            "md5": .string(Self.hex(Insecure.MD5.hash(data: bytes))),
            "sha1": .string(Self.hex(Insecure.SHA1.hash(data: bytes))),
            "md5_10m": .string(Self.hex(Insecure.MD5.hash(data: bytes.prefix(10 * 1024 * 1024)))),
        ]
    }

    private static func interopScript(_ name: String) -> URL? {
        var candidates = [
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Interop/\(name)")
        ]
        if let python = ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] {
            var root = URL(fileURLWithPath: python)
            for _ in 0..<4 { root.deleteLastPathComponent() }
            candidates.append(root.appendingPathComponent("Tests/Interop/\(name)"))
        }
        var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        while directory.path != "/" {
            candidates.append(directory.appendingPathComponent("Tests/Interop/\(name)"))
            directory.deleteLastPathComponent()
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func hex(_ digest: some Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private final class Fixture: Sendable {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: ReiStore
        let platform: PlatformService
        let api: BotAPI
        let auth: String
        let applicationID: String
        let studio = Chat(scene: .group, peerID: "studio", selfID: "bot")
        let friend = Chat(scene: .friend, peerID: "member", selfID: "bot")

        init(botRole: GroupMember.Role = .admin, guildEvents: Bool = false, applicationID: String = "app") async throws
        {
            self.applicationID = applicationID
            store = try ReiStore()
            platform = PlatformService(store: store)
            for id in ["bot", "member", "owner", "outsider"] {
                try await store.save(User(id: id, name: id.capitalized))
            }
            for id in ["studio", "private"] { try await store.save(Group(id: id, name: id.capitalized)) }
            try await store.save(GroupMember(groupID: "studio", userID: "bot", role: botRole))
            try await store.save(
                GroupMember(groupID: "studio", userID: "owner", role: botRole == .owner ? .admin : .owner))
            try await store.save(GroupMember(groupID: "studio", userID: "member", card: "Studio Member"))
            try await store.save(GroupMember(groupID: "private", userID: "outsider", role: .owner))
            await platform.registerBot(id: "bot")
            var settings = ConnectionSettings(transport: .botAPI, accessToken: "secret")
            settings.applicationID = applicationID
            settings.qqGuildEvents = guildEvents
            api = BotAPI(
                kind: .qqOfficial, selfID: "bot", platform: platform,
                media: MediaService(assetStore: try AssetStore(directory: directory), store: store), settings: settings)
            await api.configureResourceEndpoint(host: "127.0.0.1", port: 5700)
            let credentials: JSONValue = ["appId": .string(applicationID), "clientSecret": "secret"]
            let result = await api.response(
                to: HTTPRequest(
                    method: "POST", path: "/app/getAppAccessToken", query: [:],
                    headers: HTTPHeaders([("Content-Type", "application/json")]), body: try credentials.encoded()))
            auth = "QQBot " + (try #require(try JSONValue.decode(from: result.body)["access_token"]?.stringValue))
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func call(
            _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, raw: Data? = nil,
            type: String = "application/json", auth credential: String? = nil, app: String? = nil
        ) async throws -> (status: Int, value: JSONValue) {
            var headers = HTTPHeaders([("Content-Type", type), ("X-Union-Appid", app ?? applicationID)])
            let value = credential ?? auth
            if !value.isEmpty { headers.add("Authorization", value) }
            let response = await api.response(
                to: HTTPRequest(
                    method: method, path: path, query: query, headers: headers,
                    body: try raw ?? body?.encoded() ?? Data()))
            return (response.status, response.body.isEmpty ? .null : try JSONValue.decode(from: response.body))
        }

        func putPart(_ token: String, bytes: Data) async throws -> HTTPResponse {
            let request = HTTPRequest(
                method: "PUT", path: "/qq/upload-part", query: ["token": token], headers: HTTPHeaders(), body: bytes)
            return await api.response(to: request)
        }
    }
}
