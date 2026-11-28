import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("Gateway session lifecycle", .timeLimit(.minutes(1)))
struct GatewayLifecycleTests {
    @Test(
        "A disconnect between encoding and socket fan-out neither loses nor duplicates a dispatch",
        arguments: [BotPlatform.discord, .qqOfficial])
    func resumeAcrossFanOut(_ kind: BotPlatform) async throws {
        try await withGateway(kind) { fixture in
            let original = try await fixture.connect()
            let intents = kind == .discord ? 1 << 9 : 1 << 25
            let id = try await original.identify(token: fixture.token, intents: intents)
            let oldSocket = try #require(await fixture.api.sessions[id]?.socket)
            let contender = try await fixture.connect()
            try await contender.expectInvalid(fixture.resume(id, sequence: 1))

            let first = try await fixture.sendGroupMessage("Before disconnect")
            let live = try await original.read()
            #expect(live["d"]?["id"] == .string(first.id))
            #expect(live["s"] == 2)
            let crossing = try await fixture.encodeMessage(id: "703")
            try await fixture.disconnect(original, sessionID: id)
            let offline = try await fixture.encodeMessage(id: "704")

            let resumed = try await fixture.connect()
            try await resumed.send(fixture.resume(id, sequence: 2))
            let replay = try await resumed.read()
            #expect(replay["s"] == 3)
            #expect(replay["d"]?["id"] == "703")
            let newSocket = try #require(await fixture.api.sessions[id]?.socket)
            try await fixture.api.deliver(crossing, to: oldSocket)
            try await fixture.api.deliver(offline, to: newSocket)
            await fixture.api.closed(oldSocket.id)
            let sentinel = try await fixture.sendGroupMessage("After resume")
            let rest = try await resumed.read(3)
            #expect(rest.map { $0["s"] } == [4, 5, 6])
            #expect(rest.map { $0["d"]?["id"] } == ["704", nil, .string(sentinel.id)])
            #expect(rest[1]["t"] == "RESUMED")
            #expect(rest[0]["d"]?["content"] == (kind == .discord ? "" : "Private content"))
            try await resumed.heartbeatBarrier()

            try await fixture.disconnect(resumed, sessionID: id)
            let upToDate = try await fixture.connect()
            try await upToDate.send(fixture.resume(id, sequence: 6))
            #expect(try await upToDate.read() == ["op": 0, "s": 7, "t": "RESUMED", "d": [:]])
        }
    }

    @Test("Resume accepts the inclusive edge of a full journal, but not stale, malformed, or unoffered cursors")
    func replayWindow() async throws {
        try await withGateway(.discord) { fixture in
            let peer = try await fixture.connect()
            let id = try await peer.identify(token: fixture.token, intents: 1 << 9)
            try await fixture.disconnect(peer, sessionID: id)
            for index in 1...GatewaySession.replayLimit {
                await fixture.api.bufferDisconnected(
                    testFrame("MESSAGE_CREATE", ["guild_id": "300", "id": JSONValue(index)]))
            }
            for cursor: JSONValue in [0, 2, -1, true, "1", 1.5, .null] {
                let invalid = try await fixture.connect()
                try await invalid.expectInvalid(fixture.resume(id, sequence: cursor))
            }
            for packet: JSONValue in [
                fixture.resume("unknown", sequence: 1), fixture.resume(id, sequence: 1, token: "wrong"),
            ] {
                let invalid = try await fixture.connect()
                try await invalid.expectInvalid(packet)
            }

            let resumed = try await fixture.connect()
            try await resumed.send(fixture.resume(id, sequence: 1))
            let packets = try await resumed.read(GatewaySession.replayLimit)
            #expect(packets.compactMap { $0["d"]?["id"]?.intValue } == Array(1...GatewaySession.replayLimit))
            #expect(packets.compactMap { $0["s"]?.intValue } == Array(2...(GatewaySession.replayLimit + 1)))
            let boundary = GatewaySession.replayLimit + 2
            #expect(try await resumed.read() == ["op": 0, "s": JSONValue(boundary), "t": "RESUMED", "d": [:]])
            try await fixture.disconnect(resumed, sessionID: id)
            for _ in 0...GatewaySession.replayLimit {
                await fixture.api.bufferDisconnected(testFrame("MESSAGE_CREATE", ["guild_id": "300"]))
            }
            let overrun = try await fixture.connect()
            try await overrun.expectInvalid(fixture.resume(id, sequence: JSONValue(boundary)))
        }
    }

    @Test("A pending Identify orders guild snapshots before staged traffic; expiry uses a monotonic boundary")
    func identifyQueueAndExpiry() async throws {
        try await withGateway(.discord) { fixture in
            let peer = try await fixture.connect()
            let id = try await peer.identify(token: fixture.token, intents: 0)
            let socket = try #require(await fixture.api.sessions[id]?.socket)
            var journal = GatewaySession(intents: 0, socket: socket)
            let accepted = journal.stage(["t": "INTERACTION_CREATE", "d": [:]])
            #expect(accepted)
            #expect(try journal.nextPacket() == nil)
            journal.append(["t": "READY", "d": [:]])
            #expect(try journal.nextPacket()?["s"] == 1)
            let instant = ContinuousClock.now
            journal.detach(at: instant)
            let expiry = instant + GatewaySession.retention
            let expiredResume = journal.resume(on: socket, after: 1, at: expiry)
            #expect(!expiredResume)
            let timelyResume = journal.resume(on: socket, after: 1, at: expiry - .milliseconds(1))
            #expect(timelyResume)
            journal.append(["t": "GUILD_CREATE", "d": [:]])
            for _ in 2..<GatewaySession.replayLimit {
                let queued = journal.stage(["t": "MESSAGE_CREATE", "d": [:]])
                #expect(queued)
            }
            let overflow = journal.stage(["t": "OVERFLOW", "d": [:]])
            #expect(!overflow)
            #expect(try journal.nextPacket()?["t"] == "GUILD_CREATE")
            journal.finishIdentify()
            #expect(try journal.nextPacket()?["t"] == "INTERACTION_CREATE")
            #expect(try journal.nextPacket()?["t"] == "RESUMED")
        }
    }

    @Test("A Discord client sign-out invalidates its session", arguments: [UInt16(1_000), UInt16(1_001)])
    func clientSignOut(_ code: UInt16) async throws {
        try await withGateway(.discord) { fixture in
            let peer = try await fixture.connect()
            let id = try await peer.identify(token: fixture.token, intents: 0)
            peer.socket.cancel(with: code == 1_000 ? .normalClosure : .goingAway, reason: nil)
            let deadline = ContinuousClock.now + .seconds(5)
            while await fixture.api.sessions[id] != nil {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await fixture.api.sessions[id] == nil)
            let replacement = try await fixture.connect()
            try await replacement.expectInvalid(fixture.resume(id, sequence: 1))
        }
    }

    @Test("Live traffic arriving between replay writes follows the RESUMED dispatch")
    func replayWriteOrdering() async throws {
        try await withGateway(.discord) { fixture in
            let peer = try await fixture.connect()
            let id = try await peer.identify(token: fixture.token, intents: 0)
            let socket = try #require(await fixture.api.sessions[id]?.socket)
            var journal = GatewaySession(intents: 0, socket: socket)
            journal.append(["t": "READY", "d": [:]])
            journal.finishIdentify()
            #expect(try journal.nextPacket()?["s"] == 1)
            journal.detach(at: .now)
            for index in 2...4 { journal.append(["t": "MESSAGE_CREATE", "d": ["id": JSONValue(index)]]) }
            let resumed = journal.resume(on: socket, after: 1, at: .now)
            #expect(resumed)
            #expect(try journal.nextPacket()?["d"]?["id"] == 2)
            let receivedDuringWrite = journal.stage(["t": "MESSAGE_CREATE", "d": ["id": 6]])
            #expect(receivedDuringWrite)
            var remaining: [JSONValue] = []
            while let packet = try journal.nextPacket() { remaining.append(packet) }
            #expect(remaining.map { $0["s"] } == [3, 4, 5, 6])
            #expect(remaining.map { $0["d"]?["id"] } == [3, 4, nil, 6])
            #expect(remaining[2]["t"] == "RESUMED")
        }
    }

    @Test("At capacity an Identify evicts the oldest disconnected session and preserves connected peers")
    func sessionCapacity() async throws {
        try await withGateway(.discord) { fixture in
            let active = try await fixture.connect()
            let activeID = try await active.identify(token: fixture.token, intents: 0)
            var closedIDs: [String] = []
            for _ in 0..<GatewaySession.sessionLimit {
                let transient = try await fixture.connect()
                let id = try await transient.identify(token: fixture.token, intents: 0)
                try await fixture.disconnect(transient, sessionID: id)
                closedIDs.append(id)
            }
            let retained = await fixture.api.sessions
            #expect(retained.count == GatewaySession.sessionLimit)
            #expect(retained[activeID]?.socket != nil)
            #expect(retained[closedIDs[0]] == nil)
            #expect(retained[closedIDs[1]]?.disconnectedAt != nil)
            try await active.heartbeatBarrier()
        }
    }

    @Test("Heartbeat is allowed before Identify; only authorized recipients get guild content")
    func discordVisibility() async throws {
        try await withGateway(.discord) { fixture in
            let pending = try await fixture.connect()
            let full = try await fixture.connect()
            _ = try await full.identify(token: fixture.token, intents: 1 | (1 << 9) | (1 << 15))
            let guild = try await full.read()
            #expect(guild["t"] == "GUILD_CREATE")
            #expect(guild["s"] == 2)
            #expect(guild["d"]?["members"]?.arrayValue?.compactMap { $0["user"]?["id"] } == ["100"])
            #expect(guild["d"]?["member_count"] == 2)
            let before = try await fixture.sendGroupMessage("Before Identify")
            #expect(try await full.read()["d"]?["id"] == .string(before.id))
            try await pending.heartbeatBarrier()
            _ = try await pending.identify(token: fixture.token, intents: (1 << 9) | (1 << 12))
            try await pending.heartbeatBarrier()

            let body: JSONValue = [
                "id": "710", "guild_id": "300", "author": ["id": "200"], "mentions": [], "mention_everyone": true,
                "content": "Do not disclose", "attachments": [["url": "private"]], "embeds": [["title": "private"]],
                "components": [["label": "private"]], "poll": ["question": "private"],
                "referenced_message": ["content": "Private reply"],
            ]
            try await fixture.emit("GUILD_MEMBER_REMOVE", ["guild_id": "300"])
            try await fixture.emit("MESSAGE_REACTION_ADD", ["guild_id": "300"])
            try await fixture.emit("UNRECOGNIZED_EVENT", [:])
            try await fixture.emit("MESSAGE_UPDATE", body)
            #expect(try await full.read()["d"] == body)
            let limited = try await pending.read()
            #expect(limited["t"] == "MESSAGE_UPDATE")
            #expect(limited["s"] == 2)
            #expect(limited["d"]?["content"] == "")
            for key in ["attachments", "embeds", "components"] { #expect(limited["d"]?[key] == []) }
            #expect(limited["d"]?["poll"] == nil)
            #expect(limited["d"]?["referenced_message"]?["content"] == "")

            let exemptions: [JSONValue] = [
                ["guild_id": "300", "author": ["id": "100"], "content": "Written by the bot"],
                ["guild_id": "300", "mentions": [["id": "100"]], "content": "Mentions the bot"],
                ["author": ["id": "200"], "content": "Direct message"],
            ]
            for data in exemptions {
                try await fixture.emit("MESSAGE_CREATE", data)
                #expect(try await pending.read()["d"] == data)
            }
            #expect(try await full.read(2).map { $0["d"] } == exemptions.prefix(2).map(Optional.some))
            try await full.heartbeatBarrier()
            let zero = try await fixture.connect()
            _ = try await zero.identify(token: fixture.token, intents: 0)
            try await fixture.emit("MESSAGE_CREATE", body)
            try await fixture.emit("INTERACTION_CREATE", ["id": "711"])
            #expect(try await zero.read() == ["op": 0, "s": 2, "t": "INTERACTION_CREATE", "d": ["id": "711"]])
        }
    }

    @Test("QQ C2C and group, guild, member, reaction, public mention, and DM intents are independent")
    func qqVisibility() async throws {
        try await withGateway(.qqOfficial) { fixture in
            let group = try await fixture.connect()
            let guild = try await fixture.connect()
            _ = try await group.identify(token: fixture.token, intents: 1 << 25)
            _ = try await guild.identify(
                token: fixture.token, intents: (1 << 1) | (1 << 9) | (1 << 10) | (1 << 12) | (1 << 30))
            let groupEvents = ["C2C_MESSAGE_CREATE", "GROUP_AT_MESSAGE_CREATE", "FRIEND_ADD", "GROUP_DEL_ROBOT"]
            let guildEvents = [
                "GUILD_MEMBER_ADD", "MESSAGE_CREATE", "MESSAGE_REACTION_ADD", "DIRECT_MESSAGE_CREATE",
                "AT_MESSAGE_CREATE", "PUBLIC_MESSAGE_DELETE",
            ]
            for name in ["UNKNOWN", "INTERACTION_CREATE", "GROUP_MEMBER_ADD", "GUILD_UPDATE"] + groupEvents
                + guildEvents
            {
                try await fixture.emit(name, ["content": "QQ content"])
            }
            for (peer, names) in [(group, groupEvents), (guild, guildEvents)] {
                let packets = try await peer.read(names.count)
                #expect(packets.compactMap { $0["t"]?.stringValue } == names)
                #expect(packets.compactMap { $0["s"]?.intValue } == Array(2...(names.count + 1)))
                #expect(packets.allSatisfy { $0["d"]?["content"] == "QQ content" })
                try await peer.heartbeatBarrier()
            }
        }
    }

    @Test(
        "Malformed credentials, identify fields, and re-identification never grant a session",
        arguments: [BotPlatform.discord, .qqOfficial])
    func malformedAuthorization(_ kind: BotPlatform) async throws {
        try await withGateway(kind) { fixture in
            let token = JSONValue.string(fixture.token)
            var invalid: [JSONValue] = [
                ["op": "2", "d": ["token": token, "intents": 0]], ["op": true, "d": [:]],
                ["op": 2.5, "d": ["token": token, "intents": 0]], ["op": 2, "d": []],
                ["op": 2, "d": ["token": 12345, "intents": 0]], ["op": 2, "d": ["token": token]],
                ["op": 2, "d": ["token": "Bearer 12345", "intents": 0]],
                ["op": 2, "d": ["token": token, "intents": 0, "shard": [0, 2]]],
                ["op": 2, "d": ["token": token, "intents": 0, "properties": true]],
                ["op": 2, "d": ["token": token, "intents": 0, "compress": true]],
                ["op": 3, "d": [:]], ["op": 1, "d": "1"],
            ]
            for value: JSONValue in [true, "1", 1.5, -1, 4_194_304] {
                invalid.append(["op": 2, "d": ["token": token, "intents": value]])
            }
            for packet in invalid {
                let peer = try await fixture.connect()
                try await peer.expectInvalid(packet)
                #expect(await fixture.api.sessions.isEmpty)
            }
            for wire in [URLSessionWebSocketTask.Message.string("{"), .data(Data([0])), .string("[]")] {
                let peer = try await fixture.connect()
                try await peer.socket.send(wire)
                #expect(try await peer.read() == ["op": 9, "d": false])
            }
            let peer = try await fixture.connect()
            let id = try await peer.identify(token: fixture.token, intents: 0)
            try await peer.expectInvalid(["op": 2, "d": ["token": token, "intents": 0]])
            let replacement = try await fixture.connect()
            try await replacement.expectInvalid(fixture.resume(id, sequence: 1))
        }
    }
}

private func testFrame(_ name: String, _ data: JSONValue) -> OutboundFrame {
    OutboundFrame(payload: ["t": .string(name), "d": data], eventName: name)
}

private struct GatewayPeer {
    let socket: URLSessionWebSocketTask

    func send(_ packet: JSONValue) async throws { try await socket.send(.string(try packet.jsonText())) }

    func read() async throws -> JSONValue {
        try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask {
                guard case .string(let text) = try await socket.receive() else { throw URLError(.cannotParseResponse) }
                return try JSONValue.decode(from: Data(text.utf8))
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                socket.cancel()
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try #require(try await group.next())
        }
    }

    func read(_ count: Int) async throws -> [JSONValue] {
        var result: [JSONValue] = []
        for _ in 0..<count { result.append(try await read()) }
        return result
    }

    func identify(token: String, intents: Int) async throws -> String {
        try await send(["op": 2, "d": ["token": .string(token), "intents": JSONValue(intents)]])
        let packet = try await read()
        #expect(packet["op"] == 0 && packet["t"] == "READY" && packet["s"] == 1)
        #expect(packet["d"]?["user"]?["id"] == "100")
        return try #require(packet["d"]?["session_id"]?.stringValue)
    }

    func expectInvalid(_ packet: JSONValue) async throws {
        try await send(packet)
        #expect(try await read() == ["op": 9, "d": false])
    }

    func heartbeatBarrier() async throws {
        try await send(["op": 1, "d": .null])
        #expect(try await read() == ["op": 11, "d": .null])
    }
}

private struct GatewayFixture {
    let api: BotAPI
    let platform: PlatformService
    let client: URLSession
    let address: URL
    let token: String

    func connect() async throws -> GatewayPeer {
        let peer = GatewayPeer(socket: client.webSocketTask(with: address))
        peer.socket.resume()
        #expect(try await peer.read()["op"] == 10)
        return peer
    }

    func disconnect(_ peer: GatewayPeer, sessionID: String) async throws {
        peer.socket.cancel(with: .unsupportedData, reason: nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while await api.sessions[sessionID]?.disconnectedAt == nil {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func resume(_ id: String, sequence: JSONValue, token override: String? = nil) -> JSONValue {
        ["op": 6, "d": ["session_id": .string(id), "seq": sequence, "token": .string(override ?? token)]]
    }

    func sendGroupMessage(_ text: String) async throws -> Message {
        try await platform.sendMessage(
            scene: .group, peerID: "300", senderID: "200", selfID: "100", content: [.text(text)])
    }

    func encodeMessage(id: String) async throws -> OutboundFrame {
        let message = Message(
            id: id, scene: .group, peerID: "300", senderID: "200", selfID: "100", content: [.text("Private content")],
            direction: .outgoing)
        return try #require(await api.encode(event: DomainEvent(selfID: "100", payload: .message(message))).first)
    }

    func emit(_ name: String, _ data: JSONValue) async throws {
        let frame = testFrame(name, data)
        await api.bufferDisconnected(frame)
        for socket in await api.sessions.values.compactMap(\.socket) { try await api.deliver(frame, to: socket) }
    }
}

private func withGateway(_ kind: BotPlatform, run: (GatewayFixture) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ReiStore()
    let platform = PlatformService(store: store)
    try await store.save(Group(id: "300", name: "Studio"))
    for (id, name) in [("100", "Gateway Bot"), ("200", "Operator")] {
        try await store.save(User(id: id, name: name))
        try await store.save(GroupMember(groupID: "300", userID: id))
    }
    await platform.registerBot(id: "100")
    let settings = ConnectionSettings(transport: .botAPI, port: 0, accessToken: "12345")
    let media = MediaService(assetStore: try AssetStore(directory: directory), store: store)
    let api = BotAPI(kind: kind, selfID: "100", platform: platform, media: media, settings: settings)
    let session = ProtocolSession(implementation: api, platform: platform, settings: settings)
    let client = URLSession(configuration: .ephemeral)
    defer { client.invalidateAndCancel() }
    try await session.start()
    do {
        let address = try #require(await URL(string: api.gatewayURL))
        var token = settings.accessToken
        if kind == .qqOfficial {
            let body: JSONValue = ["appId": "100", "clientSecret": .string(token)]
            let request = HTTPRequest(
                method: "POST", path: "/app/getAppAccessToken", query: [:],
                headers: HTTPHeaders([("Content-Type", "application/json")]), body: try body.encoded())
            let response = await api.response(to: request)
            token = "QQBot " + (try #require(try JSONValue.decode(from: response.body)["access_token"]?.stringValue))
        }
        try await run(GatewayFixture(api: api, platform: platform, client: client, address: address, token: token))
    } catch {
        await session.stop()
        throw error
    }
    await session.stop()
}
