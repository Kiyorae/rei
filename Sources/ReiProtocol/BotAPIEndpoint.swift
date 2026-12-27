import Foundation
import ReiCore
import ReiTransport

public protocol BotAPIEndpoint: ProtocolImplementation {
    func validateConfiguration() throws
    func inspectorPayload(for frame: OutboundFrame) -> JSONValue
    func response(to request: HTTPRequest) async -> HTTPResponse
    func upgrade(_ request: HTTPRequest) -> HTTPServer.WebSocketUpgradeDecision
    func opened(_ socket: HTTPWebSocketConnection) async throws
    func received(_ frame: WebSocketFrame, on socket: HTTPWebSocketConnection) async throws
    func closed(_ id: String) async
    func deliver(_ event: OutboundFrame, to socket: HTTPWebSocketConnection) async throws
    func deliverCallback(_ event: OutboundFrame) async throws
    /// Whether an error from a gateway callback should be reported as an internal failure.
    func shouldReportGatewayFailure(_ error: any Error) -> Bool
}

extension BotAPIEndpoint {
    public static var supportedTransports: Set<TransportMode> { [.botAPI] }

    public func inspectorPayload(for frame: OutboundFrame) -> JSONValue { frame.payload }

    public func handle(call: ProtocolCall) async -> ProtocolReply {
        ProtocolReply(retcode: 404, message: "Use the platform's HTTP API.", httpStatus: 404)
    }

    public func envelope(for reply: ProtocolReply, echo: JSONValue?) -> JSONValue { reply.data }

    public func shouldReportGatewayFailure(_ error: any Error) -> Bool { true }
}
