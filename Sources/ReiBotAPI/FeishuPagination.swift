import Foundation
import ReiCore
import ReiTransport

private struct FeishuPageCursor: Codable {
    let path: String
    let query: [String: String]
    let position: Int64
    let createdAt: Date?

    init(_ request: HTTPRequest, position: Int64, createdAt: Date? = nil) {
        path = request.path
        query = request.query.filter { $0.key != "page_token" && $0.key != "page_size" }
        self.position = position
        self.createdAt = createdAt
    }

    static func read(_ request: HTTPRequest) throws -> Self? {
        guard let token = request.query["page_token"], !token.isEmpty else { return nil }
        let base64 = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base64), let cursor = try? JSONDecoder().decode(Self.self, from: data),
            cursor.position > 0, cursor.path == request.path, cursor.query == Self(request, position: 0).query
        else { throw APIError.invalid }
        return cursor
    }

    func token() throws -> JSONValue {
        .string(
            try JSONEncoder().encode(self).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_"))
    }
}

extension BotAPI {
    func feishuChatRequest(_ request: HTTPRequest, path: [String]) async throws -> HTTPResponse {
        if path.count == 3 {
            var groups = try await platform.store.groups(containing: selfID)
            switch request.query["sort_type"] {
            case nil, "ByCreateTimeAsc": groups.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            case "ByActiveTimeDesc":
                let chats = try await platform.store.activeChats(selfID: selfID).filter { $0.chat.scene == .group }
                let activity = Dictionary(uniqueKeysWithValues: chats.map { ($0.chat.peerID, $0.lastMessage.time) })
                groups.sort { (activity[$0.id] ?? $0.createdAt, $0.id) > (activity[$1.id] ?? $1.createdAt, $1.id) }
            default: throw APIError.invalid
            }
            return try feishuPage(
                groups.map {
                    [
                        "chat_id": .string("oc_" + $0.id), "name": .string($0.name), "chat_mode": "group",
                        "description": .string($0.intro),
                    ]
                }, request: request)
        }
        guard path.count == 4 else { throw APIError.missing }
        let target = try await feishuChat(path[3])
        if target.scene.isPrivate {
            let peer = try await platform.store.user(id: target.peerID)
            return ok(["name": .string(peer?.displayName ?? target.peerID), "chat_mode": "p2p"])
        }
        guard let group = try await platform.store.group(id: target.peerID) else { throw APIError.missing }
        return ok(["name": .string(group.name), "chat_mode": "group", "description": .string(group.intro)])
    }

    func feishuPage(_ items: [JSONValue], request: HTTPRequest) throws -> HTTPResponse {
        let limit = try pageLimit(request.query["page_size"], defaultValue: 20)
        let cursor = try FeishuPageCursor.read(request)
        guard cursor?.createdAt == nil, let start = Int(exactly: cursor?.position ?? 0), start <= items.count else {
            throw APIError.invalid
        }
        let page = items.dropFirst(start).prefix(limit)
        return try feishuPageResponse(
            Array(page), request: request, next: page.endIndex < items.count ? Int64(page.endIndex) : nil)
    }

    func feishuHistory(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch request.query["container_id_type"] {
        case "chat": return try await feishuChatHistory(request)
        case "thread": return try await feishuThreadHistory(request)
        default: throw APIError.invalid
        }
    }

    private func feishuChatHistory(_ request: HTTPRequest) async throws -> HTTPResponse {
        let query = request.query
        guard let id = query["container_id"] else { throw APIError.invalid }
        let target = try await feishuChat(id)
        let limit = try pageLimit(query["page_size"], defaultValue: 20)
        guard limit <= 50 else { throw APIError.invalid }
        let sort = query["sort_type"] ?? "ByCreateTimeAsc"
        guard ["ByCreateTimeAsc", "ByCreateTimeDesc"].contains(sort) else { throw APIError.invalid }
        let descending = sort == "ByCreateTimeDesc"
        let start = try feishuTimestamp("start_time", in: query) ?? 0
        let end = try feishuTimestamp("end_time", in: query) ?? Int64.max
        guard start <= end else { throw APIError.invalid }
        let interval = Date(timeIntervalSince1970: Double(start))..<Date(timeIntervalSince1970: Double(end) + 1)
        let cursor = try await feishuHistoryPosition(request, in: target)
        let matches = try await platform.store.timeOrderedChatHistory(
            in: target, within: interval, resumingAfter: cursor, descending: descending, limit: limit + 1)
        let page = matches.prefix(limit)
        var items: [JSONValue] = []
        for message in page { items.append(try await feishuRESTMessage(message)) }
        let next = matches.count > limit ? page.last : nil
        return try feishuPageResponse(items, request: request, next: next?.seq, createdAt: next?.time)
    }

    private func feishuThreadHistory(_ request: HTTPRequest) async throws -> HTTPResponse {
        let query = request.query
        guard let id = query["container_id"], let rootID = Self.feishuThreadRootID(id) else {
            throw APIError.invalid
        }
        guard query["start_time"] == nil, query["end_time"] == nil else { throw APIError.invalid }
        let limit = try pageLimit(query["page_size"], defaultValue: 20)
        guard limit <= 50 else { throw APIError.invalid }
        let sort = query["sort_type"] ?? "ByCreateTimeAsc"
        guard ["ByCreateTimeAsc", "ByCreateTimeDesc"].contains(sort) else { throw APIError.invalid }
        let descending = sort == "ByCreateTimeDesc"
        guard let root = try await platform.store.message(id: rootID), root.selfID == selfID else {
            throw APIError.missing
        }
        let target = root.chat
        _ = try await chat(peer: target.peerID, group: target.scene == .group)
        guard try await platform.store.threadRootExists(rootID: rootID, in: target) else { throw APIError.missing }
        let cursor = try FeishuPageCursor.read(request)
        let position: (time: Date, sequence: Int64)?
        if let cursor {
            guard let createdAt = cursor.createdAt else { throw APIError.invalid }
            position = (createdAt, cursor.position)
        } else {
            position = nil
        }
        let messages = try await platform.store.threadHistory(
            in: target, rootID: rootID, resumingAfter: position, descending: descending, limit: limit + 1)
        let page = messages.prefix(limit)
        var items: [JSONValue] = []
        for message in page { items.append(try await feishuRESTMessage(message)) }
        let next = messages.count > limit ? page.last : nil
        return try feishuPageResponse(items, request: request, next: next?.seq, createdAt: next?.time)
    }

    private func feishuTimestamp(_ key: String, in query: [String: String]) throws -> Int64? {
        guard let raw = query[key] else { return nil }
        guard let seconds = Int64(raw), seconds >= 0 else { throw APIError.invalid }
        return seconds
    }

    private func feishuHistoryPosition(_ request: HTTPRequest, in chat: Chat) async throws -> (
        time: Date, sequence: Int64
    )? {
        guard let cursor = try FeishuPageCursor.read(request) else { return nil }
        if let time = cursor.createdAt { return (time, cursor.position) }
        guard
            let anchor = try await platform.store.message(
                scene: chat.scene, peerID: chat.peerID, seq: cursor.position, selfID: chat.selfID)
        else { throw APIError.invalid }
        return (anchor.time, anchor.seq)
    }

    private func feishuPageResponse(_ items: [JSONValue], request: HTTPRequest, next: Int64?, createdAt: Date? = nil)
        throws -> HTTPResponse
    {
        ok(
            .compactObject([
                "items": .array(items), "has_more": .bool(next != nil),
                "page_token": try next.map {
                    try FeishuPageCursor(request, position: $0, createdAt: createdAt).token()
                },
            ]))
    }
}
