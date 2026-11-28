import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("Bot platform wire contracts", .serialized, .timeLimit(.minutes(1)))
struct BotAPIContractTests {
    private struct Fixture {
        let store: ReiStore
        let platform: PlatformService
        let api: BotAPI
        let session: ProtocolSession
        let directory: URL
        let origin: URL

        static func start(_ kind: BotPlatform, callback: String = "", guildEvents: Bool = false) async throws -> Self {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let store = try ReiStore()
            let platform = PlatformService(store: store)
            for (id, name) in [("10001", "Studio Bot"), ("10002", "Operator")] {
                try await store.save(User(id: id, name: name))
            }
            try await store.save(Group(id: "50001", name: "Studio"))
            for id in ["10001", "10002"] {
                try await store.save(GroupMember(groupID: "50001", userID: id, role: id == "10001" ? .admin : .owner))
            }
            await platform.registerBot(id: "10001")
            var settings = ConnectionSettings(transport: .botAPI, port: 0, accessToken: "local-interop-secret")
            settings.verificationToken = "local-verify"
            settings.callbackURL = callback
            settings.qqGuildEvents = guildEvents
            settings.encryptKey = callback.isEmpty ? "" : "local-encryption-key"
            let media = MediaService(assetStore: try AssetStore(directory: directory), store: store)
            let api = BotAPI(kind: kind, selfID: "10001", platform: platform, media: media, settings: settings)
            let session = ProtocolSession(implementation: api, platform: platform, settings: settings)
            try await session.start()
            guard case .ready(let port) = await session.state else { throw URLError(.cannotConnectToHost) }
            return Self(
                store: store, platform: platform, api: api, session: session, directory: directory,
                origin: try #require(URL(string: "http://127.0.0.1:\(port)")))
        }

        func stop() async {
            await session.stop()
            try? FileManager.default.removeItem(at: directory)
        }

        func request(_ method: String, _ path: String, body: JSONValue? = nil, auth: String? = nil) async throws -> (
            Int, JSONValue
        ) {
            var request = URLRequest(
                url: try #require(URL(string: path, relativeTo: origin)?.absoluteURL), timeoutInterval: 5)
            request.httpMethod = method
            request.httpBody = try body?.encoded()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(auth, forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            return (
                try #require((response as? HTTPURLResponse)?.statusCode),
                data.isEmpty ? .null : try JSONValue.decode(from: data)
            )
        }

        func ping(scene: ChatScene = .group) async throws -> Message {
            try await platform.sendMessage(
                scene: scene, peerID: scene == .group ? "50001" : "10002", senderID: "10002", selfID: "10001",
                content: [.text("interop ping")])
        }
    }

    @Test(
        "Discord and QQ gateways authenticate before dispatch and persist REST replies",
        arguments: [BotPlatform.discord, .qqOfficial])
    func gateway(_ kind: BotPlatform) async throws {
        let fixture = try await Fixture.start(kind)
        do {
            let prefix = kind == .discord ? "/api/v10" : ""
            #expect(try await fixture.request("GET", prefix + "/gateway/bot").0 == 401)
            let auth: String
            if kind == .discord {
                auth = "Bot local-interop-secret"
            } else {
                let credentials: JSONValue = ["appId": "10001", "clientSecret": "local-interop-secret"]
                #expect(try await fixture.request("POST", "/app/getAppAccessToken", body: [:]).0 == 401)
                let (_, token) = try await fixture.request("POST", "/app/getAppAccessToken", body: credentials)
                auth = "QQBot " + (try #require(token["access_token"]?.stringValue))
            }
            let (_, discovery) = try await fixture.request("GET", prefix + "/gateway/bot", auth: auth)
            let address = try #require(discovery["url"]?.stringValue.flatMap(URL.init(string:)))
            let socket = URLSession.shared.webSocketTask(with: address)
            socket.resume()
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            #expect(try await packet(socket)["op"] == 10)
            let identify: JSONValue = [
                "op": 2, "d": ["token": .string(auth), "intents": kind == .discord ? 512 : 33_554_432],
            ]
            try await socket.send(.string(try identify.jsonText()))
            #expect(try await packet(socket)["t"] == "READY")
            try await socket.send(.string(#"{"op":1,"d":1}"#))
            #expect(try await packet(socket)["op"] == 11)
            let ping = try await fixture.ping()
            let event = try await packet(socket)
            #expect(event["t"] == (kind == .discord ? "MESSAGE_CREATE" : "GROUP_AT_MESSAGE_CREATE"))
            #expect(event["d"]?["id"] == .string(ping.id))
            let route = kind == .discord ? "/api/v10/channels/50001/messages" : "/v2/groups/50001/messages"
            let (status, response) = try await fixture.request("POST", route, body: ["content": "reply"], auth: auth)
            #expect(status == 200)
            let id = try #require(response["id"]?.stringValue)
            #expect(try await fixture.store.message(id: id)?.content == [.text("reply")])
            if kind == .discord {
                let change: JSONValue = ["content": "Edited reply"]
                #expect(try await fixture.request("PATCH", route + "/" + ping.id, body: change, auth: auth).0 == 403)
                let (editStatus, edited) = try await fixture.request(
                    "PATCH", route + "/" + id, body: change, auth: auth)
                #expect(editStatus == 200)
                #expect(edited["edited_timestamp"]?.stringValue != nil)
                #expect(try await fixture.store.message(id: id)?.content == [.text("Edited reply")])
            }
            #expect(
                try await fixture.request("DELETE", route + "/" + id, auth: auth).0 == (kind == .discord ? 204 : 200))
            #expect(try await fixture.store.message(id: id)?.isRecalled == true)
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }

    private func packet(_ socket: URLSessionWebSocketTask) async throws -> JSONValue {
        guard case .string(let text) = try await socket.receive() else { throw URLError(.cannotParseResponse) }
        return try JSONValue.decode(from: Data(text.utf8))
    }

    @Test("A restarted Feishu service issues new credentials and gateway tickets")
    func restartCredentials() async throws {
        let fixture = try await Fixture.start(.feishu)
        do {
            let (_, auth) = try await fixture.request(
                "POST", "/open-apis/auth/v3/tenant_access_token/internal",
                body: ["app_id": "10001", "app_secret": "local-interop-secret"])
            let token = try #require(auth["tenant_access_token"]?.stringValue)
            let (_, bootstrap) = try await fixture.request(
                "POST", "/callback/ws/endpoint", body: ["AppID": "10001", "AppSecret": "local-interop-secret"])
            let url = try #require(bootstrap["data"]?["URL"]?.stringValue.flatMap { URLComponents(string: $0) })
            let ticket = try #require(url.queryItems?.first { $0.name == "ticket" }?.value)
            try await fixture.session.start()
            let expired = await fixture.api.response(
                to: HTTPRequest(
                    method: "GET", path: "/open-apis/bot/v3/info", query: [:],
                    headers: HTTPHeaders([("Authorization", "Bearer " + token)]), body: Data()))
            #expect(expired.status == 401)
            let upgrade = fixture.api.upgrade(
                HTTPRequest(
                    method: "GET", path: "/gateway", query: ["ticket": ticket], headers: HTTPHeaders(), body: Data()))
            guard case .reject(let response) = upgrade, response.status == 401 else {
                throw URLError(.userAuthenticationRequired)
            }
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }

    @Test("Feishu uses tenant tokens, ticketed binary events, pongs, and nested reply content")
    func feishu() async throws {
        let fixture = try await Fixture.start(.feishu)
        do {
            let (_, auth) = try await fixture.request(
                "POST", "/open-apis/auth/v3/tenant_access_token/internal",
                body: ["app_id": "10001", "app_secret": "local-interop-secret"])
            let token = "Bearer " + (try #require(auth["tenant_access_token"]?.stringValue))
            #expect(
                try await fixture.request("GET", "/open-apis/bot/v3/info", auth: token).1["bot"]?["open_id"]
                    == "ou_10001")
            let (_, bootstrap) = try await fixture.request(
                "POST", "/callback/ws/endpoint", body: ["AppID": "10001", "AppSecret": "local-interop-secret"])
            let address = try #require(bootstrap["data"]?["URL"]?.stringValue.flatMap(URL.init(string:)))
            let socket = URLSession.shared.webSocketTask(with: address)
            socket.resume()
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            var ping = Feishu_Frame()
            ping.seqID = 1
            ping.logID = 0
            ping.service = 1
            ping.method = 0
            ping.headers = [
                .with {
                    $0.key = "type"
                    $0.value = "ping"
                }
            ]
            try await socket.send(.data(try ping.serializedData()))
            guard case .data(let pong) = try await socket.receive() else { throw URLError(.cannotParseResponse) }
            #expect(try Feishu_Frame(serializedBytes: pong).headers.first?.value == "pong")
            let message = try await fixture.ping()
            guard case .data(let event) = try await socket.receive() else { throw URLError(.cannotParseResponse) }
            let frame = try Feishu_Frame(serializedBytes: event)
            let payload = try JSONValue.decode(from: frame.payload)
            #expect(payload["header"]?["event_type"] == "im.message.receive_v1")
            #expect(payload["event"]?["message"]?["message_id"] == .string("om_" + message.id))
            let (_, reply) = try await fixture.request(
                "POST", "/open-apis/im/v1/messages/om_\(message.id)/reply",
                body: ["msg_type": "text", "content": #"{"text":"reply"}"#], auth: token)
            #expect(reply["code"] == 0)
            #expect(reply["data"]?["parent_id"] == .string("om_" + message.id))
            let (_, history) = try await fixture.request(
                "GET", "/open-apis/im/v1/messages?container_id_type=chat&container_id=oc_50001&page_size=1", auth: token
            )
            #expect(history["data"]?["has_more"] == true)
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }

    @Test(
        "Installed NoneBot adapters echo an operator message through their native SDK",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil),
        arguments: [BotPlatform.discord, .qqOfficial, .feishu])
    func noneBot(_ kind: BotPlatform) async throws {
        try await exerciseAdapter(kind, callback: false)
    }

    @Test(
        "NoneBot verifies QQ signed callbacks and decrypts Feishu callbacks before replying",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil),
        arguments: [BotPlatform.qqOfficial, .feishu])
    func callbacks(_ kind: BotPlatform) async throws {
        try await exerciseAdapter(kind, callback: true)
    }

    @Test(
        "Direct messages use the native SDK reply route",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil),
        arguments: [BotPlatform.qqOfficial, .feishu, .discord])
    func directMessages(_ kind: BotPlatform) async throws {
        try await exerciseAdapter(kind, callback: false, scene: .friend)
    }

    @Test(
        "QQ guild channel and direct events route replies back to the original chat",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil),
        arguments: [ChatScene.group, .friend])
    func guildMessages(_ scene: ChatScene) async throws {
        try await exerciseAdapter(.qqOfficial, callback: false, scene: scene, guildEvents: true)
    }

    @Test(
        "NoneBot's Discord adapter sends and reads back an ephemeral interaction attachment",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil))
    func noneBotEphemeralAttachment() async throws {
        let fixture = try await Fixture.start(.discord)
        do {
            let auth = "Bot local-interop-secret"
            let (status, _) = try await fixture.request(
                "POST", "/api/v10/applications/10001/guilds/50001/commands",
                body: ["name": "report", "description": "Send a private report"], auth: auth)
            #expect(status == 201)
            let command = try await fixture.platform.sendMessage(
                scene: .group, peerID: "50001", senderID: "10002", selfID: "10001",
                content: [.text("/report")])
            let frame = try #require(
                await fixture.api.encode(event: DomainEvent(selfID: "10001", payload: .message(command))).first)
            #expect(frame.eventName == "INTERACTION_CREATE")
            let result = try await runInteropCheck(
                "discord-ephemeral", [fixture.origin.absoluteString, try frame.payload.jsonText()])
            try #require(result.status == 0, "\(result.standardError)")
            #expect(result.value["filename"] == "interop.txt")
            #expect(result.value["ephemeral"] == true)
            let messageID = try #require(result.value["message_id"]?.stringValue)
            #expect(try await fixture.store.message(id: messageID) == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }

    @Test(
        "NoneBot's Feishu adapter starts threaded replies and paginates thread and chat history",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil))
    func noneBotFeishuThreads() async throws {
        let fixture = try await Fixture.start(.feishu)
        do {
            let root = try await fixture.ping()
            let result = try await runInteropCheck(
                "feishu-thread",
                [fixture.origin.absoluteString, "oc_50001", "om_" + root.id])
            try #require(result.status == 0, "\(result.standardError)")
            let threadID = try #require(result.value["thread_id"]?.stringValue)
            #expect(threadID == "omt_" + root.id)
            let replies = try #require(result.value["reply_ids"]?.arrayValue)
            #expect(replies.count == 2)
            #expect(result.value["thread_pages"]?.arrayValue?.compactMap(\.intValue) == [1, 1, 1])
            let threadIDs = try #require(result.value["thread_ids"]?.arrayValue)
            #expect(threadIDs == [.string("om_" + root.id)] + replies)
            for reply in replies {
                let id = try #require(reply.stringValue)
                let message = try #require(try await fixture.store.message(id: String(id.dropFirst(3))))
                #expect(message.threadRootID == root.id)
                #expect(message.content.plainText.hasPrefix("SDK thread "))
            }
            let chatIDs = try #require(result.value["chat_ids"]?.arrayValue)
            #expect(chatIDs == [.string("om_" + root.id)])
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }

    private func runInteropCheck(_ name: String, _ arguments: [String]) async throws -> (
        status: Int32, standardError: String, value: JSONValue
    ) {
        let python = try #require(ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"])
        let script = try #require(Bundle.module.url(forResource: "nonebot_echo", withExtension: "py"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script.path, "check", name] + arguments
        let result = try await runInteropProcess(process)
        let value =
            result.standardOutput.split(whereSeparator: \.isNewline).reversed().compactMap {
                try? JSONValue.decode(from: Data($0.utf8))
            }.first ?? .null
        return (result.status, result.standardError, value)
    }

    private func exerciseAdapter(
        _ kind: BotPlatform, callback: Bool, scene: ChatScene = .group, guildEvents: Bool = false
    ) async throws {
        let python = try #require(ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"])
        let exchange = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: exchange, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: exchange) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        let script = try #require(Bundle.module.url(forResource: "nonebot_echo", withExtension: "py"))
        process.arguments = [
            script.path, kind.rawValue, exchange.path,
            callback ? "callback" : "ws",
        ]
        let stopProcess = try launchInteropProcess(process)
        defer { stopProcess() }
        var destination = ""
        if callback {
            let portFile = exchange.appendingPathComponent("port")
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: portFile.path) && process.isRunning {
                try await Task.sleep(for: .milliseconds(50))
            }
            let port = try #require(UInt16(String(contentsOf: portFile, encoding: .ascii)))
            destination = "http://127.0.0.1:\(port)" + (kind == .feishu ? "/feishu/10001" : "/qq/webhook")
        }
        let fixture = try await Fixture.start(kind, callback: destination, guildEvents: guildEvents)
        do {
            try fixture.origin.absoluteString.write(
                to: exchange.appendingPathComponent("origin"), atomically: true, encoding: .ascii)
            let chat = Chat(scene: scene, peerID: scene == .group ? "50001" : "10002", selfID: "10001")
            var received = false
            for _ in 0..<30 where process.isRunning {
                _ = try await fixture.ping(scene: scene)
                try await Task.sleep(for: .seconds(1))
                if try await fixture.store.messages(in: chat, limit: 10).contains(where: {
                    $0.senderID == "10001" && $0.content.plainText.contains("interop pong")
                }) {
                    received = true
                    break
                }
            }
            #expect(received, "The \(kind.rawValue) adapter did not echo through Rei's REST API.")
        } catch {
            await fixture.stop()
            throw error
        }
        await fixture.stop()
    }
}
