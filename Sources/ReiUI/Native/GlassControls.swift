import AppKit

extension NativeUI {
    static func configureGlassButton(_ button: NSButton) {
        button.bezelStyle = .glass
        button.borderShape = .capsule
    }

    static func glass(_ content: NSView, cornerRadius: CGFloat = 16, inset: CGFloat = 0) -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.style = .regular
        #if compiler(>=6.4)
            if #available(macOS 27, *) { glass.effectIsInteractive = true }
        #endif
        glass.cornerRadius = cornerRadius
        if inset > 0 {
            let padding = NSView()
            embed(content, in: padding, inset: inset)
            glass.contentView = padding
        } else {
            glass.contentView = content
        }
        return glass
    }

}
