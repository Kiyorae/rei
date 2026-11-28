import Foundation
import SwiftData
import Testing

@testable import ReiCore

@Suite("Reaction Persistence")
struct ReactionMigrationTests {
    @Test("V1 stores migrate without losing messages, personas, or membership; reactions survive reopening")
    @MainActor
    func migrateAndReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("rei.store")
        try seedV1(at: url)

        let reaction = Reaction(kind: .emoji, value: "128077")
        let formatting = Message.Formatting(identifier: "example.layout", data: Data("layout".utf8))
        do {
            let store = try ReiStore(path: url.path)
            let original = try #require(try await store.message(id: "old-message"))
            #expect(original.content == [.text("Saved before reactions")])
            #expect(original.reactions.isEmpty)
            #expect(original.editedAt == nil)
            #expect(try await store.user(id: "alice")?.name == "Alice")
            #expect(try await store.member(groupID: "group", userID: "alice")?.role == .owner)
            let changed = try await store.setReaction(
                messageID: original.id, userID: "alice", reaction: reaction, added: true)
            #expect(changed?.reactions.first?.reaction == reaction)
            let edited = try await store.editMessage(
                id: original.id, by: "alice", content: [.text("Edited after migration")], formatting: formatting)
            #expect(edited?.editedAt != nil)
        }
        let reopened = try ReiStore(path: url.path)
        let loaded = try #require(try await reopened.message(id: "old-message"))
        #expect(loaded.editedAt != nil)
        #expect(loaded.formatting == formatting)
        #expect(loaded.content == [.text("Edited after migration")])
        #expect(loaded.reactions == [MessageReaction(reaction: reaction, userIDs: ["alice"])])
        let next = try await reopened.append(
            Message(
                scene: .group, peerID: "group", senderID: "alice", selfID: "bot", content: [.text("new")],
                direction: .outgoing
            ))
        #expect(next.seq == 8)
    }

    @Test("V4 user records, formatting, and reactions survive V5 migration; thread and moderation state work")
    @MainActor
    func migrateV4PreservesRecordsAndEnablesV5State() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("rei.store")
        let expected = try seedV4(at: url)
        let chat = Chat(scene: .group, peerID: "group", selfID: "bot")

        var rootID = ""
        var mute: GroupMutePolicy?
        do {
            let store = try ReiStore(path: url.path)

            let user = try #require(try await store.user(id: "alice"))
            #expect(user.name == "Alice V4")

            let preserved = try #require(try await store.message(id: "v4-message"))
            #expect(preserved.seq == 7)
            #expect(preserved.content == [.text("Saved in V4")])
            #expect(preserved.formatting == expected.formatting)
            #expect(preserved.editedAt == expected.editedAt)
            #expect(preserved.threadRootID == nil)
            #expect(preserved.reactions == expected.reactions)

            let root = try await store.append(
                Message(
                    scene: .group, peerID: "group", senderID: "alice", selfID: "bot",
                    content: [.text("Thread root")], time: Date(timeIntervalSince1970: 1_700_001_000),
                    direction: .outgoing))
            rootID = root.id
            #expect(root.seq == 8)
            let reply = try await store.append(
                Message(
                    scene: .group, peerID: "group", senderID: "alice", selfID: "bot",
                    content: [.text("Thread reply")], time: Date(timeIntervalSince1970: 1_700_001_100),
                    direction: .outgoing, threadRootID: root.id))
            #expect(reply.threadRootID == root.id)
            let thread = try await store.threadHistory(in: chat, rootID: root.id, descending: false, limit: 10)
            #expect(thread.map(\.id) == [root.id, reply.id])
            #expect(try await store.threadRootExists(rootID: root.id, in: chat))
            let ordered = try await store.timeOrderedChatHistory(
                in: chat,
                within: Date(timeIntervalSince1970: 1_700_000_000)..<Date(timeIntervalSince1970: 1_700_002_000),
                descending: false, limit: 10)
            #expect(ordered.map(\.id) == ["v4-message", root.id])

            let now = Date.now
            let end = now.addingTimeInterval(3_600)
            _ = try await store.applyGroupModeration(
                groupID: "group", operatorID: "alice", action: .wholeMute(.timed(start: now, end: end)))
            mute = try await store.groupMutePolicy(groupID: "group", at: now.addingTimeInterval(60))
            #expect(mute == .timed(start: now, end: end))
            _ = try await store.applyGroupModeration(
                groupID: "group", operatorID: "alice", action: .blacklist(["bob"], add: true))
            let blacklist = try await store.groupBlacklist(
                groupID: "group", operatorID: "alice", after: nil, limit: 10)
            #expect(blacklist.map(\.user.id) == ["bob"])
        }

        let reopened = try ReiStore(path: url.path)
        #expect(try await reopened.user(id: "alice")?.name == "Alice V4")
        let reread = try #require(try await reopened.message(id: "v4-message"))
        #expect(reread.formatting == expected.formatting)
        #expect(reread.editedAt == expected.editedAt)
        #expect(reread.reactions == expected.reactions)
        #expect(try await reopened.threadRootExists(rootID: rootID, in: chat))
        #expect(try await reopened.groupMutePolicy(groupID: "group", at: .now) != .off)
        #expect(mute != nil)
        let blacklist = try await reopened.groupBlacklist(
            groupID: "group", operatorID: "alice", after: nil, limit: 10)
        #expect(blacklist.map(\.user.id) == ["bob"])
    }

    @Test("V4 keeps the time+seq index without thread state; V5 adds the indexed thread root and moderation")
    func schemaVersionsSeparateThreadAndModeration() throws {
        let v4 = Schema(versionedSchema: ReiSchemaV4.self)
        let v4Message = try #require(v4.entity(for: ReiSchemaV4.MessageRecord.self))
        #expect(v4Message.attributesByName["threadRoot"] == nil)
        #expect(
            v4Message.indices.contains { Array($0.suffix(5)) == ["scene", "peerID", "selfID", "time", "seq"] })
        #expect(!v4Message.indices.contains { $0.contains("threadRoot") })
        #expect(v4.entitiesByName["GroupModerationRecord"] == nil)

        let v5 = Schema(versionedSchema: ReiSchemaV5.self)
        let v5Message = try #require(v5.entity(for: ReiSchemaV5.MessageRecord.self))
        #expect(v5Message.attributesByName["threadRoot"] != nil)
        #expect(
            v5Message.indices.contains {
                Array($0.suffix(6)) == ["threadRoot", "scene", "peerID", "selfID", "time", "seq"]
            })
        #expect(v5.entitiesByName["GroupModerationRecord"] != nil)
    }

    @MainActor
    private func seedV1(at url: URL) throws {
        let schema = Schema(versionedSchema: ReiSchemaV1.self)
        let config = ModelConfiguration("Rei", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.insert(
            ReiSchemaV1.UserRecord(
                id: "alice", name: "Alice", nickname: "", avatar: nil, sex: "unknown", age: nil, sign: "",
                createdAt: .now
            ))
        context.insert(
            ReiSchemaV1.GroupMemberRecord(
                id: StorageIdentity.groupMember(groupID: "group", userID: "alice"), groupID: "group", userID: "alice",
                card: "", role: "owner", title: "",
                joinedAt: .now, lastSentAt: nil, mutedUntil: nil
            ))
        context.insert(
            ReiSchemaV1.MessageRecord(
                id: "old-message", seq: 7, scene: "group", peerID: "group", senderID: "alice", selfID: "bot",
                content: try JSONEncoder().encode([MessageSegment.text("Saved before reactions")]),
                time: .now, direction: "outgoing", recalledAt: nil, recalledBy: nil
            ))
        try context.save()
    }

    @MainActor
    private func seedV4(at url: URL) throws -> (
        formatting: Message.Formatting, editedAt: Date, reactions: [MessageReaction]
    ) {
        let schema = Schema(versionedSchema: ReiSchemaV4.self)
        let config = ModelConfiguration("Rei", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let createdAt = Date(timeIntervalSince1970: 1_699_000_000)
        context.insert(
            ReiSchemaV1.UserRecord(
                id: "alice", name: "Alice V4", nickname: "", avatar: nil, sex: "unknown", age: nil, sign: "",
                createdAt: createdAt))
        context.insert(
            ReiSchemaV1.UserRecord(
                id: "bob", name: "Bob V4", nickname: "", avatar: nil, sex: "unknown", age: nil, sign: "",
                createdAt: createdAt))
        context.insert(
            ReiSchemaV1.GroupRecord(
                id: "group", name: "Group", avatar: nil, intro: "", level: 1, maxMemberCount: 200,
                wholeMuted: false, createdAt: createdAt))
        context.insert(
            ReiSchemaV1.GroupMemberRecord(
                id: StorageIdentity.groupMember(groupID: "group", userID: "alice"), groupID: "group",
                userID: "alice", card: "", role: "owner", title: "", joinedAt: createdAt, lastSentAt: nil,
                mutedUntil: nil))
        context.insert(
            ReiSchemaV1.GroupMemberRecord(
                id: StorageIdentity.groupMember(groupID: "group", userID: "bob"), groupID: "group",
                userID: "bob", card: "", role: "member", title: "", joinedAt: createdAt, lastSentAt: nil,
                mutedUntil: nil))

        let formatting = Message.Formatting(identifier: "v4.layout", data: Data("v4-format".utf8))
        let editedAt = Date(timeIntervalSince1970: 1_700_000_500)
        let reactions = [MessageReaction(reaction: Reaction(kind: .emoji, value: "128077"), userIDs: ["alice"])]
        context.insert(
            ReiSchemaV4.MessageRecord(
                id: "v4-message", seq: 7, scene: "group", peerID: "group", senderID: "alice", selfID: "bot",
                content: try PersistenceCodec.encode([MessageSegment.text("Saved in V4")]),
                time: Date(timeIntervalSince1970: 1_700_000_000), direction: "outgoing", recalledAt: nil,
                recalledBy: nil, reactions: try PersistenceCodec.encode(reactions), editedAt: editedAt,
                formatting: try PersistenceCodec.encode(formatting)))
        try context.save()
        return (formatting, editedAt, reactions)
    }
}
