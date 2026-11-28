import Foundation
import ReiCore
import Synchronization

final class QQNoticeStore: Sendable {
    private struct Grant {
        let chat: Chat
        let expires: Date
        var used = false
    }

    private let grants = Mutex<[String: Grant]>([:])

    func remember(id: String, chat: Chat, time: Date) {
        let now = Date.now
        let expires = min(time, now).addingTimeInterval(300)
        guard !id.isEmpty, id.utf8.count <= 256, expires > now else { return }
        grants.withLock { entries in
            guard entries[id] == nil else { return }
            if entries.count >= 4096 {
                entries = entries.filter { $0.value.expires > now }
                if entries.count >= 4096, let oldest = entries.min(by: { $0.value.expires < $1.value.expires }) {
                    entries.removeValue(forKey: oldest.key)
                }
            }
            entries[id] = Grant(chat: chat, expires: expires)
        }
    }

    func reserve(_ id: String, in chat: Chat) throws {
        try grants.withLock { entries in
            guard let grant = entries[id], grant.expires > .now, grant.chat == chat else { throw APIError.missing }
            guard !grant.used else { throw APIError.invalid }
            entries[id]?.used = true
        }
    }

    func release(_ id: String) {
        grants.withLock { $0[id]?.used = false }
    }
}

extension BotAPI {
    func qqRememberNotice(_ event: DomainEvent, name: String) {
        guard kind == .qqOfficial, event.selfID == selfID else { return }
        let chat: Chat
        switch (name, event.payload) {
        case ("FRIEND_ADD", .friendAdded(let peer)):
            chat = Chat(scene: .friend, peerID: peer, selfID: selfID)
        case ("GROUP_ADD_ROBOT", .groupMemberAdded(let member)) where member.userID == selfID,
            ("GROUP_MEMBER_ADD", .groupMemberAdded(let member)) where member.userID != selfID:
            chat = Chat(scene: .group, peerID: member.groupID, selfID: selfID)
        default: return
        }
        qqNotices.remember(id: event.id, chat: chat, time: event.time)
    }
}
