import Foundation
import ReiCore
import ReiProtocol
import ReiTransport
import Testing

@Suite("Session Diagnostics")
struct SessionDiagnosticTests {
    @Test("Only internal Milky failures emit a diagnostic", arguments: ["internal", "expected"])
    func milkyFailures(kind: String) async throws {
        let fixture = try await startMilkySession()
        do {
            let response = try await request("POST", "/api/\(kind)_failure", to: fixture.origin)
            #expect(response.status == 200)
            let payload = try JSONValue.decode(from: response.body)
            #expect(payload["message"]?.stringValue == "\(kind)-error-raw")
            await fixture.session.stop()
            let diagnostics = await collect(fixture.diagnostics)
            #expect(diagnostics == (kind == "internal" ? [.requestFailed] : []))
            let replies = await collect(fixture.traffic).filter { $0.direction == .reply }
            #expect(replies.compactMap { $0.payload["message"]?.stringValue } == ["\(kind)-error-raw"])
        } catch {
            await fixture.session.stop()
            throw error
        }
    }

    @Test("Bot HTTP 5xx responses report a sanitized diagnostic")
    func botHTTPFailures() async throws {
        let session = ProtocolSession(
            implementation: DiagnosticBotAPIEndpoint(),
            platform: PlatformService(store: try ReiStore()),
            settings: ConnectionSettings(
                transport: .botAPI,
                host: "127.0.0.1",
                port: 0,
                autoReconnect: false
            )
        )
        let diagnostics = await session.diagnostics()

        do {
            try await session.start()
            let origin = try await readyOrigin(of: session)

            let unsupported = try await request("GET", "/unsupported", to: origin)
            #expect(unsupported.status == 501)
            let response = try await request("GET", "/internal", to: origin)
            #expect(response.status == 500)
            #expect(String(decoding: response.body, as: UTF8.self) == "internal-http-raw")

            await session.stop()

            let received = await collect(diagnostics)
            #expect(received == [.requestFailed])
        } catch {
            await session.stop()
            throw error
        }
    }

    private func startMilkySession() async throws -> MilkySessionFixture {
        let session = ProtocolSession(
            implementation: DiagnosticMilkyImplementation(),
            platform: PlatformService(store: try ReiStore()),
            settings: ConnectionSettings(
                transport: .milkyService,
                host: "127.0.0.1",
                port: 0,
                autoReconnect: false
            )
        )
        let diagnostics = await session.diagnostics()
        let traffic = await session.trafficLog()
        do {
            try await session.start()
            return MilkySessionFixture(
                session: session,
                origin: try await readyOrigin(of: session),
                diagnostics: diagnostics,
                traffic: traffic
            )
        } catch {
            await session.stop()
            throw error
        }
    }

    private func readyOrigin(of session: ProtocolSession) async throws -> URL {
        guard case .ready(let port) = await session.state else {
            throw TransportError.connectFailed("Protocol session did not reach ready state")
        }
        return try #require(URL(string: "http://127.0.0.1:\(port)"))
    }

    private func request(
        _ method: String,
        _ path: String,
        to origin: URL
    ) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: try #require(URL(string: path, relativeTo: origin)?.absoluteURL))
        request.httpMethod = method
        if method != "GET" {
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (body, response) = try await URLSession.shared.data(for: request)
        let status = try #require((response as? HTTPURLResponse)?.statusCode)
        return (status, body)
    }

    private func collect<Element: Sendable>(_ stream: AsyncStream<Element>) async -> [Element] {
        var elements: [Element] = []
        for await element in stream {
            elements.append(element)
        }
        return elements
    }
}

private struct MilkySessionFixture {
    let session: ProtocolSession
    let origin: URL
    let diagnostics: AsyncStream<SessionDiagnostic>
    let traffic: AsyncStream<TrafficEntry>
}

private final class DiagnosticMilkyImplementation: ProtocolImplementation {
    static let identifier = "test.session-diagnostics.milky"
    static let displayName = "Session Diagnostics Milky"
    static let supportedTransports: Set<TransportMode> = [.milkyService]

    let selfID = "10001"

    func handle(call: ProtocolCall) async -> ProtocolReply {
        switch call.name {
        case "expected_failure":
            return ProtocolReply(retcode: -400, message: "expected-error-raw")
        case "internal_failure":
            return ProtocolReply(
                retcode: -404,
                message: "internal-error-raw",
                isInternalFailure: true
            )
        default:
            return ProtocolReply(retcode: -404, message: "Unknown action", httpStatus: 404)
        }
    }

    func envelope(for reply: ProtocolReply, echo: JSONValue?) -> JSONValue {
        if reply.isSuccess {
            return ["status": "ok", "retcode": 0, "data": reply.data]
        }
        return [
            "status": "failed",
            "retcode": .number(Double(reply.retcode)),
            "message": .string(reply.message),
        ]
    }

    func encode(event: DomainEvent) async -> [OutboundFrame] { [] }
}

private final class DiagnosticBotAPIEndpoint: BotAPIEndpoint {
    static let identifier = "test.session-diagnostics.bot-api"
    static let displayName = "Session Diagnostics Bot API"

    let selfID = "10001"

    func validateConfiguration() throws {}

    func response(to request: HTTPRequest) async -> HTTPResponse {
        switch request.path {
        case "/unsupported": return .empty(status: 501)
        case "/internal":
            return .text("internal-http-raw", status: 500)
        default:
            return .empty(status: 404)
        }
    }

    func upgrade(_ request: HTTPRequest) -> HTTPServer.WebSocketUpgradeDecision { .decline }
    func opened(_ socket: HTTPWebSocketConnection) async throws {}
    func received(_ frame: WebSocketFrame, on socket: HTTPWebSocketConnection) async throws {}
    func closed(_ id: String) async {}
    func deliver(_ event: OutboundFrame, to socket: HTTPWebSocketConnection) async throws {}
    func deliverCallback(_ event: OutboundFrame) async throws {}
    func encode(event: DomainEvent) async -> [OutboundFrame] { [] }
}
