import Foundation
import ImageIO
import ReiCore
import ReiTransport
import UniformTypeIdentifiers

enum QQFileKind: Int, Codable, Sendable {
    case image = 1
    case video = 2
    case voice = 3
    case file = 4

    func segment(_ asset: Asset) -> MessageSegment {
        switch self {
        case .image: .image(asset)
        case .video: .video(asset)
        case .voice: .record(asset, duration: nil)
        case .file: .file(asset)
        }
    }

    func mime(data: Data, name: String, declared: String?) -> String {
        if self == .image, let image = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(image), let mime = UTType(type as String)?.preferredMIMEType
        {
            return mime
        }
        let prefix =
            switch self {
            case .image: "image/"
            case .video: "video/"
            case .voice: "audio/"
            case .file: ""
            }
        for candidate in [declared, AssetStore.mimeType(forFileName: name)].compactMap({ $0 })
        where candidate.hasPrefix(prefix) && candidate != "application/octet-stream" { return candidate }
        switch self {
        case .image: return "image/png"
        case .video: return "video/mp4"
        case .voice: return data.prefix(12).contains(Data("#!SILK".utf8)) ? "audio/silk" : "audio/mpeg"
        case .file: return "application/octet-stream"
        }
    }
}

private struct QQFileGrant: Codable {
    let group: Bool
    let assetID: String
    let name: String
    let mime: String?
    let kind: QQFileKind
    let expires: Int
}

extension BotAPI {
    func qqUpload(_ request: HTTPRequest, in chat: Chat) async throws -> HTTPResponse {
        let body = try parameters(request)
        if body["upload_id"] != nil { return try await qqCompleteUpload(body, in: chat) }
        try body.qqOnly(["file_type", "file_name", "url", "file_data", "srv_send_msg"])
        guard let raw = try body["file_type"]?.qqInteger(), let kind = QQFileKind(rawValue: raw),
            (body["url"] == nil) != (body["file_data"] == nil)
        else { throw APIError.invalid }
        let sendImmediately = try body.qqBool("srv_send_msg")
        let name = try body["file_name"].map { _ in try body.qqString("file_name") }
        let asset: Asset
        if body["url"] != nil {
            asset = try await qqURLAsset(body.qqString("url"), kind: kind, name: name)
        } else {
            let encoded = try body.qqString("file_data")
            guard encoded.utf8.count <= ((Self.qqInlineLimit + 2) / 3) * 4 else { throw APIError.unsupported }
            guard let bytes = Data(base64Encoded: encoded) else { throw APIError.invalid }
            asset = try await qqStore(bytes, name: name ?? "Attachment", mime: nil, kind: kind)
        }
        return json(try await qqFileResult(asset, kind: kind, in: chat, sendImmediately: sendImmediately))
    }

    func qqFileResult(_ asset: Asset, kind: QQFileKind, in chat: Chat, sendImmediately: Bool) async throws -> JSONValue
    {
        let sent = sendImmediately ? try await send([kind.segment(asset)], in: chat) : nil
        let ttl = 3600
        let grant = QQFileGrant(
            group: chat.scene == .group, assetID: asset.id, name: asset.name, mime: asset.mimeType, kind: kind,
            expires: Int(Date.now.timeIntervalSince1970) + ttl)
        return .compactObject([
            "file_uuid": .string(asset.id), "file_info": .string(try qqTicket(grant, purpose: "file")),
            "ttl": JSONValue(ttl), "id": sent.map { .string($0.id) },
        ])
    }

    func qqMedia(_ body: JSONValue, in chat: Chat) async throws -> MessageSegment {
        let ticket = try body.qqString("file_info")
        guard let grant: QQFileGrant = qqOpenTicket(ticket, purpose: "file"),
            grant.expires > Int(Date.now.timeIntervalSince1970)
        else { throw APIError.invalid }
        guard grant.group == (chat.scene == .group) else { throw APIError.denied }
        guard var asset = try await platform.store.asset(id: grant.assetID), await media.exists(grant.assetID) else {
            throw APIError.missing
        }
        asset.name = grant.name
        asset.mimeType = grant.mime
        return grant.kind.segment(asset)
    }

    func qqImage(_ part: UploadPart) async throws -> MessageSegment {
        .image(try await qqStore(part.data, name: part.filename ?? "Image", mime: part.mimeType, kind: .image))
    }

    func qqImage(url: String) async throws -> MessageSegment {
        .image(try await qqURLAsset(url, kind: .image, name: nil))
    }

    private static let qqInlineLimit = HTTPServer.maxBodyBytes

    func qqStore(_ bytes: Data, name: String, mime: String?, kind: QQFileKind) async throws -> Asset {
        guard !bytes.isEmpty else { throw APIError.invalid }
        guard bytes.count <= Self.qqInlineLimit else { throw APIError.unsupported }
        let filename = Self.qqFilename(name)
        guard
            let asset = await media.store(
                data: bytes, name: filename, mimeType: kind.mime(data: bytes, name: filename, declared: mime))
        else { throw APIError.internalError }
        return asset
    }

    private func qqURLAsset(_ text: String, kind: QQFileKind, name: String?) async throws -> Asset {
        guard let url = URLComponents(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
            url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil,
            url.port.map({ (1...65_535).contains($0) }) ?? true, let endpoint = url.url
        else { throw APIError.invalid }
        let origin = URLComponents(string: await media.baseURL)
        if url.scheme?.lowercased() == origin?.scheme, url.host?.lowercased() == origin?.host?.lowercased(),
            url.port == origin?.port
        {
            let path = url.percentEncodedPath.components(separatedBy: "/")
            guard path.count == 3, path[0].isEmpty, path[1] == "assets", let query = url.queryItems, query.count == 1,
                query[0].name == "token", let stored = try await platform.store.asset(id: path[2]),
                stored.byteCount <= Self.qqInlineLimit,
                let resource = await media.resource(id: path[2], token: query[0].value)
            else { throw APIError.denied }
            return try await qqStore(
                resource.data, name: name ?? resource.filename, mime: resource.mimeType, kind: kind)
        }
        let (data, mime) = try await Self.qqDownload(endpoint)
        return try await qqStore(data, name: name ?? endpoint.lastPathComponent, mime: mime, kind: kind)
    }

    private nonisolated static func qqDownload(_ endpoint: URL) async throws -> (Data, String?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(
                for: URLRequest(url: endpoint), delegate: QQMediaRedirectPolicy())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw APIError.invalid
            }
            guard http.expectedContentLength <= Int64(qqInlineLimit) else { throw APIError.unsupported }
            var result = Data()
            if http.expectedContentLength > 0 { result.reserveCapacity(Int(http.expectedContentLength)) }
            for try await byte in stream {
                guard result.count < qqInlineLimit else { throw APIError.unsupported }
                result.append(byte)
            }
            return (result, http.mimeType)
        } catch let error as APIError { throw error } catch { throw APIError.invalid }
    }

    func qqAttachments(_ message: Message) async -> JSONValue {
        var items: [JSONValue] = []
        for var asset in message.content.compactMap(\.botAsset) {
            guard asset.id.utf8.count == 64,
                asset.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { continue }
            asset.name = Self.qqFilename(asset.name)
            let size = asset.mimeType?.hasPrefix("image/") == true ? await media.pixelSize(of: asset) : nil
            items.append(
                .compactObject([
                    "filename": .string(asset.name),
                    "content_type": .string(asset.mimeType ?? "application/octet-stream"),
                    "size": JSONValue(asset.byteCount), "width": size.map { JSONValue($0.width) },
                    "height": size.map { JSONValue($0.height) }, "url": .string(await media.url(for: asset)),
                ]))
        }
        return .array(items)
    }

    private static func qqFilename(_ raw: String) -> String {
        let last = raw.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last ?? ""
        let clean = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty || clean == "." || clean == ".." || clean.utf8.count > 255 ? "Attachment" : clean
    }
}

private final class QQMediaRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
