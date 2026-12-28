import AppKit
import QuartzCore

@MainActor
enum WorkspaceStyle {
    static func tint(_ amount: CGFloat) -> NSColor {
        NSColor.textBackgroundColor.blended(withFraction: amount, of: .controlAccentColor) ?? .textBackgroundColor
    }
}

// AppKit updates semantic control colors automatically. Custom drawing also
// needs invalidation when the accent changes without a light/dark switch.
extension NSView {
    func redrawOnSystemColorChange() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(invalidateSystemColors), name: NSColor.systemColorsDidChangeNotification,
            object: nil)
    }

    @objc private func invalidateSystemColors(_ notification: Notification) { needsDisplay = true }
}

class WorkspaceDrawingView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        redrawOnSystemColorChange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class ConversationCanvas: WorkspaceDrawingView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

/// Keep the artwork independent of the text so long conversation names can wrap.
final class ConversationArtwork: WorkspaceDrawingView {
    override var intrinsicContentSize: NSSize { NSSize(width: 116, height: 96) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for index in (0...2).reversed() {
            context.saveGState()
            context.translateBy(x: bounds.midX + CGFloat(index - 1) * 9, y: bounds.midY)
            context.rotate(by: -CGFloat(index) * 0.12)
            let side = CGFloat(80 - index * 5)
            let rect = NSRect(x: -side / 2, y: -side / 2, width: side, height: side)
            let shape = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
            context.setShadow(
                offset: CGSize(width: 0, height: -3), blur: 7,
                color: NSColor.shadowColor.withAlphaComponent(0.16).cgColor)
            WorkspaceStyle.tint(0.12 + CGFloat(index) * 0.12).setFill()
            shape.fill()
            if index == 0 {
                NSGradient(
                    starting: .controlAccentColor,
                    ending: WorkspaceStyle.tint(0.58))?
                    .draw(in: shape, angle: 125)
                context.setShadow(offset: .zero, blur: 0, color: nil)
                let bubble = NSBezierPath(
                    roundedRect: NSRect(x: -22, y: -13, width: 44, height: 32), xRadius: 14, yRadius: 14)
                bubble.move(to: NSPoint(x: -11, y: -10))
                bubble.line(to: NSPoint(x: -14, y: -20))
                bubble.line(to: NSPoint(x: 1, y: -11))
                bubble.close()
                NSColor.textBackgroundColor.setFill()
                bubble.fill()
                NSColor.labelColor.setFill()
                for x in [-10, 0, 10] {
                    NSBezierPath(ovalIn: NSRect(x: x - 3, y: 0, width: 6, height: 6)).fill()
                }
            }
            context.restoreGState()
        }
    }
}

/// System Settings-style rounded-square icon badge with a centered SF Symbol.
final class IconBadgeView: WorkspaceDrawingView {
    private let badgeColor: NSColor
    private let cornerRadius: CGFloat
    private let icon = NSImageView()

    init(symbol: String, color: NSColor, size: CGFloat = 24, symbolSize: CGFloat? = nil) {
        badgeColor = color
        cornerRadius = size >= 40 ? 12 : 6
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: symbolSize ?? (size * 0.54), weight: .semibold)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        badgeColor.setFill()
        path.fill()
    }
}

/// System Settings-style grouped rounded card (flat subtle surface, no heavy glass shadow)
/// that stacks rows with inset dividers.
final class SettingsCardView: WorkspaceDrawingView {
    private static let cardFill = NSColor(name: "ReiCardFill") { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? (NSColor.windowBackgroundColor.blended(withFraction: 0.06, of: .white) ?? .controlBackgroundColor)
            : (NSColor.controlBackgroundColor.blended(withFraction: 0.03, of: .labelColor) ?? .controlBackgroundColor)
    }

    private static let cardBorder = NSColor(name: "ReiCardBorder") { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor.separatorColor.withAlphaComponent(isDark ? 0.25 : 0.18)
    }

    private final class CardStackView: NSStackView {
        var onBeforeLayout: (() -> Void)?

        override func layout() {
            onBeforeLayout?()
            super.layout()
        }
    }

    private let stack = CardStackView()
    private var rowEntries: [(row: NSView, divider: NSView)] = []

    init(
        rows: [NSView] = [],
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 4,
        rowSpacing: CGFloat = 0
    ) {
        super.init(frame: .zero)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)

        stack.orientation = .vertical
        stack.distribution = .fill
        stack.alignment = .leading
        stack.spacing = rowSpacing
        stack.setHuggingPriority(.init(1), for: .horizontal)
        stack.edgeInsets = NSEdgeInsets(
            top: verticalPadding, left: horizontalPadding, bottom: verticalPadding, right: horizontalPadding)
        stack.detachesHiddenViews = true
        stack.onBeforeLayout = { [weak self] in self?.syncDividerVisibility() }
        NativeUI.embed(stack, in: self)
        setRows(rows)
    }

    override func layout() {
        syncDividerVisibility()
        super.layout()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        Self.cardFill.setFill()
        path.fill()
        Self.cardBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    func setRows(_ rows: [NSView]) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        rowEntries = []
        let inset = -(stack.edgeInsets.left + stack.edgeInsets.right)
        for row in rows {
            let divider = makeDivider()
            stack.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inset).isActive = true
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inset).isActive = true
            rowEntries.append((row: row, divider: divider))
        }
        syncDividerVisibility()
    }

    func syncDividerVisibility() {
        var sawVisible = false
        for entry in rowEntries {
            let visible = !entry.row.isHidden
            entry.divider.isHidden = !visible || !sawVisible
            if visible { sawVisible = true }
        }
    }

    private func makeDivider() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }
}

extension NativeUI {
    /// All sections fill the same centered column, even when their labels are short.
    static func sizeInspectorSection(_ child: NSView, in column: NSStackView, maximum: CGFloat = 680) {
        let inset = column.edgeInsets.left + column.edgeInsets.right
        // Prefer the reading width without pulling a wider window or its divider inward.
        let fill = child.widthAnchor.constraint(equalToConstant: maximum)
        fill.priority = .init(450)
        NSLayoutConstraint.activate([
            fill,
            child.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor, constant: -inset),
            child.widthAnchor.constraint(lessThanOrEqualToConstant: maximum),
        ])
    }
}

/// Reusable spring-animated sliding highlight pill for sidebar lists (StarryPlayer / macOS style).
final class SpringSelectionIndicator: WorkspaceDrawingView {
    private let showAccentBar: Bool

    init(showAccentBar: Bool = true) {
        self.showAccentBar = showAccentBar
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
        if showAccentBar {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: rect.minX + 3, y: rect.midY - 9, width: 3, height: 18),
                xRadius: 1.5, yRadius: 1.5
            ).fill()
        }
    }

    func move(to target: NSRect, animated: Bool) {
        guard !target.isEmpty else { return }
        // Layout and selection notifications may repeat within the same transaction.
        guard isHidden || frame != target else { return }
        let shouldSlide = animated && !isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let startY = layer?.presentation()?.position.y ?? layer?.position.y
        isHidden = false
        frame = target
        layer?.removeAnimation(forKey: "springSlide")
        guard shouldSlide, let layer, let startY, startY != layer.position.y else { return }

        // Layer coordinates also account for AppKit's flipped table geometry.
        let spring = CASpringAnimation(keyPath: "position.y")
        spring.fromValue = startY
        spring.toValue = layer.position.y
        spring.stiffness = 420
        spring.damping = 36
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "springSlide")
    }

    func hide() {
        layer?.removeAnimation(forKey: "springSlide")
        isHidden = true
    }
}

/// Applies a spring-driven directional slide + fade page transition to a view's Core Animation layer.
@MainActor
enum PageTransition {
    case push, pop, slideUp, slideDown, crossfade

    static func animate(_ view: NSView, style: PageTransition) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.wantsLayer = true
        guard let layer = view.layer else { return }

        layer.removeAnimation(forKey: "pageTransitionSlide")
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.0
        opacity.toValue = 1.0
        opacity.duration = reduceMotion ? 0.12 : 0.20
        opacity.timingFunction = NativeUI.Motion.entrance.curve

        let keyPath: String?
        let fromValue: CGFloat
        switch style {
        case .push:
            keyPath = "transform.translation.x"
            fromValue = 30
        case .pop:
            keyPath = "transform.translation.x"
            fromValue = -24
        case .slideUp:
            keyPath = "transform.translation.y"
            fromValue = -16
        case .slideDown:
            keyPath = "transform.translation.y"
            fromValue = 16
        case .crossfade:
            keyPath = nil
            fromValue = 0
        }

        if let keyPath, !reduceMotion {
            let spring = CASpringAnimation(keyPath: keyPath)
            spring.fromValue = fromValue
            spring.toValue = 0
            spring.mass = 1.0
            spring.stiffness = 320
            spring.damping = 30
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: "pageTransitionSlide")
        }
        layer.add(opacity, forKey: "pageTransitionOpacity")
    }
}

/// Clickable disclosure row inside a `SettingsCardView` (icon badge + title + trailing value + chevron).
final class NavigationCardRow: NSControl {
    var onAction: (() -> Void)?
    private var isHovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(
        title: String, detail: String? = nil, trailing: String? = nil,
        symbol: String, color: NSColor, action: @escaping () -> Void
    ) {
        onAction = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        redrawOnSystemColorChange()

        let badge = IconBadgeView(symbol: symbol, color: color, size: 24)
        let titleLabel = NativeUI.label(title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        let textColumn: NSView
        if let detail, !detail.isEmpty {
            let sub = NativeUI.label(detail, style: .caption1, secondary: true)
            sub.maximumNumberOfLines = 1
            sub.lineBreakMode = .byTruncatingTail
            let stack = NativeUI.column([titleLabel, sub], spacing: 2)
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            sub.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            textColumn = stack
        } else {
            textColumn = titleLabel
        }
        textColumn.setContentHuggingPriority(.init(1), for: .horizontal)
        textColumn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var items: [NSView] = [badge, textColumn, NativeUI.spacer()]
        if let trailing, !trailing.isEmpty {
            let trailingLabel = NativeUI.label(trailing, style: .body, secondary: true)
            trailingLabel.font = .systemFont(ofSize: 13)
            trailingLabel.maximumNumberOfLines = 1
            items.append(trailingLabel)
        }
        let chevron = NSImageView()
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        items.append(chevron)

        let row = NativeUI.row(items, spacing: 10)
        row.edgeInsets = NSEdgeInsets(top: 9, left: 2, bottom: 9, right: 2)
        NativeUI.embed(row, in: self)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) { onAction?() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onAction?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            let rect = bounds.insetBy(dx: -6, dy: 2)
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        }
    }
}
