import Foundation
import ReiCore
import ReiTransport

struct DiscordEphemeralAttachments {
    static let path = "/api/v10/ephemeral-attachments"
    static let fileByteLimit = 8 * 1024 * 1024
    static let interactionByteLimit = 16 * 1024 * 1024
    static let endpointByteLimit = 64 * 1024 * 1024
    static let interactionFileLimit = 32
    static let endpointFileLimit = 1024

    struct File {
        let id: String
        let token = UUID().uuidString
        let filename: String
        let mimeType: String
        let data: Data
        var description: String?

        init(part: UploadPart, metadata: JSONValue?) throws {
            guard part.data.count <= DiscordEphemeralAttachments.fileByteLimit else {
                throw DiscordAttachmentError.capacity
            }
            let name = metadata?["filename"] ?? part.filename.map(JSONValue.string)
            guard case .string(let input) = name,
                let basename = input.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last,
                basename != ".", basename != "..", basename.utf8.count <= 255,
                !basename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw APIError.invalid }
            id = DiscordSnowflake.next()
            filename = String(basename)
            let mime = part.mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
            if let mime, mime.utf8.count <= 128,
                mime.wholeMatch(of: /[a-z0-9][a-z0-9!#$&^_.+\-]*\/[a-z0-9][a-z0-9!#$&^_.+\-]*/) != nil
            {
                mimeType = mime
            } else {
                mimeType = "application/octet-stream"
            }
            data = part.data
            try updateDescription(metadata?["description"])
        }

        mutating func updateDescription(_ value: JSONValue?) throws {
            guard let value else { return }
            if value == .null {
                description = nil
                return
            }
            guard case .string(let text) = value, text.utf16.count <= 1024 else { throw APIError.invalid }
            description = text
        }

        func wire(gateway: String, scope: String) throws -> JSONValue {
            guard var url = URLComponents(string: gateway), let scheme = url.scheme, ["ws", "wss"].contains(scheme),
                url.host != nil
            else { throw APIError.internalError }
            url.scheme = scheme == "wss" ? "https" : "http"
            url.path = DiscordEphemeralAttachments.path
            url.queryItems = [.init(name: "scope", value: scope), .init(name: "token", value: token)]
            guard let address = url.url?.absoluteString else { throw APIError.internalError }
            return .compactObject([
                "id": .string(id), "filename": .string(filename), "description": description.map(JSONValue.string),
                "content_type": .string(mimeType), "size": JSONValue(data.count), "url": .string(address),
                "proxy_url": .string(address), "ephemeral": true,
            ])
        }
    }

    private var messages: [String: [File]] = [:]
    private(set) var byteCount = 0
    private(set) var fileCount = 0

    func files(for messageID: String) -> [File] { messages[messageID] ?? [] }

    func download(token: String, for messageID: String) -> File? {
        messages[messageID]?.first { $0.token == token }
    }

    func download(token: String) -> File? {
        for files in messages.values {
            if let file = files.first(where: { $0.token == token }) { return file }
        }
        return nil
    }

    mutating func replace(_ files: [File], for messageID: String) {
        let old = messages[messageID] ?? []
        byteCount += files.reduce(0) { $0 + $1.data.count } - old.reduce(0) { $0 + $1.data.count }
        fileCount += files.count - old.count
        messages[messageID] = files.isEmpty ? nil : files
    }

    func applying(_ manifest: [JSONValue]?, uploads: [UploadPart], to messageID: String) throws -> [File] {
        let previous = files(for: messageID)
        guard let manifest else {
            guard previous.count + uploads.count <= 10 else { throw APIError.invalid }
            return try previous + uploads.map { try File(part: $0, metadata: nil) }
        }
        guard manifest.count <= 10 else { throw APIError.invalid }
        var names: Set<String> = []
        var pending = Dictionary(uniqueKeysWithValues: uploads.map { ($0.name, $0) })
        let result = try manifest.map { entry -> File in
            let id: String
            switch entry["id"] {
            case .string(let string): id = string
            case .number(let number) where (0...9).contains(number) && number.rounded() == number:
                id = String(Int(number))
            default: throw APIError.invalid
            }
            guard names.insert(id).inserted else { throw APIError.invalid }
            if let part = pending.removeValue(forKey: "files[\(id)]") { return try File(part: part, metadata: entry) }
            guard var retained = previous.first(where: { $0.id == id }) else { throw APIError.invalid }
            try retained.updateDescription(entry["description"])
            return retained
        }
        guard pending.isEmpty else { throw APIError.invalid }
        return result
    }
}

enum DiscordAttachmentError: Error { case capacity }

extension BotAPI {
    func discordEphemeralDownload(_ request: HTTPRequest, at now: ContinuousClock.Instant = .now) -> HTTPResponse {
        let cache = ("Cache-Control", "private, no-store")
        guard request.path == DiscordEphemeralAttachments.path, request.method == "GET" || request.method == "HEAD",
            request.query.count == 2, let scope = request.query["scope"], scope.utf8.count == 43,
            let token = request.query["token"], token.utf8.count == 36, let interaction = interactions[scope],
            interaction.deadline > now, let file = interaction.ephemeralAttachment(token: token)
        else { return HTTPResponse(status: 404, headers: [cache]) }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        let encoded = file.filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? "attachment"
        return HTTPResponse(
            headers: [
                cache, ("Content-Type", file.mimeType),
                ("Content-Disposition", "attachment; filename*=UTF-8''\(encoded)"),
                ("Content-Length", String(file.data.count)), ("X-Content-Type-Options", "nosniff"),
                ("Referrer-Policy", "no-referrer"),
                ("Content-Security-Policy", "sandbox; default-src 'none'"),
            ], body: request.method == "HEAD" ? Data() : file.data)
    }
}
