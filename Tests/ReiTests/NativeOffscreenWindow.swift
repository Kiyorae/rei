import AppKit

/// UI tests render AppKit views without ordering a window on screen.
@MainActor
func layoutOffscreen(_ window: NSWindow) {
    window.contentView?.layoutSubtreeIfNeeded()
    window.contentViewController?.view.layoutSubtreeIfNeeded()
}

@MainActor
@discardableResult
func offscreenWindow(for controller: NSViewController, size: NSSize) -> NSWindow {
    let window = NSWindow(contentViewController: controller)
    window.isReleasedWhenClosed = false
    window.setContentSize(size)
    layoutOffscreen(window)
    return window
}

@MainActor
func closeOffscreen(_ window: NSWindow) {
    window.contentView = nil
    window.close()
}
