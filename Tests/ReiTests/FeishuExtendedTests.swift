import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("Feishu IM v1 SDK contracts")
struct FeishuExtendedTests {
    private struct Client {
        let api: BotAPI
        let authorization: String

        static func connect(_ id: String, store: ReiStore, media: MediaService) async throws -> Self {
            var settings = ConnectionSettings(transport: .botAPI, accessToken: "test-secret")
            settings.applicationID = "cli_" + id
            let api = BotAPI(
                kind: .feishu, selfID: id, platform: PlatformService(store: store), media: media, settings: settings)
            await api.configureResourceEndpoint(host: "127.0.0.1", port: 5700)
            let token = await api.response(
                to: HTTPRequest(
                    method: "POST", path: "/open-apis/auth/v3/tenant_access_token/internal", query: [:],
                    headers: HTTPHeaders([("Content-Type", "application/json")]),
                    body: try JSONValue.object(["app_id": .string(settings.applicationID), "app_secret": "test-secret"])
                        .encoded()))
            try #require(token.status == 200)
            let auth = try #require(JSONValue.decode(from: token.body)["tenant_access_token"]?.stringValue)
            return Self(api: api, authorization: "Bearer " + auth)
        }

        func request(_ method: String, _ route: String, _ query: [String: String] = [:], body: JSONValue? = nil)
            async throws -> HTTPResponse
        {
            await api.response(
                to: HTTPRequest(
                    method: method, path: "/open-apis/im/v1/" + route, query: query,
                    headers: HTTPHeaders([("Authorization", authorization), ("Content-Type", "application/json")]),
                    body: try body?.encoded() ?? Data()))
        }

        func data(_ method: String, _ route: String, _ query: [String: String] = [:], body: JSONValue? = nil)
            async throws -> JSONValue
        {
            let response = try await request(method, route, query, body: body)
            let value = try JSONValue.decode(from: response.body)
            try #require(response.status == 200 && value["code"] == 0, "\(method) \(route): \(value)")
            return try #require(value["data"])
        }

        func send(
            _ type: String, _ content: JSONValue, replyingTo parent: String? = nil, thread: Bool? = nil
        ) async throws -> JSONValue {
            var body: [String: JSONValue] = ["msg_type": .string(type), "content": .string(try content.jsonText())]
            if let thread { body["reply_in_thread"] = .bool(thread) }
            if let parent { return try await data("POST", "messages/\(parent)/reply", body: .object(body)) }
            body["receive_id"] = "oc_studio"
            return try await data("POST", "messages", ["receive_id_type": "chat_id"], body: .object(body))
        }

        func upload(_ kind: String, _ name: String, bytes: Data, fields: [(String, String)]) async throws -> JSONValue {
            let boundary = UUID().uuidString
            var body = Data()
            for (field, value) in fields {
                body.append(
                    Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\n\r\n\(value)\r\n".utf8))
            }
            body.append(
                Data(
                    "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(kind)\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
                        .utf8))
            body.append(bytes)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            let response = await api.response(
                to: HTTPRequest(
                    method: "POST", path: "/open-apis/im/v1/\(kind)s", query: [:],
                    headers: HTTPHeaders([
                        ("Authorization", authorization), ("Content-Type", "multipart/form-data; boundary=\(boundary)"),
                    ]), body: body))
            try #require(response.status == 200)
            return try #require(JSONValue.decode(from: response.body)["data"]?[kind + "_key"])
        }
    }

    private struct Fixture {
        let directory: URL
        let store: ReiStore
        let media: MediaService
        let client: Client

        static func start(persistent: Bool = false) async throws -> Self {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let assets = try AssetStore(directory: directory)
            let store = try persistent ? ReiStore(path: directory.appendingPathComponent("rei.store").path) : ReiStore()
            let media = MediaService(assetStore: assets, store: store)
            for (id, name) in [("robot", "Studio Bot"), ("alice", "Alice"), ("other", "Other Bot")] {
                try await store.save(User(id: id, name: name))
            }
            try await store.save(Group(id: "studio", name: "Studio"))
            for id in ["robot", "alice"] { try await store.save(GroupMember(groupID: "studio", userID: id)) }
            return Self(
                directory: directory, store: store, media: media,
                client: try await Client.connect("robot", store: store, media: media))
        }

        func close() { try? FileManager.default.removeItem(at: directory) }

        func stored(_ wire: JSONValue) async throws -> Message {
            let id = try #require(wire["message_id"]?.stringValue)
            return try #require(try await store.message(id: String(id.dropFirst(3))))
        }
    }

    private func content(_ message: JSONValue) throws -> JSONValue {
        try JSONValue.decode(from: Data(try #require(message["body"]?["content"]?.stringValue).utf8))
    }

    @Test("Lark text mentions and NoneBot event and reply identities round trip independently")
    func textMentionsAndReply() async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        let client = fixture.client
        let text = #"📌 <at user_id="ou_alice">Alice</at> mail@example.org <@123> <at user_id="all"></at>"#
        let root = try await client.send("text", ["text": .string(text)])
        let rootID = try #require(root["message_id"]?.stringValue)
        let stored = try await fixture.stored(root)
        #expect(
            stored.content == [
                .text("📌 "), .mention(userID: "alice"), .text(" mail@example.org <@123> "), .mention(userID: nil),
            ])
        let quoted = try await client.data("GET", "messages/\(rootID)")["items"]?[0]
        #expect(quoted == root)
        #expect(try content(root) == ["text": "📌 @_user_1 mail@example.org <@123> @_all"])
        #expect(
            root["mentions"] == [
                ["key": "@_user_1", "id": "ou_alice", "id_type": "open_id", "name": "Alice", "tenant_key": "rei"]
            ])
        #expect(root["sender"]?["id"] == "cli_robot" && root["sender"]?["id_type"] == "app_id")
        let event = try #require(
            await client.api.encode(event: DomainEvent(selfID: "robot", payload: .message(stored))).first?.payload[
                "event"]?["message"])
        #expect(event["mentions"]?[0]?["id"] == ["open_id": "ou_alice", "user_id": "alice", "union_id": "on_alice"])
        #expect(event["mentions"]?[0]?["id_type"] == nil)
        #expect(event["content"] == root["body"]?["content"])

        let reply = try await client.send("text", ["text": "First reply"], replyingTo: rootID)
        let parentID = try #require(reply["message_id"]?.stringValue)
        let nested = try await client.send("text", ["text": "Nested reply"], replyingTo: parentID)
        let id = try #require(nested["message_id"]?.stringValue)
        #expect(nested["root_id"] == root["message_id"] && nested["parent_id"] == reply["message_id"])
        #expect(reply["thread_id"] == nil && nested["thread_id"] == nil)
        let edit = try await client.data(
            "PUT", "messages/\(id)", body: ["msg_type": "text", "content": #"{"text":"Revised"}"#])
        #expect(
            edit["updated"] == true && edit["root_id"] == root["message_id"] && edit["parent_id"] == reply["message_id"]
        )
        #expect(edit["thread_id"] == nil)
        #expect(try content(edit) == ["text": "Revised"])
    }

    @Test(
        "Localized NoneBot posts keep their title, rows, rich nodes, mentions, media and cover through REST and forwarding"
    )
    func mixedPost() async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        let client = fixture.client
        let imageBytes = Data([1, 3, 5])
        let videoBytes = Data([2, 4, 6])
        let image = try await client.upload(
            "image", "picture.png", bytes: imageBytes, fields: [("image_type", "message")])
        let cover = try await client.upload("image", "cover.png", bytes: Data([8]), fields: [("image_type", "message")])
        let video = try await client.upload(
            "file", "clip.mp4", bytes: videoBytes,
            fields: [("file_type", "mp4"), ("file_name", "clip.mp4"), ("duration", "2000")])
        let assetNode: JSONValue = ["tag": "img", "image_key": image]
        let videoNode: JSONValue = ["tag": "media", "file_key": video, "image_key": cover]
        let text: JSONValue = ["tag": "text", "text": " /explain this", "style": ["bold"]]
        let link: JSONValue = ["tag": "a", "href": "https://example.com", "text": "docs"]
        let code: JSONValue = ["tag": "code_block", "language": "PYTHON", "text": "print(1)\n"]
        let post: JSONValue = [
            "title": "Release",
            "content": [
                [["tag": "at", "user_id": "ou_alice"], text], [assetNode], [],
                [link, ["tag": "emotion", "emoji_type": "SMILE"]], [code], [videoNode],
            ],
        ]
        let sent = try await client.send("post", ["zh_cn": post])
        let stored = try await fixture.stored(sent)
        #expect(stored.content.mentions == ["alice"])
        #expect(stored.content.plainText.hasPrefix("Release\n /explain this"))
        #expect(stored.content.compactMap(\.botAsset).map(\.name) == ["picture.png", "clip.mp4"])
        let expected: JSONValue = [
            "title": "Release",
            "content": [
                [["tag": "at", "user_id": "@_user_1"], text], [assetNode], [],
                [link, ["tag": "emotion", "emoji_type": "SMILE"]], [code],
                [["tag": "media", "file_key": video, "image_key": cover, "duration": 2000]],
            ],
        ]
        #expect(sent["msg_type"] == "post" && sent["mentions"]?[0]?["id"] == "ou_alice")
        #expect(try content(sent) == expected)
        let id = try #require(sent["message_id"]?.stringValue)
        let fresh = try await Client.connect("robot", store: fixture.store, media: fixture.media)
        let fetched = try #require(try await fresh.data("GET", "messages/\(id)")["items"]?[0])
        #expect(try content(fetched) == expected)
        let forwarded = try await fresh.data(
            "POST", "messages/\(id)/forward", ["receive_id_type": "open_id"], body: ["receive_id": "ou_alice"])
        #expect(
            forwarded["message_id"] != sent["message_id"] && forwarded["chat_id"] == "oc_p2p_alice"
                && forwarded["parent_id"] == nil)
        #expect(try content(forwarded) == expected)
        for (key, kind, bytes) in [
            (image, "image", imageBytes), (video, "file", videoBytes), (cover, "image", Data([8])),
        ] {
            let resource = "messages/\(id)/resources/" + (try #require(key.stringValue))
            let download = try await fresh.request("GET", resource, ["type": kind])
            #expect(download.status == 200 && download.body == bytes)
            #expect(try await fresh.request("GET", resource).status == 400)
            #expect(
                try await fresh.request("GET", resource, ["type": kind == "image" ? "file" : "image"]).status == 404)
        }
    }

    @Test("Operator attachments arrive as native post nodes and NoneBot can quote their message")
    func operatorPost() async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        let client = fixture.client
        let image = try #require(await fixture.media.store(data: Data([1]), name: "image.png", mimeType: "image/png"))
        let video = try #require(await fixture.media.store(data: Data([2]), name: "video.mp4", mimeType: "video/mp4"))
        let file = try #require(await fixture.media.store(data: Data([3]), name: "report.txt"))
        let stored = try await fixture.store.append(
            Message(
                scene: .group, peerID: "studio", senderID: "alice", selfID: "robot",
                content: [.mention(userID: "robot"), .text(" /explain"), .image(image), .video(video), .file(file)],
                direction: .outgoing))
        let event = try #require(
            await client.api.encode(event: DomainEvent(selfID: "robot", payload: .message(stored))).first?.payload[
                "event"]?["message"])
        #expect(event["message_type"] == "post" && event["mentions"]?[0]?["id"]?["open_id"] == "ou_robot")
        let post = try JSONValue.decode(from: Data(try #require(event["content"]?.stringValue).utf8))
        #expect(post["content"]?[0] == [["tag": "at", "user_id": "@_user_1"], ["tag": "text", "text": " /explain"]])
        #expect(post["content"]?[1] == [["tag": "img", "image_key": .string(image.id)]])
        #expect(post["content"]?[2] == [["tag": "media", "file_key": .string(video.id)]])
        let attachment = try #require(post["content"]?[3]?[0])
        #expect(attachment["tag"] == "a" && attachment["text"] == "report.txt")
        let url = try #require(attachment["href"]?.stringValue.flatMap { URLComponents(string: $0) })
        let token = url.queryItems?.first(where: { $0.name == "token" })?.value
        #expect(await client.api.resource(id: file.id, token: token)?.data == Data([3]))
        let route = "messages/om_\(stored.id)"
        let rest = try #require(try await client.data("GET", route, ["user_id_type": "union_id"])["items"]?[0])
        #expect(rest["sender"]?["id"] == "on_alice" && rest["mentions"]?[0]?["id"] == "ou_robot")
        let restRows = try #require(try content(rest)["content"]?.arrayValue)
        let eventRows = try #require(post["content"]?.arrayValue)
        #expect(restRows.prefix(3) == eventRows.prefix(3))
    }

    @Test("Malformed rich nodes and unknown resources leave an edit and its reply intact")
    func invalidEdit() async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        let client = fixture.client
        let root = try await client.send("text", ["text": "Parent"])
        let rootID = try #require(root["message_id"]?.stringValue)
        let reply = try await client.send(
            "post", ["en_us": ["title": "Title", "content": [[["tag": "text", "text": "Keep this"]]]]],
            replyingTo: rootID)
        let id = try #require(reply["message_id"]?.stringValue)
        let path = "messages/\(id)"
        for (node, status): (JSONValue, Int) in [
            (["tag": "at"], 400), (["tag": "img", "image_key": "absent"], 404),
            (["tag": "file", "file_key": "absent"], 501),
        ] {
            let post: JSONValue = ["en_us": ["content": [[["tag": "text", "text": "Partial"], node]]]]
            #expect(
                try await client.request(
                    "PUT", path, body: ["msg_type": "post", "content": .string(try post.jsonText())]
                ).status == status)
        }
        let result = try #require(try await client.data("GET", path)["items"]?[0])
        #expect(result["updated"] == false && result["parent_id"] == .string(rootID))
        let currentContent = try content(result)
        let originalContent = try content(reply)
        #expect(result["msg_type"] == "post")
        #expect(currentContent == originalContent)
    }

    @Test("Resource keys belong to the uploading application or the visible message containing the attachment")
    func resourceScope() async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        let client = fixture.client
        let bytes = Data("Meeting notes".utf8)
        let key = try await client.upload(
            "file", "notes.txt", bytes: bytes, fields: [("file_type", "stream"), ("file_name", "notes.txt")])
        let keyText = try #require(key.stringValue)
        let other = try await Client.connect("other", store: fixture.store, media: fixture.media)
        #expect(try await client.request("GET", "files/\(keyText)").body == bytes)
        #expect(try await client.request("GET", "images/\(keyText)").status == 404)
        #expect(try await other.request("GET", "files/\(keyText)").status == 404)
        let avatar = try await client.upload("image", "avatar.png", bytes: bytes, fields: [("image_type", "avatar")])
        #expect(try await client.request("GET", "images/" + (try #require(avatar.stringValue))).status == 404)
        let sent = try await client.send("file", ["file_key": key])
        let id = try #require(sent["message_id"]?.stringValue)
        #expect(try content(sent) == ["file_key": key, "file_name": "notes.txt"])
        #expect(try await other.request("GET", "messages/\(id)/resources/\(keyText)", ["type": "file"]).status == 404)
        let unrelated = try await client.send("text", ["text": "Hello"])
        let unrelatedID = try #require(unrelated["message_id"]?.stringValue)
        #expect(
            try await client.request("GET", "messages/\(unrelatedID)/resources/\(keyText)", ["type": "file"]).status
                == 404)

        let attached = try #require(await fixture.media.store(data: bytes, name: "operator.txt"))
        let userMessage = try await fixture.store.append(
            Message(
                scene: .group, peerID: "studio", senderID: "alice", selfID: "robot", content: [.file(attached)],
                direction: .outgoing))
        let path = "messages/om_\(userMessage.id)/resources/\(attached.id)"
        #expect(try await client.request("GET", path, ["type": "file"]).body == bytes)
        #expect(try await client.request("GET", "files/\(attached.id)").status == 404)
        _ = try await client.data("DELETE", "messages/\(id)")
        #expect(
            try await client.request(
                "POST", "messages/\(id)/forward", ["receive_id_type": "open_id"], body: ["receive_id": "ou_alice"]
            ).status == 404)
        #expect(try await client.request("GET", "messages/\(id)/resources/\(keyText)", ["type": "file"]).status == 404)
    }

    @Test(
        "Backdated history resumes within tied creation times after the cursor message is recalled",
        arguments: [false, true])
    func backdatedHistory(descending: Bool) async throws {
        let fixture = try await Fixture.start(persistent: true)
        defer { fixture.close() }
        let tie = Date(timeIntervalSince1970: 42.25)
        func append(_ id: String, offset: TimeInterval = 0) async throws {
            _ = try await fixture.store.append(
                Message(
                    id: id, scene: .group, peerID: "studio", senderID: "alice", selfID: "robot", content: [.text(id)],
                    time: tie.addingTimeInterval(offset), direction: .outgoing))
        }
        try await append("later", offset: 0.0004)
        try await append("tie-first")
        try await append("earlier", offset: -0.0002)
        try await append("tie-second")
        try await append("tie-third")

        var query = [
            "container_id_type": "chat", "container_id": "oc_studio",
            "sort_type": descending ? "ByCreateTimeDesc" : "ByCreateTimeAsc", "page_size": "2",
        ]
        let first = try await fixture.client.data("GET", "messages", query)
        #expect(
            first["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue }
                == (descending ? ["om_later", "om_tie-third"] : ["om_earlier", "om_tie-first"]))
        let anchor = try #require(
            try await fixture.store.recallMessage(id: descending ? "tie-third" : "tie-first", by: "alice"))
        let oldCursor: JSONValue = [
            "path": "/open-apis/im/v1/messages",
            "query": .object(query.filter { $0.key != "page_size" }.mapValues(JSONValue.string)),
            "position": JSONValue(anchor.seq),
        ]
        var oldQuery = query
        oldQuery["page_token"] = try oldCursor.encoded().base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        query["page_token"] = try #require(first["page_token"]?.stringValue)
        try await append("behind-cursor", offset: descending ? 0.0001 : -0.0001)
        try await append("ahead-of-cursor", offset: descending ? -0.0001 : 0.0001)

        let second = try await fixture.client.data("GET", "messages", query)
        #expect(
            second["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue }
                == (descending ? ["om_tie-second", "om_tie-first"] : ["om_tie-second", "om_tie-third"]))
        let resumedFromOldCursor = try await fixture.client.data("GET", "messages", oldQuery)
        #expect(resumedFromOldCursor["items"] == second["items"])
        query["page_token"] = try #require(second["page_token"]?.stringValue)
        let last = try await fixture.client.data("GET", "messages", query)
        #expect(
            last["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue } == [
                "om_ahead-of-cursor", descending ? "om_earlier" : "om_later",
            ])
        #expect(last["has_more"] == false && last["page_token"] == nil)
    }

    @Test(
        "History uses an exclusive scoped cursor, filters Unix seconds, and omits the terminal token",
        arguments: [false, true])
    func history(descending: Bool) async throws {
        let fixture = try await Fixture.start()
        defer { fixture.close() }
        for seconds in 10...15 {
            _ = try await fixture.store.append(
                Message(
                    id: "row-\(seconds)", scene: .group, peerID: "studio", senderID: "alice", selfID: "robot",
                    content: [.text("Row \(seconds)")], time: Date(timeIntervalSince1970: Double(seconds)),
                    direction: .outgoing))
        }
        let client = fixture.client
        _ = try await fixture.store.recallMessage(id: "row-12", by: "alice")
        var query = [
            "container_id_type": "chat", "container_id": "oc_studio", "page_size": "2", "start_time": "11",
            "end_time": "14", "sort_type": descending ? "ByCreateTimeDesc" : "ByCreateTimeAsc",
        ]
        let first = try await client.data("GET", "messages", query)
        #expect(first["has_more"] == true)
        #expect(
            first["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue }
                == (descending ? ["om_row-14", "om_row-13"] : ["om_row-11", "om_row-13"]))
        query["page_token"] = try #require(first["page_token"]?.stringValue)
        let last = try await client.data("GET", "messages", query)
        #expect(
            last["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue }
                == (descending ? ["om_row-11"] : ["om_row-14"]))
        #expect(last["has_more"] == false && last["page_token"] == nil)
        query["sort_type"] = descending ? "ByCreateTimeAsc" : "ByCreateTimeDesc"
        #expect(try await client.request("GET", "messages", query).status == 400)
        query["page_token"] = "invalid"
        #expect(try await client.request("GET", "messages", query).status == 400)
    }

    private func historyIDs(_ data: JSONValue) -> [String] {
        data["items"]?.arrayValue?.compactMap { $0["message_id"]?.stringValue } ?? []
    }

    @Test("Topics correlate root, parent, and thread IDs across REST, gateway, pagination, and restart")
    func threadLifecycle() async throws {
        let fixture = try await Fixture.start(persistent: true)
        defer { fixture.close() }
        let client = fixture.client
        let root = try await client.send("text", ["text": "Topic root"])
        let rootID = try #require(root["message_id"]?.stringValue)
        let first = try await client.send("text", ["text": "First"], replyingTo: rootID, thread: true)
        let firstID = try #require(first["message_id"]?.stringValue)
        let threadID = try #require(first["thread_id"]?.stringValue)
        #expect(threadID.hasPrefix("omt_"))
        #expect(threadID == "omt_" + String(rootID.dropFirst(3)))
        #expect(first["root_id"] == .string(rootID) && first["parent_id"] == .string(rootID))
        let fetchedRoot = try #require(try await client.data("GET", "messages/\(rootID)")["items"]?[0])
        #expect(
            fetchedRoot["thread_id"] == .string(threadID) && fetchedRoot["parent_id"] == nil
                && fetchedRoot["root_id"] == nil)
        let editedRoot = try await client.data(
            "PUT", "messages/\(rootID)", body: ["msg_type": "text", "content": #"{"text":"Topic root revised"}"#])
        #expect(editedRoot["thread_id"] == .string(threadID) && editedRoot["parent_id"] == nil)
        #expect(try content(editedRoot) == ["text": "Topic root revised"])

        let second = try await client.send("text", ["text": "Second"], replyingTo: firstID)
        let secondID = try #require(second["message_id"]?.stringValue)
        #expect(
            second["thread_id"] == .string(threadID) && second["root_id"] == .string(rootID)
                && second["parent_id"] == .string(rootID))
        let third = try await client.send("text", ["text": "Third"], replyingTo: rootID)
        let thirdID = try #require(third["message_id"]?.stringValue)
        #expect(third["thread_id"] == .string(threadID))
        let fourth = try await client.data(
            "POST", "messages/\(secondID)/reply",
            body: [
                "msg_type": .string("text"), "content": .string(#"{"text":"Fourth"}"#), "reply_in_thread": "true",
            ])
        let fourthID = try #require(fourth["message_id"]?.stringValue)
        #expect(
            fourth["thread_id"] == .string(threadID) && fourth["root_id"] == .string(rootID)
                && fourth["parent_id"] == .string(rootID))

        let edited = try await client.data(
            "PUT", "messages/\(firstID)", body: ["msg_type": "text", "content": #"{"text":"First revised"}"#])
        #expect(edited["thread_id"] == .string(threadID) && edited["root_id"] == .string(rootID))
        #expect(try content(edited) == ["text": "First revised"])

        let stored = try await fixture.stored(second)
        let frame = try #require(
            await client.api.encode(event: DomainEvent(selfID: "robot", payload: .message(stored))).first)
        #expect(frame.eventName == "im.message.receive_v1" && frame.payload["schema"] == "2.0")
        let event = try #require(frame.payload["event"]?["message"])
        #expect(event["thread_id"] == .string(threadID) && event["root_id"] == .string(rootID))
        #expect(event["parent_id"] == .string(rootID))

        let chat = try await client.data(
            "GET", "messages", ["container_id_type": "chat", "container_id": "oc_studio", "page_size": "50"])
        #expect(historyIDs(chat) == [rootID])

        var query = ["container_id_type": "thread", "container_id": threadID, "page_size": "2"]
        let page1 = try await client.data("GET", "messages", query)
        #expect(historyIDs(page1) == [rootID, firstID])
        #expect(page1["has_more"] == true)
        query["page_token"] = try #require(page1["page_token"]?.stringValue)
        let page2 = try await client.data("GET", "messages", query)
        #expect(historyIDs(page2) == [secondID, thirdID])
        #expect(page2["has_more"] == true)
        query["page_token"] = try #require(page2["page_token"]?.stringValue)
        let page3 = try await client.data("GET", "messages", query)
        #expect(historyIDs(page3) == [fourthID])
        #expect(page3["has_more"] == false && page3["page_token"] == nil)

        let descending = try await client.data(
            "GET", "messages",
            [
                "container_id_type": "thread", "container_id": threadID, "page_size": "50",
                "sort_type": "ByCreateTimeDesc",
            ])
        #expect(historyIDs(descending) == [fourthID, thirdID, secondID, firstID, rootID])

        _ = try await fixture.store.recallMessage(id: String(firstID.dropFirst(3)), by: "robot")
        query["page_token"] = try #require(page1["page_token"]?.stringValue)
        let resumed = try await client.data("GET", "messages", query)
        #expect(historyIDs(resumed) == [secondID, thirdID])
        let remaining = try await client.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"])
        #expect(historyIDs(remaining) == [rootID, secondID, thirdID, fourthID])

        #expect(
            try await client.request(
                "GET", "messages",
                ["container_id_type": "thread", "container_id": threadID, "start_time": "1"]
            ).status == 400)
        #expect(
            try await client.request(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "51"]
            ).status == 400)
        #expect(
            try await client.request("GET", "messages", ["container_id_type": "thread", "container_id": "thread"])
                .status == 400)
        #expect(
            try await client.request("GET", "messages", ["container_id_type": "thread", "container_id": "omt_missing"])
                .status == 404)
        #expect(
            try await client.request(
                "GET", "messages",
                [
                    "container_id_type": "chat", "container_id": "oc_studio",
                    "page_token": try #require(page1["page_token"]?.stringValue),
                ]
            ).status == 400)

        let fresh = try await Client.connect("robot", store: fixture.store, media: fixture.media)
        let freshRoot = try #require(try await fresh.data("GET", "messages/\(rootID)")["items"]?[0])
        let freshSecond = try #require(try await fresh.data("GET", "messages/\(secondID)")["items"]?[0])
        #expect(freshRoot["thread_id"] == .string(threadID) && freshRoot["parent_id"] == nil)
        #expect(freshSecond["thread_id"] == .string(threadID) && freshSecond["parent_id"] == .string(rootID))
        let restarted = try await fresh.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"])
        #expect(historyIDs(restarted) == [rootID, secondID, thirdID, fourthID])
        let restartedChat = try await fresh.data(
            "GET", "messages", ["container_id_type": "chat", "container_id": "oc_studio", "page_size": "50"])
        #expect(historyIDs(restartedChat) == [rootID])

        _ = try await fixture.store.recallMessage(id: String(rootID.dropFirst(3)), by: "robot")
        let withoutRoot = try await fresh.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"])
        #expect(historyIDs(withoutRoot) == [secondID, thirdID, fourthID])
        #expect(try await fresh.request("GET", "messages/\(rootID)").status == 404)
    }

    @Test("Topic history requires membership and does not leak across topics or apps")
    func threadPermissions() async throws {
        let fixture = try await Fixture.start(persistent: true)
        defer { fixture.close() }
        let client = fixture.client
        let direct = try await client.data(
            "POST", "messages", ["receive_id_type": "open_id"],
            body: [
                "receive_id": "ou_alice", "msg_type": "text", "content": .string(#"{"text":"Direct"}"#),
            ])
        let directID = try #require(direct["message_id"]?.stringValue)
        #expect(
            try await client.request(
                "POST", "messages/\(directID)/reply",
                body: [
                    "msg_type": .string("text"), "content": .string(#"{"text":"Topic"}"#), "reply_in_thread": true,
                ]
            ).status == 400)
        let rootA = try await client.send("text", ["text": "Root A"])
        let rootAID = try #require(rootA["message_id"]?.stringValue)
        let replyA = try await client.send("text", ["text": "Reply A"], replyingTo: rootAID, thread: true)
        let replyAID = try #require(replyA["message_id"]?.stringValue)
        let threadA = try #require(replyA["thread_id"]?.stringValue)
        let rootB = try await client.send("text", ["text": "Root B"])
        let rootBID = try #require(rootB["message_id"]?.stringValue)
        let replyB = try await client.send("text", ["text": "Reply B"], replyingTo: rootBID, thread: true)
        let replyBID = try #require(replyB["message_id"]?.stringValue)
        let threadB = try #require(replyB["thread_id"]?.stringValue)
        #expect(threadA != threadB)

        let historyA = try await client.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadA, "page_size": "50"])
        let historyB = try await client.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadB, "page_size": "50"])
        #expect(historyIDs(historyA) == [rootAID, replyAID])
        #expect(historyIDs(historyB) == [rootBID, replyBID])
        let tokenA = try #require(
            try await client.data(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadA, "page_size": "1"]
            )["page_token"]?.stringValue)
        #expect(
            try await client.request(
                "GET", "messages",
                ["container_id_type": "thread", "container_id": threadB, "page_token": tokenA]
            ).status == 400)

        try await fixture.store.removeMember(groupID: "studio", userID: "robot")
        #expect(
            try await client.request(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadA]
            ).status == 403)
        #expect(
            try await client.request("GET", "messages", ["container_id_type": "chat", "container_id": "oc_studio"])
                .status == 403)
        try await fixture.store.save(GroupMember(groupID: "studio", userID: "robot"))
        #expect(
            try await client.request(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadA]
            ).status == 200)

        try await fixture.store.save(GroupMember(groupID: "studio", userID: "other"))
        let other = try await Client.connect("other", store: fixture.store, media: fixture.media)
        #expect(
            try await other.request(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadA]
            ).status == 404)
    }

    @Test("Concurrent first topic replies share one deterministic root index")
    func concurrentThreadStart() async throws {
        let fixture = try await Fixture.start(persistent: true)
        defer { fixture.close() }
        let root = try await fixture.client.send("text", ["text": "Concurrent root"])
        let rootID = try #require(root["message_id"]?.stringValue)
        async let left = fixture.client.send("text", ["text": "Left"], replyingTo: rootID, thread: true)
        async let right = fixture.client.send("text", ["text": "Right"], replyingTo: rootID, thread: true)
        let (first, second) = try await (left, right)
        let firstID = try #require(first["message_id"]?.stringValue)
        let secondID = try #require(second["message_id"]?.stringValue)
        let expected = "omt_" + String(rootID.dropFirst(3))
        #expect(first["thread_id"] == .string(expected) && second["thread_id"] == .string(expected))

        let topic = try await fixture.client.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": expected, "page_size": "50"])
        #expect(Set(historyIDs(topic)) == Set([rootID, firstID, secondID]))
        #expect(historyIDs(topic).count == 3)
        let fresh = try await Client.connect("robot", store: fixture.store, media: fixture.media)
        let restarted = try await fresh.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": expected, "page_size": "50"])
        #expect(Set(historyIDs(restarted)) == Set([rootID, firstID, secondID]))
    }

    @Test("Rich topic posts keep nodes, layout, and thread metadata through edits and restart")
    func threadRichPost() async throws {
        let fixture = try await Fixture.start(persistent: true)
        defer { fixture.close() }
        let client = fixture.client
        let root = try await client.send("text", ["text": "Post topic"])
        let rootID = try #require(root["message_id"]?.stringValue)
        let image = try await client.upload(
            "image", "topic.png", bytes: Data([1, 3, 5]), fields: [("image_type", "message")])
        let text: JSONValue = ["tag": "text", "text": " hello"]
        let post: JSONValue = [
            "title": "Topic",
            "content": [
                [["tag": "at", "user_id": "ou_alice"], text], [["tag": "img", "image_key": image]],
                [["tag": "emotion", "emoji_type": "SMILE"]],
            ],
        ]
        let sent = try await client.send("post", ["zh_cn": post], replyingTo: rootID, thread: true)
        let id = try #require(sent["message_id"]?.stringValue)
        let threadID = try #require(sent["thread_id"]?.stringValue)
        let expected: JSONValue = [
            "title": "Topic",
            "content": [
                [["tag": "at", "user_id": "@_user_1"], text], [["tag": "img", "image_key": image]],
                [["tag": "emotion", "emoji_type": "SMILE"]],
            ],
        ]
        #expect(sent["mentions"]?[0]?["id"] == "ou_alice" && sent["root_id"] == .string(rootID))
        #expect(try content(sent) == expected)
        let chat = try await client.data(
            "GET", "messages", ["container_id_type": "chat", "container_id": "oc_studio", "page_size": "50"])
        #expect(historyIDs(chat) == [rootID])
        let topic = try await client.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"])
        #expect(historyIDs(topic) == [rootID, id])
        #expect(try content(try #require(topic["items"]?[1])) == expected)

        let replacement: JSONValue = [
            "en_us": [
                "title": "Revised",
                "content": [[["tag": "text", "text": " updated"], ["tag": "emotion", "emoji_type": "THUMBSUP"]]],
            ]
        ]
        let updated = try await client.data(
            "PUT", "messages/\(id)",
            body: ["msg_type": .string("post"), "content": .string(try replacement.jsonText())])
        let expectedUpdate: JSONValue = [
            "title": "Revised",
            "content": [[["tag": "text", "text": " updated"], ["tag": "emotion", "emoji_type": "THUMBSUP"]]],
        ]
        #expect(updated["thread_id"] == .string(threadID) && updated["root_id"] == .string(rootID))
        #expect(try content(updated) == expectedUpdate)

        let fresh = try await Client.connect("robot", store: fixture.store, media: fixture.media)
        let fetched = try #require(try await fresh.data("GET", "messages/\(id)")["items"]?[0])
        #expect(fetched["thread_id"] == .string(threadID))
        #expect(try content(fetched) == expectedUpdate)
        let restarted = try await fresh.data(
            "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"])
        #expect(historyIDs(restarted) == [rootID, id])
        #expect(try content(try #require(restarted["items"]?[1])) == expectedUpdate)
        let stored = try await fixture.stored(updated)
        let event = try #require(
            await fresh.api.encode(event: DomainEvent(selfID: "robot", payload: .message(stored))).first?.payload[
                "event"]?["message"])
        #expect(event["thread_id"] == .string(threadID) && event["root_id"] == .string(rootID))
        let eventContent = try JSONValue.decode(
            from: Data(try #require(event["content"]?.stringValue).utf8))
        #expect(eventContent == expectedUpdate)

        _ = try await fixture.store.recallMessage(id: String(id.dropFirst(3)), by: "robot")
        let rootAfterRecall = try #require(try await fresh.data("GET", "messages/\(rootID)")["items"]?[0])
        #expect(rootAfterRecall["thread_id"] == nil)
        #expect(
            try await fresh.request(
                "GET", "messages", ["container_id_type": "thread", "container_id": threadID, "page_size": "50"]
            ).status == 404)
    }
}
