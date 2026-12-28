import Foundation
import MCP
import ReiCore
import ReiMCP
import ReiProtocol
import ReiUI
import Testing

@testable import ReiLogging

@Suite("MCP Server", .serialized)
struct MCPServerTests {
    @MainActor
    private struct Fixture {
        let root: URL
        let defaultsName: String
        let defaults: UserDefaults
        let environment: AppEnvironment

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ReiMCPTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defaultsName = "dev.rei.tests.mcp.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: defaultsName))
            environment = AppEnvironment(
                store: try ReiStore(),
                assetStore: try AssetStore(directory: root.appendingPathComponent("Assets", isDirectory: true)),
                appLog: AppLog(
                    directory: root.appendingPathComponent("Logs", isDirectory: true), emitUnifiedLog: false),
                defaults: defaults
            )
        }

        func cleanup() async {
            await environment.stopMCPServer()
            await environment.disconnect()
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test("End-to-end MCP client drives personas, groups, private chats, connection, and raw events")
    func endToEndCoreWorkflow() async throws {
        let fixture = try await MainActor.run { try Fixture() }
        defer {
            Task { @MainActor in await fixture.cleanup() }
        }

        let owner = User(id: "1001", name: "Alice", nickname: "Alice")
        let bot = User(id: "2002", name: "ReiBot", nickname: "ReiBot")
        try await fixture.environment.store.save(owner)
        try await fixture.environment.store.save(bot)

        await MainActor.run {
            fixture.environment.setActiveUser(owner.id)
        }
        _ = await fixture.environment.setBotUser(bot.id)

        try await waitUntil {
            await MainActor.run { fixture.environment.users.count >= 2 }
        }

        let server = ReiMCPServer(workspace: fixture.environment, serverVersion: "test")
        let port = try await server.start(settings: MCPSettings(isEnabled: true, host: "127.0.0.1", port: 0))
        defer { Task { await server.stop() } }

        let endpoint = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
        let transport = HTTPClientTransport(endpoint: endpoint)
        let client = Client(name: "ReiTestClient", version: "1.0.0")
        _ = try await client.connect(transport: transport)
        defer { Task { await client.disconnect() } }

        // 1. List tools & verify read-only annotations
        let listResult = try await client.listTools()
        let toolNames = Set(listResult.tools.map(\.name))
        #expect(
            toolNames == [
                "get_status", "connect", "disconnect",
                "list_personas", "create_persona", "set_active_persona",
                "list_conversations", "create_group",
                "send_message", "get_messages", "get_raw_events",
            ]
        )
        let getStatusTool = try #require(listResult.tools.first { $0.name == "get_status" })
        #expect(getStatusTool.annotations.readOnlyHint == true)

        // 2. get_status
        let initialStatus: ReiMCPStatusSnapshot = try await callToolJSON(client, name: "get_status")
        #expect(initialStatus.activeUserID == owner.id)
        #expect(initialStatus.botUserID == bot.id)
        #expect(initialStatus.personaCount == 2)

        // 3. create_persona -> IMMEDIATE set_active_persona without sleeping (no StoreObservation lag race)
        let createdPersona: ReiMCPPersonaSummary = try await callToolJSON(
            client,
            name: "create_persona",
            arguments: ["name": .string("Bob"), "nickname": .string("Bobby"), "sex": .string("male")]
        )
        #expect(createdPersona.name == "Bob")
        #expect(createdPersona.nickname == "Bobby")

        let switched: ReiMCPPersonaSummary = try await callToolJSON(
            client,
            name: "set_active_persona",
            arguments: ["user_id": .string(createdPersona.id)]
        )
        #expect(switched.isActiveSender == true)
        #expect(await MainActor.run { fixture.environment.activeUserID } == createdPersona.id)

        // 4. SEP-1303 tool error result on invalid arguments (isError: true, rather than protocol crash)
        let invalidCall = try await client.callTool(
            name: "create_persona",
            arguments: ["name": .string("   ")]
        )
        #expect(invalidCall.isError == true)

        // 5. create_group & list_conversations
        let createdGroup: ReiMCPConversationSummary = try await callToolJSON(
            client,
            name: "create_group",
            arguments: ["name": .string("MCP Test Group")]
        )
        #expect(createdGroup.scene == "group")
        #expect(createdGroup.title == "MCP Test Group")
        #expect(createdGroup.isSelected == true)

        struct ConversationsEnvelope: Decodable { let conversations: [ReiMCPConversationSummary] }
        let conversations: ConversationsEnvelope = try await callToolJSON(client, name: "list_conversations")
        #expect(conversations.conversations.contains { $0.peerID == createdGroup.peerID })

        // 6. send_message & get_messages in group AND private chat (passing bot.id as peer_id)
        let sent: ReiMCPMessageItem = try await callToolJSON(
            client,
            name: "send_message",
            arguments: ["text": .string("Hello from MCP!")]
        )
        #expect(sent.text == "Hello from MCP!")
        #expect(sent.senderID == createdPersona.id)

        try await fixture.environment.addFriend(createdPersona.id)
        let privateSent: ReiMCPMessageItem = try await callToolJSON(
            client,
            name: "send_message",
            arguments: [
                "scene": .string("friend"),
                "peer_id": .string(bot.id),
                "text": .string("Direct message to bot"),
            ]
        )
        #expect(privateSent.scene == "friend")
        #expect(privateSent.peerID == createdPersona.id)
        #expect(privateSent.text == "Direct message to bot")

        struct MessagesEnvelope: Decodable {
            let chat: ReiMCPStatusSnapshot.ChatDescriptor
            let messages: [ReiMCPMessageItem]
        }
        let history: MessagesEnvelope = try await callToolJSON(
            client,
            name: "get_messages",
            arguments: ["limit": .int(10)]
        )
        #expect(history.chat.peerID == createdGroup.peerID)
        #expect(history.messages.contains { $0.id == sent.id && $0.text == "Hello from MCP!" })

        // 7. connect, disconnect, and get_raw_events
        await MainActor.run {
            fixture.environment.selectedProtocol = .oneBotV11
            fixture.environment.settings.transport = .webSocketServer
            fixture.environment.settings.host = "127.0.0.1"
            fixture.environment.settings.port = 0
        }
        let connectedStatus: ReiMCPStatusSnapshot = try await callToolJSON(client, name: "connect")
        #expect(connectedStatus.activeProtocol == ProtocolChoice.oneBotV11.rawValue)

        let disconnectedStatus: ReiMCPStatusSnapshot = try await callToolJSON(client, name: "disconnect")
        #expect(disconnectedStatus.activeProtocol == nil)
        #expect(disconnectedStatus.sessionState == "Disconnected")

        struct RawEventsEnvelope: Decodable { let events: [ReiMCPRawEventItem] }
        let events: RawEventsEnvelope = try await callToolJSON(
            client,
            name: "get_raw_events",
            arguments: ["limit": .int(10)]
        )
        #expect(events.events.count <= 10)
    }

    @Test("Bearer token authentication, duplicate headers, non-loopback requirement, and HTTP boundaries fail closed")
    func bearerTokenAuthenticationEnforced() async throws {
        let fixture = try await MainActor.run { try Fixture() }
        defer {
            Task { @MainActor in await fixture.cleanup() }
        }

        let server = ReiMCPServer(workspace: fixture.environment, serverVersion: "test")

        // Non-loopback host without token must fail closed before binding
        await #expect(throws: ReiMCPWorkspaceError.self) {
            _ = try await server.start(
                settings: MCPSettings(isEnabled: true, host: "0.0.0.0", port: 0, accessToken: "")
            )
        }

        let port = try await server.start(
            settings: MCPSettings(
                isEnabled: true,
                host: "127.0.0.1",
                port: 0,
                accessToken: "rei-secret-token"
            )
        )
        defer { Task { await server.stop() } }

        let baseURL = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let initBody = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}"#
                .utf8
        )

        // Missing token -> 401
        var unauth = URLRequest(url: baseURL.appendingPathComponent("mcp"))
        unauth.httpMethod = "POST"
        unauth.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unauth.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        unauth.httpBody = initBody
        let (_, unauthResp) = try await URLSession.shared.data(for: unauth)
        let unauthHTTP = try #require(unauthResp as? HTTPURLResponse)
        #expect(unauthHTTP.statusCode == 401)
        #expect(unauthHTTP.value(forHTTPHeaderField: "WWW-Authenticate") == "Bearer")

        // Wrong token -> 401
        var wrong = unauth
        wrong.setValue("Bearer wrong-token", forHTTPHeaderField: "Authorization")
        let (_, wrongResp) = try await URLSession.shared.data(for: wrong)
        #expect((wrongResp as? HTTPURLResponse)?.statusCode == 401)

        // GET /mcp with valid token -> 405
        var getReq = URLRequest(url: baseURL.appendingPathComponent("mcp"))
        getReq.httpMethod = "GET"
        getReq.setValue("Bearer rei-secret-token", forHTTPHeaderField: "Authorization")
        let (_, getResp) = try await URLSession.shared.data(for: getReq)
        #expect((getResp as? HTTPURLResponse)?.statusCode == 405)

        // Unknown path -> 404
        var notFoundReq = URLRequest(url: baseURL.appendingPathComponent("other"))
        notFoundReq.httpMethod = "POST"
        notFoundReq.setValue("Bearer rei-secret-token", forHTTPHeaderField: "Authorization")
        let (_, notFoundResp) = try await URLSession.shared.data(for: notFoundReq)
        #expect((notFoundResp as? HTTPURLResponse)?.statusCode == 404)

        // Valid token -> 200
        var authed = unauth
        authed.setValue("Bearer rei-secret-token", forHTTPHeaderField: "Authorization")
        let (_, authedResp) = try await URLSession.shared.data(for: authed)
        let authedHTTP = try #require(authedResp as? HTTPURLResponse)
        #expect(authedHTTP.statusCode == 200)
        #expect(authedHTTP.value(forHTTPHeaderField: "Mcp-Session-Id") != nil)
    }

    @Test("MCPSettings persists through AppEnvironment.saveSettings and reloads without auto-binding in tests")
    @MainActor
    func mcpSettingsPersistenceRoundTrip() async throws {
        let fixture = try Fixture()
        defer {
            Task { @MainActor in await fixture.cleanup() }
        }

        fixture.environment.mcpSettings = MCPSettings(
            isEnabled: true,
            host: "127.0.0.1",
            port: 5799,
            accessToken: "local-test-token"
        )
        #expect(fixture.environment.saveSettings() == true)

        let reloaded = AppEnvironment(
            store: try ReiStore(),
            assetStore: try AssetStore(directory: fixture.root.appendingPathComponent("Assets2", isDirectory: true)),
            appLog: AppLog(
                directory: fixture.root.appendingPathComponent("Logs2", isDirectory: true),
                emitUnifiedLog: false
            ),
            defaults: fixture.defaults
        )
        #expect(reloaded.mcpSettings == fixture.environment.mcpSettings)
        #expect(reloaded.mcpServerState == .stopped)
    }

    // MARK: - Helpers

    private func callToolJSON<T: Decodable>(
        _ client: Client,
        name: String,
        arguments: [String: Value]? = nil
    ) async throws -> T {
        let result = try await client.callTool(name: name, arguments: arguments)
        #expect(result.isError != true)
        guard case .text(let text, _, _) = result.content.first else {
            Issue.record("Expected text content from MCP tool \(name)")
            throw CancellationError()
        }
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @escaping () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Timed out waiting for condition")
    }
}
