import CryptoKit
import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("Discord application commands", .timeLimit(.minutes(1)))
struct DiscordCommandTests {
    private static let global = "/applications/70001/commands"
    private static let guild = "/applications/70001/guilds/50001/commands"
    private static let command: JSONValue = ["name": "report", "description": "Run a report"]

    private struct Reply {
        let status: Int
        let body: JSONValue
        let cacheControl: String?
    }

    private struct Interaction {
        let id: String
        let token: String
        let application: String
        var callback: String { "/interactions/\(id)/\(token)/callback" }
        var webhook: String { "/webhooks/\(application)/\(token)" }
        var original: String { webhook + "/messages/@original" }

        init(_ data: JSONValue) throws {
            id = try #require(data["id"]?.stringValue)
            token = try #require(data["token"]?.stringValue)
            application = try #require(data["application_id"]?.stringValue)
        }
    }

    private struct Fixture {
        let store: ReiStore
        let platform: PlatformService
        let api: BotAPI
        let origin: URL?
        let assetDirectory: URL

        func call(
            _ method: String, _ path: String, _ body: JSONValue? = nil, authenticate: Bool? = nil,
            query: [String: String] = [:], contentType: String = "application/json", bytes: Data? = nil
        ) async throws -> Reply {
            let payload = try bytes ?? body?.encoded() ?? Data()
            var headers = HTTPHeaders([("Content-Type", contentType)])
            if authenticate ?? path.hasPrefix("/applications/") {
                headers.add("Authorization", "Bot command-test-secret")
            }
            let route = "/api/v10" + path
            let status: Int
            let data: Data
            let cacheControl: String?
            if let origin {
                var address = try #require(URLComponents(url: origin, resolvingAgainstBaseURL: false))
                address.path = route
                if !query.isEmpty { address.queryItems = query.map { .init(name: $0.key, value: $0.value) } }
                var request = URLRequest(url: try #require(address.url), timeoutInterval: 5)
                request.httpMethod = method
                if !payload.isEmpty { request.httpBody = payload }
                for header in headers.all { request.setValue(header.value, forHTTPHeaderField: header.name) }
                let (received, response) = try await URLSession.shared.data(for: request)
                let http = try #require(response as? HTTPURLResponse)
                status = http.statusCode
                cacheControl = http.value(forHTTPHeaderField: "Cache-Control")
                data = received
            } else {
                let response = await api.response(
                    to: HTTPRequest(method: method, path: route, query: query, headers: headers, body: payload))
                status = response.status
                cacheControl =
                    response.headers.first { $0.name.caseInsensitiveCompare("Cache-Control") == .orderedSame }?.value
                data = response.body
            }
            return Reply(
                status: status, body: data.isEmpty ? .null : try JSONValue.decode(from: data),
                cacheControl: cacheControl)
        }

        func send(_ text: String, scene: ChatScene = .group, sender: String = "10002") async throws -> Message {
            try await platform.sendMessage(
                scene: scene, peerID: scene == .group ? "50001" : sender, senderID: sender, selfID: "10001",
                content: [.text(text)])
        }

        func uploadParts(
            _ method: String, _ path: String, body: JSONValue,
            parts: [(name: String, filename: String, data: Data, mime: String?)],
            query: [String: String] = [:]
        ) async throws -> Reply {
            let boundary = UUID().uuidString
            var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n".utf8)
            data.append(try body.encoded())
            for part in parts {
                data.append(
                    Data(
                        "\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"\(part.name)\"; filename=\"\(part.filename)\"\r\nContent-Type: \(part.mime ?? "application/octet-stream")\r\n\r\n"
                            .utf8))
                data.append(part.data)
            }
            data.append(Data("\r\n--\(boundary)--\r\n".utf8))
            return try await call(
                method, path, query: query, contentType: "multipart/form-data; boundary=\(boundary)", bytes: data)
        }

        func upload(
            _ method: String, _ path: String, _ body: JSONValue, files: [(String, Data)],
            query: [String: String] = [:]
        ) async throws -> Reply {
            try await uploadParts(
                method, path, body: body,
                parts: files.enumerated().map {
                    (
                        name: "files[\($0.offset)]", filename: $0.element.0, data: $0.element.1,
                        mime: "application/octet-stream"
                    )
                }, query: query)
        }

        func download(_ url: URL, method: String = "GET") async throws -> (data: Data, response: HTTPURLResponse) {
            try #require(url.host == "127.0.0.1" && url.port == origin?.port)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            request.httpMethod = method
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, try #require(response as? HTTPURLResponse))
        }

        func event(_ text: String, scene: ChatScene = .group, sender: String = "10002") async throws -> OutboundFrame? {
            let message = try await send(text, scene: scene, sender: sender)
            return await api.encode(event: DomainEvent(selfID: "10001", payload: .message(message))).first
        }

        func invoke(_ text: String = "/report", scene: ChatScene = .group, sender: String = "10002")
            async throws -> Interaction
        {
            let event = try await event(text, scene: scene, sender: sender)
            try #require(event?.eventName == "INTERACTION_CREATE")
            return try Interaction(#require(event?.payload["d"]))
        }

        func replies(scene: ChatScene = .group) async throws -> [Message] {
            let chat = Chat(scene: scene, peerID: scene == .group ? "50001" : "10002", selfID: "10001")
            return try await store.messages(in: chat).filter { $0.senderID == "10001" }
        }
    }

    private func withFixture(
        loopback: Bool = false, applicationID: String = "70001", _ run: (Fixture) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ReiStore()
        let platform = PlatformService(store: store)
        for (id, name) in [("10001", "Studio Bot"), ("10002", "Operator"), ("10003", "Guest")] {
            try await store.save(User(id: id, name: name))
        }
        try await store.save(Group(id: "50001", name: "Studio"))
        for id in ["10001", "10002", "10003"] {
            try await store.save(GroupMember(groupID: "50001", userID: id, role: id == "10002" ? .owner : .member))
        }
        try await store.save(Group(id: "50002", name: "Another guild"))
        await platform.registerBot(id: "10001")
        var settings = ConnectionSettings(transport: .botAPI, port: 0, accessToken: "command-test-secret")
        settings.applicationID = applicationID
        let media = MediaService(assetStore: try AssetStore(directory: directory), store: store)
        let api = BotAPI(kind: .discord, selfID: "10001", platform: platform, media: media, settings: settings)
        let session = ProtocolSession(implementation: api, platform: platform, settings: settings)
        var origin: URL?
        if loopback {
            try await session.start()
            guard case .ready(let port) = await session.state else { throw URLError(.cannotConnectToHost) }
            origin = URL(string: "http://127.0.0.1:\(port)")
        } else {
            await api.configureResourceEndpoint(host: "127.0.0.1", port: 0)
        }
        do {
            try await run(
                Fixture(store: store, platform: platform, api: api, origin: origin, assetDirectory: directory))
        } catch {
            if loopback { await session.stop() }
            throw error
        }
        if loopback { await session.stop() }
    }

    private func packet(_ socket: URLSessionWebSocketTask) async throws -> JSONValue {
        guard case .string(let text) = try await socket.receive() else { throw URLError(.cannotParseResponse) }
        return try JSONValue.decode(from: Data(text.utf8))
    }

    private func attachment(_ message: JSONValue, index: Int = 0) throws -> JSONValue {
        try #require(message["attachments"]?[index])
    }

    private func attachmentURL(_ message: JSONValue, index: Int = 0) throws -> URL {
        try #require(try attachment(message, index: index)["url"]?.stringValue.flatMap(URL.init(string:)))
    }

    private func queryValue(_ url: URL, _ name: String) throws -> String {
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return try #require(components.queryItems?.first { $0.name == name }?.value)
    }

    private func replacingQuery(_ url: URL, scope: String, token: String, extra: Bool = false) throws -> URL {
        var components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        components.queryItems = [.init(name: "scope", value: scope), .init(name: "token", value: token)]
        if extra { components.queryItems?.append(.init(name: "download", value: "1")) }
        return try #require(components.url)
    }

    @Test("A zero-intent gateway invokes the guild command and completes its deferred response over HTTP")
    func gatewayLifecycle() async throws {
        try await withFixture(loopback: true) { fixture in
            let global = try await fixture.call("POST", Self.global, Self.command)
            #expect(global.status == 201)
            let definition: JSONValue = [
                "name": "report", "description": "Report on a topic",
                "options": [
                    [
                        "type": 4, "name": "count", "description": "Number of results", "required": true,
                        "min_value": 1, "max_value": 3,
                    ],
                    ["type": 3, "name": "topic", "description": "Report topic"],
                ],
            ]
            let registration = try await fixture.call("PUT", Self.guild, [definition])
            let registered = try #require(registration.body[0])
            #expect(registration.status == 200)
            #expect(registered["default_member_permissions"] == .null)
            #expect(registered["application_id"] == "70001")
            #expect(registered["guild_id"] == "50001")
            #expect(registered["id"] != global.body["id"])

            let gateway = try await fixture.call("GET", "/gateway/bot", authenticate: true)
            let socket = URLSession.shared.webSocketTask(
                with: try #require(gateway.body["url"]?.stringValue.flatMap(URL.init(string:))))
            socket.resume()
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            #expect(try await packet(socket)["op"] == 10)
            try await socket.send(.string(#"{"op":2,"d":{"token":"command-test-secret","intents":0}}"#))
            #expect(try await packet(socket)["t"] == "READY")
            _ = try await fixture.send("/report 2 disk  usage")
            let event = try await packet(socket)
            #expect(event["t"] == "INTERACTION_CREATE")
            let data = try #require(event["d"])
            let handle = try Interaction(data)
            #expect(data["data"]?["id"] == registered["id"])
            #expect(data["data"]?["guild_id"] == "50001")
            #expect(
                data["data"]?["options"] == [
                    ["name": "count", "type": 4, "value": 2], ["name": "topic", "type": 3, "value": "disk  usage"],
                ])
            #expect(data["context"] == 0)
            #expect(data["authorizing_integration_owners"] == ["0": "50001"])
            #expect(data["member"]?["user"]?["id"] == "10002")
            #expect(data["user"] == nil)
            #expect(data["attachment_size_limit"]?.intValue == HTTPServer.maxBodyBytes)
            let deferReply = try await fixture.call(
                "POST", handle.callback, ["type": 5], query: ["with_response": "true"])
            #expect(deferReply.status == 200)
            #expect(deferReply.body["interaction"]?["response_message_loading"] == true)
            #expect(deferReply.body["interaction"]?["id"] == .string(handle.id))
            #expect(try await fixture.replies().isEmpty)

            let original = try await fixture.call("PATCH", handle.original, ["content": "Report ready"])
            let id = try #require(original.body["id"]?.stringValue)
            #expect(original.status == 200)
            #expect(original.body["webhook_id"] == "70001")
            #expect(original.body["type"] == 20)
            #expect(original.body["interaction_metadata"]?["id"] == .string(handle.id))
            #expect(original.body["interaction_metadata"]?["user"]?["id"] == "10002")
            #expect(original.body["interaction_metadata"]?["original_response_message_id"] == nil)
            #expect(try await fixture.call("GET", handle.original).body["id"] == .string(id))
            let followup = try await fixture.call(
                "POST", handle.webhook, ["content": "More detail"], query: ["wait": "false"])
            let followupID = try #require(followup.body["id"]?.stringValue)
            #expect(followupID != id)
            #expect(followup.body["type"] == 0)
            #expect(followup.body["interaction_metadata"]?["original_response_message_id"] == .string(id))
            let followupPath = handle.webhook + "/messages/" + followupID
            #expect(
                try await fixture.call("PATCH", followupPath, ["content": "Revised detail"]).body["id"]
                    == .string(followupID))
            #expect(try await fixture.call("GET", followupPath).body["content"] == "Revised detail")
            #expect(try await fixture.call("DELETE", handle.original).status == 204)
            #expect(
                try await fixture.call("GET", followupPath).body["interaction_metadata"]?[
                    "original_response_message_id"] == .string(id))
            #expect(try await fixture.call("PATCH", handle.original, ["content": "Do not recreate"]).status == 404)
            #expect(try await fixture.call("DELETE", followupPath).status == 204)
            #expect(try await fixture.call("GET", followupPath).status == 404)
            #expect(try await fixture.store.message(id: id)?.isRecalled == true)
            #expect(try await fixture.store.message(id: followupID)?.isRecalled == true)
        }
    }

    @Test("Registration is authenticated, scope-owned, unique, and atomic across edits and bulk overwrites")
    func registration() async throws {
        try await withFixture { fixture in
            #expect(try await fixture.call("GET", Self.global, authenticate: false).status == 401)
            #expect(try await fixture.call("POST", "/applications/10001/commands", Self.command).status == 404)
            #expect(
                try await fixture.call("POST", "/applications/70001/guilds/50002/commands", Self.command).status == 403)
            let created = try await fixture.call("POST", Self.global, Self.command)
            let id = try #require(created.body["id"]?.stringValue)
            let again = try await fixture.call("POST", Self.global, Self.command)
            #expect(again.status == 200)
            #expect(again.body == created.body)
            #expect(try await fixture.call("GET", Self.guild + "/" + id).body["code"] == 10_063)
            let foreign = try await fixture.call("POST", Self.guild, Self.command)
            let second: JSONValue = ["name": "lookup", "description": "Look up a result"]
            #expect(try await fixture.call("POST", Self.global, second).status == 201)
            #expect(try await fixture.call("PATCH", Self.global + "/" + id, ["name": "lookup"]).status == 400)
            #expect(try await fixture.call("PUT", Self.global, [second, second]).status == 400)
            #expect(try await fixture.call("PUT", Self.global, [second, foreign.body]).status == 400)
            #expect(try await fixture.call("PUT", Self.global, [], contentType: "text/plain").status == 415)
            #expect(try await fixture.call("PUT", Self.global, Self.command).status == 400)
            #expect(try await fixture.call("GET", Self.global).body.arrayValue?.count == 2)
            #expect(try await fixture.call("GET", Self.global + "/" + id).body == created.body)
            let renamed: JSONValue = ["id": .string(id), "name": "audit", "description": "Run an audit"]
            let replaced = try await fixture.call("PUT", Self.global, [renamed])
            #expect(replaced.status == 200)
            #expect(replaced.body[0]?["version"] != created.body["version"])
            #expect(replaced.body[0]?["id"] == .string(id))
            let patched = try await fixture.call("PATCH", Self.global + "/" + id, ["description": "Review activity"])
            #expect(patched.body["description"] == "Review activity")
            #expect(try await fixture.call("DELETE", Self.global + "/" + id).status == 204)
            #expect(try await fixture.call("GET", Self.global).body == [])
            #expect(try await fixture.call("GET", Self.guild).body == [foreign.body])
            #expect(try await fixture.call("PUT", Self.guild, []).body == [])
        }
    }

    @Test("Only representable schemas, typed choices, and valid nested command arguments dispatch")
    func arguments() async throws {
        try await withFixture { fixture in
            let group: JSONValue = [
                "type": 2, "name": "tools", "description": "Tools",
                "options": [
                    [
                        "type": 1, "name": "check", "description": "Check an item",
                        "options": [
                            ["type": 5, "name": "notify", "description": "Notify", "required": true],
                            [
                                "type": 10, "name": "rate", "description": "Rate", "required": true, "min_value": 0,
                                "max_value": 1,
                            ],
                            [
                                "type": 3, "name": "color", "description": "Color",
                                "choices": [["name": "Blue", "value": "blue"]],
                            ],
                        ],
                    ]
                ],
            ]
            let leaf: JSONValue = ["type": 3, "name": "label", "description": "Label"]
            let bad: [JSONValue] = [
                ["name": "Bad", "description": "A"], ["name": 123, "description": "A"],
                ["name": "bad", "description": false],
                ["name": "bad", "description": "A", "type": 1.5],
                ["name": "bad", "description": "A", "application_id": "10001"],
                ["name": "bad", "description": "A", "options": [group, leaf]],
                ["name": "bad", "description": "A", "options": [leaf, leaf]],
                [
                    "name": "bad", "description": "A",
                    "options": [leaf, ["type": 5, "name": "next", "description": "Next", "required": true]],
                ],
                [
                    "name": "bad", "description": "A",
                    "options": [["type": 3, "name": "item", "description": "Item", "autocomplete": true]],
                ],
                [
                    "name": "bad", "description": "A",
                    "options": [["type": 11, "name": "file", "description": "Attachment"]],
                ],
            ]
            for body in bad { #expect(try await fixture.call("POST", Self.global, body).status == 400) }
            #expect(
                try await fixture.call(
                    "POST", Self.global, ["name": "report", "description": "Run a report", "options": [group]]
                ).status == 201)
            for invalid in [
                "/report", "/report tools", "/report tools other", "/report tools check yes 0.5",
                "/report tools check true nan", "/report tools check true 2", "/report tools check TRUE 0.5 red",
            ] {
                #expect(try await fixture.event(invalid)?.eventName == "MESSAGE_CREATE")
            }
            let valid = try await fixture.event("/report tools check TRUE 0.5 blue")
            #expect(valid?.eventName == "INTERACTION_CREATE")
            let options = valid?.payload["d"]?["data"]?["options"]?[0]?["options"]?[0]?["options"]
            #expect(
                options == [
                    ["type": 5, "name": "notify", "value": true], ["type": 10, "name": "rate", "value": 0.5],
                    ["type": 3, "name": "color", "value": "blue"],
                ])
        }
    }

    @Test("DM contexts, install owners, guild membership, and default permissions do not grant extra authority")
    func scope() async throws {
        try await withFixture { fixture in
            let dmOnly: JSONValue = [
                "name": "report", "description": "Private chat", "contexts": [1], "integration_types": [0, 1],
            ]
            let scoped = try await fixture.call("POST", Self.global, dmOnly)
            #expect(try await fixture.event("/report")?.eventName == "MESSAGE_CREATE")
            let dm = try await fixture.event("/report", scene: .friend)
            #expect(dm?.payload["d"]?["data"]?["id"] == scoped.body["id"])
            #expect(dm?.payload["d"]?["data"]?["guild_id"] == nil)
            #expect(dm?.payload["d"]?["user"]?["id"] == "10002")
            #expect(dm?.payload["d"]?["member"] == nil)
            #expect(dm?.payload["d"]?["context"] == 1)
            #expect(dm?.payload["d"]?["authorizing_integration_owners"] == ["0": "0"])
            #expect(
                try await fixture.call(
                    "POST", Self.global, ["name": "report", "description": "User install", "integration_types": [1]]
                ).status == 200)
            #expect(try await fixture.event("/report", scene: .friend)?.eventName == "MESSAGE_CREATE")
            #expect(
                try await fixture.call(
                    "POST", Self.global, ["name": "report", "description": "Guilds only", "dm_permission": false]
                ).status == 200)
            #expect(try await fixture.event("/report", scene: .friend)?.eventName == "MESSAGE_CREATE")
            let restricted = try await fixture.call(
                "POST", Self.guild,
                ["name": "report", "description": "Administrators only", "default_member_permissions": "0"])
            #expect(try await fixture.event("/report", sender: "10003")?.eventName == "MESSAGE_CREATE")
            #expect(try await fixture.event("/report")?.payload["d"]?["data"]?["id"] == restricted.body["id"])
            #expect(try await fixture.event("/report", sender: "10001")?.eventName == "MESSAGE_CREATE")
            try await fixture.store.removeMember(groupID: "50001", userID: "10001")
            #expect(try await fixture.event("/report") == nil)
            #expect(try await fixture.call("GET", Self.guild).status == 403)
        }
    }

    @Test("Invalid flags and private edits to a public original fail before any channel write")
    func visibility() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke()
            for flags: JSONValue in [68, 64.5, "64", false, .null] {
                let response = try await fixture.call(
                    "POST", handle.callback, ["type": 4, "data": ["flags": flags, "content": "Private"]])
                #expect(response.status == 400)
                #expect(response.body["code"] == 50_035)
            }
            for body: JSONValue in [
                ["type": 5, "data": ["flags": 68]], ["type": 4, "flags": 64, "data": ["content": "Private"]],
                ["type": 4, "data": ["content": "Private", "ephemeral": true]], ["type": 4, "data": [:]], ["type": 9],
            ] {
                #expect(try await fixture.call("POST", handle.callback, body).status == 400)
            }
            #expect(try await fixture.call("POST", handle.webhook, ["content": "No fallback broadcast"]).status == 404)
            #expect(
                try await fixture.call(
                    "POST", handle.callback, ["type": 4, "data": ["content": "Private"]], query: ["ephemeral": "true"]
                ).status == 400)
            #expect(try await fixture.replies().isEmpty)
            #expect(try await fixture.call("POST", handle.callback, ["type": 5]).status == 204)
            let privateReply: JSONValue = ["content": "For the invoker only", "flags": 64]
            #expect(try await fixture.call("PATCH", handle.original, privateReply).status == 400)
            #expect(try await fixture.call("POST", handle.webhook, privateReply).status == 400)
            #expect(
                try await fixture.call(
                    "POST", handle.webhook, ["content": "Not this channel"], query: ["thread_id": "50002"]
                ).status == 400)
            #expect(try await fixture.replies().isEmpty)
            let first = try await fixture.call(
                "POST", handle.webhook, ["content": "Hello <@10003>", "allowed_mentions": ["parse": []]])
            let id = try #require(first.body["id"]?.stringValue)
            #expect(try await fixture.call("GET", handle.original).body["id"] == .string(id))
            #expect(first.body["mentions"] == [])
            #expect(try await fixture.store.message(id: id)?.content.mentions.isEmpty == true)
            let followup = try await fixture.call("POST", handle.webhook, ["content": "Public follow-up"])
            let followupPath = handle.webhook + "/messages/" + (try #require(followup.body["id"]?.stringValue))
            #expect(try await fixture.call("PATCH", followupPath, privateReply).status == 400)
            #expect(try await fixture.call("PATCH", handle.original, privateReply).status == 400)
            #expect(try await fixture.call("GET", followupPath).body["content"] == "Public follow-up")
            #expect(try await fixture.call("GET", handle.original).body["content"] == "Hello <@10003>")
            #expect(try await fixture.replies().count == 2)
        }
    }

    @Test(
        "Ephemeral originals and follow-ups stay on their token while a guild subscriber receives the public follow-up")
    func ephemeralGatewayIsolation() async throws {
        try await withFixture(loopback: true) { fixture in
            await fixture.platform.setEchoesSelfEvents(true)
            _ = try await fixture.call("POST", Self.guild, Self.command)
            let gateway = try await fixture.call("GET", "/gateway/bot", authenticate: true)
            let socket = URLSession.shared.webSocketTask(
                with: try #require(gateway.body["url"]?.stringValue.flatMap(URL.init(string:))))
            socket.resume()
            defer { socket.cancel(with: .normalClosure, reason: nil) }
            _ = try await packet(socket)
            try await socket.send(.string(#"{"op":2,"d":{"token":"command-test-secret","intents":33280}}"#))
            try #require(try await packet(socket)["t"] == "READY")
            _ = try await fixture.send("/report")
            let event = try await packet(socket)
            let owner = try Interaction(#require(event["d"]))
            let reply = try await fixture.call(
                "POST", owner.callback, ["type": 4, "data": ["flags": 64, "content": "Only the operator <@10003>"]],
                query: ["with_response": "true"])
            let message = try #require(reply.body["resource"]?["message"])
            let id = try #require(message["id"]?.stringValue)
            #expect(reply.status == 200)
            #expect(reply.cacheControl == "no-store")
            #expect(reply.body["interaction"]?["response_message_ephemeral"] == true)
            #expect(message["flags"] == 64)
            #expect(message["type"] == 20)
            #expect(message["interaction_metadata"]?["user"]?["id"] == "10002")
            #expect(try await fixture.call("GET", owner.original).body == message)

            _ = try await fixture.send("/report", sender: "10003")
            let guestEvent = try await packet(socket)
            try #require(guestEvent["t"] == "INTERACTION_CREATE")
            let guest = try Interaction(#require(guestEvent["d"]))
            _ = try await fixture.call("POST", guest.callback, ["type": 5])
            let edited = try await fixture.call(
                "PATCH", owner.original, ["content": "Edited private response", "flags": 0])
            #expect(edited.body["id"] == .string(id))
            #expect(edited.body["flags"] == 64)
            let followup = try await fixture.upload(
                "POST", owner.webhook, ["flags": 64, "content": "Private follow-up"],
                files: [("private.bin", Data([0, 255]))])
            let followupID = try #require(followup.body["id"]?.stringValue)
            #expect(followup.body["flags"] == 64)
            #expect(followup.body["interaction_metadata"]?["original_response_message_id"] == .string(id))
            for privateID in [id, followupID] {
                let scoped = guest.webhook + "/messages/" + privateID
                #expect(try await fixture.call("GET", scoped, authenticate: true).status == 404)
                #expect(try await fixture.call("PATCH", scoped, ["content": "Guest edit"]).status == 404)
                #expect(try await fixture.call("DELETE", scoped).status == 404)
                #expect(
                    try await fixture.call("GET", "/channels/50001/messages/" + privateID, authenticate: true).status
                        == 404)
                #expect(try await fixture.store.message(id: privateID) == nil)
            }
            let followupRoute = owner.webhook + "/messages/" + followupID
            #expect(
                try await fixture.call("PATCH", followupRoute, ["content": "Another private edit"]).body["flags"] == 64)
            #expect(try await fixture.call("GET", followupRoute).body["content"] == "Another private edit")
            #expect(try await fixture.call("DELETE", followupRoute).status == 204)
            #expect(try await fixture.call("GET", followupRoute).status == 404)
            #expect(try await fixture.call("DELETE", owner.original).status == 204)
            #expect(try await fixture.call("GET", owner.original).status == 404)
            #expect(try await fixture.replies().isEmpty)

            let publicReply = try await fixture.call(
                "POST", owner.webhook, ["content": "Shared with the guild", "flags": 0])
            let next = try await packet(socket)
            #expect(publicReply.body["flags"] == 0)
            #expect(next["t"] == "MESSAGE_CREATE")
            #expect(next["d"]?["id"] == publicReply.body["id"])
            #expect(next["d"]?["content"] == "Shared with the guild")
            #expect(try await fixture.replies().map(\.content.plainText) == ["Shared with the guild"])
        }
    }

    @Test(
        "Both completion routes preserve an ephemeral defer and its loading message ID", arguments: ["POST", "PATCH"])
    func ephemeralDeferral(method: String) async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke(scene: .friend)
            let ack = try await fixture.call(
                "POST", handle.callback, ["type": 5, "data": ["flags": 64]], query: ["with_response": "true"])
            let id = try #require(ack.body["interaction"]?["response_message_id"]?.stringValue)
            #expect(ack.body["interaction"]?["response_message_loading"] == true)
            #expect(ack.body["interaction"]?["response_message_ephemeral"] == true)
            #expect(try await fixture.call("GET", handle.original).body["flags"] == 192)
            let route = method == "POST" ? handle.webhook : handle.original
            let completed = try await fixture.call(method, route, ["content": "Deferred private reply"])
            #expect(completed.body["id"] == .string(id))
            #expect(completed.body["flags"] == 64)
            let read = try await fixture.call("GET", handle.webhook + "/messages/" + id)
            #expect(read.body == completed.body)
            #expect(read.cacheControl == "no-store")
            #expect(
                try await fixture.call("POST", handle.callback, ["type": 4, "data": ["content": "Duplicate"]]).body[
                    "code"] == 40_060)
            #expect(try await fixture.store.message(id: id) == nil)
            #expect(try await fixture.replies(scene: .friend).isEmpty)
            await fixture.api.configureResourceEndpoint(host: "127.0.0.1", port: 0)
            #expect(try await fixture.call("GET", handle.original).status == 404)
        }
    }

    @Test("Callbacks and webhook messages are bound to their issued token, application, chat, and message")
    func ownership() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let first = try await fixture.invoke()
            let second = try await fixture.invoke()
            let crossCallback = "/interactions/\(first.id)/\(second.token)/callback"
            let response: JSONValue = ["type": 4, "data": ["content": "First interaction"]]
            #expect(try await fixture.call("POST", crossCallback, response, authenticate: true).body["code"] == 10_062)
            #expect(
                try await fixture.call(
                    "POST", "/interactions/\(first.id)/not-issued/callback", response, authenticate: true
                ).status == 404)
            #expect(try await fixture.call("PATCH", second.original, ["content": "Not acknowledged"]).status == 404)
            let immediate = try await fixture.call("POST", first.callback, response, query: ["with_response": "true"])
            let originalID = try #require(immediate.body["resource"]?["message"]?["id"]?.stringValue)
            #expect(immediate.status == 200)
            #expect(immediate.body["interaction"]?["response_message_id"] == .string(originalID))
            #expect(immediate.body["interaction"]?["response_message_ephemeral"] == false)
            #expect(try await fixture.call("POST", first.callback, response).body["code"] == 40_060)
            #expect(try await fixture.call("POST", second.callback, ["type": 5]).status == 204)
            #expect(
                try await fixture.call(
                    "POST", "/webhooks/10001/\(first.token)", ["content": "Wrong application"], authenticate: true
                ).body["code"] == 10_015)
            let unrelated = try await fixture.call(
                "POST", "/channels/50001/messages", ["content": "Ordinary bot message"], authenticate: true)
            let unrelatedID = try #require(unrelated.body["id"]?.stringValue)
            for id in [originalID, unrelatedID] {
                let route = second.webhook + "/messages/" + id
                #expect(try await fixture.call("GET", route, authenticate: true).status == 404)
                #expect(try await fixture.call("PATCH", route, ["content": "Unowned"]).status == 404)
                #expect(try await fixture.call("DELETE", route).status == 404)
            }
            #expect(try await fixture.call("DELETE", second.original).status == 204)
            let following = try await fixture.call("POST", second.webhook, ["content": "New follow-up"])
            #expect(following.status == 200)
            #expect(try await fixture.call("GET", second.original).status == 404)
            #expect(try await fixture.store.message(id: originalID)?.content.plainText == "First interaction")
            #expect(try await fixture.store.message(id: unrelatedID)?.isRecalled == false)
            try await fixture.store.removeMember(groupID: "50001", userID: "10001")
            #expect(try await fixture.call("GET", first.original).status == 403)
            #expect(try await fixture.call("POST", first.webhook, ["content": "No longer a member"]).status == 403)
        }
    }

    @Test("Only one concurrent acknowledgement can publish, and deferred edits cannot create duplicate originals")
    func concurrentReplies() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let first = try await fixture.invoke()
            let statuses = try await withThrowingTaskGroup(of: Int.self, returning: [Int].self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        try await fixture.call("POST", first.callback, ["type": 4, "data": ["content": "Once"]]).status
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(statuses.filter { $0 == 204 }.count == 1)
            #expect(statuses.filter { $0 == 400 }.count == 7)
            #expect(try await fixture.replies().count == 1)
            let second = try await fixture.invoke()
            #expect(try await fixture.call("POST", second.callback, ["type": 5]).status == 204)
            let materialized = try await withThrowingTaskGroup(of: Reply.self, returning: [Reply].self) { group in
                for index in 0..<8 {
                    group.addTask {
                        try await fixture.call("PATCH", second.original, ["content": .string("Edit \(index)")])
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(materialized.allSatisfy { $0.status == 200 || $0.status == 409 })
            #expect(Set(materialized.compactMap { $0.body["id"] }).count == 1)
            #expect(try await fixture.replies().count == 2)
        }
    }

    @Test("An unacknowledged token expires after three seconds; a timely defer remains usable")
    func acknowledgementDeadline() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let expired = try await fixture.invoke()
            let deferred = try await fixture.invoke()
            #expect(try await fixture.call("POST", deferred.callback, ["type": 5]).status == 204)
            try await Task.sleep(for: .milliseconds(3_100))
            #expect(try await fixture.call("POST", expired.callback, ["type": 5]).body["code"] == 10_062)
            #expect(try await fixture.call("POST", expired.webhook, ["content": "Too late"]).status == 404)
            #expect(try await fixture.call("PATCH", deferred.original, ["content": "Still valid"]).status == 200)
            #expect(try await fixture.replies().map(\.content.plainText) == ["Still valid"])
        }
    }

    @Test("A rejected store write permits a valid acknowledgement and follow-ups remain bounded")
    func replyQuota() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke()
            let publicReply: JSONValue = ["type": 4, "data": ["content": "Public response"]]
            var member = try #require(try await fixture.store.member(groupID: "50001", userID: "10001"))
            member.mutedUntil = .now.addingTimeInterval(60)
            try await fixture.store.save(member)
            #expect(try await fixture.call("POST", handle.callback, publicReply).status == 403)
            #expect(try await fixture.replies().isEmpty)
            member.mutedUntil = nil
            try await fixture.store.save(member)
            #expect(try await fixture.call("POST", handle.callback, publicReply).status == 204)
            let followup: JSONValue = ["content": "Quota check"]
            var ids: Set<String> = []
            for index in 0..<63 {
                let body: JSONValue =
                    index.isMultiple(of: 2) ? ["flags": 64, "content": "Private quota check"] : followup
                let response = try await fixture.call("POST", handle.webhook, body)
                ids.insert(try #require(response.body["id"]?.stringValue))
            }
            let remaining = try await withThrowingTaskGroup(of: Reply.self, returning: [Reply].self) { group in
                for _ in 0..<4 { group.addTask { try await fixture.call("POST", handle.webhook, followup) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(ids.count == 63)
            #expect(remaining.filter { $0.status == 200 }.count == 1)
            #expect(remaining.filter { $0.body["code"] == 40_094 }.count == 3)
            #expect(try await fixture.replies().count == 33)
            let id = try #require(ids.first)
            #expect(try await fixture.call("DELETE", handle.webhook + "/messages/" + id).status == 204)
            #expect(try await fixture.call("POST", handle.webhook, followup).status == 200)
            await fixture.api.configureResourceEndpoint(host: "127.0.0.1", port: 0)
            #expect(try await fixture.call("GET", handle.original).body["code"] == 10_015)
        }
    }

    @Test("Multipart callbacks preserve visibility and retain attachments across ordinary text edits")
    func multipart() async throws {
        try await withFixture { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke()
            func multipart(_ body: JSONValue) throws -> Data {
                Data(
                    ("--test\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n"
                        + (try body.jsonText())
                        + "\r\n--test\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"result.txt\"\r\nContent-Type: text/plain\r\n\r\nDocument\r\n--test--\r\n")
                        .utf8)
            }
            let type = "multipart/form-data; boundary=test"
            let attachments: JSONValue = [["id": "0", "filename": "result.txt"]]
            let privateReply = try await fixture.call(
                "POST", handle.callback, contentType: type,
                bytes: multipart([
                    "type": 4, "data": ["flags": 64, "content": "Private", "attachments": attachments],
                ]))
            #expect(privateReply.status == 204)
            #expect(try await fixture.replies().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.assetDirectory.path).isEmpty)
            let privateOriginal = try await fixture.call("GET", handle.original)
            #expect(privateOriginal.body["flags"] == 64)
            #expect(privateOriginal.body["attachments"]?[0]?["filename"] == "result.txt")

            let deferred = try await fixture.invoke()
            _ = try await fixture.call("POST", deferred.callback, ["type": 5, "data": ["flags": 64]])
            let completed = try await fixture.call(
                "POST", deferred.webhook, contentType: type,
                bytes: multipart(["content": "Deferred", "attachments": attachments]))
            #expect(completed.status == 200)
            #expect(completed.body["flags"] == 64)
            #expect(completed.body["attachments"]?[0]?["filename"] == "result.txt")
            #expect(try await fixture.call("GET", deferred.original).body["flags"] == 64)
            #expect(try await fixture.replies().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.assetDirectory.path).isEmpty)
            #expect(try await fixture.call("DELETE", deferred.original).status == 204)
            #expect(try await fixture.call("PATCH", deferred.original, ["content": "Do not recreate"]).status == 404)

            let channel = try await fixture.invoke()
            #expect(
                try await fixture.call(
                    "POST", channel.callback, contentType: type,
                    bytes: multipart(["type": 4, "data": ["flags": 0, "attachments": attachments]])
                ).status == 204)
            let original = try await fixture.call("GET", channel.original)
            #expect(original.body["attachments"]?[0]?["filename"] == "result.txt")
            let edited = try await fixture.call("PATCH", channel.original, ["content": "Attached"])
            #expect(edited.body["attachments"] == original.body["attachments"])
            #expect(try await fixture.call("PATCH", channel.original, ["attachments": []]).body["attachments"] == [])
            #expect(try await fixture.replies().count == 1)
        }
    }

    @Test("Private attachments use interaction-scoped signed URLs and survive edits until deletion")
    func ephemeralAttachments() async throws {
        try await withFixture(loopback: true) { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let owner = try await fixture.invoke()
            let report = Data("private report".utf8)
            let created = try await fixture.uploadParts(
                "POST", owner.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Private report",
                        "attachments": [["id": "0", "filename": "report.txt", "description": "Draft"]],
                    ],
                ],
                parts: [("files[0]", "report.txt", report, "text/plain")],
                query: ["with_response": "true"])
            #expect(created.status == 200)
            #expect(created.cacheControl == "no-store")
            let message = try #require(created.body["resource"]?["message"])
            let messageID = try #require(message["id"]?.stringValue)
            #expect(message["flags"] == 64)
            #expect(message["attachments"]?.arrayValue?.count == 1)
            let first = try attachment(message)
            let firstID = try #require(first["id"]?.stringValue)
            #expect(firstID != "0")
            #expect(first["filename"] == "report.txt")
            #expect(first["description"] == "Draft")
            #expect(first["size"]?.intValue == report.count)
            #expect(first["content_type"] == "text/plain")
            #expect(first["ephemeral"] == true)
            let link = try attachmentURL(message)
            #expect(first["proxy_url"] == .string(link.absoluteString))
            let components = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
            #expect(components.path == DiscordEphemeralAttachments.path)
            #expect(components.queryItems?.map(\.name) == ["scope", "token"])
            let scope = try queryValue(link, "scope")
            let token = try queryValue(link, "token")
            #expect(scope.utf8.count == 43)
            #expect(token.utf8.count == 36)
            #expect(scope != owner.token)
            #expect(token != owner.token)
            #expect(try await fixture.store.message(id: messageID) == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.assetDirectory.path).isEmpty)

            let get = try await fixture.download(link)
            #expect(get.response.statusCode == 200)
            #expect(get.data == report)
            #expect(get.response.value(forHTTPHeaderField: "Content-Type") == "text/plain")
            #expect(get.response.value(forHTTPHeaderField: "Content-Length") == String(report.count))
            #expect(get.response.value(forHTTPHeaderField: "Cache-Control") == "private, no-store")
            #expect(get.response.value(forHTTPHeaderField: "X-Content-Type-Options") == "nosniff")
            #expect(get.response.value(forHTTPHeaderField: "Referrer-Policy") == "no-referrer")
            #expect(
                get.response.value(forHTTPHeaderField: "Content-Security-Policy") == "sandbox; default-src 'none'")
            #expect(get.response.value(forHTTPHeaderField: "Content-Disposition")?.contains("report.txt") == true)
            let head = try await fixture.download(link, method: "HEAD")
            #expect(head.response.statusCode == 200)
            #expect(head.data.isEmpty)
            #expect(head.response.value(forHTTPHeaderField: "Content-Length") == String(report.count))
            #expect(head.response.value(forHTTPHeaderField: "Content-Type") == "text/plain")

            let original = try await fixture.call("GET", owner.original)
            #expect(original.body["attachments"] == message["attachments"])
            let edited = try await fixture.call("PATCH", owner.original, ["content": "Updated private report"])
            #expect(edited.body["id"] == .string(messageID))
            #expect(edited.body["content"] == "Updated private report")
            #expect(edited.body["attachments"] == message["attachments"])
            #expect(try await fixture.download(link).data == report)

            let described = try await fixture.call(
                "PATCH", owner.original, ["attachments": [["id": .string(firstID), "description": "Final"]]])
            #expect(described.body["attachments"]?[0]?["id"] == .string(firstID))
            #expect(described.body["attachments"]?[0]?["description"] == "Final")
            #expect(described.body["attachments"]?[0]?["url"] == .string(link.absoluteString))
            #expect(described.body["content"] == "Updated private report")

            let extra = Data([0, 1, 2, 255])
            let added = try await fixture.uploadParts(
                "PATCH", owner.original,
                body: [
                    "attachments": [
                        ["id": .string(firstID), "filename": "report.txt"],
                        ["id": "0", "filename": "extra.bin"],
                    ]
                ],
                parts: [("files[0]", "extra.bin", extra, "application/octet-stream")])
            #expect(added.status == 200)
            let addedAttachments = try #require(added.body["attachments"]?.arrayValue)
            #expect(addedAttachments.count == 2)
            #expect(addedAttachments[0]["id"] == .string(firstID))
            #expect(addedAttachments[1]["filename"] == "extra.bin")
            let extraID = try #require(addedAttachments[1]["id"]?.stringValue)
            #expect(extraID != "0")
            let extraLink = try attachmentURL(added.body, index: 1)
            #expect(try await fixture.download(extraLink).data == extra)

            let retained = try await fixture.call("PATCH", owner.original, ["attachments": [["id": .string(extraID)]]])
            #expect(retained.body["attachments"]?.arrayValue?.count == 1)
            #expect(retained.body["attachments"]?[0]?["id"] == .string(extraID))
            #expect(try await fixture.download(link).response.statusCode == 404)
            #expect(try await fixture.download(extraLink).data == extra)
            let extraToken = try queryValue(extraLink, "token")

            let guest = try await fixture.invoke(sender: "10003")
            let guestBytes = Data("guest report".utf8)
            let guestReply = try await fixture.uploadParts(
                "POST", guest.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Guest",
                        "attachments": [["id": "0", "filename": "guest.txt"]],
                    ],
                ],
                parts: [("files[0]", "guest.txt", guestBytes, "text/plain")],
                query: ["with_response": "true"])
            let guestMessage = try #require(guestReply.body["resource"]?["message"])
            let guestLink = try attachmentURL(guestMessage)
            let guestScope = try queryValue(guestLink, "scope")
            let guestToken = try queryValue(guestLink, "token")
            #expect(try await fixture.download(guestLink).data == guestBytes)
            let guestToOwner = try replacingQuery(extraLink, scope: guestScope, token: extraToken)
            let ownerToGuest = try replacingQuery(extraLink, scope: scope, token: guestToken)
            let forgedToken = try replacingQuery(
                extraLink, scope: scope, token: "00000000-0000-0000-0000-000000000000")
            let extraQuery = try replacingQuery(extraLink, scope: scope, token: extraToken, extra: true)
            for forged in [guestToOwner, ownerToGuest, forgedToken, extraQuery] {
                #expect(try await fixture.download(forged).response.statusCode == 404)
            }
            #expect(try await fixture.download(extraLink, method: "POST").response.statusCode == 404)
            #expect(
                try await fixture.call("GET", guest.webhook + "/messages/" + messageID, authenticate: true).status
                    == 404)
            #expect(
                try await fixture.call("PATCH", guest.webhook + "/messages/" + messageID, ["content": "Cross"])
                    .status == 404)
            #expect(try await fixture.call("DELETE", guest.webhook + "/messages/" + messageID).status == 404)

            #expect(try await fixture.call("PATCH", owner.original, ["attachments": []]).body["attachments"] == [])
            #expect(try await fixture.download(extraLink).response.statusCode == 404)
            #expect(try await fixture.call("DELETE", owner.original).status == 204)
            #expect(try await fixture.call("GET", owner.original).status == 404)

            let expiring = try await fixture.invoke()
            let expiringBytes = Data([4, 5, 6])
            let expiringReply = try await fixture.uploadParts(
                "POST", expiring.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Expiring",
                        "attachments": [["id": "0", "filename": "expire.bin"]],
                    ],
                ],
                parts: [("files[0]", "expire.bin", expiringBytes, "application/octet-stream")],
                query: ["with_response": "true"])
            let expiringLink = try attachmentURL(try #require(expiringReply.body["resource"]?["message"]))
            #expect(try await fixture.download(expiringLink).data == expiringBytes)
            #expect(try await fixture.call("DELETE", guest.original).status == 204)
            #expect(try await fixture.download(guestLink).response.statusCode == 404)

            await fixture.api.configureResourceEndpoint(host: "127.0.0.1", port: 0)
            #expect(try await fixture.download(expiringLink).response.statusCode == 404)

            #expect(try await fixture.replies().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.assetDirectory.path).isEmpty)
        }
    }

    @Test("Deferred and follow-up private attachments stay on their own message and delete cleanly")
    func ephemeralDeferredAttachments() async throws {
        try await withFixture(loopback: true) { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke(scene: .friend)
            let ack = try await fixture.call(
                "POST", handle.callback, ["type": 5, "data": ["flags": 64]], query: ["with_response": "true"])
            let loadingID = try #require(ack.body["interaction"]?["response_message_id"]?.stringValue)
            let loading = try await fixture.call("GET", handle.original)
            #expect(loading.body["id"] == .string(loadingID))
            #expect(loading.body["flags"] == 192)
            #expect(loading.body["attachments"] == [])

            let bytes = Data("deferred private".utf8)
            let completed = try await fixture.uploadParts(
                "PATCH", handle.original,
                body: ["content": "Ready", "attachments": [["id": "0", "filename": "deferred.txt"]]],
                parts: [("files[0]", "deferred.txt", bytes, "text/plain")])
            #expect(completed.status == 200)
            #expect(completed.body["id"] == .string(loadingID))
            #expect(completed.body["flags"] == 64)
            #expect(completed.body["type"] == 20)
            let link = try attachmentURL(completed.body)
            #expect(try await fixture.download(link).data == bytes)
            let edited = try await fixture.call("PATCH", handle.original, ["content": "Still ready"])
            #expect(edited.body["id"] == .string(loadingID))
            #expect(edited.body["attachments"]?[0]?["url"] == .string(link.absoluteString))

            let followBytes = Data([9, 8, 7])
            let follow = try await fixture.uploadParts(
                "POST", handle.webhook,
                body: [
                    "flags": 64, "content": "More private",
                    "attachments": [["id": "0", "filename": "more.bin"]],
                ],
                parts: [("files[0]", "more.bin", followBytes, "application/octet-stream")])
            #expect(follow.status == 200)
            let followID = try #require(follow.body["id"]?.stringValue)
            #expect(followID != loadingID)
            #expect(follow.body["flags"] == 64)
            #expect(follow.body["interaction_metadata"]?["original_response_message_id"] == .string(loadingID))
            let followLink = try attachmentURL(follow.body)
            #expect(try await fixture.download(followLink).data == followBytes)
            let followEdited = try await fixture.call(
                "PATCH", handle.webhook + "/messages/" + followID, ["content": "More private edited"])
            #expect(followEdited.body["attachments"]?[0]?["url"] == .string(followLink.absoluteString))
            #expect(try await fixture.download(followLink).data == followBytes)

            #expect(try await fixture.call("DELETE", handle.webhook + "/messages/" + loadingID).status == 204)
            #expect(try await fixture.download(link).response.statusCode == 404)
            #expect(try await fixture.download(followLink).data == followBytes)
            #expect(try await fixture.call("DELETE", handle.webhook + "/messages/" + followID).status == 204)
            #expect(try await fixture.download(followLink).response.statusCode == 404)
            #expect(try await fixture.store.message(id: loadingID) == nil)
            #expect(try await fixture.store.message(id: followID) == nil)
            #expect(try await fixture.replies(scene: .friend).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.assetDirectory.path).isEmpty)
        }
    }

    @Test("Private attachment uploads are bounded per file and per interaction")
    func ephemeralAttachmentLimits() async throws {
        try await withFixture(loopback: true) { fixture in
            _ = try await fixture.call("POST", Self.global, Self.command)
            let handle = try await fixture.invoke()
            let largest = Data(repeating: 0x41, count: DiscordEphemeralAttachments.fileByteLimit + 1)
            let perFile = try await fixture.uploadParts(
                "POST", handle.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Too large",
                        "attachments": [["id": "0", "filename": "large.bin"]],
                    ],
                ],
                parts: [("files[0]", "large.bin", largest, "application/octet-stream")])
            #expect(perFile.status == 413)
            #expect(perFile.body["code"] == 40_005)

            let chunk = Data(
                repeating: 0x42, count: DiscordEphemeralAttachments.interactionByteLimit / 3 + 1)
            let perInteraction = try await fixture.uploadParts(
                "POST", handle.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Too much",
                        "attachments": [["id": "0"], ["id": "1"], ["id": "2"]],
                    ],
                ],
                parts: (0..<3).map {
                    (
                        name: "files[\($0)]", filename: "part\($0).bin", data: chunk,
                        mime: "application/octet-stream"
                    )
                })
            #expect(perInteraction.status == 413)
            #expect(perInteraction.body["code"] == 40_005)

            let boundary = Data(repeating: 0x43, count: DiscordEphemeralAttachments.fileByteLimit)
            let fits = try await fixture.uploadParts(
                "POST", handle.callback,
                body: [
                    "type": 4,
                    "data": [
                        "flags": 64, "content": "Fits",
                        "attachments": [["id": "0"], ["id": "1"]],
                    ],
                ],
                parts: [
                    ("files[0]", "a.bin", boundary, "application/octet-stream"),
                    ("files[1]", "b.bin", boundary, "application/octet-stream"),
                ])
            #expect(fits.status == 204)
            let message = try await fixture.call("GET", handle.original)
            #expect(message.body["attachments"]?.arrayValue?.count == 2)
        }
    }

    @Test("Private attachment accounting releases bytes when files are replaced or removed")
    func ephemeralAttachmentAccounting() throws {
        let part = UploadPart(
            name: "files[0]", filename: "note.txt", mimeType: "text/plain", data: Data([1, 2, 3]))
        let file = try DiscordEphemeralAttachments.File(part: part, metadata: nil)
        var attachments = DiscordEphemeralAttachments()
        attachments.replace([file], for: "message")
        #expect(attachments.byteCount == 3)
        #expect(attachments.fileCount == 1)
        #expect(attachments.download(token: file.token, for: "message")?.data == Data([1, 2, 3]))
        attachments.replace([], for: "message")
        #expect(attachments.byteCount == 0)
        #expect(attachments.fileCount == 0)
        #expect(attachments.download(token: file.token, for: "message") == nil)
    }

    @Test("Timed whole-group mutes clear SEND_MESSAGES permissions on guild command interactions")
    func timedWholeMuteInteractionPermissions() async throws {
        try await withFixture { fixture in
            _ = try await fixture.store.applyGroupModeration(
                groupID: "50001", operatorID: "10002",
                action: .wholeMute(.timed(start: .now.addingTimeInterval(-60), end: .now.addingTimeInterval(600))))
            let created = try await fixture.call(
                "POST", Self.guild, ["name": "ping", "description": "Check permissions"])
            #expect(created.status == 201)
            let guestMessage = Message(
                scene: .group, peerID: "50001", senderID: "10003", selfID: "10001",
                content: [.text("/ping")], direction: .outgoing)
            let interaction = try #require(try await fixture.api.commandInteraction(guestMessage))
            let memberBits = try #require(interaction["member"]?["permissions"]?.stringValue.flatMap(UInt64.init))
            let appBits = try #require(interaction["app_permissions"]?.stringValue.flatMap(UInt64.init))
            #expect(memberBits & (1 << 11) == 0)
            #expect(appBits & (1 << 11) == 0)
        }
    }

    @Test(
        "The installed NoneBot adapter syncs a guild command and completes its deferred response",
        .enabled(if: ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"] != nil))
    func noneBot() async throws {
        let python = try #require(ProcessInfo.processInfo.environment["REI_INTEROP_PYTHON"])
        try await withFixture(loopback: true, applicationID: "10001") { fixture in
            let program = """
                import sys
                import nonebot
                from yarl import URL
                from nonebot.adapters.discord import Adapter
                from nonebot.adapters.discord.api import StringOption
                from nonebot.adapters.discord.commands import on_slash_command
                from nonebot.adapters.discord.event import ApplicationCommandInteractionEvent

                nonebot.init(driver="~none+~aiohttp", log_level="ERROR", discord_bots=[{
                    "token": "command-test-secret", "application_commands": {"report": ["50001"]}
                }])
                nonebot.get_driver().register_adapter(Adapter)
                nonebot.get_adapter(Adapter).base_url = URL(sys.argv[1] + "/api/v10")
                command = on_slash_command("report", "Run a report", options=[
                    StringOption(name="topic", description="Report topic", required=True)
                ])

                @command.handle()
                async def respond(event: ApplicationCommandInteractionEvent):
                    await command.send_deferred_response()
                    await command.edit_response("SDK report: " + event.data.options[0].value)
                    await command.send_followup_msg("SDK follow-up")

                nonebot.run()
                """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-c", program, try #require(fixture.origin?.absoluteString)]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let stopProcess = try launchInteropProcess(process)
            defer { stopProcess() }
            let route = "/applications/10001/guilds/50001/commands"
            var registered = false
            for _ in 0..<150 where process.isRunning {
                if try await fixture.call("GET", route).body[0]?["name"] == "report" {
                    registered = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(registered, "The adapter did not synchronize its guild command.")
            _ = try await fixture.send("/report storage")
            for _ in 0..<100 where process.isRunning {
                if try await fixture.replies().count >= 2 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(
                try await Set(fixture.replies().map(\.content.plainText)) == ["SDK report: storage", "SDK follow-up"])
        }
    }
}
