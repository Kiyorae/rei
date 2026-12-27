import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import SwiftProtobuf

extension BotAPI {
    static let clientConfig: JSONValue = [
        "ReconnectCount": -1, "ReconnectInterval": 3, "ReconnectNonce": 1, "PingInterval": 30,
    ]

    public nonisolated func shouldReportGatewayFailure(_ error: any Error) -> Bool {
        if let error = error as? APIError { return error == .internalError }
        if error is BinaryDecodingError { return false }
        if let error = error as? SwiftProtobufError {
            return error.code != .binaryDecodingError && error.code != .binaryStreamDecodingError
        }
        return true
    }

    public func opened(_ socket: HTTPWebSocketConnection) async throws {
        if kind == .feishu { return }
        try await write(["op": 10, "d": ["heartbeat_interval": 30000]], to: socket)
    }

    public func received(_ frame: WebSocketFrame, on socket: HTTPWebSocketConnection) async throws {
        if kind == .feishu {
            guard case .binary(let data) = frame else { throw APIError.invalid }
            let incoming = try Feishu_Frame(serializedBytes: data)
            if incoming.method == 0, incoming.headers.contains(where: { $0.key == "type" && $0.value == "ping" }) {
                let pong = try feishuFrame(
                    method: 0, type: "pong", id: "", data: Self.clientConfig, sequence: incoming.seqID)
                try await socket.send(.binary(pong))
            }
            return
        }
        guard case .text(let text) = frame, text.utf8.count <= 4_096,
            let packet = try? JSONValue.decode(from: Data(text.utf8)),
            let opcode = Self.gatewayInteger(packet["op"])
        else { try await reject(.invalid, on: socket) }
        let data = packet["d"] ?? .null
        switch opcode {
        case 1:
            guard data == .null || Self.gatewayInteger(data) != nil else { try await reject(.invalid, on: socket) }
            try await write(["op": 11, "d": .null], to: socket)
        case 2, 6:
            guard connectionSessions[socket.id] == nil, case .string(let token) = data["token"],
                authorized(token) || (kind == .discord && authorized("Bot " + token))
            else { try await reject(.unauthorized, on: socket) }
            if opcode == 6 {
                try await resume(data, socket: socket)
            } else {
                try await identify(data, socket: socket)
            }
        case 3, 4:
            guard kind == .discord, let id = connectionSessions[socket.id], (sessions[id]?.highestOffered ?? 0) > 0
            else { try await reject(.unauthorized, on: socket) }
        default: throw APIError.unsupported
        }
    }

    private static func gatewayInteger(_ value: JSONValue?) -> Int? {
        guard case .number(let number) = value, number >= 0, number <= 9_007_199_254_740_991 else { return nil }
        return Int(exactly: number)
    }

    private func reject(_ error: APIError, on socket: HTTPWebSocketConnection) async throws -> Never {
        if let id = connectionSessions.removeValue(forKey: socket.id) { sessions[id] = nil }
        try await write(["op": 9, "d": false], to: socket)
        throw error
    }

    private func identify(_ data: JSONValue, socket: HTTPWebSocketConnection) async throws {
        let validBits = kind == .discord ? Self.discordIntentMask : Self.qqIntentMask
        guard let intents = Self.gatewayInteger(data["intents"]), intents & ~validBits == 0,
            data["shard"].map({ $0 == [0, 1] }) ?? true,
            data["compress"].map({ $0 == false }) ?? true,
            data["properties"].map({ $0.objectValue != nil }) ?? true,
            reserveSessionSlot()
        else { try await reject(.invalid, on: socket) }
        let sessionID = UUID().uuidString
        sessions[sessionID] = GatewaySession(intents: intents, socket: socket)
        connectionSessions[socket.id] = sessionID
        do {
            var ready: [String: JSONValue] = [
                "session_id": .string(sessionID), "user": try await user(selfID), "shard": [0, 1],
            ]
            let groups: [Group]
            if kind == .discord {
                groups = try await platform.store.groups(containing: selfID)
                ready["v"] = 10
                ready["resume_gateway_url"] = .string(gatewayURL)
                ready["guilds"] = .array(groups.map { ["id": .string($0.id), "unavailable": true] })
                ready["application"] = ["id": .string(appID), "flags": 0]
            } else {
                groups = []
                ready["version"] = 1
            }
            try await initialDispatch(["t": "READY", "d": .object(ready)], sessionID: sessionID)
            if intents & 1 != 0 {
                for group in groups {
                    let guild = initialGuild(try await discordGuild(group), intents: intents)
                    try await initialDispatch(["t": "GUILD_CREATE", "d": guild], sessionID: sessionID)
                }
            }
            sessions[sessionID]?.finishIdentify()
        } catch {
            discardSession(sessionID)
            throw error
        }
        try await drain(sessionID)
    }

    private func initialDispatch(_ event: JSONValue, sessionID: String) async throws {
        try Task.checkCancellation()
        guard sessions[sessionID] != nil else { throw APIError.invalid }
        sessions[sessionID]?.append(event)
        try? await drain(sessionID)
    }

    private func reserveSessionSlot() -> Bool {
        let now = ContinuousClock.now
        for id in Array(sessions.keys) where sessions[id]?.expired(at: now) == true { sessions[id] = nil }
        if sessions.count < GatewaySession.sessionLimit { return true }
        let oldest = sessions.compactMap { id, session in session.disconnectedAt.map { (id, $0) } }.min { $0.1 < $1.1 }
        guard let oldest else { return false }
        sessions[oldest.0] = nil
        return true
    }

    private func resume(_ data: JSONValue, socket: HTTPWebSocketConnection) async throws {
        guard case .string(let id) = data["session_id"], let sequence = Self.gatewayInteger(data["seq"]),
            sessions[id]?.resume(on: socket, after: sequence, at: .now) == true
        else { try await reject(.invalid, on: socket) }
        connectionSessions[socket.id] = id
        try await drain(id)
    }

    public func closed(_ id: String) {
        closed(id, peerCloseCode: connectionSessions[id].flatMap { sessions[$0]?.socket?.peerCloseCode })
    }

    func closed(_ id: String, peerCloseCode: UInt16?) {
        guard let sessionID = connectionSessions.removeValue(forKey: id) else { return }
        let signedOut = kind == .discord && (peerCloseCode == 1_000 || peerCloseCode == 1_001)
        if signedOut || sessions[sessionID]?.highestOffered == 0 {
            sessions[sessionID] = nil
        } else {
            sessions[sessionID]?.detach(at: .now)
        }
    }

    private func discardSession(_ id: String) {
        if let socket = sessions.removeValue(forKey: id)?.socket {
            connectionSessions[socket.id] = nil
            socket.close()
        }
    }

    private func drain(_ id: String) async throws {
        guard let socket = sessions[id]?.socket, sessions[id]?.isWriting == false else { return }
        sessions[id]?.isWriting = true
        defer { if connectionSessions[socket.id] == id { sessions[id]?.isWriting = false } }
        do {
            while connectionSessions[socket.id] == id, let packet = try sessions[id]?.nextPacket() {
                try await write(packet, to: socket)
            }
        } catch {
            closed(socket.id)
            socket.close()
            throw error
        }
    }

    public func deliver(_ event: OutboundFrame, to socket: HTTPWebSocketConnection) async throws {
        if kind == .feishu {
            let data = try feishuFrame(
                method: 1, type: "event", id: event.payload["header"]?["event_id"]?.stringValue ?? "",
                data: feishuDelivery(event.payload))
            try await socket.send(.binary(data))
        } else if let id = connectionSessions[socket.id] {
            try await drain(id)
        }
    }

    private static let discordIntentMask = (1 << 17) - 1 | (3 << 20) | (3 << 24)
    private static let qqIntentMask = [0, 1, 9, 10, 12, 18, 19, 24, 25, 26, 27, 28, 29, 30].reduce(0) { $0 | (1 << $1) }

    private func intentBit(for name: String, data: JSONValue) -> Int? {
        if kind == .qqOfficial {
            switch name {
            case "GUILD_CREATE", "GUILD_UPDATE", "GUILD_DELETE", "CHANNEL_CREATE", "CHANNEL_UPDATE", "CHANNEL_DELETE":
                return 0
            case "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE", "GUILD_MEMBER_UPDATE": return 1
            case "MESSAGE_CREATE", "MESSAGE_DELETE": return 9
            case "MESSAGE_REACTION_ADD", "MESSAGE_REACTION_REMOVE": return 10
            case "DIRECT_MESSAGE_CREATE", "DIRECT_MESSAGE_DELETE": return 12
            case "GROUP_MEMBER_ADD", "GROUP_MEMBER_REMOVE": return 24
            case "C2C_MESSAGE_CREATE", "GROUP_AT_MESSAGE_CREATE", "FRIEND_ADD", "FRIEND_DEL", "C2C_MSG_REJECT",
                "C2C_MSG_RECEIVE", "GROUP_ADD_ROBOT", "GROUP_DEL_ROBOT", "GROUP_MSG_REJECT", "GROUP_MSG_RECEIVE":
                return 25
            case "INTERACTION_CREATE": return 26
            case "MESSAGE_AUDIT_PASS", "MESSAGE_AUDIT_REJECT": return 27
            case "AT_MESSAGE_CREATE", "PUBLIC_MESSAGE_DELETE": return 30
            default: return nil
            }
        }
        let guild = data["guild_id"].map { !$0.isNull } ?? false
        switch name {
        case "GUILD_CREATE", "GUILD_UPDATE", "GUILD_DELETE", "CHANNEL_CREATE", "CHANNEL_UPDATE", "CHANNEL_DELETE":
            return 0
        case "GUILD_MEMBER_ADD", "GUILD_MEMBER_UPDATE", "GUILD_MEMBER_REMOVE": return 1
        case "MESSAGE_CREATE", "MESSAGE_UPDATE", "MESSAGE_DELETE", "MESSAGE_DELETE_BULK": return guild ? 9 : 12
        case "MESSAGE_REACTION_ADD", "MESSAGE_REACTION_REMOVE", "MESSAGE_REACTION_REMOVE_ALL",
            "MESSAGE_REACTION_REMOVE_EMOJI":
            return guild ? 10 : 13
        case "TYPING_START": return guild ? 11 : 14
        case "MESSAGE_POLL_VOTE_ADD", "MESSAGE_POLL_VOTE_REMOVE": return guild ? 24 : 25
        default: return nil
        }
    }

    private func initialGuild(_ guild: JSONValue, intents: Int) -> JSONValue {
        guard var fields = guild.objectValue,
            intents & (1 << 8) == 0 || (guild["member_count"]?.intValue ?? 0) > 75_000
        else { return guild }
        let visible = Set((guild["voice_states"]?.arrayValue ?? []).compactMap { $0["user_id"] }).union([
            .string(selfID)
        ])
        fields["members"] = .array(
            (guild["members"]?.arrayValue ?? []).filter { $0["user"]?["id"].map(visible.contains) == true })
        fields["presences"] = .array(
            (guild["presences"]?.arrayValue ?? []).filter { $0["user"]?["id"].map(visible.contains) == true })
        return .object(fields)
    }

    private func redactMessage(_ message: JSONValue) -> JSONValue {
        guard var fields = message.objectValue else { return message }
        if let reference = fields["referenced_message"] { fields["referenced_message"] = redactMessage(reference) }
        let bot = JSONValue.string(selfID)
        if fields["author"]?["id"] != bot, fields["mentions"]?.arrayValue?.contains(where: { $0["id"] == bot }) != true
        {
            if fields["content"] != nil { fields["content"] = "" }
            for key in ["embeds", "attachments", "components"] where fields[key] != nil { fields[key] = [] }
            fields["poll"] = nil
            if fields["message_snapshots"] != nil { fields["message_snapshots"] = [] }
        }
        return .object(fields)
    }

    private func gatewayEvent(_ event: OutboundFrame, intents: Int) -> JSONValue? {
        guard case .string(let name) = event.payload["t"], let data = event.payload["d"],
            event.eventName == nil || event.eventName == name
        else { return nil }
        let unconditional =
            kind == .discord
            && (name == "INTERACTION_CREATE"
                || (name == "GUILD_MEMBER_UPDATE" && data["user"]?["id"] == .string(selfID)))
        if !unconditional {
            guard let bit = intentBit(for: name, data: data), intents & (1 << bit) != 0 else { return nil }
        }
        if kind == .qqOfficial { return event.payload }
        var body = data
        if name == "MESSAGE_CREATE" || name == "MESSAGE_UPDATE", intents & (1 << 15) == 0,
            let guildID = data["guild_id"], !guildID.isNull
        {
            body = redactMessage(data)
        } else if name == "GUILD_CREATE" {
            body = initialGuild(data, intents: intents)
        } else if name == "GUILD_UPDATE", var fields = data.objectValue {
            for key in [
                "members", "presences", "channels", "threads", "voice_states", "stage_instances",
                "guild_scheduled_events", "soundboard_sounds", "large", "joined_at", "member_count",
            ] { fields[key] = nil }
            body = .object(fields)
        }
        return ["t": .string(name), "d": body]
    }

    func bufferDisconnected(_ event: OutboundFrame) {
        guard kind != .feishu else { return }
        let now = ContinuousClock.now
        for id in Array(sessions.keys) {
            if sessions[id]?.expired(at: now) == true {
                sessions[id] = nil
                continue
            }
            guard let intents = sessions[id]?.intents, let payload = gatewayEvent(event, intents: intents) else {
                continue
            }
            if sessions[id]?.stage(payload) == false { discardSession(id) }
        }
    }

    private func write(_ packet: JSONValue, to socket: HTTPWebSocketConnection) async throws {
        try await socket.send(.text(try packet.jsonText()))
    }

    private func feishuFrame(method: Int32, type: String, id: String, data: JSONValue, sequence: UInt64 = 0) throws
        -> Data
    {
        var frame = Feishu_Frame()
        frame.seqID = sequence
        frame.logID = 0
        frame.service = serviceID
        frame.method = method
        var headers = [("type", type)]
        if method == 1 { headers += [("message_id", id), ("sum", "1"), ("seq", "0"), ("trace_id", id)] }
        frame.headers = headers.map { key, value in
            .with {
                $0.key = key
                $0.value = value
            }
        }
        frame.payload = try data.encoded()
        return try frame.serializedData()
    }

    public func deliverCallback(_ event: OutboundFrame) async throws {
        guard kind != .discord, !settings.callbackURL.isEmpty,
            let url = ConnectionSettings.webhookEndpoint(for: settings.callbackURL)
        else { return }
        let client = HTTPWebhookClient(configuration: .init(url: url))
        if !callbackVerified {
            try await verifyCallback(client)
            callbackVerified = true
        }
        var payload = event.payload
        if kind == .qqOfficial {
            var fields = payload.objectValue ?? [:]
            fields["op"] = 0
            payload = .object(fields)
        } else if kind == .feishu {
            payload = feishuDelivery(payload)
        }
        let delivery = try callbackPacket(payload)
        try await client.post(delivery.body, headers: delivery.headers)
    }

    private func feishuDelivery(_ event: JSONValue) -> JSONValue {
        var fields = event.objectValue ?? [:]
        var header = fields["header"]?.objectValue ?? [:]
        header["token"] = .string(settings.verificationToken)
        fields["header"] = .object(header)
        return .object(fields)
    }
}
