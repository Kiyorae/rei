import Foundation

/// Single source of truth describing what Rei sends to Sentry and what it strips
/// before any payload leaves the device.
public enum SentryPrivacyManifest {
    public struct Section: Sendable, Equatable {
        public let title: String
        public let items: [String]

        public init(title: String, items: [String]) {
            self.title = title
            self.items = items
        }
    }

    public static let summarySections: [Section] = [
        Section(
            title: "Sent (Allowlisted Only)",
            items: [
                "Crash exception types, instruction addresses, and binary UUIDs for symbolication",
                "Fixed error identifiers, failure categories, allowlisted error domains, and protocol/transport labels (max 1/min per kind)",
                "Performance timings (\(operationList)) with closed-enum tags only",
                "App version, build number, and development/production environment",
            ]
        ),
        Section(
            title: "Always Redacted or Disabled",
            items: [
                "Message bodies, attachments, persona/group names, and account or user IDs",
                "Access tokens, credentials, endpoints, request URLs, and raw wire traffic",
                "Exception text, local file paths, device/user context, breadcrumbs, child spans, and IP/geo data",
            ]
        ),
    ]

    public static var footerNote: String {
        "Changes apply immediately. Traces sample 100% in Debug builds and 10% in Release builds."
    }

    public static var formattedDocument: String {
        let operations = SentryReporting.TraceOperation.allCases.map { "  - \($0.rawValue)" }.joined(separator: "\n")
        let protocols = AppLogProtocol.allCases.map(\.rawValue).joined(separator: ", ")
        let transports = AppLogTransport.allCases.map(\.rawValue).joined(separator: ", ")
        let scenes = SentryReporting.TraceScene.allCases.map(\.rawValue).joined(separator: ", ")
        let workspaceModes = SentryReporting.TraceWorkspaceMode.allCases.map(\.rawValue).joined(separator: ", ")
        let mcpTools = SentryReporting.TraceMCPTool.allCases.map(\.rawValue).joined(separator: ", ")
        let outcomes = SentryReporting.TraceOutcome.allCases.map(\.rawValue).joined(separator: ", ")

        return """
            Rei Sentry Diagnostics & Redaction Manifest
            ===========================================

            Every event is rebuilt from a strict allowlist inside `SentryReporting` before
            leaving the app. Anything not listed below is dropped client-side.

            1. Crashes & App Hangs
            ----------------------
            Kept:
              - Known exception or hang type (unknown types become "Rei native exception")
              - Unhandled crash mechanism flag
              - Stack frame instruction address, image address, and in-app flag
              - Mach-O binary UUID, load address, VM address, size, and "Rei" image name
            Stripped:
              - Exception messages, local file paths, function names, register values, and variables
              - Full binary paths on disk (only the "Rei" binary name is retained)

            2. Handled Errors & Failure Logs
            --------------------------------
            Kept:
              - Fixed app event identifier (for example, app.message.send.returnedError)
              - Failure category, operation enum, and allowlisted error domain
              - Protocol and transport enum labels for connection failures
              - Rate-limited to at most 1 event per minute per failure kind and protocol
            Stripped:
              - Raw NSError descriptions, non-allowlisted error domains, and numeric error details
              - Unrecognized log messages and all SDK-attached log attributes

            3. Performance Traces
            ---------------------
            Allowed transaction names:
            \(operations)

            Allowed trace metadata:
              - trace_id (32 hex chars), span_id (16 hex chars), op, and status (ok, cancelled, internal_error)
              - Sampling rate: 100% in Debug (development), 10% in Release (production)

            Allowed closed-enum tags:
              - protocol: \(protocols)
              - transport: \(transports)
              - scene: \(scenes)
              - workspace.mode: \(workspaceModes)
              - mcp.tool: \(mcpTools)
              - outcome: \(outcomes)

            Stripped:
              - Any unknown transaction name or non-allowlisted tag key/value
              - All child spans (dropped via beforeSendSpan) and span descriptions/data

            4. Always Disabled or Stripped
            ------------------------------
              - Default PII collection: disabled (sendDefaultPii = false)
              - IP inference: explicitly disabled (sdk.settings.infer_ip = "never")
              - Server-side scrubbing: IP storage disabled and $user.geo.** removed
              - User context, device/OS context, request URLs, extra payloads: stripped
              - Breadcrumbs: disabled (maxBreadcrumbs = 0, beforeBreadcrumb drops all)
              - Attachments & metrics: disabled (maxAttachmentSize = 0, beforeSendMetric drops all)
              - Auto-instrumentation: network, file I/O, Core Data, session tracking, and trace propagation disabled
              - Raw Events traffic inspector and exported log files remain strictly local

            5. Control & Destination
            ------------------------
              - Opt-out: Settings > About > Privacy > "Send diagnostics to Sentry" (takes effect immediately)
              - Release metadata: app version, build number, and environment (development / production)
              - Destination: https://o4505203476660224.ingest.us.sentry.io (project 4512661551054848)
            """
    }

    private static var operationList: String {
        SentryReporting.TraceOperation.allCases.map(\.rawValue).joined(separator: ", ")
    }
}
