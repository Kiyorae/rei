import Foundation

/// Identifier minting.
///
/// Peers care about the *shape* of an ID: OneBot v11 declares `user_id` and
/// `message_id` as 64-bit integers, so anything Rei invents has to survive a
/// round-trip through an integer without collapsing. Every generator here emits
/// digits only, and stays inside `Int64`.
public enum IDGenerator {
    /// Monotonic counter shared by all ID kinds, so two IDs minted in the same
    /// millisecond still differ.
    private static let counter = Counter()

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0
        private var lastTick: UInt64 = 0

        /// Returns a strictly increasing (tick, sequence) pair with `seq < 1000`.
        func next(tick: UInt64) -> (tick: UInt64, seq: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            if tick > lastTick {
                lastTick = tick
                value = 0
            } else if value < 999 {
                value += 1
            } else {
                lastTick += 1
                value = 0
            }
            return (lastTick, value)
        }
    }

    private static let epochMillis: UInt64 = 1_700_000_000_000

    private static func stamped(prefix: UInt64, bodyDigits: Int) -> String {
        let ms = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        let (tick, seq) = counter.next(tick: ms)
        var modulus: UInt64 = 1
        for _ in 0..<bodyDigits { modulus *= 10 }
        let tickModulus = max(1, modulus / 1000)
        let elapsed = tick >= epochMillis ? tick - epochMillis : tick
        let body = (elapsed % tickModulus) * 1000 + seq
        let digits = String(body)
        let padding = String(repeating: "0", count: max(0, bodyDigits - digits.count))
        return "\(prefix)\(padding)\(digits)"
    }

    /// QQ-like account number (10 digits starting with 1).
    public static func userID() -> String { stamped(prefix: 1, bodyDigits: 9) }

    /// QQ-like group number (9 digits starting with 5).
    public static func groupID() -> String { stamped(prefix: 5, bodyDigits: 8) }

    /// Message ID (16 digits starting with 7, inside JSON 53-bit integer limits).
    /// Time-ordered across decades so "recall the last message" style lookups sort
    /// correctly, and always positive without leading zeros.
    public static func messageID() -> String { stamped(prefix: 7, bodyDigits: 15) }

    /// Correlation ID for a request/response pair or an event `id` field.
    public static func requestID() -> String { UUID().uuidString.lowercased() }

    /// Opaque token for a pending friend/group request that a peer later
    /// approves or rejects. OneBot calls this a "flag".
    public static func flag() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "") }
}
