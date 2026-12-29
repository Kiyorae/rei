import Foundation
import Sentry
import Testing

@testable import ReiLogging

@Suite("Sentry reporting")
struct SentryReportingTests {
    @Test func configuration() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SentryReporting.enabled(in: defaults))
        defaults.set(false, forKey: "diagnostics.sentryEnabled")
        #expect(!SentryReporting.enabled(in: defaults))
        let url = try #require(SentryReporting.options().parsedDsn?.url)
        #expect(url.scheme == "https")
        #expect(url.host == "o4505203476660224.ingest.us.sentry.io")
        #expect(url.lastPathComponent == "4512661551054848")
        #expect(url.password == nil)
    }

    @Test func handledErrorsOnlyUseTypedFields() throws {
        let options = SentryReporting.options()
        #expect(!options.sendDefaultPii && !options.enableNetworkTracking && !options.enableAutoSessionTracking)
        #expect(options.tracePropagationTargets.isEmpty && options.maxAttachmentSize == 0)
        let beforeSend = try #require(options.beforeSend)
        let error = NSError(domain: "private", code: 81_726_354, userInfo: [NSLocalizedDescriptionKey: "private"])
        var filter = SentryEventFilter()
        #expect(filter.report(for: .operationCompleted(.sendMessage)) == nil)
        let failure = AppLogEvent.operationReturnedError(operation: .sendMessage, failure: AppLogFailure(error))
        let candidate = filter.report(for: failure)
        let app = try #require(candidate)
        app.tags = ["protocol": "private"]
        app.message = SentryMessage(formatted: "private")
        app.extra = ["token": "private"]
        let clean = try #require(beforeSend(app))
        #expect(clean.message?.formatted == "app.message.send.returnedError")
        #expect(
            clean.tags == [
                "operation": "message.send", "category": "application", "error.domain": "redacted.errorDomain",
            ])
        let body = try JSONSerialization.data(withJSONObject: clean.serialize())
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("private") && !text.contains("81726354"))
        #expect(beforeSend(Event(level: .error)) == nil)
        let logFilter = try #require(options.beforeSendLog)
        #expect(logFilter(SentryLog(level: .error, body: "private")) == nil)
    }

    @Test func sessionFailuresAreBoundedAndLabeled() throws {
        var filter = SentryEventFilter()
        let now = ContinuousClock.now
        for kind in AppLogProtocol.allCases {
            let request = AppLogEvent.connectionRequested(protocolKind: kind, transportKind: .botAPI, port: 5700)
            #expect(filter.report(for: request) == nil)
            let failure = AppLogEvent.protocolFailure(.requestFailed)
            let candidate = filter.report(for: failure, now: now)
            let report = try #require(candidate)
            #expect(report.dimensions == ["protocol": kind.rawValue, "category": "connection", "transport": "botAPI"])
            #expect(filter.report(for: failure, now: now) == nil)
            #expect(filter.report(for: failure, now: now + .seconds(60)) != nil)
            #expect(filter.report(for: .sessionEventDeliveryFailed)?.level == .warning)
        }
    }

    @Test func nativeCrashKeepsOnlySymbolicationData() throws {
        let event = Event(level: .fatal)
        let frame = Frame()
        frame.fileName = "/Users/private/file.swift"
        frame.function = "private"
        frame.vars = ["secret": "private"]
        frame.instructionAddress = "0x1234"
        let exception = Exception(value: "private", type: "private")
        exception.mechanism = Mechanism(type: "private")
        exception.stacktrace = SentryStacktrace(frames: [frame], registers: ["private": "private"])
        event.exceptions = [exception]
        let image = DebugMeta()
        image.debugID = UUID().uuidString
        image.imageAddress = "0x1000"
        image.codeFile = "/Users/private/Rei"
        event.debugMeta = [image]
        event.user = User(userId: "private")
        event.request = SentryRequest()
        event.request?.url = "https://private.invalid/?access_token=private"
        event.context = ["device": ["name": "private"]]
        event.breadcrumbs = [Breadcrumb(level: .info, category: "private")]
        event.extra = ["secret": "private"]
        event.tags = ["account": "private"]
        event.sdk = ["version": "9.38.0", "name": "private", "settings": ["infer_ip": "auto"]]
        let beforeSend = try #require(SentryReporting.options().beforeSend)
        let clean = try #require(beforeSend(event))
        let data = try JSONSerialization.data(withJSONObject: clean.serialize())
        #expect(!String(decoding: data, as: UTF8.self).contains("private"))
        #expect(clean.debugMeta?.first?.debugID == image.debugID)
        #expect(clean.debugMeta?.first?.codeFile == "Rei")
        #expect((clean.sdk?["settings"] as? [String: String]) == ["infer_ip": "never"])
        #expect(clean.exceptions?.first?.stacktrace?.frames.first?.instructionAddress == "0x1234")
    }

    @Test func performanceTransactionsOnlyKeepAllowlistedFields() throws {
        let options = SentryReporting.options()
        let beforeSend = try #require(options.beforeSend)
        let beforeSendSpan = try #require(options.beforeSendSpan)

        let traceID = String(repeating: "a", count: 32)
        let spanID = String(repeating: "b", count: 16)

        let transaction = Event(level: .info)
        transaction.type = "transaction"
        transaction.transaction = SentryReporting.TraceOperation.mcpToolCall.rawValue
        transaction.startTimestamp = Date(timeIntervalSince1970: 1_700_000_000)
        transaction.timestamp = Date(timeIntervalSince1970: 1_700_000_001)
        transaction.context = [
            "trace": [
                "trace_id": traceID,
                "span_id": spanID,
                "op": "private",
                "status": "ok",
                "description": "private",
                "data": ["secret": "private"],
            ],
            "device": ["name": "private"],
        ]
        transaction.tags = [
            "protocol": AppLogProtocol.oneBotV11.rawValue,
            "transport": AppLogTransport.webSocketServer.rawValue,
            "scene": SentryReporting.TraceScene.group.rawValue,
            "workspace.mode": SentryReporting.TraceWorkspaceMode.standard.rawValue,
            "mcp.tool": SentryReporting.TraceMCPTool.sendMessage.rawValue,
            "outcome": SentryReporting.TraceOutcome.ok.rawValue,
            "account": "private",
            "token": "secret",
        ]
        transaction.user = User(userId: "private")
        transaction.request = SentryRequest()
        transaction.request?.url = "https://private.invalid/?access_token=secret"
        transaction.breadcrumbs = [Breadcrumb(level: .info, category: "private")]
        transaction.extra = ["body": "private"]

        let clean = try #require(beforeSend(transaction))
        let serialized = clean.serialize()
        let data = try JSONSerialization.data(withJSONObject: serialized)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("private") && !text.contains("secret"))
        #expect(clean.type == "transaction")
        #expect(clean.transaction == "mcp.tool.call")
        let trace = try #require(clean.context?["trace"] as? [String: String])
        #expect(
            trace == [
                "trace_id": traceID,
                "span_id": spanID,
                "op": "mcp.tool.call",
                "status": "ok",
            ])
        #expect(
            clean.tags == [
                "protocol": "oneBotV11",
                "transport": "webSocketServer",
                "scene": "group",
                "workspace.mode": "standard",
                "mcp.tool": "send_message",
                "outcome": "ok",
            ])

        // Reject invalid enum values and untrusted status strings.
        let tainted = Event(level: .info)
        tainted.type = "transaction"
        tainted.transaction = SentryReporting.TraceOperation.sessionStart.rawValue
        tainted.context = [
            "trace": [
                "trace_id": traceID,
                "span_id": spanID,
                "op": "session.start",
                "status": "private",
            ]
        ]
        tainted.tags = [
            "protocol": "private",
            "mcp.tool": "private",
            "outcome": "private",
        ]
        let cleanTainted = try #require(beforeSend(tainted))
        let taintedTrace = try #require(cleanTainted.context?["trace"] as? [String: String])
        #expect(taintedTrace["status"] == nil)
        #expect(cleanTainted.tags == nil)

        // Drop unknown transaction names completely.
        let unknown = Event(level: .info)
        unknown.type = "transaction"
        unknown.transaction = "private.operation"
        unknown.context = ["trace": ["trace_id": traceID, "span_id": spanID]]
        #expect(beforeSend(unknown) == nil)

        // Drop arbitrary child spans.
        let span = SentrySDK.startTransaction(name: "private", operation: "private")
        #expect(beforeSendSpan(span) == nil)
    }

    @Test func privacyManifestDocumentsAllTraceOperationsAndRedactions() {
        #expect(SentryPrivacyManifest.summarySections.count == 2)
        let document = SentryPrivacyManifest.formattedDocument
        for operation in SentryReporting.TraceOperation.allCases {
            #expect(document.contains(operation.rawValue))
        }
        #expect(document.contains("infer_ip"))
        #expect(document.contains("beforeSendSpan"))
        #expect(document.contains("4512661551054848"))
    }
}
