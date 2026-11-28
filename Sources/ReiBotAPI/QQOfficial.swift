import CryptoKit
import Foundation
import ReiCore
import ReiTransport
import Synchronization

struct QQDirect: Codable {
    let chat: Chat
    let sourceGuild: String?
}

struct QQReplyWindow {
    let expires: Date
    var sequences: Set<Int> = []
}

final class QQClientState: Sendable {
    let signingKey = SymmetricKey(size: .bits256)
    let replies = Mutex<[String: QQReplyWindow]>([:])
    let uploads = QQUploadStore()
    let notices = QQNoticeStore()
}

extension BotAPI {
    func qq(_ request: HTTPRequest, _ path: [String]) async throws -> HTTPResponse {
        let application = request.headers.values(for: "X-Union-Appid")
        guard application.isEmpty || application == [appID] else { throw APIError.unauthorized }
        if request.method == "GET" {
            switch path {
            case ["gateway", "bot"]: return gatewayInfo()
            case ["gateway"]: return json(["url": .string(gatewayURL)])
            case ["users", "@me"]: return json(try await qqUser(selfID))
            case ["users", "@me", "guilds"]: return try await qqGuildList(request)
            default: break
            }
        }
        if path == ["users", "@me", "dms"], request.method == "POST" {
            let body = try parameters(request)
            let recipient = try body.qqString("recipient_id")
            let source = try body.qqString("source_guild_id")
            _ = try await qqScopedGroup(source)
            _ = try await qqMembership(recipient, in: source)
            _ = try await chat(peer: recipient, group: false)
            let direct = QQDirect(chat: Chat(scene: .temp, peerID: recipient, selfID: selfID), sourceGuild: source)
            let address = JSONValue.string(try qqTicket(direct, purpose: "dm"))
            return json(["guild_id": address, "channel_id": address, "create_time": .string(Date.now.ISO8601Format())])
        }
        guard path.count >= 2 else { throw APIError.missing }
        switch path[0] {
        case "guilds":
            let group = try await qqScopedGroup(path[1])
            return try await qqGuildRoute(request, route: Array(path.dropFirst(2)), group: group)
        case "channels", "dms":
            let route = Array(path.dropFirst(2))
            if path[0] == "dms" || path[1].hasPrefix("dm.") {
                guard route.first == "messages", path[0] == "dms" || request.method == "GET" else {
                    throw APIError.missing
                }
                let direct = try await qqDirect(path[1])
                return try await qqMessages(request, route: route, chat: direct.chat, guild: true, direct: direct)
            }
            let group = try await qqScopedGroup(path[1])
            if route.first == "messages" {
                return try await qqMessages(
                    request, route: route, chat: Chat(scene: .group, peerID: group.id, selfID: selfID), guild: true)
            }
            return try await qqChannelRoute(request, route: route, group: group)
        case "v2" where path.count >= 4:
            let route = Array(path.dropFirst(3))
            let conversation: Chat
            if path[1] == "groups" {
                let group = try await qqScopedGroup(path[2])
                if !["messages", "files", "upload_prepare", "upload_part_finish"].contains(path[3]) {
                    return try await qqGroupRoute(request, route: route, group: group)
                }
                conversation = Chat(scene: .group, peerID: group.id, selfID: selfID)
            } else if path[1] == "users" {
                conversation = try await chat(peer: path[2], group: false)
            } else {
                throw APIError.missing
            }
            switch route {
            case ["files"] where request.method == "POST": return try await qqUpload(request, in: conversation)
            case ["upload_prepare"] where request.method == "POST":
                return try await qqPrepareUpload(request, in: conversation)
            case ["upload_part_finish"] where request.method == "POST":
                return try qqConfirmPart(request, in: conversation)
            default: return try await qqMessages(request, route: route, chat: conversation, guild: false)
            }
        default: throw APIError.missing
        }
    }

    private func qqDirect(_ id: String) async throws -> QQDirect {
        guard let direct: QQDirect = qqOpenTicket(id, purpose: "dm"), direct.chat.selfID == selfID,
            direct.chat.scene.isPrivate
        else { throw APIError.missing }
        _ = try await chat(peer: direct.chat.peerID, group: false)
        if let source = direct.sourceGuild {
            _ = try await qqScopedGroup(source)
            _ = try await qqMembership(direct.chat.peerID, in: source)
        }
        return direct
    }

    func qqScopedGroup(_ id: String) async throws -> Group {
        guard let group = try await platform.store.group(id: id) else { throw APIError.missing }
        guard try await platform.store.member(groupID: id, userID: selfID) != nil else { throw APIError.denied }
        return group
    }

    func qqMembership(_ id: String, in group: String) async throws -> GroupMember {
        guard let member = try await platform.store.member(groupID: group, userID: id) else { throw APIError.missing }
        return member
    }

    func qqUser(_ id: String) async throws -> JSONValue {
        guard let person = try await platform.store.user(id: id) else { throw APIError.missing }
        let isBot = await platform.bots.contains(id) || id == selfID
        return ["id": .string(id), "username": .string(person.displayName), "bot": .bool(isBot)]
    }

    var qqUploads: QQUploadStore { qqClient.uploads }
    var qqNotices: QQNoticeStore { qqClient.notices }

    func qqResetTransientState() {
        qqClient = QQClientState()
    }

    func qqReserveReply(_ target: Message, sequence: Int, expires: Date) -> HTTPResponse? {
        qqClient.replies.withLock { windows in
            if windows.count >= 4096 {
                windows = windows.filter { $0.value.expires > .now }
                if windows[target.id] == nil, windows.count >= 4096 {
                    return json(["code": 22_009, "message": "Too many active reply windows"], status: 429)
                }
            }
            var window = windows[target.id] ?? QQReplyWindow(expires: expires)
            if window.sequences.contains(sequence) {
                return json(["code": 400, "message": "This msg_id and msg_seq have already been used"], status: 400)
            }
            guard window.sequences.count < 5 else {
                return json(
                    ["code": 22_009, "message": "The reply limit for this message has been reached"], status: 429)
            }
            window.sequences.insert(sequence)
            windows[target.id] = window
            return nil
        }
    }

    func qqReleaseReply(_ target: Message, sequence: Int) {
        qqClient.replies.withLock { windows in
            windows[target.id]?.sequences.remove(sequence)
            if windows[target.id]?.sequences.isEmpty == true { windows[target.id] = nil }
        }
    }

    func qqTicket<Claims: Encodable>(_ claims: Claims, purpose: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(claims).qqBase64
        let unsigned = purpose + "." + payload
        let signature = HMAC<SHA256>.authenticationCode(for: Data(unsigned.utf8), using: qqClient.signingKey)
        return unsigned + "." + Data(signature).qqBase64
    }

    func qqOpenTicket<Claims: Decodable>(_ ticket: String, purpose: String) -> Claims? {
        guard ticket.utf8.count <= 8192 else { return nil }
        let parts = ticket.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == purpose, let signature = Data(qqBase64: parts[2]),
            HMAC<SHA256>.isValidAuthenticationCode(
                signature, authenticating: Data(ticket[..<parts[1].endIndex].utf8),
                using: qqClient.signingKey),
            let payload = Data(qqBase64: parts[1])
        else { return nil }
        return try? JSONDecoder().decode(Claims.self, from: payload)
    }
}

extension JSONValue {
    func qqString(_ key: String) throws -> String {
        guard case .string(let text) = self[key], !text.isEmpty else { throw APIError.invalid }
        return text
    }

    func qqInteger() throws -> Int {
        switch self {
        case .number(let number):
            if let value = Int(exactly: number) { return value }
        case .string(let text):
            if let value = Int(text) { return value }
        default: break
        }
        throw APIError.invalid
    }

    func qqBool(_ key: String, default fallback: Bool = false) throws -> Bool {
        guard let field = self[key] else { return fallback }
        guard case .bool(let value) = field else { throw APIError.invalid }
        return value
    }

    func qqOnly(_ fields: Set<String>) throws {
        guard let objectValue else { throw APIError.invalid }
        guard fields.isSuperset(of: objectValue.keys) else { throw APIError.unsupported }
    }
}

extension Data {
    fileprivate var qqBase64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    fileprivate init?(qqBase64 text: Substring) {
        let padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: padded + String(repeating: "=", count: (4 - padded.utf8.count % 4) % 4))
    }
}
