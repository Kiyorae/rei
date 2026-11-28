import Foundation
import SwiftData

extension ReiStore {
    /// Messages in a topic, including its root and every reply indexed to it.
    public func threadHistory(
        in chat: Chat,
        rootID: String,
        resumingAfter cursor: (time: Date, sequence: Int64)? = nil,
        descending: Bool,
        limit: Int
    ) async throws -> [Message] {
        try await executor.threadHistory(
            in: chat, rootID: rootID, resumingAfter: cursor, descending: descending, limit: limit)
    }

    public func threadRootExists(rootID: String, in chat: Chat) async throws -> Bool {
        try await executor.threadRootExists(rootID: rootID, in: chat)
    }

    /// Chat history with thread replies removed at the query boundary.
    public func timeOrderedChatHistory(
        in chat: Chat,
        within interval: Range<Date>,
        resumingAfter cursor: (time: Date, sequence: Int64)? = nil,
        descending: Bool,
        limit: Int
    ) async throws -> [Message] {
        try await executor.timeOrderedChatHistory(
            in: chat, within: interval, resumingAfter: cursor, descending: descending, limit: limit)
    }
}

extension StoreExecutor {
    func threadHistory(
        in chat: Chat,
        rootID: String,
        resumingAfter cursor: (time: Date, sequence: Int64)?,
        descending: Bool,
        limit: Int
    ) throws -> [Message] {
        guard limit > 0 else { return [] }
        let scene = chat.scene.rawValue
        let peer = chat.peerID
        let bot = chat.selfID
        let root = rootID
        let visible = #Predicate<MessageRecord> {
            $0.scene == scene && $0.peerID == peer && $0.selfID == bot && $0.recalledAt == nil
                && ($0.id == root || $0.threadRoot == root)
        }
        var predicate = visible
        if let cursor {
            let time = cursor.time
            let sequence = cursor.sequence
            if descending {
                predicate = #Predicate {
                    visible.evaluate($0) && ($0.time < time || ($0.time == time && $0.seq < sequence))
                }
            } else {
                predicate = #Predicate {
                    visible.evaluate($0) && ($0.time > time || ($0.time == time && $0.seq > sequence))
                }
            }
        }
        let order: SortOrder = descending ? .reverse : .forward
        var descriptor = FetchDescriptor<MessageRecord>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\MessageRecord.time, order: order), SortDescriptor(\MessageRecord.seq, order: order),
            ])
        descriptor.fetchLimit = min(limit, 101)
        return try modelContext.fetch(descriptor).map { try $0.domainValue() }
    }

    func threadRootExists(rootID: String, in chat: Chat) throws -> Bool {
        let scene = chat.scene.rawValue
        let peer = chat.peerID
        let bot = chat.selfID
        let root = rootID
        var descriptor = FetchDescriptor<MessageRecord>(
            predicate: #Predicate {
                $0.scene == scene && $0.peerID == peer && $0.selfID == bot && $0.threadRoot == root
                    && $0.recalledAt == nil
            })
        descriptor.fetchLimit = 1
        return try !modelContext.fetch(descriptor).isEmpty
    }

    func timeOrderedChatHistory(
        in chat: Chat,
        within interval: Range<Date>,
        resumingAfter cursor: (time: Date, sequence: Int64)?,
        descending: Bool,
        limit: Int
    ) throws -> [Message] {
        guard limit > 0, !interval.isEmpty else { return [] }
        let scene = chat.scene.rawValue
        let peer = chat.peerID
        let bot = chat.selfID
        let start = interval.lowerBound
        let end = interval.upperBound
        let visible = #Predicate<MessageRecord> {
            $0.scene == scene && $0.peerID == peer && $0.selfID == bot && $0.recalledAt == nil
                && $0.threadRoot == nil && $0.time >= start && $0.time < end
        }
        var predicate = visible
        if let cursor {
            let time = cursor.time
            let sequence = cursor.sequence
            if descending {
                predicate = #Predicate {
                    visible.evaluate($0) && ($0.time < time || ($0.time == time && $0.seq < sequence))
                }
            } else {
                predicate = #Predicate {
                    visible.evaluate($0) && ($0.time > time || ($0.time == time && $0.seq > sequence))
                }
            }
        }
        let order: SortOrder = descending ? .reverse : .forward
        var descriptor = FetchDescriptor<MessageRecord>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\MessageRecord.time, order: order), SortDescriptor(\MessageRecord.seq, order: order),
            ])
        descriptor.fetchLimit = min(limit, 101)
        return try modelContext.fetch(descriptor).map { try $0.domainValue() }
    }
}
