import Foundation

/// Configuration for Rei's built-in local Streamable HTTP MCP server.
///
/// Disabled by default so the app does not open an extra listening socket until
/// the operator opts in. Loopback is the default host because an empty
/// ``accessToken`` accepts unauthenticated requests from local clients.
public struct MCPSettings: Codable, Sendable, Hashable {
    public static let defaultHost = "127.0.0.1"
    public static let defaultPort: UInt16 = 5710
    public static let endpointPath = "/mcp"

    public var isEnabled: Bool
    public var host: String
    public var port: UInt16
    public var accessToken: String

    public init(
        isEnabled: Bool = false,
        host: String = MCPSettings.defaultHost,
        port: UInt16 = MCPSettings.defaultPort,
        accessToken: String = ""
    ) {
        self.isEnabled = isEnabled
        self.host = host
        self.port = port
        self.accessToken = accessToken
    }

    public var normalizedHost: String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultHost : trimmed
    }

    public var isLoopbackHost: Bool {
        Self.isLoopbackHost(normalizedHost)
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        let lower = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "127.0.0.1" || lower == "localhost"
            || lower == "::1" || lower == "[::1]"
    }

    public var endpointURL: URL? {
        var components = URLComponents()
        components.scheme = "http"
        let resolved = normalizedHost
        if resolved.contains(":") && !resolved.hasPrefix("[") {
            components.host = "[\(resolved)]"
        } else {
            components.host = resolved
        }
        components.port = Int(port)
        components.path = Self.endpointPath
        return components.url
    }
}
