import CryptoKit
import Foundation
import ReiCore
import ReiTransport
import Synchronization

struct QQUploadPlan: Sendable {
    static let blockSize = 4 * 1024 * 1024
    static let lifetime: TimeInterval = 600
    let id = UUID().uuidString.lowercased()
    let chat: Chat
    let kind: QQFileKind
    let name: String
    let size: Int
    let md5: String
    let sha1: String
    let prefixMD5: String
    let expires: Date

    init(_ body: JSONValue, in chat: Chat, now: Date = .now) throws {
        try body.qqOnly(["file_name", "file_size", "file_type", "md5", "sha1", "md5_10m"])
        guard let type = try body["file_type"]?.qqInteger(), let kind = QQFileKind(rawValue: type),
            let size = try body["file_size"]?.qqInteger(), (1...HTTPServer.maxBodyBytes).contains(size)
        else { throw APIError.invalid }
        name = try body.qqString("file_name")
        guard name.utf8.count <= 1024 else { throw APIError.invalid }
        self.chat = chat
        self.kind = kind
        self.size = size
        md5 = try Self.digest(body, "md5", length: 32)
        sha1 = try Self.digest(body, "sha1", length: 40)
        prefixMD5 = try Self.digest(body, "md5_10m", length: 32)
        expires = now.addingTimeInterval(Self.lifetime)
    }

    var count: Int { (size + Self.blockSize - 1) / Self.blockSize }

    func length(of index: Int) throws -> Int {
        guard (1...count).contains(index) else { throw APIError.invalid }
        return min(Self.blockSize, size - (index - 1) * Self.blockSize)
    }

    static func digest(_ body: JSONValue, _ key: String, length: Int) throws -> String {
        let value = try body.qqString(key).lowercased()
        guard value.utf8.count == length, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw APIError.invalid }
        return value
    }

    static func hex(_ digest: some Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    func matches(_ bytes: Data) -> Bool {
        bytes.count == size && Self.hex(Insecure.MD5.hash(data: bytes)) == md5
            && Self.hex(Insecure.SHA1.hash(data: bytes)) == sha1
            && Self.hex(Insecure.MD5.hash(data: bytes.prefix(10 * 1024 * 1024))) == prefixMD5
    }
}

private struct QQPartGrant: Codable {
    let upload: String
    let index: Int
    let chat: Chat
    let expires: Date
}

final class QQUploadStore: Sendable {
    private struct Part {
        let bytes: Data
        var confirmed: Bool
    }

    private struct Entry {
        let plan: QQUploadPlan
        var parts: [Int: Part] = [:]
        var finishing = false
        var result: JSONValue?
        var immediate = false
    }

    enum Completion {
        case assembled(QQUploadPlan, Data)
        case finished(JSONValue)
    }

    private let entries = Mutex<[String: Entry]>([:])
    private let cleanup = DispatchSource.makeTimerSource()

    init() {
        cleanup.schedule(deadline: .now() + 60, repeating: .seconds(60))
        cleanup.setEventHandler { [weak self] in self?.purge(at: .now) }
        cleanup.activate()
    }

    deinit { cleanup.cancel() }

    func prepare(_ plan: QQUploadPlan) -> Bool {
        purge(at: .now)
        return entries.withLock { entries in
            let pending = entries.values.filter { $0.result == nil }
            guard entries.count < 128, pending.count < 16,
                pending.reduce(plan.size, { $0 + $1.plan.size }) <= 2 * HTTPServer.maxBodyBytes
            else { return false }
            entries[plan.id] = Entry(plan: plan)
            return true
        }
    }

    func purge(at now: Date) { entries.withLock { $0 = $0.filter { $0.value.plan.expires > now } } }

    private func update<Result>(_ id: String, chat: Chat, _ perform: (inout Entry) throws -> Result) throws -> Result {
        try entries.withLock { entries in
            guard entries[id]?.plan.chat == chat, let expires = entries[id]?.plan.expires, expires > .now else {
                throw APIError.missing
            }
            return try perform(&entries[id]!)
        }
    }

    func put(_ bytes: Data, index: Int, upload: String, chat: Chat) throws {
        try update(upload, chat: chat) { entry in
            guard entry.result == nil, !entry.finishing, bytes.count == (try entry.plan.length(of: index)) else {
                throw APIError.invalid
            }
            if let part = entry.parts[index], part.confirmed {
                guard part.bytes == bytes else { throw APIError.invalid }
            } else {
                entry.parts[index] = Part(bytes: bytes, confirmed: false)
            }
        }
    }

    func confirm(_ body: JSONValue, in chat: Chat) throws {
        try body.qqOnly(["upload_id", "part_index", "block_size", "md5"])
        let id = try body.qqString("upload_id")
        guard let index = try body["part_index"]?.qqInteger(), let size = try body["block_size"]?.qqInteger() else {
            throw APIError.invalid
        }
        let md5 = try QQUploadPlan.digest(body, "md5", length: 32)
        try update(id, chat: chat) { entry in
            guard !entry.finishing, size == (try entry.plan.length(of: index)), let part = entry.parts[index],
                QQUploadPlan.hex(Insecure.MD5.hash(data: part.bytes)) == md5
            else { throw APIError.invalid }
            entry.parts[index]?.confirmed = true
        }
    }

    func assemble(_ id: String, chat: Chat, immediate: Bool) throws -> Completion {
        try update(id, chat: chat) { entry in
            if let result = entry.result {
                guard entry.immediate == immediate else { throw APIError.invalid }
                return .finished(result)
            }
            guard !entry.finishing, entry.parts.count == entry.plan.count, entry.parts.values.allSatisfy(\.confirmed)
            else { throw APIError.invalid }
            var bytes = Data(capacity: entry.plan.size)
            for index in 1...entry.plan.count { bytes.append(entry.parts[index]!.bytes) }
            entry.finishing = true
            entry.immediate = immediate
            return .assembled(entry.plan, bytes)
        }
    }

    func finish(_ id: String, result: JSONValue) {
        entries.withLock { entries in
            entries[id]?.parts.removeAll()
            entries[id]?.result = result
            entries[id]?.finishing = false
        }
    }

    func retry(_ id: String) { entries.withLock { $0[id]?.finishing = false } }
    func discard(_ id: String) { entries.withLock { entries in _ = entries.removeValue(forKey: id) } }
}

extension BotAPI {
    func qqPrepareUpload(_ request: HTTPRequest, in chat: Chat) async throws -> HTTPResponse {
        let plan = try QQUploadPlan(parameters(request), in: chat)
        let origin = await media.baseURL
        let parts: [JSONValue] = try (1...plan.count).map { index in
            let grant = QQPartGrant(upload: plan.id, index: index, chat: chat, expires: plan.expires)
            let url = origin + "/qq/upload-part?token=" + (try qqTicket(grant, purpose: "part"))
            return ["index": JSONValue(index), "presigned_url": .string(url)]
        }
        let uploads = qqUploads
        guard uploads.prepare(plan) else {
            return json(["code": 429, "message": "Upload capacity reached"], status: 429)
        }
        return json([
            "upload_id": .string(plan.id), "block_size": JSONValue(QQUploadPlan.blockSize), "parts": .array(parts),
            "upload_config": ["concurrency": 3, "retry_timeout": 10, "retry_delay": 1],
        ])
    }

    func qqPresignedUpload(_ request: HTTPRequest) async throws -> HTTPResponse? {
        guard kind == .qqOfficial, request.path == "/qq/upload-part" else { return nil }
        guard request.method == "PUT" else { throw APIError.missing }
        let apps = request.headers.values(for: "X-Union-Appid")
        let credentials = request.headers.values(for: "Authorization")
        guard apps.isEmpty || apps == [appID],
            credentials.isEmpty || (credentials.count == 1 && authorized(credentials.first))
        else { throw APIError.unauthorized }
        guard let token = request.query["token"], let grant: QQPartGrant = qqOpenTicket(token, purpose: "part"),
            grant.chat.selfID == selfID, grant.expires > .now
        else { throw APIError.denied }
        _ = try await chat(peer: grant.chat.peerID, group: grant.chat.scene == .group)
        try qqUploads.put(request.body, index: grant.index, upload: grant.upload, chat: grant.chat)
        return .empty(status: 200)
    }

    func qqConfirmPart(_ request: HTTPRequest, in chat: Chat) throws -> HTTPResponse {
        try qqUploads.confirm(parameters(request), in: chat)
        return .empty(status: 200)
    }

    func qqCompleteUpload(_ body: JSONValue, in chat: Chat) async throws -> HTTPResponse {
        try body.qqOnly(["upload_id", "srv_send_msg"])
        let id = try body.qqString("upload_id")
        let immediate = try body.qqBool("srv_send_msg")
        let uploads = qqUploads
        switch try uploads.assemble(id, chat: chat, immediate: immediate) {
        case .finished(let result): return json(result)
        case .assembled(let plan, let bytes):
            guard plan.matches(bytes) else {
                uploads.discard(id)
                throw APIError.invalid
            }
            do {
                let asset = try await qqStore(bytes, name: plan.name, mime: nil, kind: plan.kind)
                let result = try await qqFileResult(asset, kind: plan.kind, in: chat, sendImmediately: immediate)
                uploads.finish(id, result: result)
                return json(result)
            } catch {
                uploads.retry(id)
                throw error
            }
        }
    }
}
