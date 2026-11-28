import Foundation
import ReiCore

extension PlatformService {
    func groupPolicyResult<Value: Sendable>(_ operation: () async throws -> Value) async throws -> Value {
        do { return try await operation() } catch let failure as GroupModerationFailure {
            switch failure {
            case .groupMissing(let id): throw PlatformError.groupNotFound(id)
            case .userMissing(let id): throw PlatformError.userNotFound(id)
            case .alreadyMember(let id): throw PlatformError.alreadyExists("User \(id) is already a group member")
            case .operatorMissing(let group, let user): throw PlatformError.notAMember(groupID: group, userID: user)
            case .denied(let reason): throw PlatformError.notPermitted(reason)
            case .invalid(let reason): throw PlatformError.invalidParameter(reason)
            case .missingRequest(let id): throw PlatformError.requestNotFound(id)
            }
        }
    }

    public func groupBlacklist(groupID: String, operatorID: String, after: String?, limit: Int) async throws
        -> [GroupBlacklistEntry]
    {
        try await groupPolicyResult {
            try await store.groupBlacklist(groupID: groupID, operatorID: operatorID, after: after, limit: limit)
        }
    }

    public func moderateGroup(groupID: String, operatorID: String, action: GroupModerationAction) async throws {
        let previousMembers = try await groupPolicyResult {
            try await store.applyGroupModeration(groupID: groupID, operatorID: operatorID, action: action)
        }
        let targets = bots.intersection(previousMembers)
        let recipients = targets.isEmpty ? bots : targets
        func announce(_ change: DomainEvent.Payload) {
            for id in recipients { publish(DomainEvent(selfID: id, payload: change), origin: operatorID) }
        }
        func announceMute(_ id: String?, muted: Bool, end: Date? = nil) {
            announce(
                .groupMuted(
                    .init(
                        groupID: groupID, userID: id, operatorID: operatorID, muted: muted,
                        duration: end.map { max(0, $0.timeIntervalSinceNow) } ?? 0)))
        }
        switch action {
        case .wholeMute(.off): announceMute(nil, muted: false)
        case .wholeMute(.indefinite): announceMute(nil, muted: true)
        case .wholeMute(.timed(_, let end)): announceMute(nil, muted: true, end: end)
        case .muteMembers(let changes):
            for change in changes { announceMute(change.userID, muted: change.until != nil, end: change.until) }
        case .removeMembers(let ids, _):
            for id in ids {
                announce(
                    .groupMemberRemoved(
                        .init(groupID: groupID, userID: id, operatorID: operatorID, reason: .administrative)))
            }
        case .blacklist: break
        }
    }

    func admitMember(
        groupID: String, userID: String, operatorID: String?, reason: DomainEvent.GroupMemberChange.Reason,
        approving requestID: String? = nil
    ) async throws -> GroupMember {
        let member = try await groupPolicyResult {
            try await store.admitGroupMember(
                groupID: groupID, userID: userID, operatorID: operatorID, approving: requestID)
        }
        try await publishToGroupBots(
            groupID: groupID,
            payload: .groupMemberAdded(
                .init(groupID: groupID, userID: userID, operatorID: operatorID ?? userID, reason: reason)),
            origin: operatorID)
        return member
    }
}
