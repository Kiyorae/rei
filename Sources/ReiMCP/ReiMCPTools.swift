import Foundation
import MCP
import ReiCore
import ReiLogging
import ReiProtocol

enum ReiMCPTools {
    static func register(on server: Server, workspace: any ReiMCPWorkspace) async {
        await registerStatusAndConnection(on: server, workspace: workspace)
        await registerPersonas(on: server, workspace: workspace)
        await registerConversationsAndMessages(on: server, workspace: workspace)
        await registerRawEvents(on: server, workspace: workspace)
    }

    // MARK: - Status & Connection

    private static func registerStatusAndConnection(on server: Server, workspace: any ReiMCPWorkspace) async {
        let getStatus = Tool(
            name: "get_status",
            description:
                "Inspect Rei's current protocol, connection state, active personas, selected chat, and counts.",
            inputSchema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ],
            title: "Get Workspace Status",
            annotations: [.readOnly, .closedWorld]
        )
        await addTracedTool(getStatus, kind: .getStatus, on: server) { _ in
            let snapshot = await workspace.mcpStatusSnapshot()
            return try encodeResult(snapshot)
        }

        let connect = Tool(
            name: "connect",
            description: "Start the configured protocol session in Rei and return the updated status.",
            inputSchema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ],
            title: "Connect Protocol Session",
            annotations: [.nonDestructive, .openWorld]
        )
        await addTracedTool(connect, kind: .connect, on: server) { _ in
            let snapshot = await workspace.mcpConnect()
            return try encodeResult(snapshot)
        }

        let disconnect = Tool(
            name: "disconnect",
            description: "Stop the active protocol session in Rei and return the updated status.",
            inputSchema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ],
            title: "Disconnect Protocol Session",
            annotations: [.nonDestructive, .idempotent, .closedWorld]
        )
        await addTracedTool(disconnect, kind: .disconnect, on: server) { _ in
            let snapshot = await workspace.mcpDisconnect()
            return try encodeResult(snapshot)
        }
    }

    // MARK: - Personas

    private static func registerPersonas(on server: Server, workspace: any ReiMCPWorkspace) async {
        let listPersonas = Tool(
            name: "list_personas",
            description: "List all simulated user personas in Rei, marking the active sender and bot account.",
            inputSchema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ],
            title: "List Personas",
            annotations: [.readOnly, .closedWorld]
        )
        await addTracedTool(listPersonas, kind: .listPersonas, on: server) { _ in
            let personas = await workspace.mcpListPersonas()
            return try encodeResult(["personas": personas])
        }

        let createPersona = Tool(
            name: "create_persona",
            description: "Create a new simulated user persona in Rei.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Required persona name."],
                    "nickname": ["type": "string", "description": "Optional display nickname."],
                    "sex": [
                        "type": "string",
                        "enum": ["male", "female", "unknown"],
                        "description": "Optional sex field (defaults to unknown).",
                    ],
                ],
                "required": ["name"],
                "additionalProperties": false,
            ],
            title: "Create Persona",
            annotations: [.nonDestructive, .closedWorld]
        )
        await addTracedTool(createPersona, kind: .createPersona, on: server) { arguments in
            guard let name = arguments["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty
            else {
                throw ReiMCPWorkspaceError.invalidParameter("Missing or empty required string argument: name")
            }
            let nickname = arguments["nickname"]?.stringValue ?? ""
            let sex: User.Sex
            if let rawSex = arguments["sex"]?.stringValue {
                guard let parsed = User.Sex(rawValue: rawSex) else {
                    throw ReiMCPWorkspaceError.invalidParameter("sex must be one of: male, female, unknown")
                }
                sex = parsed
            } else {
                sex = .unknown
            }
            let created = try await workspace.mcpCreatePersona(name: name, nickname: nickname, sex: sex)
            return try encodeResult(created)
        }

        let setActivePersona = Tool(
            name: "set_active_persona",
            description: "Switch the active sending identity used in Rei.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "user_id": ["type": "string", "description": "ID of the persona to activate as sender."]
                ],
                "required": ["user_id"],
                "additionalProperties": false,
            ],
            title: "Set Active Persona",
            annotations: [.nonDestructive, .idempotent, .closedWorld]
        )
        await addTracedTool(setActivePersona, kind: .setActivePersona, on: server) { arguments in
            guard let userID = arguments["user_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                !userID.isEmpty
            else {
                throw ReiMCPWorkspaceError.invalidParameter("Missing or empty required string argument: user_id")
            }
            let active = try await workspace.mcpSetActivePersona(userID: userID)
            return try encodeResult(active)
        }
    }

    // MARK: - Conversations & Messages

    private static func registerConversationsAndMessages(on server: Server, workspace: any ReiMCPWorkspace) async {
        let listConversations = Tool(
            name: "list_conversations",
            description: "List simulated groups and conversations available to the current bot account.",
            inputSchema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ],
            title: "List Conversations",
            annotations: [.readOnly, .closedWorld]
        )
        await addTracedTool(listConversations, kind: .listConversations, on: server) { _ in
            let conversations = await workspace.mcpListConversations()
            return try encodeResult(["conversations": conversations])
        }

        let createGroup = Tool(
            name: "create_group",
            description: "Create a new simulated group with the current bot account and select it in Rei.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Required group name."],
                    "owner_id": [
                        "type": "string",
                        "description": "Optional owner persona ID (defaults to the active sending persona).",
                    ],
                ],
                "required": ["name"],
                "additionalProperties": false,
            ],
            title: "Create Group",
            annotations: [.nonDestructive, .closedWorld]
        )
        await addTracedTool(createGroup, kind: .createGroup, on: server) { arguments in
            guard let name = arguments["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty
            else {
                throw ReiMCPWorkspaceError.invalidParameter("Missing or empty required string argument: name")
            }
            let ownerID = arguments["owner_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let created = try await workspace.mcpCreateGroup(
                name: name,
                ownerID: ownerID?.isEmpty == true ? nil : ownerID
            )
            return try encodeResult(created)
        }

        let sendMessage = Tool(
            name: "send_message",
            description:
                "Send a simulated message through Rei's platform service so both the GUI and connected bot receive it.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "description": "Message text to send."],
                    "scene": [
                        "type": "string",
                        "enum": ["group", "friend", "temp"],
                        "description": "Optional conversation scene. Omit with peer_id to use the selected chat.",
                    ],
                    "peer_id": [
                        "type": "string",
                        "description": "Optional group ID or peer user ID. Omit with scene to use the selected chat.",
                    ],
                    "sender_id": [
                        "type": "string",
                        "description": "Optional sender persona ID (defaults to the active sending persona).",
                    ],
                    "reply_to_message_id": [
                        "type": "string",
                        "description": "Optional message ID to quote/reply to.",
                    ],
                    "mentions": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description":
                            "Optional list of user IDs to mention before the text (use \"all\" for @everyone).",
                    ],
                ],
                "required": ["text"],
                "additionalProperties": false,
            ],
            title: "Send Message",
            annotations: [.nonDestructive, .openWorld]
        )
        await addTracedTool(sendMessage, kind: .sendMessage, on: server) { arguments in
            guard let text = arguments["text"]?.stringValue else {
                throw ReiMCPWorkspaceError.invalidParameter("Missing required string argument: text")
            }
            let scene = try parseOptionalScene(arguments["scene"]?.stringValue)
            let peerID = arguments["peer_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let senderID = arguments["sender_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let replyTo = arguments["reply_to_message_id"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let mentions: [String]?
            if let rawMentions = arguments["mentions"]?.arrayValue {
                mentions = try rawMentions.map { item in
                    guard let value = item.stringValue else {
                        throw ReiMCPWorkspaceError.invalidParameter("mentions entries must be strings")
                    }
                    return value
                }
            } else {
                mentions = nil
            }
            let sent = try await workspace.mcpSendMessage(
                scene: scene,
                peerID: peerID?.isEmpty == true ? nil : peerID,
                senderID: senderID?.isEmpty == true ? nil : senderID,
                text: text,
                replyToMessageID: replyTo?.isEmpty == true ? nil : replyTo,
                mentions: mentions
            )
            return try encodeResult(sent)
        }

        let getMessages = Tool(
            name: "get_messages",
            description: "Read chronological message history for a conversation (defaults to the selected chat).",
            inputSchema: [
                "type": "object",
                "properties": [
                    "scene": [
                        "type": "string",
                        "enum": ["group", "friend", "temp"],
                        "description": "Optional conversation scene.",
                    ],
                    "peer_id": [
                        "type": "string",
                        "description": "Optional group ID or peer user ID.",
                    ],
                    "limit": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 200,
                        "description": "Maximum number of recent messages to return (default 20, max 200).",
                    ],
                ],
                "additionalProperties": false,
            ],
            title: "Get Messages",
            annotations: [.readOnly, .closedWorld]
        )
        await addTracedTool(getMessages, kind: .getMessages, on: server) { arguments in
            let scene = try parseOptionalScene(arguments["scene"]?.stringValue)
            let peerID = arguments["peer_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let limit = min(max(arguments["limit"]?.intValue ?? 20, 1), 200)
            let result = try await workspace.mcpGetMessages(
                scene: scene,
                peerID: peerID?.isEmpty == true ? nil : peerID,
                limit: limit
            )
            struct MessagesPayload: Encodable {
                let chat: ReiMCPStatusSnapshot.ChatDescriptor
                let messages: [ReiMCPMessageItem]
            }
            return try encodeResult(
                MessagesPayload(
                    chat: ReiMCPStatusSnapshot.ChatDescriptor(chat: result.chat),
                    messages: result.messages
                )
            )
        }
    }

    // MARK: - Raw Events

    private static func registerRawEvents(on server: Server, workspace: any ReiMCPWorkspace) async {
        let getRawEvents = Tool(
            name: "get_raw_events",
            description: "Inspect recent raw protocol traffic captured in Rei's in-memory inspector (newest first).",
            inputSchema: [
                "type": "object",
                "properties": [
                    "direction": [
                        "type": "string",
                        "enum": ["all", "inbound_call", "outbound_event", "reply"],
                        "description": "Optional traffic direction filter (defaults to all).",
                    ],
                    "limit": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 500,
                        "description": "Maximum number of entries to return (default 50, max 500).",
                    ],
                    "contains": [
                        "type": "string",
                        "description": "Optional case-insensitive substring filter against summary and JSON payload.",
                    ],
                ],
                "additionalProperties": false,
            ],
            title: "Get Raw Events",
            annotations: [.readOnly, .closedWorld]
        )
        await addTracedTool(getRawEvents, kind: .getRawEvents, on: server) { arguments in
            let direction = arguments["direction"]?.stringValue
            if let direction, !["all", "inbound_call", "outbound_event", "reply"].contains(direction) {
                throw ReiMCPWorkspaceError.invalidParameter(
                    "direction must be one of: all, inbound_call, outbound_event, reply"
                )
            }
            let limit = min(max(arguments["limit"]?.intValue ?? 50, 1), 500)
            let contains = arguments["contains"]?.stringValue
            let events = await workspace.mcpGetRawEvents(
                direction: direction == "all" ? nil : direction,
                limit: limit,
                contains: contains
            )
            return try encodeResult(["events": events])
        }
    }

    // MARK: - Helpers

    private static func addTracedTool(
        _ tool: Tool,
        kind: SentryReporting.TraceMCPTool,
        on server: Server,
        handler: @escaping @Sendable ([String: Value]) async throws -> CallTool.Result
    ) async {
        await server.addTool(tool) { arguments, _ in
            try await SentryReporting.measure(.mcpToolCall, tags: .init(mcpTool: kind)) {
                try await handler(arguments)
            }
        }
    }

    private static func parseOptionalScene(_ raw: String?) throws -> ChatScene? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let scene = ChatScene(rawValue: raw) else {
            throw ReiMCPWorkspaceError.invalidParameter("scene must be one of: group, friend, temp")
        }
        return scene
    }

    private static func encodeResult<T: Encodable>(_ value: T) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw MCPError.internalError("Failed to encode JSON response")
        }
        return .text(text)
    }
}
