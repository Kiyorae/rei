import CryptoKit
import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Synchronization

struct DiscordInteraction {
    enum Original: Equatable {
        case unacknowledged
        case posting
        case deferred(ephemeralID: String?)
        case message(String)
        case deleted(String?)

        fileprivate var deferredVisibility: DiscordReplyVisibility? {
            guard case .deferred(let id) = self else { return nil }
            return id == nil ? .channel : .ephemeral
        }
    }

    fileprivate final class Expiry: Sendable {
        let task: Task<Void, Never>

        init(_ task: Task<Void, Never>) { self.task = task }
        deinit { task.cancel() }
    }

    static let capacity = 512
    static let followupLimit = 64
    let id: String
    let downloadScope: String
    let chat: Chat
    let invoker: JSONValue
    let created = ContinuousClock.now
    var original = Original.unacknowledged
    var followups: Set<String> = []
    var ephemeralMessages: [String: Message] = [:]
    var ephemeralAttachments = DiscordEphemeralAttachments()
    var pendingFollowups = 0
    fileprivate var expiry: Expiry?

    var owners: JSONValue { ["0": .string(chat.scene == .group ? chat.peerID : "0")] }

    var deadline: ContinuousClock.Instant {
        created.advanced(by: original == .unacknowledged ? .seconds(3) : .seconds(900))
    }

    func ephemeralAttachment(token: String) -> DiscordEphemeralAttachments.File? {
        for messageID in ephemeralMessages.keys {
            if let file = ephemeralAttachments.download(token: token, for: messageID) { return file }
        }
        return nil
    }

    static func key(for token: String) -> String {
        Data(SHA256.hash(data: Data(token.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(
                of: "=", with: "")
    }
}

enum DiscordSnowflake {
    static let last = Mutex<UInt64>(0)

    static func next() -> String {
        let milliseconds = UInt64(Date.now.timeIntervalSince1970 * 1000) - 1_420_070_400_000
        return last.withLock { previous in
            previous = max(milliseconds << 22, previous + 1)
            return String(previous)
        }
    }
}

extension JSONValue {
    fileprivate var discordString: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    fileprivate var discordNumber: Double? {
        guard case .number(let number) = self, abs(number) <= 9_007_199_254_740_992 else { return nil }
        return number
    }

    fileprivate var discordInteger: Int? { discordNumber.flatMap(Int.init(exactly:)) }
}

private enum SlashCommand {
    static func nameIsValid(_ name: String) -> Bool {
        name == name.lowercased()
            && name.range(of: #"\A[-_\u02BC\p{L}\p{N}\p{sc=Deva}\p{sc=Thai}]{1,32}\z"#, options: .regularExpression)
                != nil
    }

    static func descriptionIsValid(_ text: String) -> Bool { (1...100).contains(text.unicodeScalars.count) }

    static func localizations(_ value: JSONValue?, validate: (String) -> Bool) -> Bool {
        guard let value, value != .null else { return true }
        guard let fields = value.objectValue, fields.count <= 40 else { return false }
        return fields.allSatisfy {
            (1...16).contains($0.key.utf8.count) && $0.value.discordString.map(validate) == true
        }
    }

    static func optionsAreValid(_ options: [JSONValue], parent: Int = 0) -> Bool {
        guard options.count <= 25 else { return false }
        var names: Set<String> = []
        var optionalSeen = false
        let branches = options.first?["type"] == 1 || options.first?["type"] == 2
        for option in options {
            guard let fields = option.objectValue, let type = option["type"]?.discordInteger,
                let name = option["name"]?.discordString, nameIsValid(name), names.insert(name).inserted,
                option["description"]?.discordString.map(descriptionIsValid) == true,
                localizations(option["name_localizations"], validate: nameIsValid),
                localizations(option["description_localizations"], validate: descriptionIsValid)
            else { return false }
            var allowed: Set<String> = [
                "type", "name", "description", "name_localizations", "description_localizations",
            ]
            if branches {
                guard (type == 1 && parent != 1) || (type == 2 && parent == 0) else { return false }
                allowed.insert("options")
                guard let children = (option["options"] ?? []).arrayValue, type != 2 || !children.isEmpty,
                    optionsAreValid(children, parent: type)
                else { return false }
            } else {
                guard parent != 2, [3, 4, 5, 10].contains(type) else { return false }
                allowed.insert("required")
                guard case .bool(let required) = option["required"] ?? false, !required || !optionalSeen else {
                    return false
                }
                optionalSeen = !required
                if type != 5 {
                    allowed.formUnion(["choices", "autocomplete"])
                    guard option["autocomplete"] == nil || option["autocomplete"] == false else { return false }
                    if let choices = option["choices"] {
                        guard let choices = choices.arrayValue, choices.count <= 25,
                            choices.allSatisfy({ choice in
                                guard let keys = choice.objectValue?.keys,
                                    Set(keys).isSubset(of: ["name", "name_localizations", "value"]),
                                    choice["name"]?.discordString.map(descriptionIsValid) == true,
                                    localizations(choice["name_localizations"], validate: descriptionIsValid),
                                    let value = choice["value"]
                                else { return false }
                                switch type {
                                case 3: return value.discordString.map { $0.unicodeScalars.count <= 100 } == true
                                case 4: return value.discordInteger != nil
                                default: return value.discordNumber != nil
                                }
                            })
                        else { return false }
                    }
                    let minimum = type == 3 ? "min_length" : "min_value"
                    let maximum = type == 3 ? "max_length" : "max_value"
                    allowed.formUnion([minimum, maximum])
                    for key in [minimum, maximum] {
                        guard let bound = option[key] else { continue }
                        guard bound.discordNumber != nil, type == 10 || bound.discordInteger != nil else {
                            return false
                        }
                        if type == 3, !((key == minimum ? 0 : 1)...6000).contains(bound.discordInteger ?? -1) {
                            return false
                        }
                    }
                    if let lower = option[minimum]?.discordNumber, let upper = option[maximum]?.discordNumber,
                        lower > upper
                    {
                        return false
                    }
                }
            }
            guard Set(fields.keys).isSubset(of: allowed) else { return false }
        }
        return true
    }

    static func arguments(_ definitions: [JSONValue], input: inout Substring) -> [JSONValue]? {
        if definitions.first?["type"] == 1 || definitions.first?["type"] == 2 {
            let name = nextWord(&input)
            guard let branch = definitions.first(where: { $0["name"]?.discordString == name }),
                let nested = arguments(branch["options"]?.arrayValue ?? [], input: &input)
            else { return nil }
            return [.compactObject(["name": branch["name"], "type": branch["type"], "options": .array(nested)])]
        }
        var result: [JSONValue] = []
        for (index, option) in definitions.enumerated() {
            guard !input.isEmpty else { return option["required"] == true ? nil : result }
            let value: JSONValue
            let type = option["type"]?.discordInteger
            if type == 3, index == definitions.count - 1 {
                value = .string(String(input))
                input = input.suffix(0)
            } else {
                let word = nextWord(&input)
                switch type {
                case 3: value = .string(word)
                case 4:
                    guard let integer = Int64(word), (-9_007_199_254_740_992...9_007_199_254_740_992).contains(integer)
                    else { return nil }
                    value = JSONValue(integer)
                case 5:
                    guard let flag = Bool(word.lowercased()) else { return nil }
                    value = .bool(flag)
                case 10:
                    guard let number = Double(word), JSONValue(number).discordNumber != nil else { return nil }
                    value = .number(number)
                default: return nil
                }
            }
            if let choices = option["choices"]?.arrayValue, !choices.isEmpty,
                !choices.contains(where: { $0["value"] == value })
            {
                return nil
            }
            if let measure = value.discordNumber ?? value.discordString.map({ Double($0.unicodeScalars.count) }) {
                let minimum = option[type == 3 ? "min_length" : "min_value"]?.discordNumber ?? -.infinity
                let maximum =
                    option[type == 3 ? "max_length" : "max_value"]?.discordNumber ?? (type == 3 ? 6000 : .infinity)
                guard (minimum...maximum).contains(measure) else { return nil }
            }
            result.append(.compactObject(["name": option["name"], "type": option["type"], "value": value]))
        }
        return input.isEmpty ? result : nil
    }

    static func nextWord(_ input: inout Substring) -> String {
        let word = input.prefix { !$0.isWhitespace }
        input = input[word.endIndex...].drop(while: \.isWhitespace)
        return String(word)
    }
}

extension BotAPI {
    private func discordError(_ status: Int, _ code: Int, _ message: String) -> HTTPResponse {
        json(["code": JSONValue(code), "message": .string(message)], status: status)
    }

    func discordCommands(_ request: HTTPRequest, _ path: [String]) async throws -> HTTPResponse {
        guard path.count >= 3, path[0] == "applications", path[1] == appID else {
            return discordError(404, 10_002, "Unknown Application")
        }
        let scope: String
        let suffix: ArraySlice<String>
        if path[2] == "commands" {
            scope = ""
            suffix = path.dropFirst(3)
        } else if path.count >= 5, path[2] == "guilds", path[4] == "commands" {
            _ = try await chat(peer: path[3], group: true)
            scope = path[3]
            suffix = path.dropFirst(5)
        } else {
            throw APIError.missing
        }
        var list = commands[scope] ?? []
        if suffix.isEmpty {
            switch request.method {
            case "GET": return json(.array(list))
            case "POST":
                let body = try parameters(request)
                guard body["id"] == nil else { throw APIError.invalid }
                let index = list.firstIndex { $0["name"] == body["name"] }
                let command = try commandObject(body, scope: scope, previous: index.map { list[$0] })
                if let index { list[index] = command } else { list.append(command) }
                try storeCommands(list, scope: scope)
                return json(command, status: index == nil ? 201 : 200)
            case "PUT":
                guard request.headers["Content-Type"]?.split(separator: ";").first?.lowercased() == "application/json"
                else { throw APIError.contentType }
                guard let input = try? JSONValue.decode(from: request.body).arrayValue, input.count <= 100 else {
                    throw APIError.invalid
                }
                let replacement = try input.map { body in
                    let previous: JSONValue?
                    if let id = body["id"] {
                        guard let owned = list.first(where: { $0["id"] == id }) else { throw APIError.invalid }
                        previous = owned
                    } else {
                        previous = list.first { $0["name"] == body["name"] }
                    }
                    return try commandObject(body, scope: scope, previous: previous)
                }
                try storeCommands(replacement, scope: scope)
                return json(.array(replacement))
            default: throw APIError.missing
            }
        }
        guard suffix.count == 1, let id = suffix.first, let index = list.firstIndex(where: { $0["id"] == .string(id) })
        else {
            return discordError(404, 10_063, "Unknown Application Command")
        }
        switch request.method {
        case "GET": return json(list[index])
        case "DELETE":
            list.remove(at: index)
            try storeCommands(list, scope: scope)
            return .empty(status: 204)
        case "PATCH":
            guard let update = try parameters(request).objectValue else { throw APIError.invalid }
            let merged = (list[index].objectValue ?? [:]).merging(update) { _, new in new }
            let command = try commandObject(.object(merged), scope: scope, previous: list[index])
            list[index] = command
            try storeCommands(list, scope: scope)
            return json(command)
        default: throw APIError.missing
        }
    }

    private func storeCommands(_ list: [JSONValue], scope: String) throws {
        guard list.count <= 100, Set(list.compactMap { $0["name"] }).count == list.count,
            Set(list.compactMap { $0["id"] }).count == list.count,
            list.isEmpty || commands[scope] != nil || commands.count < 512
        else { throw APIError.invalid }
        commands[scope] = list.isEmpty ? nil : list
    }

    private func commandObject(_ body: JSONValue, scope: String, previous: JSONValue?) throws -> JSONValue {
        let allowed: Set<String> = [
            "id", "version", "application_id", "guild_id", "name", "description", "type", "options",
            "name_localizations", "description_localizations", "default_member_permissions", "dm_permission",
            "default_permission", "nsfw", "integration_types", "contexts",
        ]
        guard var fields = body.objectValue, Set(fields.keys).isSubset(of: allowed),
            let name = fields["name"]?.discordString, SlashCommand.nameIsValid(name),
            fields["description"]?.discordString.map(SlashCommand.descriptionIsValid) == true,
            (fields["type"] ?? 1) == 1, let options = (fields["options"] ?? []).arrayValue,
            SlashCommand.optionsAreValid(options),
            SlashCommand.localizations(fields["name_localizations"], validate: SlashCommand.nameIsValid),
            SlashCommand.localizations(fields["description_localizations"], validate: SlashCommand.descriptionIsValid),
            fields["application_id"] == nil || fields["application_id"] == .string(appID),
            fields["id"] == nil || fields["id"] == previous?["id"],
            fields["guild_id"] == nil || (!scope.isEmpty && fields["guild_id"] == .string(scope)),
            try body.encoded().count <= 64 * 1024
        else { throw APIError.invalid }
        for field in ["dm_permission", "nsfw", "default_permission"] {
            if field == "default_permission", fields[field] == .null { fields[field] = nil }
            if let value = fields[field], value != true && value != false { throw APIError.invalid }
        }
        let permissions = fields["default_member_permissions"] ?? .null
        if permissions != .null {
            guard let text = permissions.discordString, let bits = UInt64(text), String(bits) == text else {
                throw APIError.invalid
            }
        }
        if fields["contexts"] == .null { fields["contexts"] = nil }
        guard
            scope.isEmpty
                || (fields["dm_permission"] == nil && fields["contexts"] == nil && fields["integration_types"] == nil)
        else { throw APIError.invalid }
        for field in ["contexts", "integration_types"] {
            guard let value = fields[field] else { continue }
            let supported: Set<JSONValue> = field == "contexts" ? [0, 1, 2] : [0, 1]
            guard let values = value.arrayValue, !values.isEmpty, Set(values).count == values.count,
                Set(values).isSubset(of: supported)
            else { throw APIError.invalid }
        }
        fields["type"] = 1
        fields["default_member_permissions"] = permissions
        fields["application_id"] = .string(appID)
        fields["guild_id"] = scope.isEmpty ? nil : .string(scope)
        fields["id"] = previous?["id"] ?? .string(DiscordSnowflake.next())
        fields["version"] = previous?["version"]
        if let previous, previous == .object(fields) { return previous }
        fields["version"] = .string(DiscordSnowflake.next())
        return .object(fields)
    }

    private func registeredCommand(_ name: String, in chat: Chat) -> JSONValue? {
        if chat.scene == .group, let local = commands[chat.peerID]?.first(where: { $0["name"] == .string(name) }) {
            return local
        }
        return commands[""]?.first { $0["name"] == .string(name) }
    }

    private func permissions(_ member: GroupMember, wholeMuted: Bool) -> UInt64 {
        var bits: UInt64 = (1 << 10) | (1 << 16) | (1 << 31)
        if member.role >= .admin { bits |= 1 << 3 }
        if !member.isMuted, !wholeMuted || member.role >= .admin { bits |= 1 << 11 }
        return bits
    }

    func commandInteraction(_ message: Message) async throws -> JSONValue? {
        guard message.selfID == selfID else { throw APIError.denied }
        guard message.senderID != selfID, message.direction == .outgoing, !message.isRecalled,
            case .text(let first) = message.content.first, first.hasPrefix("/"),
            message.content.allSatisfy({ if case .text = $0 { true } else { false } })
        else { return nil }
        var input = message.content.plainText.dropFirst()
        let name = SlashCommand.nextWord(&input)
        let isGuild = message.scene == .group
        let context: JSONValue = isGuild ? 0 : 1
        guard let command = registeredCommand(name, in: message.chat), command["nsfw"] != true,
            command["integration_types"]?.arrayValue?.contains(0) != false,
            command["contexts"]?.arrayValue?.contains(context) != false,
            isGuild || command["dm_permission"] != false,
            let options = SlashCommand.arguments(command["options"]?.arrayValue ?? [], input: &input)
        else { return nil }

        var memberData: JSONValue?
        var userData: JSONValue?
        var appPermissions = "0"
        if isGuild {
            guard let group = try await platform.store.group(id: message.peerID),
                let bot = try await platform.store.member(groupID: group.id, userID: selfID),
                let sender = try await platform.store.member(groupID: group.id, userID: message.senderID)
            else { throw APIError.denied }
            let wholeMuted = try await platform.store.isGroupEffectivelyMuted(groupID: group.id)
            let bits = permissions(sender, wholeMuted: wholeMuted)
            if sender.role < .admin {
                if command["default_permission"] == false { return nil }
                if let required = command["default_member_permissions"]?.discordString.flatMap(UInt64.init),
                    required == 0 || bits & required != required
                {
                    return nil
                }
            }
            var member = try await discordMember(sender).objectValue ?? [:]
            member["permissions"] = .string(String(bits))
            memberData = .object(member)
            appPermissions = String(permissions(bot, wholeMuted: wholeMuted))
        } else {
            guard message.senderID == message.peerID else { throw APIError.denied }
            userData = try await user(message.senderID)
        }
        let channel = try await discordChannel(message.chat)
        guard registeredCommand(name, in: message.chat) == command else { return nil }
        if interactions.count >= DiscordInteraction.capacity {
            interactions = interactions.filter { $0.value.deadline > .now }
        }
        guard interactions.count < DiscordInteraction.capacity else { throw APIError.denied }
        guard let invoker = memberData?["user"] ?? userData else { throw APIError.missing }
        let token = UUID().uuidString
        let key = DiscordInteraction.key(for: token)
        let state = DiscordInteraction(
            id: DiscordSnowflake.next(), downloadScope: key, chat: message.chat, invoker: invoker)
        interactions[key] = state
        scheduleInteractionExpiry(key, deadline: state.deadline)
        let data = JSONValue.compactObject([
            "id": command["id"], "name": command["name"], "type": 1, "options": .array(options),
            "guild_id": command["guild_id"],
        ])
        return .compactObject([
            "id": .string(state.id), "application_id": .string(appID), "type": 2, "data": data,
            "channel_id": .string(message.peerID),
            "channel": channel, "guild_id": isGuild ? .string(message.peerID) : nil, "member": memberData,
            "user": userData,
            "token": .string(token), "version": 1, "locale": "en-US", "guild_locale": isGuild ? "en-US" : nil,
            "attachment_size_limit": JSONValue(HTTPServer.maxBodyBytes), "app_permissions": .string(appPermissions),
            "entitlements": [],
            "authorizing_integration_owners": state.owners, "context": context,
        ])
    }

    private func scheduleInteractionExpiry(_ key: String, deadline: ContinuousClock.Instant) {
        let task = Task { [weak self] in
            var next = deadline
            while true {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                guard let expiry = await self?.liveInteraction(key)?.deadline else { return }
                next = expiry
            }
        }
        interactions[key]?.expiry = DiscordInteraction.Expiry(task)
    }

    private func liveInteraction(_ key: String) -> DiscordInteraction? {
        guard let state = interactions[key] else { return nil }
        guard state.deadline > .now else {
            interactions[key] = nil
            return nil
        }
        return state
    }
}

private struct DiscordReply {
    let visibility: DiscordReplyVisibility
    let text: [MessageSegment]?
    let files: [UploadPart]
    let attachments: [JSONValue]?
}

private enum DiscordReplyVisibility: Int {
    case channel = 0
    case ephemeral = 64

    init(flags: JSONValue?, existing: Self? = nil) throws {
        guard flags == nil || flags == 0 || flags == 64 else { throw InteractionError.flags }
        if existing == .channel, flags == 64 { throw InteractionError.publicOriginal }
        self = existing ?? (flags == 64 ? .ephemeral : .channel)
    }
}

private enum InteractionError: Error {
    case flags
    case publicOriginal
    case busy
    case expired
    case acknowledged
    case followupLimit
}

extension BotAPI {
    private func interactionBody(_ request: HTTPRequest) throws -> (JSONValue, [UploadPart]) {
        guard request.headers["Content-Type"]?.lowercased().hasPrefix("multipart/") == true else {
            return (try parameters(request), [])
        }
        var payload: JSONValue?
        var files: [UploadPart] = []
        var names: Set<String> = []
        for part in try UploadPart.parse(request) {
            guard names.insert(part.name).inserted else { throw APIError.invalid }
            if part.name == "payload_json" {
                guard let value = try? JSONValue.decode(from: part.data), value.objectValue != nil else {
                    throw APIError.invalid
                }
                payload = value
            } else {
                guard part.name.wholeMatch(of: /files\[[0-9]{1,20}\]/) != nil, let filename = part.filename,
                    !filename.isEmpty
                else { throw APIError.invalid }
                files.append(part)
            }
        }
        return (payload ?? [:], files)
    }

    private func replyContent(_ body: JSONValue, files: [UploadPart], existing: DiscordReplyVisibility? = nil) throws
        -> DiscordReply
    {
        let allowed: Set<String> = [
            "flags", "tts", "content", "allowed_mentions", "embeds", "components", "attachments",
        ]
        guard let fields = body.objectValue, Set(fields.keys).isSubset(of: allowed) else { throw APIError.invalid }
        let visibility = try DiscordReplyVisibility(flags: fields["flags"], existing: existing)
        guard fields["tts"] == nil || fields["tts"] == false, (fields["embeds"] ?? []) == [],
            (fields["components"] ?? []) == []
        else { throw APIError.invalid }
        if let attachments = fields["attachments"] {
            guard let entries = attachments.arrayValue, entries.count <= 10 else { throw APIError.invalid }
            if visibility == .channel {
                let indices = entries.compactMap {
                    $0["id"]?.discordString ?? $0["id"]?.discordInteger.map(String.init)
                }
                guard entries.count == files.count, indices.count == entries.count,
                    Set(indices.map { "files[\($0)]" }) == Set(files.map(\.name))
                else { throw APIError.invalid }
            }
        }
        var mentions: Set<String>?
        if let restrictions = fields["allowed_mentions"] {
            guard let allowed = restrictions.objectValue,
                Set(allowed.keys).isSubset(of: ["parse", "users", "roles", "replied_user"]),
                let parse = (allowed["parse"] ?? []).arrayValue,
                Set(parse).isSubset(of: ["users", "roles", "everyone"]),
                allowed["replied_user"] == nil || allowed["replied_user"] == false || allowed["replied_user"] == true
            else { throw APIError.invalid }
            for key in ["users", "roles"] {
                guard let ids = (allowed[key] ?? []).arrayValue, ids.count <= 100,
                    ids.allSatisfy({ $0.discordString.flatMap(UInt64.init) != nil }),
                    ids.isEmpty || !parse.contains(.string(key))
                else { throw APIError.invalid }
            }
            if !parse.contains("users") {
                mentions = Set(allowed["users"]?.arrayValue?.compactMap(\.discordString) ?? [])
            }
        }
        var text: [MessageSegment]?
        if let content = fields["content"] {
            guard let string = content.discordString, string.utf16.count <= 2000 else { throw APIError.invalid }
            text = try textSegments(body, key: "content").map { segment in
                if case .mention(let id?) = segment, let mentions, !mentions.contains(id) { return .text("<@\(id)>") }
                return segment
            }
        }
        return DiscordReply(
            visibility: visibility, text: text, files: files, attachments: fields["attachments"]?.arrayValue)
    }

    private func segments(_ reply: DiscordReply, editing existing: Message? = nil) async throws -> [MessageSegment] {
        guard reply.visibility == .channel else { throw InteractionError.publicOriginal }
        var result = reply.text ?? existing?.content.filter { $0.botAsset == nil } ?? []
        if reply.attachments == nil, let existing { result += existing.content.filter { $0.botAsset != nil } }
        for file in reply.files {
            guard
                let asset = await media.store(
                    data: file.data, name: file.filename ?? "Attachment", mimeType: file.mimeType)
            else { throw APIError.internalError }
            result.append(Self.segment(asset))
        }
        guard !result.isEmpty else { throw APIError.invalid }
        return result
    }

    func interactionResponse(_ request: HTTPRequest, _ path: [String]) async throws -> HTTPResponse {
        let callback = path.first == "interactions"
        guard path.count >= 3, callback || path.first == "webhooks" else { throw APIError.missing }
        let unknown =
            callback ? discordError(404, 10_062, "Unknown interaction") : discordError(404, 10_015, "Unknown Webhook")
        guard path[2].utf8.count == 36 else { return unknown }
        let key = DiscordInteraction.key(for: path[2])
        guard let state = liveInteraction(key) else { return unknown }
        do {
            var response: HTTPResponse
            if callback {
                guard path.count == 4, path[1] == state.id, path[3] == "callback", request.method == "POST" else {
                    return unknown
                }
                guard Set(request.query.keys).isSubset(of: ["with_response"]) else { throw APIError.invalid }
                response = try await interactionCallback(request, key: key, state: state)
            } else {
                guard path[1] == appID, state.original != .unacknowledged else { return unknown }
                if !request.query.isEmpty {
                    guard path.count == 3, request.method == "POST", request.query.count == 1,
                        let wait = request.query["wait"], ["true", "false", "1", "0"].contains(wait)
                    else { throw APIError.invalid }
                }
                response = try await interactionWebhook(request, path: path, key: key)
            }
            response.headers.append(("Cache-Control", "no-store"))
            return response
        } catch InteractionError.expired {
            return unknown
        } catch InteractionError.acknowledged {
            return discordError(400, 40_060, "Interaction has already been acknowledged.")
        } catch InteractionError.flags {
            return discordError(400, 50_035, "Supported interaction message flags are 0 and EPHEMERAL (64).")
        } catch InteractionError.publicOriginal {
            return discordError(
                400, 50_035, "A public response cannot be made ephemeral. Send a separate ephemeral follow-up.")
        } catch DiscordAttachmentError.capacity {
            return discordError(413, 40_005, "Ephemeral attachment capacity exceeded.")
        } catch InteractionError.busy {
            return discordError(409, 40_060, "The original response is being created. Retry the request.")
        } catch InteractionError.followupLimit {
            return discordError(400, 40_094, "This interaction has reached its follow-up message limit.")
        }
    }

    private func interactionCallback(_ request: HTTPRequest, key: String, state: DiscordInteraction) async throws
        -> HTTPResponse
    {
        guard let current = liveInteraction(key) else { throw InteractionError.expired }
        guard current.original == .unacknowledged else { throw InteractionError.acknowledged }
        let (body, files) = try interactionBody(request)
        guard let fields = body.objectValue, Set(fields.keys).isSubset(of: ["type", "data"]),
            let type = body["type"]?.discordInteger
        else { throw APIError.invalid }
        let withResponse: Bool
        switch request.query["with_response"] {
        case nil, "false", "0": withResponse = false
        case "true", "1": withResponse = true
        default: throw APIError.invalid
        }
        let data = body["data"] ?? [:]
        let visibility = try DiscordReplyVisibility(flags: data["flags"])
        let result: Message?
        var responseID: String?
        switch type {
        case 4:
            let reply = try replyContent(data, files: files)
            result = try await postOriginal(reply, key: key, state: state)
            responseID = result?.id
        case 5:
            guard let data = data.objectValue, Set(data.keys).isSubset(of: ["flags"]), files.isEmpty else {
                throw APIError.invalid
            }
            guard liveInteraction(key) != nil else { throw InteractionError.expired }
            if visibility == .ephemeral {
                let loading = newEphemeralMessage(in: state.chat)
                interactions[key]?.ephemeralMessages[loading.id] = loading
                responseID = loading.id
            }
            interactions[key]?.original = .deferred(ephemeralID: responseID)
            result = nil
        default: throw APIError.invalid
        }
        guard withResponse else { return .empty(status: 204) }
        let resource: JSONValue?
        if let result {
            resource = ["type": 4, "message": try await interactionMessage(result, for: state, visibility: visibility)]
        } else {
            resource = nil
        }
        return json(
            .compactObject([
                "interaction": .compactObject([
                    "id": .string(state.id), "type": 2, "response_message_id": responseID.map(JSONValue.string),
                    "response_message_loading": .bool(type == 5),
                    "response_message_ephemeral": .bool(visibility == .ephemeral),
                ]),
                "resource": resource,
            ]))
    }

    private func interactionWebhook(_ request: HTTPRequest, path: [String], key: String)
        async throws -> HTTPResponse
    {
        guard let state = liveInteraction(key) else { throw InteractionError.expired }
        if state.original == .posting { throw InteractionError.busy }
        if path.count == 3, request.method == "POST" {
            let (body, files) = try interactionBody(request)
            let reply = try replyContent(body, files: files, existing: state.original.deferredVisibility)
            let message: Message
            if state.original.deferredVisibility != nil {
                message = try await postOriginal(reply, key: key, state: state)
            } else {
                message = try await postFollowup(reply, key: key, state: state)
            }
            return json(try await interactionMessage(message, for: state, visibility: reply.visibility))
        }
        guard path.count == 5, path[3] == "messages" else { throw APIError.missing }
        let id: String
        if case .deferred(let ephemeralID) = state.original, path[4] == "@original" || path[4] == ephemeralID {
            switch request.method {
            case "PATCH":
                let (body, files) = try interactionBody(request)
                let reply = try replyContent(body, files: files, existing: state.original.deferredVisibility)
                let posted = try await postOriginal(reply, key: key, state: state)
                return json(try await interactionMessage(posted, for: state, visibility: reply.visibility))
            case "DELETE":
                if let ephemeralID {
                    interactions[key]?.ephemeralMessages.removeValue(forKey: ephemeralID)
                    interactions[key]?.ephemeralAttachments.replace([], for: ephemeralID)
                }
                interactions[key]?.original = .deleted(ephemeralID)
                return .empty(status: 204)
            case "GET":
                guard let ephemeralID, let message = state.ephemeralMessages[ephemeralID] else {
                    throw APIError.missing
                }
                return json(try await interactionMessage(message, for: state, visibility: .ephemeral, loading: true))
            default: throw APIError.missing
            }
        }
        if path[4] == "@original" {
            guard case .message(let originalID) = state.original else { throw APIError.missing }
            id = originalID
        } else {
            id = path[4]
            guard state.followups.contains(id) || state.original == .message(id) else { throw APIError.missing }
        }
        if let ephemeral = state.ephemeralMessages[id] {
            switch request.method {
            case "GET": return json(try await interactionMessage(ephemeral, for: state, visibility: .ephemeral))
            case "DELETE":
                interactions[key]?.ephemeralMessages.removeValue(forKey: id)
                interactions[key]?.ephemeralAttachments.replace([], for: id)
                forgetInteractionMessage(id, key: key)
                return .empty(status: 204)
            case "PATCH":
                let (body, files) = try interactionBody(request)
                let reply = try replyContent(body, files: files, existing: .ephemeral)
                let updated = try saveEphemeralReply(reply, key: key, editing: ephemeral)
                if case .deferred(let ephemeralID) = state.original, ephemeralID == id {
                    interactions[key]?.original = .message(id)
                }
                return json(try await interactionMessage(updated, for: state, visibility: .ephemeral))
            default: throw APIError.missing
            }
        }
        let existing = try await message(id, in: state.chat)
        guard existing.senderID == selfID else { throw APIError.missing }
        guard liveInteraction(key) != nil else { throw InteractionError.expired }
        switch request.method {
        case "GET": return json(try await interactionMessage(existing, for: state, visibility: .channel))
        case "DELETE":
            _ = try await platform.recallMessage(id: id, operatorID: selfID)
            forgetInteractionMessage(id, key: key)
            return .empty(status: 204)
        case "PATCH":
            let (body, files) = try interactionBody(request)
            let content = try await segments(replyContent(body, files: files, existing: .channel), editing: existing)
            guard liveInteraction(key) != nil else { throw InteractionError.expired }
            let edited = try await platform.editMessage(id: id, operatorID: selfID, content: content)
            return json(try await interactionMessage(edited, for: state, visibility: .channel))
        default: throw APIError.missing
        }
    }

    private func forgetInteractionMessage(_ id: String, key: String) {
        if interactions[key]?.original == .message(id) { interactions[key]?.original = .deleted(id) }
        interactions[key]?.followups.remove(id)
    }

    private func newEphemeralMessage(in chat: Chat) -> Message {
        Message(
            id: DiscordSnowflake.next(), scene: chat.scene, peerID: chat.peerID, senderID: selfID, selfID: selfID,
            content: [], direction: .incoming)
    }

    private func saveEphemeralReply(_ reply: DiscordReply, key: String, editing existing: Message? = nil) throws
        -> Message
    {
        guard let state = liveInteraction(key) else { throw InteractionError.expired }
        var message = existing ?? newEphemeralMessage(in: state.chat)
        message.content = reply.text ?? message.content
        var attachments = state.ephemeralAttachments
        let files = try attachments.applying(reply.attachments, uploads: reply.files, to: message.id)
        guard !message.content.isEmpty || !files.isEmpty else { throw APIError.invalid }
        attachments.replace(files, for: message.id)
        guard attachments.byteCount <= DiscordEphemeralAttachments.interactionByteLimit,
            attachments.fileCount <= DiscordEphemeralAttachments.interactionFileLimit
        else { throw DiscordAttachmentError.capacity }
        var bytes = attachments.byteCount
        var count = attachments.fileCount
        for (otherKey, other) in interactions where otherKey != key && other.deadline > .now {
            bytes += other.ephemeralAttachments.byteCount
            count += other.ephemeralAttachments.fileCount
        }
        guard bytes <= DiscordEphemeralAttachments.endpointByteLimit,
            count <= DiscordEphemeralAttachments.endpointFileLimit
        else { throw DiscordAttachmentError.capacity }
        if existing != nil { message.editedAt = .now }
        interactions[key]?.ephemeralAttachments = attachments
        interactions[key]?.ephemeralMessages[message.id] = message
        return message
    }

    private func postOriginal(_ reply: DiscordReply, key: String, state: DiscordInteraction) async throws -> Message {
        guard let current = liveInteraction(key) else { throw InteractionError.expired }
        guard current.original == state.original else {
            throw state.original == .unacknowledged ? InteractionError.acknowledged : InteractionError.busy
        }
        if reply.visibility == .ephemeral {
            let placeholder: Message?
            if case .deferred(let id?) = current.original {
                guard let original = current.ephemeralMessages[id] else { throw APIError.missing }
                placeholder = original
            } else {
                placeholder = nil
            }
            let message = try saveEphemeralReply(reply, key: key, editing: placeholder)
            interactions[key]?.original = .message(message.id)
            return message
        }
        interactions[key]?.original = .posting
        do {
            let content = try await segments(reply)
            guard liveInteraction(key) != nil else { throw InteractionError.expired }
            let message = try await send(content, in: state.chat)
            interactions[key]?.original = .message(message.id)
            return message
        } catch {
            if error is APIError || error is PlatformError {
                interactions[key]?.original = state.original
                _ = liveInteraction(key)
            } else {
                interactions[key] = nil
            }
            throw error
        }
    }

    private func postFollowup(_ reply: DiscordReply, key: String, state: DiscordInteraction) async throws -> Message {
        guard let current = liveInteraction(key) else { throw InteractionError.expired }
        guard current.pendingFollowups + current.followups.count < DiscordInteraction.followupLimit else {
            throw InteractionError.followupLimit
        }
        if reply.visibility == .ephemeral {
            let message = try saveEphemeralReply(reply, key: key)
            interactions[key]?.followups.insert(message.id)
            return message
        }
        interactions[key]?.pendingFollowups += 1
        defer { interactions[key]?.pendingFollowups -= 1 }
        let content = try await segments(reply)
        guard liveInteraction(key) != nil else { throw InteractionError.expired }
        let message = try await send(content, in: state.chat)
        interactions[key]?.followups.insert(message.id)
        return message
    }

    private func interactionMessage(
        _ message: Message, for state: DiscordInteraction, visibility: DiscordReplyVisibility, loading: Bool = false
    ) async throws -> JSONValue {
        let rendered: Message
        let attachments: JSONValue?
        if visibility == .ephemeral {
            guard let current = liveInteraction(state.downloadScope),
                let privateMessage = current.ephemeralMessages[message.id]
            else { throw APIError.missing }
            rendered = privateMessage
            attachments = .array(
                try current.ephemeralAttachments.files(for: message.id).map {
                    try $0.wire(gateway: gatewayURL, scope: state.downloadScope)
                })
        } else {
            rendered = message
            attachments = nil
        }
        var fields = try await discordMessage(rendered).objectValue ?? [:]
        if let attachments { fields["attachments"] = attachments }
        var metadata: [String: JSONValue] = [
            "id": .string(state.id), "type": 2, "user": state.invoker, "authorizing_integration_owners": state.owners,
        ]
        let originalID: String?
        switch state.original {
        case .message(let id): originalID = id
        case .deleted(let id): originalID = id
        default: originalID = message.id
        }
        if let originalID, originalID != message.id { metadata["original_response_message_id"] = .string(originalID) }
        fields["type"] = originalID == message.id ? 20 : 0
        fields["interaction_metadata"] = .object(metadata)
        fields["webhook_id"] = .string(appID)
        fields["application_id"] = .string(appID)
        fields["flags"] = JSONValue(visibility.rawValue | (loading ? 128 : 0))
        return .object(fields)
    }
}
