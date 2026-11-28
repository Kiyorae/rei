import CryptoKit
import Foundation
import ReiCore
import ReiTransport

struct FeishuUpload: Codable {
    var asset: Asset
    var kind: String
    var duration: Int?
}

extension BotAPI {
    private func feishuCacheFile(_ namespace: String, id: String) async -> URL {
        let components = [selfID, appID, namespace, id]
        let key = SHA256.hash(data: Data(components.map { "\($0.utf8.count):\($0)" }.joined().utf8))
        let directory: URL
        if let storeURL = platform.store.fileURL {
            directory = storeURL.appendingPathExtension("feishu")
        } else {
            directory = URL(fileURLWithPath: await media.path(for: ".feishu"), isDirectory: true)
        }
        return directory.appendingPathComponent(key.map { String(format: "%02x", $0) }.joined())
    }

    func feishuRead<Value: Decodable>(_ type: Value.Type, namespace: String, id: String) async throws -> Value? {
        let url = await feishuCacheFile(namespace, id: id)
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func feishuWrite(_ value: some Encodable, namespace: String, id: String) async throws {
        let url = await feishuCacheFile(namespace, id: id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    func feishuUpload(_ key: JSONValue?, kind: String) async throws -> (String, FeishuUpload) {
        guard case .string(let key) = key, !key.isEmpty else { throw APIError.invalid }
        guard let upload = try await feishuRead(FeishuUpload.self, namespace: "upload", id: key), upload.kind == kind
        else { throw APIError.missing }
        return (key, upload)
    }

    func feishuAssetRequest(_ request: HTTPRequest, path: [String]) async throws -> HTTPResponse {
        let image = path[2] == "images"
        let kind = image ? "image" : "file"
        if path.count == 4, request.method == "GET" {
            let (_, upload) = try await feishuUpload(.string(path[3]), kind: kind)
            return try await feishuDownload(upload.asset)
        }
        guard path.count == 3, request.method == "POST" else { throw APIError.missing }
        let parts = try UploadPart.parse(request)
        func field(_ name: String) -> String? {
            parts.first(where: { $0.name == name }).flatMap { String(data: $0.data, encoding: .utf8) }
        }
        guard let part = parts.first(where: { $0.name == kind }), !part.data.isEmpty else { throw APIError.invalid }
        var uploadKind = kind
        var duration: Int?
        let name: String
        if image {
            guard let type = field("image_type"), ["message", "avatar"].contains(type) else { throw APIError.invalid }
            if type == "avatar" { uploadKind = "avatar" }
            name = part.filename ?? "Image"
        } else {
            guard let type = field("file_type"), ["opus", "mp4", "pdf", "doc", "xls", "ppt", "stream"].contains(type),
                let filename = field("file_name"), !filename.isEmpty
            else { throw APIError.invalid }
            name = filename
            if let raw = field("duration") {
                guard let millis = Int(raw), (0...Int(Int32.max)).contains(millis) else { throw APIError.invalid }
                duration = millis
            }
        }
        guard let asset = await media.store(data: part.data, name: name, mimeType: part.mimeType) else {
            throw APIError.internalError
        }
        let key = (image ? "img_" : "file_") + UUID().uuidString.lowercased()
        try await feishuWrite(
            FeishuUpload(asset: asset, kind: uploadKind, duration: duration), namespace: "upload", id: key)
        return ok([kind + "_key": .string(key)])
    }

    func feishuMessageResource(_ message: Message, key: String, type: String?) async throws -> HTTPResponse {
        guard let type, ["image", "file"].contains(type) else { throw APIError.invalid }
        let wire = try await feishuWireContent(message)
        guard let resource = wire.resources[key], resource.kind == type else { throw APIError.missing }
        return try await feishuDownload(resource.asset)
    }

    private func feishuDownload(_ asset: Asset) async throws -> HTTPResponse {
        guard let bytes = await media.data(for: asset.id) else { throw APIError.missing }
        let filenameCharacters = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        let filename = asset.name.addingPercentEncoding(withAllowedCharacters: filenameCharacters) ?? "attachment"
        return HTTPResponse(
            headers: [
                ("Content-Type", "application/octet-stream"),
                ("Content-Disposition", "attachment; filename*=UTF-8''\(filename)"),
            ], body: bytes)
    }
}
