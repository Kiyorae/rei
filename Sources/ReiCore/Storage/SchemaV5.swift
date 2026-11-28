import Foundation
import SwiftData

/// Adds QQ group moderation state and an indexed thread root to messages.
///
/// V4 stores written before these features existed migrate into this version with
/// a lightweight stage: the new entity gets its own table, and `threadRoot` is an
/// optional attribute, so existing rows keep every V4 value.
enum ReiSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] {
        ReiSchemaV4.models.filter { $0 != ReiSchemaV4.MessageRecord.self } + [
            MessageRecord.self, GroupModerationRecord.self,
        ]
    }

    @Model final class MessageRecord {
        #Index<MessageRecord>(
            [\.scene, \.peerID, \.selfID, \.seq], [\.scene, \.peerID, \.selfID, \.time, \.seq], [\.selfID, \.time],
            [\.time], [\.threadRoot, \.scene, \.peerID, \.selfID, \.time, \.seq])
        @Attribute(.unique) var id: String
        var seq: Int64
        var scene: String
        var peerID: String
        var senderID: String
        var selfID: String
        var content: Data
        var time: Date
        var direction: String
        var recalledAt: Date?
        var recalledBy: String?
        var reactions: Data?
        var editedAt: Date?
        var formatting: Data?
        var threadRoot: String?

        init(
            id: String, seq: Int64, scene: String, peerID: String, senderID: String, selfID: String, content: Data,
            time: Date, direction: String, recalledAt: Date?, recalledBy: String?, reactions: Data?, editedAt: Date?,
            formatting: Data?, threadRoot: String?
        ) {
            self.id = id
            self.seq = seq
            self.scene = scene
            self.peerID = peerID
            self.senderID = senderID
            self.selfID = selfID
            self.content = content
            self.time = time
            self.direction = direction
            self.recalledAt = recalledAt
            self.recalledBy = recalledBy
            self.reactions = reactions
            self.editedAt = editedAt
            self.formatting = formatting
            self.threadRoot = threadRoot
        }
    }
}
