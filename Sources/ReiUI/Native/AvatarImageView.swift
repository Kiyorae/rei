import AppKit
import ImageIO

final class AvatarImageView: NSImageView {
    private let displaySize: CGFloat
    private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static func thumbnail(path: String, size: CGFloat) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        let pixels = Int(ceil(size * 2))
        let key = "\(path):\(modified.timeIntervalSinceReferenceDate):\(pixels)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
                ] as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
        thumbnails.setObject(image, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }

    init(name: String, path: String?, group: Bool = false, size: CGFloat = 28) {
        displaySize = size
        super.init(frame: .zero)
        redrawOnSystemColorChange()
        display(name: name, path: path, group: group)
        imageScaling = .scaleProportionallyUpOrDown
        animates = false
        contentTintColor = .secondaryLabelColor
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.masksToBounds = true
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }

    func display(name: String, path: String?, group: Bool) {
        if let path, let thumbnail = Self.thumbnail(path: path, size: displaySize) {
            image = thumbnail
        } else {
            let size = NSSize(width: displaySize, height: displaySize)
            let initial = name.first.map { String($0).uppercased() } ?? "?"
            image = NSImage(size: size, flipped: false) { rect in
                NSColor.controlAccentColor.withAlphaComponent(group ? 0.24 : 0.13).setFill()
                NSBezierPath(ovalIn: rect).fill()
                let text = NSAttributedString(
                    string: initial,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: rect.height * 0.46, weight: .semibold),
                        .foregroundColor: NSColor.labelColor,
                    ])
                text.draw(at: NSPoint(x: rect.midX - text.size().width / 2, y: rect.midY - text.size().height / 2))
                return true
            }
            image?.cacheMode = .never
        }
        setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
