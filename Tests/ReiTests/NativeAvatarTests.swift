import AppKit
import Testing

@testable import ReiUI

@Suite("Native avatar thumbnails")
@MainActor
struct NativeAvatarTests {
    @Test("Custom artwork redraws on system color changes and derives its tint from the current accent")
    func systemColors() throws {
        // Offscreen AppKit windows can stay dirty until the first display pass.
        // Observe the redraw request itself instead of polling that flag.
        final class DrawingProbe: WorkspaceDrawingView {
            var redraws = 0
            override var needsDisplay: Bool {
                get { super.needsDisplay }
                set {
                    if newValue { redraws += 1 }
                    super.needsDisplay = newValue
                }
            }
        }
        let probe = DrawingProbe(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        let previous = probe.redraws
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        #expect(probe.redraws > previous)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let expected = NSColor.textBackgroundColor.blended(withFraction: 0.22, of: .controlAccentColor)
                #expect(WorkspaceStyle.tint(0.22) == expected)
            }
        }
    }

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
