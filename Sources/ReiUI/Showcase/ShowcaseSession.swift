import Foundation
import Observation
import ReiCore
import ReiLogging
import ReiProtocol

/// An opt-in, in-memory platform. The normal library and preferences are never
/// opened by this launch mode; all mutations still use the real platform service.
@Observable
@MainActor
public final class ShowcaseSession {
    public let environment: AppEnvironment
    let connection: ShowcaseConnection
    public var isPlaying = true
    public var isFollowing = true
    public private(set) var isPrepared = false
    public private(set) var stepIndex = 0
    public private(set) var cycle = 0
    public private(set) var currentChat: Chat
    public private(set) var errorMessage: String?

    static let botID = "900001"
    static let userID = "900002"
    static let friendID = "900003"
    static let groupChat = Chat(scene: .group, peerID: "900100", selfID: botID)
    static let directChat = Chat(scene: .friend, peerID: userID, selfID: botID)
    static let stepCount = 30

    private var media: ShowcaseMedia?
    private var anchor: Message?
    private var imageMessage: Message?
    private var recalledMessage: Message?
    private var isAdvancing = false
    private var isPreparing = false

    public init(appLog: AppLog, cacheDirectory: URL) throws {
        let suite = "dev.rei.showcase.\(cacheDirectory.lastPathComponent)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        defaults.removePersistentDomain(forName: suite)
        environment = AppEnvironment(
            store: try ReiStore(), assetStore: try AssetStore(directory: cacheDirectory),
            appLog: appLog, defaults: defaults
        )
        connection = ShowcaseConnection(environment: environment)
        currentChat = Self.groupChat
    }

    public static func requested(in arguments: [String]) -> Bool { arguments.contains("--demo") }

    func prepare() async throws {
        guard !isPrepared, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        let media = try await ShowcaseMedia.load(into: environment)
        self.media = media
        let avatar = try ShowcaseMedia.resource("Akame", extension: "png").path
        for user in [
            User(id: Self.botID, name: "Akame", avatar: avatar, sign: "See what's new in Rei."),
            User(id: Self.userID, name: "Akashina"),
            User(id: Self.friendID, name: "Yuki"),
        ] { try await environment.store.save(user) }
        try await environment.store.save(Group(id: Self.groupChat.peerID, name: "Akame’s Studio", avatar: avatar))
        for id in [Self.botID, Self.userID, Self.friendID] {
            try await environment.store.save(
                GroupMember(
                    groupID: Self.groupChat.peerID, userID: id,
                    role: id == Self.userID ? .owner : id == Self.botID ? .admin : .member,
                    title: id == Self.botID ? "Guide" : ""
                ))
        }
        try await environment.store.save(Friendship(userID: Self.botID, friendID: Self.userID))
        await environment.setBotUser(Self.botID)
        environment.setActiveUser(Self.userID)
        environment.selectedProtocol = .milky
        environment.settings.transport = .milkyService
        try await environment.groupMembers(in: Self.groupChat.peerID, reportingFailure: false)
        try await environment.platform.setPeerPin(in: Self.groupChat, isPinned: true)
        try await environment.platform.setPeerPin(in: Self.directChat, isPinned: true)
        try await environment.platform.postAnnouncement(
            groupID: Self.groupChat.peerID, operatorID: Self.userID,
            content:
                "Welcome to the studio. A message arrives every four seconds. Pause to explore a reply, play a clip, or open Details for shared files and highlights.",
            image: media.image
        )
        try await environment.platform.shareFile(
            in: Self.groupChat, operatorID: Self.userID, asset: media.file, name: media.file.name)
        let fileURL = try await environment.attachmentURL(for: media.file)
        try await environment.platform.shareFile(
            in: Self.directChat, operatorID: Self.botID, asset: media.file, name: media.file.name,
            fileHash: FileFingerprint.triSHA1(at: fileURL)
        )
        // Both fixed conversations are visible immediately, before playback starts.
        try await environment.platform.sendMessage(
            scene: .friend, peerID: Self.userID, senderID: Self.botID, selfID: Self.botID,
            content: [.text("Hi, I'm Akame ☀️\nMeet me here after the group chat.")]
        )
        environment.selectChat(Self.groupChat)
        isPrepared = true
    }

    public func run() async {
        do {
            try await prepare()
            connection.connect()
            while !Task.isCancelled {
                if isPlaying { try await advance() }
                try await Task.sleep(for: .seconds(isPlaying ? 4 : 0.25))
            }
        } catch is CancellationError {
            // Closing the window stops the producer without touching normal data.
        } catch {
            environment.recordOperationFailure(.runShowcase, error)
            errorMessage = error.localizedDescription
            isPlaying = false
        }
        await connection.disconnect()
    }

    func advance() async throws {
        guard isPrepared, let media, !isAdvancing else { return }
        isAdvancing = true
        defer { isAdvancing = false }
        let chat = stepIndex < 18 ? Self.groupChat : Self.directChat
        if stepIndex == 0 || stepIndex == 18 {
            // Reset only the next demo conversation, while the other one remains
            // visible. Manual browsing pauses playback before reaching this point.
            if cycle > 0 { try await environment.store.deleteMessages(in: chat) }
            anchor = nil
            imageMessage = nil
            recalledMessage = nil
        }
        currentChat = chat
        if isFollowing { environment.selectChat(chat) }
        try await performStep(stepIndex, in: chat, media: media)
        stepIndex += 1
        if stepIndex == Self.stepCount {
            stepIndex = 0
            cycle += 1
        }
    }

    public func selectedChatChanged(_ chat: Chat?) {
        guard isFollowing, chat != currentChat, isPrepared else { return }
        isFollowing = false
        isPlaying = false
    }

    public func resumeFollowing() {
        isFollowing = true
        environment.selectChat(currentChat)
    }

    @discardableResult
    private func send(_ content: [MessageSegment], in chat: Chat, from userID: String) async throws -> Message {
        try await environment.platform.sendMessage(
            scene: chat.scene, peerID: chat.peerID, senderID: userID, selfID: Self.botID, content: content)
    }

    private func performStep(_ index: Int, in chat: Chat, media: ShowcaseMedia) async throws {
        switch index {
        case 0:
            anchor = try await send(
                [.text("Good afternoon from the studio ☀️\nWhat would you like to see first?")], in: chat,
                from: Self.botID)
        case 1:
            try await send(
                [.reply(messageID: try reference(anchor)), .text("The pictures! I heard one of them moves.")], in: chat,
                from: Self.userID)
        case 2:
            imageMessage = try await send(
                [.text("Here's the original. Click to take a closer look."), .image(media.image)], in: chat,
                from: Self.botID)
        case 3:
            imageMessage = try await send(
                [.text("One more spin ☀️"), .image(media.animation)], in: chat, from: Self.friendID)
        case 4:
            for id in [Self.botID, Self.userID, Self.friendID] {
                try await environment.platform.react(
                    messageID: try reference(imageMessage), userID: id,
                    reaction: Reaction(kind: .emoji, value: "128155"), added: true)
            }
            try await send([.text("Three hearts on that picture already 💛")], in: chat, from: Self.userID)
        case 5:
            try await send(
                [
                    .mention(userID: Self.botID), .text(" listen to this little chime."),
                    .record(media.audio, duration: 5),
                ], in: chat,
                from: Self.userID)
        case 6:
            try await send(
                [.text("Here's the video. Try scrubbing through the spin."), .video(media.video)], in: chat,
                from: Self.botID)
        case 7:
            try await send(
                [.text("I saved the studio notes in Shared Files."), .file(media.file)], in: chat, from: Self.friendID)
        case 8:
            try await send(
                [.forward(id: "showcase-forward-\(cycle)", nodes: media.forwardNodes)], in: chat, from: Self.botID)
        case 9:
            recalledMessage = try await send(
                [.text("Watch this message. I'm about to recall it.")], in: chat, from: Self.friendID)
        case 10:
            try await send(
                [
                    .reply(messageID: try reference(recalledMessage)),
                    .text("I'll keep the reply here so we can see it change."),
                ], in: chat,
                from: Self.userID)
        case 11:
            try await environment.platform.recallMessage(id: try reference(recalledMessage), operatorID: Self.friendID)
        case 12:
            try await environment.platform.setMessageEssence(
                messageID: try reference(imageMessage), operatorID: Self.userID, isSet: true)
            try await send(
                [.text("I added the portrait to Highlights. You'll find it in Details.")], in: chat, from: Self.botID)
        case 13:
            try await send(
                [.mention(userID: nil), .text(" the pictures and files are ready ✨")], in: chat, from: Self.userID)
        case 14:
            try await send(
                [
                    .text(
                        """
                        ## Studio notes

                        Set a word in **bold** or *italics*, or write `inline code`.

                        > The light moved across the desk while the new messages came in.

                        - [x] Select a line of text
                        - [x] Mix scripts: Hello · 你好 · こんにちは 🌿

                        ```swift
                        let message = "Hello, Rei"
                        print(message)
                        ```

                        | Component | Status |
                        | --- | --- |
                        | Chat list | Ready |
                        | Markdown layout | Ready |

                        [Visit Rei on GitHub](https://github.com/Kiyorae/rei)
                        """
                    )
                ], in: chat, from: Self.friendID)
        case 15:
            try await send(
                [.image(media.image), .text("The still and the animation, side by side."), .image(media.animation)],
                in: chat,
                from: Self.botID)
        case 16:
            let sequence = try await latestSequence(in: chat)
            try await environment.platform.markRead(in: chat, through: sequence)
        case 17:
            try await send(
                [.text("Let's switch to a direct message. Pick a conversation yourself to pause the demo.")], in: chat,
                from: Self.botID)
        case 18:
            anchor = try await send(
                [.text("Just us here. The studio is still in the sidebar.")], in: chat, from: Self.botID)
        case 19:
            try await send(
                [.reply(messageID: try reference(anchor)), .text("It's good to have a quieter corner.")], in: chat,
                from: Self.userID)
        case 20:
            try await send([.image(media.image)], in: chat, from: Self.botID)
        case 21:
            try await send([.text("One last spin."), .image(media.animation)], in: chat, from: Self.userID)
        case 22:
            try await send([.record(media.audio, duration: 5)], in: chat, from: Self.botID)
        case 23:
            try await send([.video(media.video)], in: chat, from: Self.userID)
        case 24:
            try await send([.file(media.file)], in: chat, from: Self.botID)
        case 25:
            try await send(
                [.forward(id: "showcase-dm-forward-\(cycle)", nodes: media.forwardNodes)], in: chat, from: Self.userID)
        case 26:
            recalledMessage = try await send([.text("I can recall a direct message too.")], in: chat, from: Self.botID)
        case 27:
            try await environment.platform.recallMessage(id: try reference(recalledMessage), operatorID: Self.botID)
        case 28:
            try await environment.platform.likeProfile(userID: Self.botID, operatorID: Self.userID, count: 1)
            try await send([.text("A heart for Akame 💛 See you back in the studio.")], in: chat, from: Self.userID)
        default:
            try await send(
                [.text("Pause here to write a message, or stay for another round.")], in: chat, from: Self.botID)
        }
    }

    private func reference(_ message: Message?) throws -> String {
        guard let message else { throw CocoaError(.coderValueNotFound) }
        return message.id
    }

    private func latestSequence(in chat: Chat) async throws -> Int64 {
        try await environment.store.messages(in: chat).last?.seq ?? 0
    }
}
