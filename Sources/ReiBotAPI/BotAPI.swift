import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Synchronization

public enum BotPlatform: String, Sendable { case discord, qqOfficial, feishu }

public actor BotAPI: BotAPIEndpoint {
    public static let identifier = "bot.api"
    public static let displayName = "Bot API Service"
    public nonisolated let selfID: String
    let kind: BotPlatform
    let platform: PlatformService
    let media: MediaService
    let settings: ConnectionSettings
    let appID: String
    lazy var qqClient = QQClientState()
    private let gatewayTicket = Mutex<String?>(nil)
    var issuedToken: String?
    var tokenExpiry = Date.distantPast
    var gatewayURL = ""
    var callbackVerified = false
    var sessions: [String: GatewaySession] = [:]
    var connectionSessions: [String: String] = [:]
    var commands: [String: [JSONValue]] = [:]
    var interactions: [String: DiscordInteraction] = [:]
    var serviceID: Int32 { 1 }

    public init(
        kind: BotPlatform, selfID: String, platform: PlatformService, media: MediaService, settings: ConnectionSettings
    ) {
        self.kind = kind
        self.selfID = selfID
        self.platform = platform
        self.media = media
        self.settings = settings
        appID = settings.applicationID.isEmpty ? selfID : settings.applicationID
    }

    public func configureResourceEndpoint(host: String, port: UInt16) async {
        issuedToken = nil
        tokenExpiry = .distantPast
        callbackVerified = false
        sessions.removeAll()
        connectionSessions.removeAll()
        interactions.removeAll()
        commands.removeAll()
        if kind == .qqOfficial { qqResetTransientState() }
        var address = URLComponents()
        address.scheme = "ws"
        address.host = host == "0.0.0.0" || host == "::" ? "127.0.0.1" : host
        address.port = Int(port)
        address.path = "/gateway"
        if kind == .feishu {
            let ticket = UUID().uuidString
            gatewayTicket.withLock { $0 = ticket }
            address.queryItems = [
                URLQueryItem(name: "service_id", value: "1"), URLQueryItem(name: "device_id", value: selfID),
                URLQueryItem(name: "ticket", value: ticket),
            ]
        }
        gatewayURL = address.string ?? ""
        await media.setBaseURL(host: host, port: port)
    }

    public nonisolated func validateConfiguration() throws {
        guard !settings.accessToken.isEmpty else { throw BotConfigurationError.missingCredential }
        if kind != .discord, !settings.callbackURL.isEmpty {
            guard ConnectionSettings.webhookEndpoint(for: settings.callbackURL) != nil else {
                throw BotConfigurationError.invalidCallback
            }
            if kind == .feishu, settings.verificationToken.isEmpty, settings.encryptKey.isEmpty {
                throw BotConfigurationError.missingCallbackKey
            }
        }
    }

    public nonisolated func inspectorPayload(for frame: OutboundFrame) -> JSONValue {
        guard kind == .discord, frame.eventName == "INTERACTION_CREATE", var packet = frame.payload.objectValue,
            var data = packet["d"]?.objectValue
        else { return frame.payload }
        data["token"] = "[redacted]"
        packet["d"] = .object(data)
        return .object(packet)
    }

    public func resource(id: String, token: String?) async -> ProtocolResource? {
        await media.resource(id: id, token: token)
    }

    public nonisolated func upgrade(_ request: HTTPRequest) -> HTTPServer.WebSocketUpgradeDecision {
        guard request.path == "/gateway", request.method == "GET" else { return .decline }
        if kind == .feishu {
            guard let ticket = request.query["ticket"], gatewayTicket.withLock({ $0 == ticket }) else {
                return .reject(.empty(status: 401))
            }
        }
        if request.query["compress"] != nil || request.query["encoding"].map({ $0 != "json" }) == true {
            return .reject(.text("Select uncompressed JSON for this gateway.", status: 400))
        }
        return .accept
    }

    public func response(to request: HTTPRequest) async -> HTTPResponse {
        do {
            guard !gatewayURL.isEmpty else { return .empty(status: 503) }
            if kind == .discord, request.path == DiscordEphemeralAttachments.path {
                return discordEphemeralDownload(request)
            }
            if kind == .qqOfficial, let uploaded = try await qqPresignedUpload(request) { return uploaded }
            if kind == .feishu, request.method == "GET", request.path == "/bot/avatar.svg" {
                let avatar =
                    ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="32" fill="#555e70"/><circle cx="32" cy="24" r="10" fill="white"/><path d="M12 57a20 20 0 0 1 40 0" fill="white"/></svg>"##
                return HTTPResponse(headers: [("Content-Type", "image/svg+xml")], body: Data(avatar.utf8))
            }
            let path = request.path.split(separator: "/").map(String.init)
            if kind == .discord {
                guard Array(path.prefix(2)) == ["api", "v10"] else { throw APIError.missing }
                if request.method == "GET", path.dropFirst(2) == ["gateway"] {
                    return json(["url": .string(gatewayURL)])
                }
                if let resource = path.dropFirst(2).first, ["interactions", "webhooks"].contains(resource) {
                    return try await interactionResponse(request, Array(path.dropFirst(2)))
                }
            }
            if let bootstrap = try authentication(request) { return bootstrap }
            guard authorized(request.headers["Authorization"]) else { throw APIError.unauthorized }
            switch kind {
            case .discord: return try await discord(request, Array(path.dropFirst(2)))
            case .qqOfficial: return try await qq(request, path)
            case .feishu:
                guard path.first == "open-apis" else { throw APIError.missing }
                return try await feishu(request, Array(path.dropFirst()))
            }
        } catch {
            let failure: APIError
            switch error {
            case let failureValue as APIError: failure = failureValue
            case PlatformError.notPermitted, PlatformError.notAMember, PlatformError.muted,
                PlatformError.wholeGroupMuted:
                failure = .denied
            case PlatformError.invalidParameter: failure = .invalid
            case is PlatformError: failure = .missing
            default: failure = .internalError
            }
            let code = kind == .discord ? failure.discordCode : failure.rawValue
            let key = kind == .feishu ? "msg" : "message"
            return json(["code": .number(Double(code)), key: .string(failure.description)], status: failure.rawValue)
        }
    }

    func authorized(_ authorization: String?) -> Bool {
        switch kind {
        case .discord: return !settings.accessToken.isEmpty && authorization == "Bot \(settings.accessToken)"
        case .qqOfficial, .feishu:
            guard let issuedToken, tokenExpiry > .now else { return false }
            return authorization == (kind == .feishu ? "Bearer " : "QQBot ") + issuedToken
        }
    }

    private func authentication(_ request: HTTPRequest) throws -> HTTPResponse? {
        let qqToken = kind == .qqOfficial && request.path == "/app/getAppAccessToken"
        let feishuToken = kind == .feishu && request.path == "/open-apis/auth/v3/tenant_access_token/internal"
        let bootstrap = kind == .feishu && request.path == "/callback/ws/endpoint"
        guard qqToken || feishuToken || bootstrap else { return nil }
        guard request.method == "POST" else { throw APIError.missing }
        let body = try parameters(request)
        let idKey = qqToken ? "appId" : (bootstrap ? "AppID" : "app_id")
        let secretKey = qqToken ? "clientSecret" : (bootstrap ? "AppSecret" : "app_secret")
        guard !settings.accessToken.isEmpty, body[idKey] == .string(appID),
            body[secretKey] == .string(settings.accessToken)
        else { throw APIError.unauthorized }
        if bootstrap { return ok(["URL": .string(gatewayURL), "ClientConfig": Self.clientConfig]) }
        if issuedToken == nil || tokenExpiry <= .now {
            issuedToken = UUID().uuidString
            tokenExpiry = Date.now.addingTimeInterval(7200)
        }
        let token = JSONValue.string(issuedToken!)
        let seconds = max(1, Int(tokenExpiry.timeIntervalSinceNow))
        return qqToken
            ? json(["access_token": token, "expires_in": .string(String(seconds))])
            : json(["code": 0, "msg": "ok", "tenant_access_token": token, "expire": .number(Double(seconds))])
    }

    func parameters(_ request: HTTPRequest) throws -> JSONValue {
        guard request.headers["Content-Type"]?.lowercased().hasPrefix("application/json") == true else {
            throw APIError.contentType
        }
        guard let body = try? JSONValue.decode(from: request.body), body.objectValue != nil else {
            throw APIError.invalid
        }
        return body
    }

    func json(_ value: JSONValue, status: Int = 200) -> HTTPResponse {
        guard let data = try? value.encoded() else { return .empty(status: 500) }
        return .json(data, status: status)
    }

    func ok(_ data: JSONValue) -> HTTPResponse { json(["code": 0, "msg": "ok", "data": data]) }

    func chat(peer: String, group: Bool? = nil) async throws -> Chat {
        let isGroup: Bool
        if let group { isGroup = group } else { isGroup = try await platform.store.group(id: peer) != nil }
        if isGroup {
            guard try await platform.store.member(groupID: peer, userID: selfID) != nil else { throw APIError.denied }
        } else {
            guard peer != selfID, try await platform.store.user(id: peer) != nil else { throw APIError.missing }
        }
        return Chat(scene: isGroup ? .group : .friend, peerID: peer, selfID: selfID)
    }

    func message(_ id: String, in chat: Chat? = nil) async throws -> Message {
        guard let message = try await platform.store.message(id: id), !message.isRecalled, message.selfID == selfID,
            chat.map({ $0 == message.chat }) ?? true
        else { throw APIError.missing }
        if message.scene == .group, try await platform.store.member(groupID: message.peerID, userID: selfID) == nil {
            throw APIError.denied
        }
        return message
    }

    func send(
        _ content: [MessageSegment], in chat: Chat, formatting: Message.Formatting? = nil, threadRootID: String? = nil
    ) async throws -> Message {
        guard !content.isEmpty,
            content.contains(where: {
                if case .reply = $0 { return false }
                return true
            })
        else { throw APIError.invalid }
        return try await platform.sendMessage(
            scene: chat.scene, peerID: chat.peerID, senderID: selfID, selfID: selfID, content: content,
            formatting: formatting, threadRootID: threadRootID)
    }

    func user(_ id: String) async throws -> JSONValue {
        guard let user = try await platform.store.user(id: id) else { throw APIError.missing }
        return [
            "id": .string(id), "username": .string(user.displayName), "bot": .bool(id == selfID), "avatar": .null,
            "discriminator": "0",
        ]
    }

    func gatewayInfo() -> HTTPResponse {
        json([
            "url": .string(gatewayURL), "shards": 1,
            "session_start_limit": ["total": 1000, "remaining": 1000, "reset_after": 86_400_000, "max_concurrency": 1],
        ])
    }
}

private enum BotConfigurationError: LocalizedError {
    case missingCredential, invalidCallback, missingCallbackKey

    var errorDescription: String? {
        switch self {
        case .missingCredential: "Enter a local bot token or app secret in Settings."
        case .invalidCallback: "Enter an absolute HTTP or HTTPS callback URL in Settings."
        case .missingCallbackKey: "Enter a verification token or encrypt key for Feishu callbacks."
        }
    }
}

enum APIError: Int, Error {
    case invalid = 400
    case unauthorized = 401
    case denied = 403
    case missing = 404
    case contentType = 415
    case unsupported = 501
    case internalError = 500

    var discordCode: Int {
        switch self {
        case .denied: 50013
        case .missing: 10008
        case .invalid, .contentType: 50035
        default: rawValue
        }
    }

    var description: String {
        switch self {
        case .invalid: "Invalid request parameters"
        case .unauthorized: "Invalid credentials"
        case .denied: "Missing permissions"
        case .missing: "Resource or route not found"
        case .contentType: "Expected application/json"
        case .unsupported: "Unsupported operation"
        case .internalError: "The operation could not be completed"
        }
    }
}
