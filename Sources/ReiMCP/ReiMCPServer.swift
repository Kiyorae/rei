import Foundation
import MCP
import ReiTransport

/// Runtime state of Rei's embedded MCP server.
public enum ReiMCPServerState: Sendable, Equatable {
    case stopped
    case running(host: String, port: UInt16)
    case failed(String)

    public var displayName: String {
        switch self {
        case .stopped:
            return "Stopped"
        case .running(let host, let port):
            let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            return "Running on http://\(formattedHost):\(port)\(MCPSettings.endpointPath)"
        case .failed(let reason):
            return "Failed: \(reason)"
        }
    }

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// Hosts Rei's local Streamable HTTP Model Context Protocol server over ``HTTPServer``.
///
/// Serves both stateless (2026-07-28) and stateful handshake-era MCP clients on
/// `POST /mcp` (plus `DELETE /mcp` for closing sessions). Requests are authenticated
/// against ``MCPSettings/accessToken`` before reaching MCP routing when a token is
/// configured, and non-loopback bindings require a non-empty token.
public actor ReiMCPServer {
    public static let serverName = "io.github.kiyorae/rei"

    private let workspace: any ReiMCPWorkspace
    private let serverVersion: String
    private var httpServer: HTTPServer?
    private var router: Router?

    public private(set) var listeningPort: UInt16?

    public init(
        workspace: any ReiMCPWorkspace,
        serverVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    ) {
        self.workspace = workspace
        self.serverVersion = serverVersion
    }

    public func start(settings: MCPSettings) async throws -> UInt16 {
        await stop()

        let resolvedHost = settings.normalizedHost
        let accessToken = settings.accessToken
        if !MCPSettings.isLoopbackHost(resolvedHost), accessToken.isEmpty {
            throw ReiMCPWorkspaceError.invalidParameter(
                "An Access Token is required when binding the MCP server to a non-loopback host."
            )
        }

        let routerHolder = RouterHolder()
        let server = HTTPServer(host: resolvedHost, port: settings.port) { request in
            await Self.handleHTTPRequest(
                request,
                accessToken: accessToken,
                routerHolder: routerHolder
            )
        }
        try await server.start()

        guard let boundPort = server.listeningPort else {
            server.stop()
            throw TransportError.listenFailed(port: settings.port, underlying: "Unable to resolve listening port")
        }

        let router = Router(
            host: resolvedHost,
            port: Int(boundPort),
            serverVersion: serverVersion,
            workspace: workspace
        )
        do {
            try await router.start()
        } catch {
            server.stop()
            throw error
        }

        await routerHolder.set(router)
        self.httpServer = server
        self.router = router
        self.listeningPort = boundPort
        return boundPort
    }

    public func stop() async {
        httpServer?.stop()
        httpServer = nil
        listeningPort = nil
        if let router {
            await router.stop()
            self.router = nil
        }
    }

    // MARK: - HTTP Bridge

    private static func handleHTTPRequest(
        _ request: ReiTransport.HTTPRequest,
        accessToken: String,
        routerHolder: RouterHolder
    ) async -> ReiTransport.HTTPResponse {
        guard request.path == MCPSettings.endpointPath else {
            return .json(Data(#"{"error":"Not Found"}"#.utf8), status: 404)
        }

        if !accessToken.isEmpty {
            guard let supplied = singleBearerToken(in: request.headers),
                constantTimeEquals(supplied, accessToken)
            else {
                return ReiTransport.HTTPResponse(
                    status: 401,
                    headers: [
                        ("Content-Type", "application/json; charset=utf-8"),
                        ("WWW-Authenticate", "Bearer"),
                    ],
                    body: Data(#"{"error":"Unauthorized"}"#.utf8)
                )
            }
        }

        if request.method == "GET" {
            return ReiTransport.HTTPResponse(
                status: 405,
                headers: [("Allow", "POST, DELETE")],
                body: Data()
            )
        }

        guard let router = await routerHolder.get() else {
            return .json(Data(#"{"error":"MCP server is starting"}"#.utf8), status: 503)
        }

        let mcpRequest = MCP.HTTPRequest(
            method: request.method,
            headerFields: request.headers.all,
            body: request.body.isEmpty ? nil : request.body,
            path: request.path
        )
        let mcpResponse = await router.handle(mcpRequest)
        return await convertResponse(mcpResponse)
    }

    /// Extracts a Bearer token only when at most one `Authorization` header was sent.
    private static func singleBearerToken(in headers: HTTPHeaders) -> String? {
        let values = headers.values(for: "Authorization")
        guard values.count == 1 else { return nil }
        let raw = values[0].trimmingCharacters(in: .whitespaces)
        let parts = raw.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].lowercased() == "bearer", !parts[1].isEmpty else {
            return nil
        }
        return String(parts[1])
    }

    private static func convertResponse(_ response: MCP.HTTPResponse) async -> ReiTransport.HTTPResponse {
        let headers = response.headers.map { (name: $0.key, value: $0.value) }
        switch response.body {
        case .empty:
            return ReiTransport.HTTPResponse(status: response.statusCode, headers: headers, body: Data())
        case .data(let data):
            return ReiTransport.HTTPResponse(status: response.statusCode, headers: headers, body: data)
        case .stream(let stream):
            var buffer = Data()
            do {
                for try await chunk in stream {
                    buffer.append(chunk)
                }
            } catch {
                // Return any chunks already emitted or empty body on cancellation.
            }
            return ReiTransport.HTTPResponse(status: response.statusCode, headers: headers, body: buffer)
        }
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in a.indices {
            diff |= a[index] ^ b[index]
        }
        return diff == 0
    }
}

// MARK: - Host & Origin Validation

/// Protects against DNS rebinding and cross-origin browser requests while honoring
/// explicit operator host bindings.
private struct ReiMCPHostOriginValidator: HTTPRequestValidator {
    private let delegate: OriginValidator?
    private let allowedBrowserOrigins: Set<String>

    init(host: String, port: Int) {
        let lower = host.lowercased()
        let loopbackHosts = [
            "127.0.0.1:\(port)",
            "localhost:\(port)",
            "[::1]:\(port)",
        ]
        let loopbackOrigins = [
            "http://127.0.0.1:\(port)",
            "http://localhost:\(port)",
            "http://[::1]:\(port)",
        ]

        if lower == "0.0.0.0" || lower == "::" || lower == "[::]" {
            // Wildcard interface binding (always gated by Bearer token authentication):
            // accept any Host header reaching the socket, but still reject browser Origin
            // headers outside loopback.
            delegate = nil
            allowedBrowserOrigins = Set(loopbackOrigins)
        } else if MCPSettings.isLoopbackHost(lower) {
            delegate = OriginValidator.localhost(port: port)
            allowedBrowserOrigins = Set(loopbackOrigins)
        } else {
            let bracketed = lower.contains(":") && !lower.hasPrefix("[") ? "[\(lower)]" : lower
            let customHost = "\(bracketed):\(port)"
            let customOrigin = "http://\(customHost)"
            delegate = OriginValidator(
                allowedHosts: loopbackHosts + [customHost],
                allowedOrigins: loopbackOrigins + [customOrigin]
            )
            allowedBrowserOrigins = Set(loopbackOrigins + [customOrigin])
        }
    }

    func validate(_ request: MCP.HTTPRequest, context: HTTPValidationContext) -> MCP.HTTPResponse? {
        if let delegate {
            return delegate.validate(request, context: context)
        }
        if let origin = request.value(forHeader: HTTPHeaderName.origin)?.lowercased(),
            !allowedBrowserOrigins.contains(origin)
        {
            return .error(
                statusCode: 403,
                .invalidRequest("Forbidden: Origin not allowed"),
                sessionID: nil
            )
        }
        return nil
    }
}

// MARK: - Dual-Era MCP Router

private actor RouterHolder {
    private var router: Router?

    func set(_ router: Router) {
        self.router = router
    }

    func get() -> Router? {
        router
    }
}

private actor Router {
    private struct Session {
        let server: Server
        let transport: StatefulHTTPServerTransport
        var lastUsed = Date()
        var inFlight = 0
    }

    static let maxSessions = 32
    static let idleTimeout: TimeInterval = 600

    private let hostValidator: ReiMCPHostOriginValidator
    private let serverVersion: String
    private let workspace: any ReiMCPWorkspace
    private let stateless: StatelessHTTPServerTransport
    private var statelessServer: Server?
    private var sessions: [String: Session] = [:]
    private var pendingSessions = 0
    private var reaperTask: Task<Void, Never>?

    init(host: String, port: Int, serverVersion: String, workspace: any ReiMCPWorkspace) {
        let validator = ReiMCPHostOriginValidator(host: host, port: port)
        self.hostValidator = validator
        self.serverVersion = serverVersion
        self.workspace = workspace
        stateless = StatelessHTTPServerTransport(
            validators: [
                validator,
                AcceptHeaderValidator(mode: .requiresJSON),
                ContentTypeValidator(),
                ProtocolVersionValidator(),
            ]
        )
    }

    func start() async throws {
        let server = await makeServer()
        try await server.start(transport: stateless)
        statelessServer = server
        reaperTask = Task { [weak self] in
            await self?.reapIdleSessions()
        }
    }

    func stop() async {
        reaperTask?.cancel()
        reaperTask = nil
        if let statelessServer {
            await statelessServer.stop()
            self.statelessServer = nil
        }
        for id in Array(sessions.keys) {
            await close(id)
        }
    }

    func handle(_ request: MCP.HTTPRequest) async -> MCP.HTTPResponse {
        if request.statelessProtocolVersion != nil {
            return await stateless.handleRequest(request)
        }

        if let id = request.value(forHeader: HTTPHeaderName.sessionID) {
            guard let session = sessions[id] else {
                return .error(statusCode: 404, .invalidRequest("Session not found"))
            }
            sessions[id]?.lastUsed = Date()
            sessions[id]?.inFlight += 1
            let response = await session.transport.handleRequest(request)
            if request.method == "DELETE", response.statusCode == 200 {
                await close(id)
                return response
            }
            return tracked(response) { await self.finished(id) }
        }

        guard request.method == "POST", Self.isInitialize(request.body) else {
            return .error(statusCode: 400, .invalidRequest("Missing Mcp-Session-Id; send initialize first"))
        }
        guard sessions.count + pendingSessions < Self.maxSessions else {
            return .error(statusCode: 503, .internalError("Too many sessions"))
        }
        pendingSessions += 1
        defer { pendingSessions -= 1 }

        let transport = StatefulHTTPServerTransport(
            validators: [
                hostValidator,
                AcceptHeaderValidator(mode: .requiresEventStream),
                ContentTypeValidator(),
                ProtocolVersionValidator(),
                SessionValidator(),
            ]
        )
        let server = await makeServer()
        do {
            try await server.start(transport: transport)
        } catch {
            return .error(statusCode: 500, .internalError("\(error)"))
        }

        let response = await transport.handleRequest(request)
        if let id = response.headers[HTTPHeaderName.sessionID], response.statusCode == 200 {
            sessions[id] = Session(server: server, transport: transport, inFlight: 1)
            return tracked(response) { await self.finished(id) }
        }
        await server.stop()
        return response
    }

    private func makeServer() async -> Server {
        let server = Server(name: ReiMCPServer.serverName, version: serverVersion)
        await ReiMCPTools.register(on: server, workspace: workspace)
        return server
    }

    private static func isInitialize(_ body: Data?) -> Bool {
        guard let body, let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return false
        }
        return message["method"] as? String == "initialize"
    }

    private nonisolated func tracked(
        _ response: MCP.HTTPResponse,
        onEnd: @escaping @Sendable () async -> Void
    ) -> MCP.HTTPResponse {
        guard case .stream(let events) = response.body else {
            Task { await onEnd() }
            return response
        }
        let (forwarded, continuation) = AsyncThrowingStream<Data, Swift.Error>.makeStream()
        let forwarding = Task {
            do {
                for try await chunk in events { continuation.yield(chunk) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
            await onEnd()
        }
        continuation.onTermination = { _ in forwarding.cancel() }
        var copy = response
        copy.body = .stream(forwarded)
        return copy
    }

    private func finished(_ id: String) {
        sessions[id]?.inFlight -= 1
        sessions[id]?.lastUsed = Date()
    }

    private func close(_ id: String) async {
        await sessions.removeValue(forKey: id)?.server.stop()
    }

    private func reapIdleSessions() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                break
            }
            for id in Array(sessions.keys) {
                guard let session = sessions[id],
                    session.inFlight == 0,
                    Date().timeIntervalSince(session.lastUsed) > Self.idleTimeout
                else { continue }
                await close(id)
            }
        }
    }
}
