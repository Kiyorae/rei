import Foundation
import ReiCore
import ReiProtocol

/// Snapshot of Rei's current workspace and protocol session state returned by MCP tools.
public struct ReiMCPStatusSnapshot: Codable, Sendable, Equatable {
    public struct ChatDescriptor: Codable, Sendable, Equatable {
        public let scene: String
        public let peerID: String
        public let selfID: String

        public init(chat: Chat) {
            scene = chat.scene.rawValue
            peerID = chat.peerID
            selfID = chat.selfID
        }
    }

    public let selectedProtocol: String
    public let activeProtocol: String?
    public let transportMode: String
    public let activeTransportMode: String?
    public let sessionState: String
    public let isConnectedOrReady: Bool
    public let configuredHost: String
    public let configuredPort: UInt16
    public let configuredPath: String
    public let activeUserID: String?
    public let botUserID: String?
    public let activeBotUserID: String?
    public let selectedChat: ChatDescriptor?
    public let lastError: String?
    public let personaCount: Int
    public let groupCount: Int
    public let conversationCount: Int
    public let rawEventCount: Int

    public init(
        selectedProtocol: String,
        activeProtocol: String?,
        transportMode: String,
        activeTransportMode: String?,
        sessionState: String,
        isConnectedOrReady: Bool,
        configuredHost: String,
        configuredPort: UInt16,
        configuredPath: String,
        activeUserID: String?,
        botUserID: String?,
        activeBotUserID: String?,
        selectedChat: ChatDescriptor?,
        lastError: String?,
        personaCount: Int,
        groupCount: Int,
        conversationCount: Int,
        rawEventCount: Int
    ) {
        self.selectedProtocol = selectedProtocol
        self.activeProtocol = activeProtocol
        self.transportMode = transportMode
        self.activeTransportMode = activeTransportMode
        self.sessionState = sessionState
        self.isConnectedOrReady = isConnectedOrReady
        self.configuredHost = configuredHost
        self.configuredPort = configuredPort
        self.configuredPath = configuredPath
        self.activeUserID = activeUserID
        self.botUserID = botUserID
        self.activeBotUserID = activeBotUserID
        self.selectedChat = selectedChat
        self.lastError = lastError
        self.personaCount = personaCount
        self.groupCount = groupCount
        self.conversationCount = conversationCount
        self.rawEventCount = rawEventCount
    }
}

public struct ReiMCPPersonaSummary: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let nickname: String
    public let displayName: String
    public let sex: String
    public let isActiveSender: Bool
    public let isBotAccount: Bool
    public let isFriend: Bool

    public init(
        id: String,
        name: String,
        nickname: String,
        displayName: String,
        sex: String,
        isActiveSender: Bool,
        isBotAccount: Bool,
        isFriend: Bool
    ) {
        self.id = id
        self.name = name
        self.nickname = nickname
        self.displayName = displayName
        self.sex = sex
        self.isActiveSender = isActiveSender
        self.isBotAccount = isBotAccount
        self.isFriend = isFriend
    }
}

public struct ReiMCPConversationSummary: Codable, Sendable, Equatable {
    public let scene: String
    public let peerID: String
    public let selfID: String
    public let title: String
    public let lastMessagePreview: String?
    public let lastMessageTime: String?
    public let isSelected: Bool

    public init(
        scene: String,
        peerID: String,
        selfID: String,
        title: String,
        lastMessagePreview: String?,
        lastMessageTime: String?,
        isSelected: Bool
    ) {
        self.scene = scene
        self.peerID = peerID
        self.selfID = selfID
        self.title = title
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageTime = lastMessageTime
        self.isSelected = isSelected
    }
}

public struct ReiMCPMessageItem: Codable, Sendable, Equatable {
    public let id: String
    public let seq: Int64
    public let scene: String
    public let peerID: String
    public let selfID: String
    public let senderID: String
    public let senderName: String
    public let timestamp: String
    public let isRecalled: Bool
    public let text: String
    public let segments: [MessageSegment]

    public init(
        id: String,
        seq: Int64,
        scene: String,
        peerID: String,
        selfID: String,
        senderID: String,
        senderName: String,
        timestamp: String,
        isRecalled: Bool,
        text: String,
        segments: [MessageSegment]
    ) {
        self.id = id
        self.seq = seq
        self.scene = scene
        self.peerID = peerID
        self.selfID = selfID
        self.senderID = senderID
        self.senderName = senderName
        self.timestamp = timestamp
        self.isRecalled = isRecalled
        self.text = text
        self.segments = segments
    }
}

public struct ReiMCPRawEventItem: Codable, Sendable, Equatable {
    public let id: String
    public let direction: String
    public let timestamp: String
    public let summary: String
    public let payload: JSONValue

    public init(
        id: String,
        direction: String,
        timestamp: String,
        summary: String,
        payload: JSONValue
    ) {
        self.id = id
        self.direction = direction
        self.timestamp = timestamp
        self.summary = summary
        self.payload = payload
    }
}

/// Errors returned by workspace operations invoked through MCP tools.
public enum ReiMCPWorkspaceError: Error, LocalizedError, Sendable {
    case invalidParameter(String)
    case notFound(String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidParameter(let message),
            .notFound(let message),
            .operationFailed(let message):
            return message
        }
    }
}

/// Main-actor bridge implemented by ``AppEnvironment`` so `ReiMCP` can inspect
/// and drive the live GUI workspace without depending on AppKit.
@MainActor
public protocol ReiMCPWorkspace: AnyObject, Sendable {
    func mcpStatusSnapshot() -> ReiMCPStatusSnapshot
    func mcpConnect() async -> ReiMCPStatusSnapshot
    func mcpDisconnect() async -> ReiMCPStatusSnapshot
    func mcpListPersonas() -> [ReiMCPPersonaSummary]
    func mcpCreatePersona(name: String, nickname: String, sex: User.Sex) async throws -> ReiMCPPersonaSummary
    func mcpSetActivePersona(userID: User.ID) async throws -> ReiMCPPersonaSummary
    func mcpListConversations() -> [ReiMCPConversationSummary]
    func mcpCreateGroup(name: String, ownerID: User.ID?) async throws -> ReiMCPConversationSummary
    func mcpSendMessage(
        scene: ChatScene?,
        peerID: String?,
        senderID: User.ID?,
        text: String,
        replyToMessageID: Message.ID?,
        mentions: [String]?
    ) async throws -> ReiMCPMessageItem
    func mcpGetMessages(
        scene: ChatScene?,
        peerID: String?,
        limit: Int
    ) async throws -> (chat: Chat, messages: [ReiMCPMessageItem])
    func mcpGetRawEvents(
        direction: String?,
        limit: Int,
        contains: String?
    ) -> [ReiMCPRawEventItem]
}
