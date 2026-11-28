import Foundation
import SwiftData

/// The schema exercised by the app before group moderation and thread roots.
///
/// This version keeps the message fields (`editedAt`, `formatting`), reactions and
/// the time+sequence index exactly as persisted by that build, so stores written
/// by it keep migrating non-destructively. New storage features land in
/// ``ReiSchemaV5`` instead of mutating this version in place.
enum ReiSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] {
        ReiSchemaV3.models.filter { $0 != ReiSchemaV2.MessageRecord.self } + [
            MessageRecord.self
        ]
    }

    @Model final class MessageRecord {
        #Index<MessageRecord>(
            [\.scene, \.peerID, \.selfID, \.seq], [\.scene, \.peerID, \.selfID, \.time, \.seq], [\.selfID, \.time],
            [\.time])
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

        init(
            id: String, seq: Int64, scene: String, peerID: String, senderID: String, selfID: String, content: Data,
            time: Date, direction: String, recalledAt: Date?, recalledBy: String?, reactions: Data?, editedAt: Date?,
            formatting: Data?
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
        }
    }
}
