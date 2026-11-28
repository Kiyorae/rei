import Foundation
import SwiftData

extension ReiSchemaV5 {
    @Model final class GroupModerationRecord {
        #Index<GroupModerationRecord>([\.groupID, \.userID], [\.userID])
        @Attribute(.unique) var id: String
        var groupID: String
        var userID: String?
        var startedAt: Date
        var endsAt: Date?

        init(groupID: String, userID: String?, startedAt: Date, endsAt: Date? = nil) {
            id = userID.map { StorageIdentity.groupMember(groupID: groupID, userID: $0) } ?? "mute|" + groupID
            self.groupID = groupID
            self.userID = userID
            self.startedAt = startedAt
            self.endsAt = endsAt
        }
    }
}

public enum GroupMutePolicy: Equatable, Sendable {
    case off
    case indefinite
    case timed(start: Date, end: Date)
}

public struct MemberMuteUpdate: Sendable {
    public let userID: String
    public let until: Date?

    public init(userID: String, until: Date?) {
        self.userID = userID
        self.until = until
    }
}

public enum GroupModerationAction: Sendable {
    case wholeMute(GroupMutePolicy)
    case muteMembers([MemberMuteUpdate])
    case removeMembers([String], blacklist: Bool)
    case blacklist([String], add: Bool)
}

public struct GroupBlacklistEntry: Sendable {
    public let user: User
    public let bannedAt: Date
}

public enum GroupModerationFailure: Error, Sendable {
    case groupMissing(String)
    case userMissing(String)
    case alreadyMember(String)
    case operatorMissing(group: String, user: String)
    case denied(String)
    case invalid(String)
    case missingRequest(String)
}

extension ReiStore {
    public func groupMutePolicy(groupID: String, at time: Date = .now) async throws -> GroupMutePolicy {
        try await executor.groupMutePolicy(groupID: groupID, at: time)
    }

    public func isGroupEffectivelyMuted(groupID: String, at time: Date = .now) async throws -> Bool {
        try await groupMutePolicy(groupID: groupID, at: time) != .off
    }

    public func groupBlacklist(groupID: String, operatorID: String, after: String?, limit: Int) async throws
        -> [GroupBlacklistEntry]
    {
        try await executor.groupBlacklist(groupID: groupID, operatorID: operatorID, after: after, limit: limit)
    }

    public func applyGroupModeration(groupID: String, operatorID: String, action: GroupModerationAction) async throws
        -> [String]
    {
        try await executor.applyGroupModeration(groupID: groupID, operatorID: operatorID, action: action)
    }

    public func admitGroupMember(groupID: String, userID: String, operatorID: String?, approving requestID: String?)
        async throws -> GroupMember
    {
        try await executor.admitGroupMember(
            groupID: groupID, userID: userID, operatorID: operatorID, approving: requestID)
    }

    public func saveGroupAdmissionRequest(_ request: PendingRequest) async throws {
        try await executor.saveGroupAdmissionRequest(request)
    }
}

extension StoreExecutor {
    private typealias Policy = ReiSchemaV5.GroupModerationRecord

    private func policy(_ groupID: String, userID: String?) throws -> Policy? {
        let key = userID.map { StorageIdentity.groupMember(groupID: groupID, userID: $0) } ?? "mute|" + groupID
        var descriptor = FetchDescriptor<Policy>(predicate: #Predicate { $0.id == key })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    func deleteModerationPolicies(groupID: String) throws {
        for row in try modelContext.fetch(FetchDescriptor<Policy>(predicate: #Predicate { $0.groupID == groupID })) {
            modelContext.delete(row)
        }
    }

    func deleteModerationPolicies(userID: String) throws {
        for row in try modelContext.fetch(FetchDescriptor<Policy>(predicate: #Predicate { $0.userID == userID })) {
            modelContext.delete(row)
        }
    }

    private func moderator(in groupID: String, id: String) throws -> GroupMember.Role {
        guard let actor = try member(groupID: groupID, userID: id) else {
            throw GroupModerationFailure.operatorMissing(group: groupID, user: id)
        }
        guard actor.role > .member else {
            throw GroupModerationFailure.denied("Administrator privileges are required for moderation")
        }
        return actor.role
    }

    func groupMutePolicy(groupID: String, at time: Date) throws -> GroupMutePolicy {
        guard let group = try groupRecord(id: groupID) else { throw GroupModerationFailure.groupMissing(groupID) }
        if group.wholeMuted { return .indefinite }
        if let rule = try policy(groupID, userID: nil), let end = rule.endsAt, rule.startedAt <= time, end > time {
            return .timed(start: rule.startedAt, end: end)
        }
        return .off
    }

    func groupBlacklist(groupID: String, operatorID: String, after: String?, limit: Int) throws -> [GroupBlacklistEntry]
    {
        _ = try moderator(in: groupID, id: operatorID)
        guard limit > 0 else { throw GroupModerationFailure.invalid("Expected a positive page size") }
        let cursor = after ?? ""
        var descriptor = FetchDescriptor<Policy>(
            predicate: #Predicate { $0.groupID == groupID && $0.userID != nil && ($0.userID ?? "") > cursor },
            sortBy: [SortDescriptor(\Policy.userID)]
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).compactMap { row in
            guard let id = row.userID, let user = try user(id: id) else { return nil }
            return GroupBlacklistEntry(user: user, bannedAt: row.startedAt)
        }
    }

    func applyGroupModeration(groupID: String, operatorID: String, action: GroupModerationAction) throws -> [String] {
        guard let group = try groupRecord(id: groupID) else { throw GroupModerationFailure.groupMissing(groupID) }
        let rank = try moderator(in: groupID, id: operatorID)
        let ids: [String]
        let membersRequired: Bool
        switch action {
        case .wholeMute:
            ids = []
            membersRequired = false
        case .muteMembers(let changes):
            ids = changes.map(\.userID)
            membersRequired = true
        case .removeMembers(let targets, _):
            ids = targets
            membersRequired = true
        case .blacklist(let targets, _):
            ids = targets
            membersRequired = false
        }
        if case .wholeMute = action {
        } else {
            guard !ids.isEmpty, !ids.contains(""), Set(ids).count == ids.count else {
                throw GroupModerationFailure.invalid("Expected distinct member IDs")
            }
        }
        var targets: [String: GroupMemberRecord] = [:]
        for id in ids {
            guard id != operatorID else { throw GroupModerationFailure.denied("Cannot moderate yourself") }
            if let member = try memberRecord(groupID: groupID, userID: id) {
                guard try member.domainValue().role < rank else {
                    throw GroupModerationFailure.denied("Cannot moderate a member with an equal or higher role")
                }
                targets[id] = member
            } else {
                let exists = try userRecord(id: id) != nil
                if membersRequired || !exists { throw GroupModerationFailure.userMissing(id) }
            }
        }
        let now = Date.now
        let roster = try members(groupID: groupID)
        let recipients = roster.map(\.userID)
        try modelContext.transaction {
            switch action {
            case .wholeMute(let rule):
                let existing = try policy(groupID, userID: nil)
                group.wholeMuted = rule == .indefinite
                if case .timed(let start, let end) = rule {
                    guard start <= now, end > now else { throw GroupModerationFailure.invalid("Invalid mute interval") }
                    let row = existing ?? Policy(groupID: groupID, userID: nil, startedAt: start, endsAt: end)
                    row.startedAt = start
                    row.endsAt = end
                    if existing == nil { modelContext.insert(row) }
                } else if let existing {
                    modelContext.delete(existing)
                }
            case .muteMembers(let changes):
                guard changes.allSatisfy({ $0.until.map { $0 > now } ?? true }) else {
                    throw GroupModerationFailure.invalid("A member mute must expire in the future")
                }
                for change in changes { targets[change.userID]?.mutedUntil = change.until }
            case .removeMembers(_, let blacklist):
                for row in targets.values {
                    if blacklist { try setBlacklist(groupID, userID: row.userID, added: true, at: now) }
                    modelContext.delete(row)
                }
            case .blacklist(_, let add):
                for id in ids { try setBlacklist(groupID, userID: id, added: add, at: now) }
            }
            try modelContext.save()
        }
        switch action {
        case .wholeMute, .blacklist: publish(.groups)
        case .muteMembers, .removeMembers: publish([.groups, .members])
        }
        return recipients
    }

    private func setBlacklist(_ group: String, userID: String, added: Bool, at time: Date) throws {
        if let row = try policy(group, userID: userID) {
            if !added { modelContext.delete(row) }
        } else if added {
            modelContext.insert(Policy(groupID: group, userID: userID, startedAt: time))
        }
    }

    func requireAdmission(groupID: String, userID: String) throws {
        guard try policy(groupID, userID: userID) == nil else {
            throw GroupModerationFailure.denied("This user is on the group's blacklist")
        }
    }

    func saveGroupAdmissionRequest(_ request: PendingRequest) throws {
        guard let groupID = request.groupID, request.kind != .friend else {
            throw GroupModerationFailure.invalid("Expected a group admission request")
        }
        try requireAdmission(
            groupID: groupID, userID: request.kind == .groupJoin ? request.requesterID : request.selfID)
        try save(request)
    }

    func admitGroupMember(groupID: String, userID: String, operatorID: String?, approving requestID: String?) throws
        -> GroupMember
    {
        guard let group = try groupRecord(id: groupID) else { throw GroupModerationFailure.groupMissing(groupID) }
        guard try userRecord(id: userID) != nil else { throw GroupModerationFailure.userMissing(userID) }
        if let operatorID, try memberRecord(groupID: groupID, userID: operatorID) == nil {
            throw GroupModerationFailure.operatorMissing(group: groupID, user: operatorID)
        }
        try requireAdmission(groupID: groupID, userID: userID)
        guard try memberRecord(groupID: groupID, userID: userID) == nil else {
            throw GroupModerationFailure.alreadyMember(userID)
        }
        guard try memberCount(groupID: groupID) < group.maxMemberCount else {
            throw GroupModerationFailure.denied("The group has reached its member limit of \(group.maxMemberCount)")
        }
        let member = GroupMember(groupID: groupID, userID: userID)
        try modelContext.transaction {
            if let requestID {
                guard let row = try requestRecord(id: requestID) else {
                    throw GroupModerationFailure.missingRequest(requestID)
                }
                let request = try row.domainValue()
                guard request.resolution == nil else {
                    throw GroupModerationFailure.denied("This request has already been resolved")
                }
                let invite = request.kind == .groupInvite
                guard request.kind != .friend, request.groupID == groupID,
                    (invite ? request.selfID : request.requesterID) == userID,
                    (invite ? request.requesterID : request.selfID) == operatorID
                else {
                    throw GroupModerationFailure.invalid("The admission request does not match this group and user")
                }
                row.resolution = try PersistenceCodec.encode(PendingRequest.Resolution.accepted)
            }
            modelContext.insert(GroupMemberRecord.make(from: member))
            try modelContext.save()
        }
        publish(requestID == nil ? .members : [.requests, .members])
        return member
    }
}
