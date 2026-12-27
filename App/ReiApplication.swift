import AppKit
import ReiLogging
import ReiUI

@main
@MainActor
enum ReiApplication {
    static func main() {
        SentryReporting.start()
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let delegate = ReiApplicationDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
