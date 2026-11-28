import Foundation
import ReiCore
import ReiTransport

struct UploadPart {
    let name: String
    let filename: String?
    let mimeType: String?
    let data: Data

    static func parse(_ request: HTTPRequest) throws -> [Self] {
        let type = request.headers["Content-Type"] ?? ""
        guard type.lowercased().hasPrefix("multipart/form-data"), let boundary = parameter("boundary", in: type),
            (1...70).contains(boundary.utf8.count), !boundary.contains("\r"), !boundary.contains("\n")
        else { throw APIError.contentType }
        let delimiter = Data("--\(boundary)".utf8)
        let nextDelimiter = Data("\r\n".utf8) + delimiter
        let body = request.body
        guard body.starts(with: delimiter) else { throw APIError.invalid }
        var cursor = body.startIndex + delimiter.count
        var parts: [Self] = []
        while !body[cursor...].starts(with: [45, 45]) {
            guard parts.count < 32, body[cursor...].starts(with: [13, 10]),
                let end = body.range(of: Data("\r\n\r\n".utf8), in: (cursor + 2)..<min(body.endIndex, cursor + 8192)),
                let headers = String(data: body[(cursor + 2)..<end.lowerBound], encoding: .utf8),
                let marker = boundaryRange(nextDelimiter, in: body, after: end.upperBound)
            else { throw APIError.invalid }
            let lines = headers.components(separatedBy: "\r\n")
            guard let disposition = lines.first(where: { $0.lowercased().hasPrefix("content-disposition:") }),
                let name = parameter("name", in: disposition)
            else { throw APIError.invalid }
            let mime = lines.first { $0.lowercased().hasPrefix("content-type:") }?.dropFirst(13).trimmingCharacters(
                in: .whitespaces)
            parts.append(
                Self(
                    name: name, filename: parameter("filename", in: disposition), mimeType: mime,
                    data: body.subdata(in: end.upperBound..<marker.lowerBound)))
            cursor = marker.upperBound
        }
        return parts
    }

    private static func boundaryRange(_ delimiter: Data, in body: Data, after start: Int) -> Range<Int>? {
        var cursor = start
        while let candidate = body.range(of: delimiter, in: cursor..<body.endIndex) {
            let suffix = body[candidate.upperBound...]
            if suffix.starts(with: [13, 10]) || suffix.starts(with: [45, 45]) { return candidate }
            cursor = candidate.upperBound
        }
        return nil
    }

    private static func parameter(_ name: String, in value: String) -> String? {
        var quoted = false
        var escaped = false
        var field = ""
        for character in value + ";" {
            if escaped {
                field.append(character)
                escaped = false
            } else if quoted, character == "\\" {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
            } else if !quoted, character == ";" {
                let pair = field.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, pair[0].lowercased() == name { return pair[1] }
                field = ""
            } else {
                field.append(character)
            }
        }
        return nil
    }
}

extension BotAPI {
    func discordBody(_ request: HTTPRequest) async throws -> (JSONValue, [MessageSegment]) {
        guard request.headers["Content-Type"]?.lowercased().hasPrefix("multipart/") == true else {
            return (try parameters(request), [])
        }
        let parts = try UploadPart.parse(request)
        var body: JSONValue = [:]
        if let json = parts.first(where: { $0.name == "payload_json" }) {
            guard let value = try? JSONValue.decode(from: json.data), value.objectValue != nil else {
                throw APIError.invalid
            }
            body = value
        }
        var segments: [MessageSegment] = []
        for part in parts where part.name.hasPrefix("files[") {
            guard
                let asset = await media.store(
                    data: part.data, name: part.filename ?? "Attachment", mimeType: part.mimeType)
            else { throw APIError.internalError }
            segments.append(Self.segment(asset))
        }
        return (body, segments)
    }

    static func segment(_ asset: Asset) -> MessageSegment {
        switch asset.mimeType?.split(separator: "/").first {
        case "image": .image(asset)
        case "audio": .record(asset, duration: nil)
        case "video": .video(asset)
        default: .file(asset)
        }
    }
}
