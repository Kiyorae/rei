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
        image =
            path.flatMap { Self.thumbnail(path: $0, size: displaySize) }
            ?? NSImage(systemSymbolName: group ? "person.3.fill" : "person.fill", accessibilityDescription: nil)
        setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
