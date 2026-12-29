import Foundation
import Sentry
import Synchronization

public enum SentryReporting {
    private static let preference = "diagnostics.sentryEnabled"
    private static let filter = Mutex<SentryEventFilter?>(nil)
    private static let dsn =
        "https://cbd5c127837fea27359a735addc78625@o4505203476660224.ingest.us.sentry.io/4512661551054848"

    @MainActor public static var isEnabled: Bool {
        get { enabled(in: .standard) }
        set {
            UserDefaults.standard.set(newValue, forKey: preference)
            if newValue { start() } else { stop() }
        }
    }

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preference) as? Bool ?? true
    }

    @MainActor public static func start() {
        guard isEnabled, !SentrySDK.isEnabled else { return }
        SentrySDK.start(options: options())
        filter.withLock { $0 = SentryEventFilter() }
    }

    @MainActor public static func stop() {
        filter.withLock { $0 = nil }
        if SentrySDK.isEnabled { SentrySDK.close() }
    }

    package enum TraceOperation: String, CaseIterable, Sendable {
        case workspaceOpen = "workspace.open"
        case sessionStart = "session.start"
        case chatLoad = "chat.load"
        case messageSend = "message.send"
        case mcpStart = "mcp.start"
        case mcpToolCall = "mcp.tool.call"
    }

    package enum TraceOutcome: String, CaseIterable, Sendable {
        case ok
        case cancelled
        case error

        var spanStatus: SentrySpanStatus {
            switch self {
            case .ok: .ok
            case .cancelled: .cancelled
            case .error: .internalError
            }
        }
    }

    package enum TraceScene: String, CaseIterable, Sendable {
        case group
        case friend
        case temp
    }

    package enum TraceWorkspaceMode: String, CaseIterable, Sendable {
        case standard
        case demo
    }

    package enum TraceMCPTool: String, CaseIterable, Sendable {
        case getStatus = "get_status"
        case connect
        case disconnect
        case listPersonas = "list_personas"
        case createPersona = "create_persona"
        case setActivePersona = "set_active_persona"
        case listConversations = "list_conversations"
        case createGroup = "create_group"
        case sendMessage = "send_message"
        case getMessages = "get_messages"
        case getRawEvents = "get_raw_events"
    }

    package struct TraceTags: Sendable, Equatable {
        package var protocolKind: AppLogProtocol?
        package var transportKind: AppLogTransport?
        package var scene: TraceScene?
        package var workspaceMode: TraceWorkspaceMode?
        package var mcpTool: TraceMCPTool?

        package init(
            protocolKind: AppLogProtocol? = nil,
            transportKind: AppLogTransport? = nil,
            scene: TraceScene? = nil,
            workspaceMode: TraceWorkspaceMode? = nil,
            mcpTool: TraceMCPTool? = nil
        ) {
            self.protocolKind = protocolKind
            self.transportKind = transportKind
            self.scene = scene
            self.workspaceMode = workspaceMode
            self.mcpTool = mcpTool
        }

        var dictionary: [String: String] {
            var values: [String: String] = [:]
            if let protocolKind { values["protocol"] = protocolKind.rawValue }
            if let transportKind { values["transport"] = transportKind.rawValue }
            if let scene { values["scene"] = scene.rawValue }
            if let workspaceMode { values["workspace.mode"] = workspaceMode.rawValue }
            if let mcpTool { values["mcp.tool"] = mcpTool.rawValue }
            return values
        }
    }

    private struct SpanBox: @unchecked Sendable {
        let span: Span
    }

    package final class TraceHandle: Sendable {
        private let state: Mutex<SpanBox?>

        fileprivate init(_ span: Span?) {
            self.state = Mutex(span.map(SpanBox.init))
        }

        package func finish(_ outcome: TraceOutcome = .ok) {
            let active = state.withLock { current -> SpanBox? in
                defer { current = nil }
                return current
            }
            guard let active else { return }
            active.span.setTag(value: outcome.rawValue, key: "outcome")
            active.span.finish(status: outcome.spanStatus)
        }
    }

    package static func begin(_ operation: TraceOperation, tags: TraceTags = .init()) -> TraceHandle {
        guard SentrySDK.isEnabled else { return TraceHandle(nil) }
        let trace = SentrySDK.startTransaction(
            name: operation.rawValue, operation: operation.rawValue, bindToScope: false
        )
        for (key, value) in tags.dictionary {
            trace.setTag(value: value, key: key)
        }
        return TraceHandle(trace)
    }

    package static func measure<T>(
        _ operation: TraceOperation,
        tags: TraceTags = .init(),
        isolation: isolated (any Actor)? = #isolation,
        body: () async throws -> T
    ) async rethrows -> T {
        let trace = begin(operation, tags: tags)
        do {
            let result = try await body()
            trace.finish(.ok)
            return result
        } catch is CancellationError {
            trace.finish(.cancelled)
            throw CancellationError()
        } catch {
            trace.finish(.error)
            throw error
        }
    }

    static func options() -> Options {
        let options = Options()
        options.dsn = dsn
        #if DEBUG
            options.environment = "development"
            options.tracesSampleRate = 1
        #else
            options.environment = "production"
            options.tracesSampleRate = 0.1
        #endif
        options.enableUncaughtNSExceptionReporting = true
        options.enableMemoryIntrospection = false
        options.sendDefaultPii = false
        options.enableAutoSessionTracking = false
        options.enableScopePersistence = false
        options.enableAutoPerformanceTracing = false
        options.enableNetworkTracking = false
        options.enableCaptureFailedRequests = false
        options.tracePropagationTargets = []
        options.enableFileIOTracing = false
        options.enableCoreDataTracing = false
        options.enableAutoBreadcrumbTracking = false
        options.enableNetworkBreadcrumbs = false
        options.maxBreadcrumbs = 0
        options.beforeBreadcrumb = { _ in nil }
        options.beforeSendSpan = { _ in nil }
        options.beforeSendLog = { log in
            guard AppLogCategory(rawValue: log.body) != nil else { return nil }
            // SDK enrichment can include a device or user identifier.
            log.attributes = [:]
            return log
        }
        options.beforeSendMetric = { _ in nil }
        options.sendClientReports = false
        options.maxAttachmentSize = 0
        options.attachStacktrace = false
        options.beforeSend = { [release = options.releaseName, environment = options.environment] event in
            guard let clean = sanitized(event) else { return nil }
            clean.releaseName = release
            clean.environment = environment
            return clean
        }
        return options
    }

    static func record(_ event: AppLogEvent) {
        if let report = filter.withLock({ $0?.report(for: event) }) {
            SentrySDK.capture(event: report)
            if event.level == .warning {
                SentrySDK.logger.warn(event.category.rawValue)
            } else {
                SentrySDK.logger.error(event.category.rawValue)
            }
        }
    }

    /// Rebuild from the allowlist. SDK crash events can carry serialized scope
    /// data independently of their public user and breadcrumb properties.
    private static func sanitized(_ source: Event) -> Event? {
        let clean = Event(level: source.level)
        clean.eventId = source.eventId
        clean.timestamp = source.timestamp
        // Preserve the SDK's explicit IP opt-out even when discarding all SDK metadata.
        if let version = source.sdk?["version"] as? String,
            version.wholeMatch(of: /[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/) != nil
        {
            clean.sdk = ["name": "sentry.cocoa", "version": version, "settings": ["infer_ip": "never"]]
        }
        if source.type == "transaction" {
            // Sentry exposes the transaction name and root span only in the serialized event.
            let data = source.serialize()
            guard let name = data["transaction"] as? String, let operation = TraceOperation(rawValue: name),
                let context = data["contexts"] as? [String: Any], let trace = context["trace"] as? [String: Any],
                let traceID = trace["trace_id"] as? String, traceID.count == 32, traceID.allSatisfy(\.isHexDigit),
                let spanID = trace["span_id"] as? String, spanID.count == 16, spanID.allSatisfy(\.isHexDigit)
            else { return nil }
            var traceContext: [String: String] = [
                "trace_id": traceID,
                "span_id": spanID,
                "op": operation.rawValue,
            ]
            if let status = trace["status"] as? String,
                ["ok", "cancelled", "internal_error"].contains(status)
            {
                traceContext["status"] = status
            }
            clean.type = "transaction"
            clean.transaction = operation.rawValue
            clean.startTimestamp = source.startTimestamp
            clean.context = ["trace": traceContext]
            let rawTags = (data["tags"] as? [String: String]) ?? source.tags
            let cleanTags = allowedTransactionTags(rawTags)
            if !cleanTags.isEmpty {
                clean.tags = cleanTags
            }
            return clean
        }
        if let report = source as? ReiFailureEvent {
            clean.message = SentryMessage(formatted: report.identifier)
            clean.tags = report.dimensions
            clean.fingerprint = [report.identifier, report.dimensions["protocol"] ?? "desktop"]
            return clean
        }

        guard source.level == .fatal || source.exceptions?.isEmpty == false else { return nil }
        let original = source.exceptions?.first
        let type = original?.type ?? ""
        let knownTypes = [
            "EXC_BAD_ACCESS", "EXC_BAD_INSTRUCTION", "EXC_ARITHMETIC", "EXC_BREAKPOINT", "EXC_CRASH",
            "SIGABRT", "SIGSEGV", "SIGILL", "SIGBUS", "SIGTRAP", "NSInvalidArgumentException", "NSRangeException",
            "NSInternalInconsistencyException", "App Hanging", "App Hang",
        ]
        let exception = Exception(value: nil, type: knownTypes.contains(type) ? type : "Rei native exception")
        let stack =
            original?.stacktrace ?? source.threads?.first(where: { $0.crashed?.boolValue == true })?.stacktrace
            ?? source.stacktrace
        if let stack {
            let frames = stack.frames.compactMap { original -> Frame? in
                guard let instruction = address(original.instructionAddress) else { return nil }
                let frame = Frame()
                frame.instructionAddress = instruction
                frame.imageAddress = address(original.imageAddress)
                frame.inApp = original.inApp
                return frame
            }
            exception.stacktrace = SentryStacktrace(frames: frames, registers: [:])
        }
        if source.level == .fatal {
            let mechanism = Mechanism(type: "generic")
            mechanism.handled = false
            exception.mechanism = mechanism
        }
        clean.exceptions = [exception]
        clean.debugMeta = source.debugMeta?.compactMap { image in
            guard let id = image.debugID.flatMap(UUID.init(uuidString:)),
                let base = address(image.imageAddress)
            else { return nil }
            let result = DebugMeta()
            result.type = "macho"
            if image.codeFile?.hasSuffix("/Rei") == true { result.codeFile = "Rei" }
            result.debugID = id.uuidString
            result.imageAddress = base
            result.imageVmAddress = address(image.imageVmAddress)
            result.imageSize = image.imageSize
            return result
        }
        return clean
    }

    private static func allowedTransactionTags(_ tags: [String: String]?) -> [String: String] {
        guard let tags else { return [:] }
        var clean: [String: String] = [:]
        if let value = tags["protocol"], AppLogProtocol(rawValue: value) != nil {
            clean["protocol"] = value
        }
        if let value = tags["transport"], AppLogTransport(rawValue: value) != nil {
            clean["transport"] = value
        }
        if let value = tags["scene"], TraceScene(rawValue: value) != nil {
            clean["scene"] = value
        }
        if let value = tags["workspace.mode"], TraceWorkspaceMode(rawValue: value) != nil {
            clean["workspace.mode"] = value
        }
        if let value = tags["mcp.tool"], TraceMCPTool(rawValue: value) != nil {
            clean["mcp.tool"] = value
        }
        if let value = tags["outcome"], TraceOutcome(rawValue: value) != nil {
            clean["outcome"] = value
        }
        return clean
    }

    private static func address(_ value: String?) -> String? {
        guard let value, value.hasPrefix("0x"), let number = UInt64(value.dropFirst(2), radix: 16) else { return nil }
        return "0x" + String(number, radix: 16)
    }
}

/// Only typed events can supply a handled report. Never copy mutable SDK tags.
final class ReiFailureEvent: Event {
    let identifier: String
    let dimensions: [String: String]

    @available(*, unavailable)
    required init() { fatalError("A typed app event is required") }

    fileprivate init(_ event: AppLogEvent, connection: (AppLogProtocol, AppLogTransport)?) {
        identifier = event.identifier
        var tags = ["category": event.category.rawValue]
        tags["operation"] = event.fields.operation?.rawValue
        tags["error.domain"] = event.fields.errorDomain
        if event.category == .connection, let (kind, transport) = connection {
            tags["protocol"] = kind.rawValue
            tags["transport"] = transport.rawValue
        }
        dimensions = tags
        super.init(level: event.level == .warning ? .warning : .error)
    }
}

struct SentryEventFilter {
    private var connection: (AppLogProtocol, AppLogTransport)?
    private var lastSent: [String: ContinuousClock.Instant] = [:]

    mutating func report(for event: AppLogEvent, now: ContinuousClock.Instant = .now) -> ReiFailureEvent? {
        switch event {
        case .connectionRequested(let kind, let transport, _):
            connection = (kind, transport)
            return nil
        case .sessionStopped:
            connection = nil
            return nil
        case .sessionEventDeliveryFailed:
            break
        default:
            guard event.level == .error else { return nil }
        }
        // Bound retry storms by a finite combination of enum values.
        let key = event.identifier + (event.category == .connection ? connection?.0.rawValue ?? "" : "")
        if let last = lastSent[key], now - last < .seconds(60) { return nil }
        lastSent[key] = now
        return ReiFailureEvent(event, connection: connection)
    }
}
