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

    package enum Startup: String {
        case workspace = "workspace.open"
        case session = "session.start"
    }

    @MainActor package static func begin(_ startup: Startup) -> () -> Void {
        guard SentrySDK.isEnabled else { return {} }
        let trace = SentrySDK.startTransaction(name: startup.rawValue, operation: startup.rawValue, bindToScope: false)
        return { trace.finish() }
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
            guard let name = data["transaction"] as? String, let startup = Startup(rawValue: name),
                let context = data["contexts"] as? [String: Any], let trace = context["trace"] as? [String: Any],
                let traceID = trace["trace_id"] as? String, traceID.count == 32, traceID.allSatisfy(\.isHexDigit),
                let spanID = trace["span_id"] as? String, spanID.count == 16, spanID.allSatisfy(\.isHexDigit)
            else { return nil }
            clean.type = "transaction"
            clean.transaction = startup.rawValue
            clean.startTimestamp = source.startTimestamp
            clean.context = ["trace": ["trace_id": traceID, "span_id": spanID, "op": startup.rawValue]]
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
