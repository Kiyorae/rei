import Foundation
import ReiCore

struct FeishuWireContent {
    var type: String
    var body: JSONValue = [:]
    var mentions: [(key: String, id: String)] = []
    var resources: [String: (kind: String, asset: Asset)] = [:]
    private var nextMention = 1

    init(type: String) {
        self.type = type
    }

    mutating func mention(_ id: String?, post: Bool, reserved: Set<String> = []) -> String {
        guard let id else { return post ? "all" : "@_all" }
        while reserved.contains("@_user_\(nextMention)") { nextMention += 1 }
        let key = "@_user_\(nextMention)"
        nextMention += 1
        mentions.append((key, id))
        return key
    }
}

struct FeishuLayout: Codable {
    static let identifier = "feishu.layout.v1"

    struct Node: Codable {
        let index: Int
        var fields: [String: JSONValue]
    }

    let type: String
    var title: Int?
    var rows: [[Node]] = []
}

struct FeishuDraft {
    var segments: [MessageSegment] = []
    var layout: FeishuLayout?

    func formatting() throws -> Message.Formatting? {
        if let layout {
            return try Message.Formatting(identifier: FeishuLayout.identifier, data: JSONEncoder().encode(layout))
        }
        return nil
    }
}

extension BotAPI {
    private func feishuMentionID(_ value: String) throws -> String? {
        if value == "all" { return nil }
        let id = value.hasPrefix("ou_") || value.hasPrefix("on_") ? String(value.dropFirst(3)) : value
        guard !id.isEmpty else { throw APIError.invalid }
        return id
    }

    private func feishuText(_ text: String) throws -> [MessageSegment] {
        var result: [MessageSegment] = []
        var start = text.startIndex
        for match in text.matches(of: #/<at\s+user_id\s*=\s*"([^"<>\s]+)"\s*>[^<>]*</at>/#) {
            if start < match.range.lowerBound { result.append(.text(String(text[start..<match.range.lowerBound]))) }
            result.append(.mention(userID: try feishuMentionID(String(match.1))))
            start = match.range.upperBound
        }
        if start < text.endIndex { result.append(.text(String(text[start...]))) }
        return result
    }

    func feishuDraft(_ body: JSONValue) async throws -> FeishuDraft {
        guard case .string(let type) = body["msg_type"], case .string(let content) = body["content"],
            let value = try? JSONValue.decode(from: Data(content.utf8)), value.objectValue != nil
        else { throw APIError.invalid }
        if type == "text" {
            guard case .string(let text) = value["text"], !text.isEmpty else { throw APIError.invalid }
            return FeishuDraft(segments: try feishuText(text))
        }
        var draft = FeishuDraft()
        var layout = FeishuLayout(type: type)
        if type == "post" {
            let post = value["en_us"] ?? value["zh_cn"] ?? value.objectValue?.keys.sorted().first.flatMap { value[$0] }
            guard let post, case .array(let rows) = post["content"] else { throw APIError.invalid }
            if let title = post["title"] {
                guard case .string(let title) = title else { throw APIError.invalid }
                if !title.isEmpty {
                    layout.title = 0
                    draft.segments.append(.text(title))
                }
            }
            for (index, row) in rows.enumerated() {
                guard case .array(let nodes) = row else { throw APIError.invalid }
                if index > 0 || layout.title != nil { draft.segments.append(.text("\n")) }
                var result: [FeishuLayout.Node] = []
                for node in nodes {
                    guard case .string(let tag) = node["tag"] else { throw APIError.invalid }
                    let (segment, fields) = try await feishuPostNode(node, tag: tag)
                    result.append(.init(index: draft.segments.count, fields: fields))
                    draft.segments.append(segment)
                }
                layout.rows.append(result)
            }
            guard layout.title != nil || layout.rows.contains(where: { !$0.isEmpty }) else { throw APIError.invalid }
        } else {
            let (segment, fields) = try await feishuAttachment(value, type: type)
            layout.rows = [[.init(index: 0, fields: fields)]]
            draft.segments = [segment]
        }
        draft.layout = layout
        return draft
    }

    private func feishuPostNode(_ node: JSONValue, tag: String) async throws -> (MessageSegment, [String: JSONValue]) {
        var fields: [String: JSONValue] = ["tag": .string(tag)]
        switch tag {
        case "text", "a", "code_block", "md":
            guard case .string(let text) = node["text"] else { throw APIError.invalid }
            if tag == "a" {
                guard case .string(let href) = node["href"], !href.isEmpty else { throw APIError.invalid }
                fields["href"] = .string(href)
            }
            fields["style"] = node["style"]
            fields["language"] = node["language"]
            fields["un_escape"] = node["un_escape"]
            return (.text(text), fields)
        case "at":
            guard case .string(let id) = node["user_id"] else { throw APIError.invalid }
            return (.mention(userID: try feishuMentionID(id)), fields)
        case "emotion":
            guard case .string(let emoji) = node["emoji_type"], !emoji.isEmpty else { throw APIError.invalid }
            return (.face(id: emoji, name: emoji), fields)
        case "hr": return (.text("---"), fields)
        case "img", "media":
            let (segment, attachment) = try await feishuAttachment(node, type: tag == "img" ? "image" : "media")
            return (segment, fields.merging(attachment) { _, value in value })
        default: throw APIError.unsupported
        }
    }

    private func feishuAttachment(_ content: JSONValue, type: String) async throws -> (
        MessageSegment, [String: JSONValue]
    ) {
        switch type {
        case "image":
            let (key, upload) = try await feishuUpload(content["image_key"], kind: "image")
            return (.image(upload.asset), ["image_key": .string(key)])
        case "file", "media", "audio", "sticker":
            let kind =
                type == "sticker" && content["file_key"]?.stringValue?.hasPrefix("img_") == true ? "image" : "file"
            let (key, upload) = try await feishuUpload(content["file_key"], kind: kind)
            var fields: [String: JSONValue] = ["file_key": .string(key)]
            switch type {
            case "media":
                if let cover = content["image_key"] {
                    let (coverKey, _) = try await feishuUpload(cover, kind: "image")
                    fields["image_key"] = .string(coverKey)
                }
                fields["duration"] = upload.duration.map { JSONValue($0) }
                return (.video(upload.asset), fields)
            case "audio": return (.record(upload.asset, duration: upload.duration.map { Double($0) / 1000 }), fields)
            case "sticker": return (.image(upload.asset), fields)
            default: return (.file(upload.asset), fields)
            }
        default: throw APIError.unsupported
        }
    }

    func feishuLayout(_ message: Message) throws -> FeishuLayout? {
        guard let formatting = message.formatting, formatting.identifier == FeishuLayout.identifier else {
            return nil
        }
        return try JSONDecoder().decode(FeishuLayout.self, from: formatting.data)
    }

    func feishuWireContent(_ message: Message) async throws -> FeishuWireContent {
        let segments = message.content.filter { !$0.isFeishuReply }
        let layout = try feishuLayout(message)
        if let layout { return try await feishuRender(layout, segments: segments) }
        if segments.count == 1, let segment = segments.first, let asset = segment.botAsset {
            let type: String
            switch segment {
            case .image: type = "image"
            case .record: type = "audio"
            case .video: type = "media"
            default: type = "file"
            }
            return try await feishuRender(
                .init(
                    type: type,
                    rows: [[.init(index: 0, fields: [type == "image" ? "image_key" : "file_key": .string(asset.id)])]]),
                segments: segments)
        }
        guard
            segments.contains(where: { segment in
                if case .face = segment { return true }
                return segment.botAsset != nil
            })
        else {
            var wire = FeishuWireContent(type: "text")
            let reserved = Set(segments.plainText.matches(of: /@_user_[0-9]+/).map { String($0.output) })
            var text = ""
            for segment in segments {
                if case .mention(let id) = segment {
                    text += wire.mention(id, post: false, reserved: reserved)
                } else {
                    text += segment.textPreview
                }
            }
            wire.body = ["text": .string(text)]
            return wire
        }
        var wire = FeishuWireContent(type: "post")
        var rows: [JSONValue] = []
        var inline: [JSONValue] = []
        for segment in segments {
            switch segment {
            case .image(let asset), .video(let asset):
                if !inline.isEmpty {
                    rows.append(.array(inline))
                    inline.removeAll(keepingCapacity: true)
                }
                let image: Bool = if case .image = segment { true } else { false }
                rows.append([["tag": image ? "img" : "media", image ? "image_key" : "file_key": .string(asset.id)]])
                wire.resources[asset.id] = (image ? "image" : "file", asset)
            case .record(let asset, _), .file(let asset):
                inline.append(["tag": "a", "text": .string(asset.name), "href": .string(await media.url(for: asset))])
            case .mention(let id): inline.append(["tag": "at", "user_id": .string(wire.mention(id, post: true))])
            case .face(let id, _): inline.append(["tag": "emotion", "emoji_type": .string(id)])
            default: inline.append(["tag": "text", "text": .string(segment.textPreview)])
            }
        }
        if !inline.isEmpty { rows.append(.array(inline)) }
        wire.body = ["title": "", "content": .array(rows)]
        return wire
    }

    private func feishuRender(_ layout: FeishuLayout, segments: [MessageSegment]) async throws -> FeishuWireContent {
        var wire = FeishuWireContent(type: layout.type)
        var rows: [JSONValue] = []
        for row in layout.rows {
            var nodes: [JSONValue] = []
            for node in row {
                guard segments.indices.contains(node.index) else { throw APIError.internalError }
                let segment = segments[node.index]
                var fields = node.fields
                switch segment {
                case .text(let text) where fields["tag"] != "hr": fields["text"] = .string(text)
                case .mention(let id): fields["user_id"] = .string(wire.mention(id, post: true))
                case .face(let emoji, _): fields["emoji_type"] = .string(emoji)
                case .image(let asset), .file(let asset), .video(let asset), .record(let asset, _):
                    if let key = fields["file_key"]?.stringValue, layout.type != "sticker" {
                        wire.resources[key] = ("file", asset)
                        if layout.type == "file" || layout.type == "media" { fields["file_name"] = .string(asset.name) }
                    }
                    if let key = fields["image_key"]?.stringValue {
                        if case .video = segment {
                            let (_, cover) = try await feishuUpload(.string(key), kind: "image")
                            wire.resources[key] = ("image", cover.asset)
                        } else {
                            wire.resources[key] = ("image", asset)
                        }
                    }
                    if case .record(_, let seconds?) = segment, seconds.isFinite,
                        (0...Double(Int32.max)).contains(seconds * 1000)
                    {
                        fields["duration"] = JSONValue(Int((seconds * 1000).rounded()))
                    }
                default: break
                }
                nodes.append(.object(fields))
            }
            rows.append(.array(nodes))
        }
        if layout.type == "post" {
            let title = layout.title.flatMap { segments.indices.contains($0) ? segments[$0].textPreview : nil } ?? ""
            wire.body = ["title": .string(title), "content": .array(rows)]
        } else {
            guard let body = rows.first?[0] else { throw APIError.internalError }
            wire.body = body
        }
        return wire
    }
}
