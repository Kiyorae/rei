import Foundation
import ReiTransport
import Testing

@testable import ReiBotAPI

@Suite("Bot multipart uploads")
struct BotUploadTests {
    @Test("Quoted filenames and boundary-like bytes round-trip without changing a file")
    func binaryPart() throws {
        let bytes = Data([0, 255]) + Data("\r\n--upload-preview".utf8)
        let prefix = Data(
            "--upload\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"Field; Notes.pdf\"\r\nContent-Type: application/pdf\r\n\r\n"
                .utf8)
        let parts = try UploadPart.parse(
            HTTPRequest(
                method: "POST", path: "/", query: [:],
                headers: HTTPHeaders([("Content-Type", "multipart/form-data; boundary=\"upload\"")]),
                body: prefix + bytes + Data("\r\n--upload--\r\n".utf8)))
        #expect(parts.count == 1)
        let file = try #require(parts.first)
        #expect(file.filename == "Field; Notes.pdf")
        #expect(file.data == bytes)
        #expect(file.mimeType == "application/pdf")
    }
}
