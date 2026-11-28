import AppKit
import ReiCore
import ReiProtocol
import Testing

@testable import ReiLogging
@testable import ReiUI

let nativeSettingsPreviewRequested =
    ProcessInfo.processInfo.environment["REI_WORKSPACE_PREVIEW_DIRECTORY"] != nil

@Suite("Native Settings Presentation", .serialized)
@MainActor
struct NativeSettingsPresentationTests {
    private static let sizes = [
        ("min", NSSize(width: 780, height: 560)),
        ("default", NSSize(width: 900, height: 680)),
    ]
    private static let appearances = [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)]
    private static let pages: [(String, ReiSettingsTab)] = [
        ("connection", .connection), ("personas", .roles), ("about", .about),
    ]

    @Test("Settings render offscreen at minimum and default sizes in both appearances")
    func snapshots() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let settings = SettingsWindowController(environment: fixture.environment, tab: .connection)
        defer { settings.close() }
        let window = try #require(settings.window)
        let content = try #require(window.contentView)
        let materials = normalizeOffscreenMaterials(content)
        defer { restore(materials) }
        let output = previewDirectory
        let sidebarTable = try #require(
            descendants(NSTableView.self, in: content).first {
                $0.accessibilityLabel() == "Settings Pages"
            })

        for (appearanceName, appearance) in Self.appearances {
            window.appearance = NSAppearance(named: appearance)
            for (sizeName, size) in Self.sizes {
                window.setContentSize(size)
                prepareForDisplay(window)
                #expect(abs(content.bounds.width - size.width) < 1)
                #expect(abs(content.bounds.height - size.height) < 1)
                let split = try #require(window.contentViewController as? NSSplitViewController)
                for (pageName, tab) in Self.pages {
                    settings.select(tab)
                    prepareForDisplay(window)
                    #expect(
                        sidebarTable.selectedRow == settingsPageRow(for: tab),
                        "\(pageName) \(sizeName) \(appearanceName): native sidebar selection"
                    )
                    let detail = split.splitViewItems[1].viewController.view
                    if tab == .connection {
                        let popups = descendants(NSPopUpButton.self, in: detail)
                        #expect(popups.contains { $0.titleOfSelectedItem == "Milky 1.3" })
                        #expect(popups.contains { $0.titleOfSelectedItem == "Milky Service" })
                        let strings = Set(
                            descendants(NSTextField.self, in: detail)
                                .filter { !$0.isHidden && !$0.stringValue.isEmpty }
                                .map(\.stringValue))
                        #expect(strings.contains("Protocol"))
                        #expect(!strings.contains("Protocol Standard"))
                        #expect(!strings.contains("The protocol used by your bot framework."))
                        #expect(!strings.contains("How Rei connects to your bot framework."))
                    }
                    let scroll = try #require(descendants(NSScrollView.self, in: detail).first)
                    #expect(
                        scroll.bounds.height > 200,
                        "\(pageName) \(sizeName) \(appearanceName): settings scrolling area \(scroll.bounds)")
                    #expect(abs(scroll.documentVisibleRect.minY) < 1, "Each settings page starts at its first section")
                    let actionTitle = tab == .about ? "Done" : "Save"
                    let action = try #require(
                        descendants(ActionButton.self, in: detail).first { $0.title == actionTitle })
                    #expect(content.bounds.contains(action.convert(action.bounds, to: content)))
                    if let output {
                        let name = "settings-\(pageName)-\(sizeName)-\(appearanceName)"
                        try writeSnapshot(content, name: name, directory: output)
                    }
                }
            }
        }
    }

    @Test("Settings labels, controls, contrast, keyboard loop, and long endpoints stay usable")
    func accessibilityAndContrast() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let settings = SettingsWindowController(environment: fixture.environment, tab: .connection)
        defer { settings.close() }
        let window = try #require(settings.window)
        let content = try #require(window.contentView)
        let split = try #require(window.contentViewController as? NSSplitViewController)
        let materials = normalizeOffscreenMaterials(content)
        defer { restore(materials) }
        let sidebarTable = try #require(
            descendants(NSTableView.self, in: content).first {
                $0.accessibilityLabel() == "Settings Pages"
            })
        var contrastSamples: [[String: Any]] = []
        var accessibilityIssues: [String] = []
        var keyLoop: [String] = []

        for (appearanceName, appearanceNameValue) in Self.appearances {
            window.appearance = NSAppearance(named: appearanceNameValue)
            window.setContentSize(NSSize(width: 900, height: 680))
            prepareForDisplay(window)
            for (pageName, tab) in Self.pages {
                settings.select(tab)
                prepareForDisplay(window)
                #expect(
                    sidebarTable.selectedRow == settingsPageRow(for: tab),
                    "\(pageName) \(appearanceName): native sidebar selection"
                )
                let detail = split.splitViewItems[1].viewController.view

                let expectedHeadings: [String]
                switch tab {
                case .connection: expectedHeadings = ["Address", "Authentication", "Behavior"]
                case .roles: expectedHeadings = ["Identity Assignment", "Manage Personas"]
                case .about: expectedHeadings = ["Protocol Documentation", "Components & Licenses"]
                }
                let labels = descendants(NSTextField.self, in: detail).filter {
                    !$0.isHidden && !$0.stringValue.isEmpty && $0.alphaValue > 0
                }
                let strings = Set(labels.map(\.stringValue))
                for heading in expectedHeadings {
                    #expect(strings.contains(heading), "Missing English heading \(heading) on \(pageName)")
                }
                for value in strings {
                    #expect(!["TODO", "FIXME", "missing value", "<null>"].contains(value))
                    #expect(!value.contains("Optional("))
                    #expect(!value.contains("\\("))
                }

                let controls = descendants(NSControl.self, in: detail).filter(isInteractive)
                for control in controls where !hasAccessibleName(control) {
                    accessibilityIssues.append("\(pageName): \(type(of: control)) has no accessible name")
                }
                if tab != .about {
                    let save = try #require(descendants(ActionButton.self, in: detail).first { $0.title == "Save" })
                    let cancel = try #require(descendants(ActionButton.self, in: detail).first { $0.title == "Cancel" })
                    #expect(save.keyEquivalent == "\r")
                    #expect(cancel.keyEquivalent == "\u{1b}")
                } else {
                    let done = try #require(descendants(ActionButton.self, in: detail).first { $0.title == "Done" })
                    #expect(done.keyEquivalent == "\r")
                }
                if keyLoop.isEmpty {
                    keyLoop = collectKeyLoop(window: window, controls: controls)
                }

                for label in descendants(NSTextField.self, in: detail) where isTextLabel(label) {
                    let ratio = try contrastRatio(for: label, appearance: appearanceNameValue)
                    let primary = (label.textColor?.alphaComponent ?? 1) >= 0.7
                    if ratio < 4.5 {
                        accessibilityIssues.append(
                            "\(pageName) \(appearanceName): \(label.stringValue.prefix(32)) contrast \(ratio)")
                    }
                    contrastSamples.append([
                        "page": pageName, "appearance": appearanceName, "text": label.stringValue,
                        "ratio": ratio, "primary": primary, "fontSize": label.font?.pointSize ?? 0,
                        "belowAA": ratio < 4.5 && (label.font?.pointSize ?? 13) < 18,
                    ])
                }
            }
        }

        for (appearanceName, appearanceNameValue) in Self.appearances {
            window.appearance = NSAppearance(named: appearanceNameValue)
            settings.select(.connection)
            prepareForDisplay(window)
            let sidebar = split.splitViewItems[0].viewController.view
            if let row = descendants(NSTableRowView.self, in: sidebar).first(where: { $0.isSelected }),
                let label = descendants(NSTextField.self, in: row).first(where: { $0.stringValue == "Connection" })
            {
                let ratio = try contrastRatio(for: label, appearance: appearanceNameValue)
                contrastSamples.append([
                    "page": "sidebar", "appearance": appearanceName, "text": label.stringValue,
                    "ratio": ratio, "primary": true, "fontSize": label.font?.pointSize ?? 0,
                    "belowAA": ratio < 4.5,
                ])
                if ratio < 4.5 {
                    accessibilityIssues.append("sidebar \(appearanceName) selected row contrast \(ratio)")
                }
            }
        }

        settings.select(.connection)
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 780, height: 560))
        prepareForDisplay(window)
        let detail = split.splitViewItems[1].viewController.view
        let host = try #require(
            descendants(NSTextField.self, in: detail).first { $0.placeholderString == "Host" })
        let port = try #require(
            descendants(NSTextField.self, in: detail).first { $0.placeholderString == "Port" })
        let longHost = "bot-gateway.production.example.internal.region.example.com.bot-gateway.example.net"
        host.stringValue = longHost
        port.stringValue = "65535"
        host.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: host))
        prepareForDisplay(window)
        let endpoint = try #require(
            descendants(NSTextField.self, in: detail).first {
                $0.stringValue.contains("ws://") || $0.stringValue.contains("API:")
            })
        #expect(endpoint.stringValue.contains(longHost))
        #expect(endpoint.isSelectable)
        #expect(endpoint.bounds.width > 100)
        #expect(endpoint.bounds.height > 18, "A long endpoint must wrap instead of clipping")
        let scroll = try #require(descendants(NSScrollView.self, in: detail).first)
        let document = try #require(scroll.documentView)
        #expect(endpoint.frame.width <= document.bounds.width + 1)
        #expect(endpoint.frame.height > (endpoint.font?.pointSize ?? 12) * 1.2)
        if let output = previewDirectory {
            try writeSnapshot(content, name: "settings-connection-long-endpoint-min-light", directory: output)
            let boxFrames = descendants(NSBox.self, in: content).map { box in
                [
                    "frame": NSStringFromRect(box.frame),
                    "content": box.contentView.map { NSStringFromRect($0.frame) } ?? "nil",
                    "subviews": box.subviews.map { NSStringFromRect($0.frame) },
                ] as [String: Any]
            }
            var keyLoopStatus = keyLoop
            if let save = descendants(ActionButton.self, in: content).first(where: { $0.title == "Save" }),
                let cancel = descendants(ActionButton.self, in: content).first(where: { $0.title == "Cancel" })
            {
                keyLoopStatus.append(
                    "Save acceptsFirstResponder=\(save.acceptsFirstResponder) key=\(save.keyEquivalent)")
                keyLoopStatus.append(
                    "Cancel acceptsFirstResponder=\(cancel.acceptsFirstResponder) key=\(cancel.keyEquivalent)")
            }
            try writeJSON(
                [
                    "contrast": contrastSamples, "keyLoop": keyLoopStatus, "issues": accessibilityIssues,
                    "boxes": boxFrames,
                    "configuration": [
                        "protocol": "Milky 1.3", "transport": "Milky Service", "port": 63612,
                    ],
                ],
                name: "settings-accessibility.json", directory: output)
        }
        #expect(accessibilityIssues.isEmpty, "\(accessibilityIssues)")
        #expect(keyLoop.contains("Settings Pages"))
        #expect(keyLoop.contains("Host") && keyLoop.contains("Port"))
        #expect(keyLoop.contains("Save Settings") && keyLoop.contains("Cancel Settings"))
        let footer = try #require(
            descendants(ActionButton.self, in: content).first { $0.title == "Save" })
        let cancel = try #require(
            descendants(ActionButton.self, in: content).first { $0.title == "Cancel" })
        #expect(footer.acceptsFirstResponder && cancel.acceptsFirstResponder)
        #expect(footer.keyEquivalent == "\r" && cancel.keyEquivalent == "\u{1b}")

        let protocolPopup = try #require(
            descendants(NSPopUpButton.self, in: detail).first {
                $0.titleOfSelectedItem == "Milky 1.3"
            })
        protocolPopup.selectItem(withTitle: "OneBot V11")
        try activate(protocolPopup)
        prepareForDisplay(window)
        let transportPopup = try #require(
            descendants(NSPopUpButton.self, in: detail).first {
                $0.itemArray.map(\.title).contains("WebSocket Server")
            })
        transportPopup.selectItem(withTitle: "WebSocket Server")
        try activate(transportPopup)
        prepareForDisplay(window)
        let oneBotLoop = collectKeyLoop(window: window, controls: [])
        #expect(oneBotLoop.contains("Resource Host"))
        #expect(!oneBotLoop.contains("Encrypt Key"))
        #expect(!oneBotLoop.contains("Verification Token"))
    }

    @Test(
        "Settings layout and page switching are measured when a preview directory is requested",
        .enabled(if: nativeSettingsPreviewRequested))
    func performance() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let clock = ContinuousClock()
        var construction: [Duration] = []
        var firstLayout: [Duration] = []
        for _ in 0..<10 {
            let start = clock.now
            let settings = SettingsWindowController(environment: fixture.environment, tab: .connection)
            let window = try #require(settings.window)
            construction.append(clock.now - start)
            let layoutStart = clock.now
            window.setContentSize(NSSize(width: 900, height: 680))
            layoutOffscreen(window)
            firstLayout.append(clock.now - layoutStart)
            settings.close()
        }

        var pageSwitches: [String: [Duration]] = [:]
        var renders: [Duration] = []
        for (appearanceName, appearanceNameValue) in Self.appearances {
            let settings = SettingsWindowController(environment: fixture.environment, tab: .connection)
            defer { settings.close() }
            let window = try #require(settings.window)
            window.appearance = NSAppearance(named: appearanceNameValue)
            window.setContentSize(NSSize(width: 900, height: 680))
            layoutOffscreen(window)
            let content = try #require(window.contentView)
            let materials = normalizeOffscreenMaterials(content)
            defer { restore(materials) }
            let sidebarTable = try #require(
                descendants(NSTableView.self, in: content).first {
                    $0.accessibilityLabel() == "Settings Pages"
                })
            for (_, tab) in Self.pages {
                settings.select(tab)
                layoutOffscreen(window)
                #expect(sidebarTable.selectedRow == settingsPageRow(for: tab))
            }
            for iteration in 0..<12 {
                let (name, tab) = Self.pages[iteration % Self.pages.count]
                let start = clock.now
                settings.select(tab)
                layoutOffscreen(window)
                let elapsed = clock.now - start
                #expect(sidebarTable.selectedRow == settingsPageRow(for: tab))
                pageSwitches["\(appearanceName)-\(name)", default: []].append(elapsed)
            }
            for _ in 0..<5 {
                let start = clock.now
                _ = try nativeViewSnapshot(content)
                renders.append(clock.now - start)
            }
        }

        let report: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "operatingSystem": ProcessInfo.processInfo.operatingSystemVersionString,
            "construction": stats(construction),
            "firstLayout": stats(firstLayout),
            "pageSwitches": pageSwitches.mapValues(stats),
            "render": stats(renders),
            "sizes": Self.sizes.map { ["name": $0.0, "width": $0.1.width, "height": $0.1.height] },
        ]
        if let output = previewDirectory {
            try writeJSON(report, name: "settings-performance.json", directory: output)
        }
        #expect(construction.count == 10)
        #expect(firstLayout.count == 10)
        #expect(renders.count == 10)
        #expect(pageSwitches.values.allSatisfy { $0.count == 4 })
    }

    @Test("Settings shows one title and keeps content clear of the titlebar")
    func titleAndTitlebar() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let settings = SettingsWindowController(environment: fixture.environment, tab: .connection)
        defer { settings.close() }
        let window = try #require(settings.window)
        let content = try #require(window.contentView)
        let split = try #require(window.contentViewController as? NSSplitViewController)
        let materials = normalizeOffscreenMaterials(content)
        defer { restore(materials) }
        let sidebarTable = try #require(
            descendants(NSTableView.self, in: content).first {
                $0.accessibilityLabel() == "Settings Pages"
            })
        var diagnostics: [[String: Any]] = []

        for (appearanceName, appearance) in Self.appearances {
            window.appearance = NSAppearance(named: appearance)
            for (sizeName, size) in Self.sizes {
                window.setContentSize(size)
                prepareForDisplay(window)
                settings.select(.connection)
                prepareForDisplay(window)
                #expect(sidebarTable.selectedRow == settingsPageRow(for: .connection))
                let titleLabels = descendants(NSTextField.self, in: content).filter {
                    $0.stringValue == "Settings" && !$0.isHidden && $0.alphaValue > 0
                }
                let detail = split.splitViewItems[1].viewController.view
                let pageHeadings = descendants(NSTextField.self, in: detail).filter {
                    $0.stringValue == "Connection" && !$0.isHidden && $0.alphaValue > 0
                }
                let sidebar = split.splitViewItems[0].viewController.view
                let sidebarScroll = try #require(descendants(NSScrollView.self, in: sidebar).first)
                let heading = try #require(pageHeadings.first)
                let headingFrame = heading.convert(heading.bounds, to: content)
                let sidebarFrame = sidebarScroll.convert(sidebarScroll.bounds, to: content)
                let titlebarInset = max(0, content.frame.maxY - window.contentLayoutRect.maxY)
                diagnostics.append([
                    "appearance": appearanceName, "size": sizeName,
                    "windowTitle": window.title, "titleVisibility": window.titleVisibility.rawValue,
                    "contentTitleCount": titleLabels.count, "pageHeadingCount": pageHeadings.count,
                    "safeAreaTop": content.safeAreaInsets.top, "titlebarInset": titlebarInset,
                    "contentHeight": content.bounds.height,
                    "headingMinY": headingFrame.minY, "headingMaxY": headingFrame.maxY,
                    "sidebarMinY": sidebarFrame.minY, "sidebarMaxY": sidebarFrame.maxY,
                ])
            }
        }
        if let output = previewDirectory {
            try writeJSON(["diagnostics": diagnostics], name: "settings-title.json", directory: output)
        }
        #expect(window.title == "Settings")
        let visibleTitleCount =
            (window.titleVisibility == .visible ? 1 : 0)
            + (diagnostics.first?["contentTitleCount"] as? Int ?? 0)
        #expect(visibleTitleCount == 1, "Expected exactly one visible Settings title, found \(visibleTitleCount)")
        #expect(diagnostics.allSatisfy { ($0["pageHeadingCount"] as? Int) == 1 })
        for entry in diagnostics {
            let inset = entry["titlebarInset"] as? Double ?? 0
            let height = entry["contentHeight"] as? Double ?? 0
            let headingMaxY = entry["headingMaxY"] as? Double ?? 0
            let sidebarMaxY = entry["sidebarMaxY"] as? Double ?? 0
            let headingMinY = entry["headingMinY"] as? Double ?? 0
            let sidebarMinY = entry["sidebarMinY"] as? Double ?? 0
            #expect(headingMaxY <= height - inset + 1, "Page heading overlaps the titlebar: \(entry)")
            #expect(sidebarMaxY <= height - inset + 1, "Sidebar overlaps the titlebar: \(entry)")
            #expect(headingMinY >= 0 && sidebarMinY >= 0, "Content clipped below the window: \(entry)")
        }
    }

    @Test(
        "The main workspace renders offscreen for comparison in both appearances",
        .enabled(if: nativeSettingsPreviewRequested))
    func mainWorkspaceSnapshots() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let workspace = WorkspaceViewController(environment: fixture.environment, showcase: nil)
        let window = offscreenWindow(for: workspace, size: NSSize(width: 1320, height: 820))
        defer { closeOffscreen(window) }
        let content = try #require(window.contentView)
        let conversations = try #require(
            descendants(NSTableView.self, in: workspace.sidebar.view).first {
                $0.accessibilityLabel() == "Conversations"
            })
        for _ in 0..<100 where conversations.numberOfRows == 0 {
            try await Task.sleep(for: .milliseconds(10))
            prepareForDisplay(window)
        }
        #expect(conversations.numberOfRows > 0)
        let materials = normalizeOffscreenMaterials(content)
        defer { restore(materials) }
        for (appearanceName, appearance) in Self.appearances {
            window.appearance = NSAppearance(named: appearance)
            prepareForDisplay(window)
            if let output = previewDirectory {
                try writeSnapshot(content, name: "main-default-\(appearanceName)", directory: output)
            }
        }
    }

    // MARK: Render and measurement helpers

    private var previewDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["REI_WORKSPACE_PREVIEW_DIRECTORY"] else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func writeSnapshot(_ view: NSView, name: String, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try nativeViewSnapshot(view).write(to: directory.appendingPathComponent(name + ".png"))
    }

    private func writeJSON(_ value: [String: Any], name: String, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent(name))
    }

    private func normalizeOffscreenMaterials(
        _ root: NSView
    ) -> [(NSVisualEffectView, NSVisualEffectView.BlendingMode, NSVisualEffectView.State)] {
        descendants(NSVisualEffectView.self, in: root).map { effect in
            let original = (effect.blendingMode, effect.state)
            effect.state = .active
            if effect.blendingMode == .behindWindow { effect.blendingMode = .withinWindow }
            return (effect, original.0, original.1)
        }
    }

    private func prepareForDisplay(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        markNeedsDisplay(content)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
    }

    private func markNeedsDisplay(_ view: NSView) {
        view.needsDisplay = true
        for child in view.subviews { markNeedsDisplay(child) }
    }

    private func restore(
        _ materials: [(NSVisualEffectView, NSVisualEffectView.BlendingMode, NSVisualEffectView.State)]
    ) {
        for (view, blending, state) in materials {
            view.blendingMode = blending
            view.state = state
        }
    }

    private func settingsPageRow(for tab: ReiSettingsTab) -> Int {
        switch tab {
        case .connection: 0
        case .roles: 1
        case .about: 2
        }
    }

    private func isInteractive(_ control: NSControl) -> Bool {
        if control is NSPopUpButton || control is NSSwitch { return true }
        if let field = control as? NSTextField { return field.isEditable }
        if control is NSButton { return true }
        return false
    }

    private func isTextLabel(_ field: NSTextField) -> Bool {
        !field.isEditable && !field.isBordered && !field.stringValue.isEmpty && !field.isHidden
    }

    private func hasAccessibleName(_ control: NSControl) -> Bool {
        if let label = control.accessibilityLabel(), !label.isEmpty { return true }
        if let button = control as? NSButton, !button.title.isEmpty { return true }
        if let field = control as? NSTextField, !(field.placeholderString ?? "").isEmpty { return true }
        return false
    }

    private func collectKeyLoop(window: NSWindow, controls: [NSControl]) -> [String] {
        var names: [String] = []
        var seen = Set<ObjectIdentifier>()
        var view = window.initialFirstResponder
        while let current = view, seen.count < 100 {
            guard seen.insert(ObjectIdentifier(current)).inserted else { break }
            if let table = current as? NSTableView {
                names.append(table.accessibilityLabel() ?? "Table")
            }
            if let control = current as? NSControl {
                names.append(controlTitle(control))
            }
            view = current.nextKeyView
        }
        if names.isEmpty, let first = controls.first {
            view = first
            seen.removeAll()
            while let current = view, seen.count < 100 {
                guard seen.insert(ObjectIdentifier(current)).inserted else { break }
                if let table = current as? NSTableView {
                    names.append(table.accessibilityLabel() ?? "Table")
                }
                if let control = current as? NSControl { names.append(controlTitle(control)) }
                view = current.nextKeyView
            }
        }
        return names
    }

    private func controlTitle(_ control: NSControl) -> String {
        if let field = control as? NSTextField {
            return field.accessibilityLabel() ?? field.placeholderString ?? field.stringValue
        }
        if let button = control as? NSButton {
            return button.accessibilityLabel() ?? button.title
        }
        return control.accessibilityLabel() ?? String(describing: type(of: control))
    }

    private func contrastRatio(for label: NSTextField, appearance: NSAppearance.Name) throws -> Double {
        let appearanceValue = try #require(NSAppearance(named: appearance))
        var ratio = 0.0
        appearanceValue.performAsCurrentDrawingAppearance {
            let background = backgroundColor(for: label)
            let foreground = label.textColor ?? .labelColor
            let effectiveForeground = composite(foreground, over: background)
            ratio = contrast(effectiveForeground, background)
        }
        return ratio
    }

    private func backgroundColor(for view: NSView) -> NSColor {
        var current = view.superview
        while let candidate = current {
            if let row = candidate as? NSTableRowView, row.isSelected {
                return .unemphasizedSelectedContentBackgroundColor
            }
            if let box = candidate as? NSBox, box.boxType == .custom {
                let fill = box.fillColor
                if fill.alphaComponent > 0.5 { return fill }
            }
            current = candidate.superview
        }
        return .windowBackgroundColor
    }

    private func composite(_ foreground: NSColor, over background: NSColor) -> NSColor {
        guard let front = foreground.usingColorSpace(.sRGB),
            let back = background.usingColorSpace(.sRGB)
        else { return foreground }
        let alpha = front.alphaComponent
        return NSColor(
            srgbRed: front.redComponent * alpha + back.redComponent * (1 - alpha),
            green: front.greenComponent * alpha + back.greenComponent * (1 - alpha),
            blue: front.blueComponent * alpha + back.blueComponent * (1 - alpha), alpha: 1)
    }

    private func contrast(_ first: NSColor, _ second: NSColor) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private func luminance(_ color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }

    private func stats(_ durations: [Duration]) -> [String: Any] {
        let values = durations.map(milliseconds).sorted()
        guard !values.isEmpty else { return ["count": 0] }
        func percentile(_ fraction: Double) -> Double {
            values[min(values.count - 1, Int((Double(values.count - 1) * fraction).rounded()))]
        }
        return [
            "count": values.count, "minMs": values.first ?? 0, "medianMs": percentile(0.5),
            "p95Ms": percentile(0.95), "maxMs": values.last ?? 0, "samplesMs": values,
        ]
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
    }

    @MainActor
    private struct Fixture {
        let directory: URL
        let defaultsName: String
        let defaults: UserDefaults
        let environment: AppEnvironment
        let chat = Chat(scene: .group, peerID: "settings-group", selfID: "bot")

        init() async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "Rei-NativeSettings-\(UUID().uuidString)")
            defaultsName = "dev.rei.tests.native-settings.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: defaultsName))
            let store = try ReiStore()
            try await store.save(User(id: "bot", name: "Bot"))
            try await store.save(User(id: "author", name: "Author"))
            try await store.save(Group(id: chat.peerID, name: "Rei · Settings Review"))
            try await store.save(GroupMember(groupID: chat.peerID, userID: "author", role: .owner))
            try await store.save(GroupMember(groupID: chat.peerID, userID: "bot", role: .member))
            for index in 0..<4 {
                let sender = index.isMultiple(of: 2) ? "author" : "bot"
                try await store.save(
                    Message(
                        id: "settings-message-\(index)", seq: Int64(index), scene: chat.scene,
                        peerID: chat.peerID, senderID: sender, selfID: chat.selfID,
                        content: [.text("Settings review message \(index) · 中文")],
                        direction: sender == chat.selfID ? .outgoing : .incoming))
            }
            environment = AppEnvironment(
                store: store, assetStore: try AssetStore(directory: directory.appendingPathComponent("assets")),
                appLog: AppLog(directory: directory.appendingPathComponent("logs"), emitUnifiedLog: false),
                defaults: defaults)
            environment.setActiveUser("author")
            _ = await environment.setBotUser("bot")
            environment.selectedProtocol = .milky
            environment.settings.transport = .milkyService
            environment.settings.host = "127.0.0.1"
            environment.settings.port = 63612
            environment.selectChat(chat)
            for _ in 0..<100 where environment.messages.count < 4 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func remove() {
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
