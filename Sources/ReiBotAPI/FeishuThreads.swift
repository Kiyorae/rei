import Foundation
import ReiCore
import ReiProtocol

extension BotAPI {
    nonisolated static func feishuThreadID(rootID: String) -> String { "omt_" + rootID }

    nonisolated static func feishuThreadRootID(_ threadID: String) -> String? {
        guard threadID.hasPrefix("omt_") else { return nil }
        let rootID = String(threadID.dropFirst(4))
        return rootID.isEmpty ? nil : rootID
    }

    /// A message's topic ID: replies use their indexed root. A root message has no
    /// index entry, so it becomes a topic when at least one reply points at it.
    func feishuThreadID(for message: Message) async throws -> String? {
        if let rootID = message.threadRootID { return Self.feishuThreadID(rootID: rootID) }
        guard try await platform.store.threadRootExists(rootID: message.id, in: message.chat) else { return nil }
        return Self.feishuThreadID(rootID: message.id)
    }

    /// Sends a topic reply. Feishu parents every topic reply at the topic root, and
    /// the root index is written by the same message append as the reply itself.
    func feishuThreadReply(_ draft: FeishuDraft, replyingTo target: Message) async throws -> Message {
        guard target.scene == .group else { throw APIError.invalid }
        let rootID = target.threadRootID ?? target.id
        return try await send(
            [.reply(messageID: rootID)] + draft.segments, in: target.chat, formatting: draft.formatting(),
            threadRootID: rootID)
    }
}
