import Foundation
import ReiCore
import ReiTransport

extension BotAPI {
    func qqGuildList(_ request: HTTPRequest) async throws -> HTTPResponse {
        let groups = try await platform.store.groups(containing: selfID).sorted { $0.id < $1.id }
        let before = request.query["before"]
        let after = request.query["after"]
        guard before == nil || after == nil else { throw APIError.invalid }
        let limit = try qqLimit(request.query["limit"], maximum: 100)
        let page: ArraySlice<Group>
        if let before {
            page = groups.prefix { $0.id < before }.suffix(limit)
        } else {
            page = groups.drop { $0.id <= (after ?? "") }.prefix(limit)
        }
        var values: [JSONValue] = []
        for group in page { values.append(try await qqGuild(group)) }
        return json(.array(values))
    }

    func qqGuildRoute(_ request: HTTPRequest, route: [String], group: Group) async throws -> HTTPResponse {
        let method = request.method
        if route.isEmpty, method == "GET" { return json(try await qqGuild(group)) }
        if route == ["channels"], method == "GET" { return json([try await qqChannel(group)]) }
        if route.count == 3, route.first == "roles", route.last == "members", method == "GET" {
            let role = try qqRole(route[1])
            let roster = try await qqRoster(group.id).filter { role == .member || $0.role == role }
            let limit = try qqLimit(request.query["limit"] ?? "1", maximum: 400)
            guard let index = Int(request.query["start_index"] ?? "0"), index >= 0 else { throw APIError.invalid }
            let page = roster.dropFirst(min(index, roster.count)).prefix(limit)
            return json([
                "data": try await qqMemberList(page, guild: true),
                "next": .string(page.endIndex < roster.endIndex ? String(page.endIndex) : "0"),
            ])
        }
        if route == ["members"], method == "GET" {
            let limit = try qqLimit(request.query["limit"] ?? "1", maximum: 400)
            let roster = try await qqRoster(group.id).drop { $0.userID <= (request.query["after"] ?? "") }.prefix(limit)
            return json(try await qqMemberList(roster, guild: true))
        }
        if route == ["mute"], method == "PATCH" {
            let body = try parameters(request)
            try body.qqOnly(["mute_seconds", "mute_end_timestamp", "user_ids"])
            let now = Date.now
            let until = try qqMuteUntil(body, now: now)
            if body["user_ids"] != nil {
                let ids = try qqModerationIDs(body, key: "user_ids")
                try await platform.moderateGroup(
                    groupID: group.id, operatorID: selfID,
                    action: .muteMembers(ids.map { MemberMuteUpdate(userID: $0, until: until) }))
                return json(.array(ids.map(qqIDValue)))
            }
            try await platform.moderateGroup(
                groupID: group.id, operatorID: selfID,
                action: .wholeMute(until.map { .timed(start: now, end: $0) } ?? .off))
            return .empty(status: 204)
        }
        guard route.first == "members", route.count >= 2 else { throw APIError.missing }
        let member = try await qqMembership(route[1], in: group.id)
        let action = route.dropFirst(2)
        if action.isEmpty {
            if method == "GET" { return json(try await qqMember(member, guild: true)) }
            if method == "DELETE" {
                let body: JSONValue = request.body.isEmpty ? [:] : try parameters(request)
                try body.qqOnly(["add_blacklist", "delete_history_msg_days"])
                let purge = try body["delete_history_msg_days"]?.qqInteger() ?? 0
                guard purge == 0 else { throw APIError.unsupported }
                try await platform.moderateGroup(
                    groupID: group.id, operatorID: selfID,
                    action: .removeMembers([member.userID], blacklist: body.qqBool("add_blacklist")))
                return .empty(status: 204)
            }
        }
        if action == ["mute"], method == "PATCH" {
            let body = try parameters(request)
            try body.qqOnly(["mute_seconds", "mute_end_timestamp"])
            try await platform.moderateGroup(
                groupID: group.id, operatorID: selfID,
                action: .muteMembers([MemberMuteUpdate(userID: member.userID, until: qqMuteUntil(body, now: .now))]))
            return .empty(status: 204)
        }
        if action.first == "roles", action.count == 2, method == "PUT" || method == "DELETE" {
            guard action.last == "2" else { throw APIError.unsupported }
            if !request.body.isEmpty { try parameters(request).qqOnly([]) }
            try await platform.setAdmin(
                groupID: group.id, userID: member.userID, operatorID: selfID, granted: method == "PUT")
            return .empty(status: 204)
        }
        throw APIError.missing
    }

    func qqChannelRoute(_ request: HTTPRequest, route: [String], group: Group) async throws -> HTTPResponse {
        if route.isEmpty {
            if request.method == "GET" { return json(try await qqChannel(group)) }
            if request.method == "PATCH" {
                let body = try parameters(request)
                try body.qqOnly(["name"])
                try await platform.setGroupName(groupID: group.id, operatorID: selfID, name: body.qqString("name"))
                return json(try await qqChannel(qqScopedGroup(group.id)))
            }
        }
        if route.count == 3, route[2] == "permissions", request.method == "GET" {
            let role: GroupMember.Role
            let muted: Bool
            let key: String
            switch route[0] {
            case "members":
                let member = try await qqMembership(route[1], in: group.id)
                (key, role, muted) = ("user_id", member.role, member.isMuted)
            case "roles": (key, role, muted) = ("role_id", try qqRole(route[1]), false)
            default: throw APIError.missing
            }
            let manages = role > .member
            let groupMuted = try await platform.store.isGroupEffectivelyMuted(groupID: group.id)
            let speaks = !muted && (!groupMuted || manages)
            let bits = 1 | (manages ? 2 : 0) | (speaks ? 4 : 0)
            return json(["channel_id": .string(group.id), key: .string(route[1]), "permissions": .string(String(bits))])
        }
        throw APIError.missing
    }

    func qqGroupRoute(_ request: HTTPRequest, route: [String], group: Group) async throws -> HTTPResponse {
        if route.count == 2, route.first == "members", request.method == "GET" {
            return json(try await qqMember(qqMembership(route[1], in: group.id), guild: false))
        }
        if route == ["info"], request.method == "GET" {
            return json([
                "group_openid": .string(group.id), "group_name": .string(group.name),
                "group_finger_memo": .string(group.intro), "group_class_text": "", "group_tags": [],
                "group_member_num": JSONValue(try await platform.store.memberCount(groupID: group.id)),
            ])
        }
        if route == ["members"] {
            let roster = try await qqRoster(group.id)
            if request.method == "GET" {
                let cursor = request.query["cursor"] ?? ""
                let remaining = roster.drop { $0.userID <= cursor }
                let page = remaining.prefix(100)
                return json(
                    .compactObject([
                        "members": try await qqMemberList(page, guild: false),
                        "next_cursor": remaining.count > page.count ? page.last.map { .string($0.userID) } : nil,
                    ]))
            }
            if request.method == "POST" {
                let body = try parameters(request)
                let start = try body["start_index"]?.qqInteger() ?? 0
                let limit = try body["limit"]?.qqInteger() ?? 100
                guard start >= 0, (1...400).contains(limit) else { throw APIError.invalid }
                let page = roster.dropFirst(min(start, roster.count)).prefix(limit)
                return json(
                    .compactObject([
                        "members": .array(
                            page.map {
                                [
                                    "member_openid": .string($0.userID),
                                    "join_timestamp": .string($0.joinedAt.ISO8601Format()),
                                ]
                            }), "next_index": page.endIndex < roster.endIndex ? JSONValue(page.endIndex) : nil,
                    ]))
            }
        }
        if route == ["restrict_chat_setting"] {
            if request.method == "GET" {
                var muted: [JSONValue] = []
                for member in try await qqRoster(group.id) where member.isMuted {
                    if let until = member.mutedUntil {
                        muted.append([
                            "member_openid": .string(member.userID), "mute_expire_at": .string(until.ISO8601Format()),
                            "username": try await qqUser(member.userID)["username"] ?? "",
                        ])
                    }
                }
                return json(["global_rule": try await qqMuteRule(group.id), "members": .array(muted)])
            }
            if request.method == "POST" {
                let body = try parameters(request)
                try body.qqOnly(["members"])
                let now = Date.now
                let changes = try qqModerationTargets(body, key: "members").map { try qqMuteUpdate($0, now: now) }
                try await platform.moderateGroup(groupID: group.id, operatorID: selfID, action: .muteMembers(changes))
                return .empty(status: 204)
            }
        }
        if route == ["batch_remove_members"], request.method == "POST" {
            let body = try parameters(request)
            try body.qqOnly(["member_openids", "add_to_member_blacklist"])
            try await platform.moderateGroup(
                groupID: group.id, operatorID: selfID,
                action: .removeMembers(
                    qqModerationIDs(body, key: "member_openids"), blacklist: body.qqBool("add_to_member_blacklist")))
            return json(["add_to_member_blacklist_fail_openids": .array([])])
        }
        if route == ["member_blacklist"] { return try await qqBlacklist(request, groupID: group.id) }
        if route == ["join_request_list"], request.method == "GET" {
            return try await qqJoinRequestList(request, groupID: group.id)
        }
        if route.count == 2, route.first == "approval_join_request", request.method == "POST" {
            return try await qqApproveJoinRequest(request, memberID: route[1], groupID: group.id)
        }
        throw APIError.missing
    }

    private func qqMuteUntil(_ body: JSONValue, now: Date) throws -> Date? {
        func setting(_ key: String) throws -> Int? {
            guard let field = body[key], field != .string("None") else { return nil }
            let value = try field.qqInteger()
            guard (0...253_402_300_799).contains(value) else { throw APIError.invalid }
            return value
        }
        let seconds = try setting("mute_seconds")
        if let end = try setting("mute_end_timestamp") {
            let date = Date(timeIntervalSince1970: Double(end))
            return date > now ? date : nil
        }
        guard let seconds else { throw APIError.invalid }
        return seconds == 0 ? nil : now.addingTimeInterval(Double(seconds))
    }

    private func qqDate(_ value: JSONValue) throws -> Date {
        if case .number(let number) = value {
            return Date(timeIntervalSince1970: Double(number))
        }
        if case .string(let text) = value {
            if let seconds = Int(text) {
                return Date(timeIntervalSince1970: Double(seconds))
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
        }
        throw APIError.invalid
    }

    private func qqIDValue(_ id: String) -> JSONValue {
        if let number = Int(id) { return .number(Double(number)) }
        return .string(id)
    }

    private func qqModerationIDs(_ body: JSONValue, key: String) throws -> [String] {
        guard let field = body[key], case .array(let values) = field, !values.isEmpty else {
            throw APIError.invalid
        }
        let ids = try values.map { value -> String in
            guard case .string(let id) = value, !id.isEmpty, id.utf8.count <= 256 else { throw APIError.invalid }
            return id
        }
        guard Set(ids).count == ids.count else { throw APIError.invalid }
        return ids
    }

    private func qqModerationTargets(_ body: JSONValue, key: String) throws -> [JSONValue] {
        guard let field = body[key], case .array(let values) = field, !values.isEmpty else {
            throw APIError.invalid
        }
        for value in values where value.objectValue == nil { throw APIError.invalid }
        return values
    }

    private func qqMuteUpdate(_ value: JSONValue, now: Date) throws -> MemberMuteUpdate {
        let userID = try value.qqString("member_openid")
        let operation = try value.qqString("op")
        switch operation {
        case "del":
            return MemberMuteUpdate(userID: userID, until: nil)
        case "add", "update":
            guard let expiry = value["mute_expire_at"], expiry != .string("None") else { throw APIError.invalid }
            let until = try qqDate(expiry)
            guard until > now else { throw APIError.invalid }
            return MemberMuteUpdate(userID: userID, until: until)
        default:
            throw APIError.invalid
        }
    }

    private func qqMuteRule(_ groupID: String) async throws -> JSONValue {
        let muted = try await platform.store.isGroupEffectivelyMuted(groupID: groupID)
        return [
            "mode": .string(muted ? "always" : "none"),
            "schedule_rules": .array([]), "recurring_rules": .array([]),
        ]
    }

    private func qqBlacklist(_ request: HTTPRequest, groupID: String) async throws -> HTTPResponse {
        switch request.method {
        case "GET":
            let limit = try qqLimit(request.query["limit"], maximum: 100)
            let cursor = request.query["cursor"] ?? request.query["after"] ?? ""
            let entries = try await platform.groupBlacklist(
                groupID: groupID, operatorID: selfID, after: cursor.isEmpty ? nil : cursor, limit: limit + 1)
            let page = entries.prefix(limit)
            var users: [JSONValue] = []
            for entry in page {
                let isBot = await platform.bots.contains(entry.user.id)
                users.append([
                    "member_openid": .string(entry.user.id), "username": .string(entry.user.displayName),
                    "banned_at": .string(entry.bannedAt.ISO8601Format()), "bot": .bool(isBot),
                ])
            }
            return json(
                .compactObject([
                    "users": .array(users),
                    "next_cursor": entries.count > limit
                        ? page.last.map { JSONValue.string($0.user.id) } : nil,
                ]))
        case "POST":
            let body = try parameters(request)
            try body.qqOnly(["op", "member_openids"])
            let operation = try body.qqString("op")
            guard operation == "add" || operation == "del" else { throw APIError.invalid }
            let ids = try qqModerationIDs(body, key: "member_openids")
            try await platform.moderateGroup(
                groupID: groupID, operatorID: selfID, action: .blacklist(ids, add: operation == "add"))
            return json(["fail_openids": .array([])])
        default:
            throw APIError.missing
        }
    }

    private func qqJoinRequestList(_ request: HTTPRequest, groupID: String) async throws -> HTTPResponse {
        try await qqRequireModerator(groupID)
        let limit = try qqLimit(request.query["limit"], maximum: 100)
        let cursor = request.query["cursor"] ?? ""
        let pending =
            try await platform.store.pendingRequests(selfID: selfID, kind: .groupJoin)
            .filter { $0.groupID == groupID }
            .sorted { $0.id < $1.id }
        let remaining = pending.drop { $0.id <= cursor }
        let page = remaining.prefix(limit)
        var values: [JSONValue] = []
        for item in page { values.append(try await qqJoinRequest(item)) }
        return json([
            "list": .array(values),
            "next_cursor": .string(remaining.count > page.count ? page.last?.id ?? "" : ""),
        ])
    }

    private func qqJoinRequest(_ request: PendingRequest) async throws -> JSONValue {
        let username = try await qqUser(request.requesterID)["username"] ?? ""
        let isBot = await platform.bots.contains(request.requesterID)
        return [
            "join_request_id": .string(request.id), "member_openid": .string(request.requesterID),
            "username": username, "apply_at": .string(request.time.ISO8601Format()),
            "apply_source": .string("self_apply"), "bot": .bool(isBot),
        ]
    }

    private func qqApproveJoinRequest(_ request: HTTPRequest, memberID: String, groupID: String)
        async throws -> HTTPResponse
    {
        try await qqRequireModerator(groupID)
        let body = try parameters(request)
        try body.qqOnly(["op", "join_request_id", "reject_reason", "add_to_member_blacklist"])
        let operation = try body.qqString("op")
        guard operation == "approve" || operation == "decline" else { throw APIError.invalid }
        let blacklist = try body.qqBool("add_to_member_blacklist")
        guard operation == "decline" || !blacklist else { throw APIError.invalid }
        let requestedID = body["join_request_id"]?.stringValue
        let pending = try await platform.store.pendingRequests(selfID: selfID, kind: .groupJoin)
        guard
            let item = pending.first(where: {
                $0.groupID == groupID && $0.requesterID == memberID && (requestedID == nil || $0.id == requestedID)
            })
        else { throw APIError.missing }
        if blacklist {
            try await platform.moderateGroup(
                groupID: groupID, operatorID: selfID, action: .blacklist([memberID], add: true))
        }
        try await platform.resolveRequest(
            flag: item.flag, approve: operation == "approve", reason: body["reject_reason"]?.stringValue ?? "")
        return .empty(status: 204)
    }

    private func qqRequireModerator(_ groupID: String) async throws {
        guard let actor = try await platform.store.member(groupID: groupID, userID: selfID), actor.role > .member else {
            throw APIError.denied
        }
    }

    private func qqLimit(_ query: String?, maximum: Int) throws -> Int {
        guard let query else { return min(100, maximum) }
        guard let number = Double(query), let limit = Int(exactly: number), (1...maximum).contains(limit) else {
            throw APIError.invalid
        }
        return limit
    }

    private func qqRoster(_ id: String) async throws -> [GroupMember] {
        try await platform.store.members(groupID: id).sorted { $0.userID < $1.userID }
    }

    private func qqRole(_ id: String) throws -> GroupMember.Role {
        switch id {
        case "1": .member
        case "2": .admin
        case "4": .owner
        default: throw APIError.missing
        }
    }

    private func qqMemberList(_ roster: ArraySlice<GroupMember>, guild: Bool) async throws -> JSONValue {
        var members: [JSONValue] = []
        for member in roster { members.append(try await qqMember(member, guild: guild)) }
        return .array(members)
    }

    func qqMember(_ member: GroupMember, guild: Bool) async throws -> JSONValue {
        let account = try await qqUser(member.userID)
        let joined = JSONValue.string(member.joinedAt.ISO8601Format())
        if guild {
            let role: JSONValue =
                switch member.role {
                case .owner: "4"
                case .admin: "2"
                case .member: "1"
                }
            return [
                "user": account, "nick": member.card.isEmpty ? account["username"] ?? "" : .string(member.card),
                "roles": [role], "joined_at": joined,
            ]
        }
        return [
            "member_openid": .string(member.userID), "member_role": .string(member.role.rawValue),
            "username": account["username"] ?? "", "bot": account["bot"] ?? false, "joined_at": joined,
        ]
    }

    private func qqGuild(_ group: Group) async throws -> JSONValue {
        let members = try await platform.store.members(groupID: group.id)
        let owner = members.first { $0.role == .owner }?.userID ?? ""
        guard let me = members.first(where: { $0.userID == selfID }) else { throw APIError.denied }
        return [
            "id": .string(group.id), "name": .string(group.name), "icon": "", "owner_id": .string(owner),
            "owner": .bool(owner == selfID), "member_count": JSONValue(members.count),
            "max_members": JSONValue(group.maxMemberCount), "description": .string(group.intro),
            "joined_at": .string(me.joinedAt.ISO8601Format()),
        ]
    }

    private func qqChannel(_ group: Group) async throws -> JSONValue {
        [
            "id": .string(group.id), "guild_id": .string(group.id), "name": .string(group.name), "type": 0,
            "sub_type": 0, "position": 0, "parent_id": "0", "private_type": 0,
            "speak_permission": try await platform.store.isGroupEffectivelyMuted(groupID: group.id) ? 2 : 1,
        ]
    }
}
