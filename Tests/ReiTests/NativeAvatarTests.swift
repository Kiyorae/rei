import AppKit
import Testing

@testable import ReiUI

@Suite("Native avatar thumbnails")
@MainActor
struct NativeAvatarTests {
    @Test("Rows share downsampled images and refresh when the source changes")
    func reusesThumbnails() throws {
        let asset = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: asset) }
        let image = NSImage(size: NSSize(width: 512, height: 256), flipped: false) { bounds in
            NSColor.controlAccentColor.setFill()
            bounds.fill()
            return true
        }
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: asset)
        let first = AvatarImageView(name: "Alex", path: asset.path, size: 24)
        let reused = AvatarImageView(name: "Alex", path: asset.path, size: 24)
        let thumbnail = try #require(first.image)
        #expect(reused.image === thumbnail)
        #expect(thumbnail.size == NSSize(width: 48, height: 24))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: asset.path)
        reused.display(name: "Studio", path: asset.path, group: true)
        #expect(reused.image !== thumbnail)
        #expect(reused.accessibilityLabel() == "Studio")
    }
}
