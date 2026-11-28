import ReiCore
import ReiTransport

struct GatewaySession {
    static let replayLimit = 128
    static let sessionLimit = 64
    static let retention: Duration = .seconds(60)

    let intents: Int
    private(set) var socket: HTTPWebSocketConnection?
    private(set) var disconnectedAt: ContinuousClock.Instant?
    private(set) var sequence = 0
    private(set) var highestOffered = 0
    var isWriting = false

    private var cursor = 0
    private var journal: [JSONValue] = []
    private var catchUp: ArraySlice<JSONValue> = []
    private var duringIdentify: [JSONValue]? = []

    init(intents: Int, socket: HTTPWebSocketConnection) {
        self.intents = intents
        self.socket = socket
    }

    mutating func append(_ event: JSONValue) {
        var fields = event.objectValue ?? [:]
        fields["op"] = 0
        fields["s"] = JSONValue(sequence + 1)
        let packet = JSONValue.object(fields)
        if journal.count < Self.replayLimit {
            journal.append(packet)
        } else {
            journal[sequence % Self.replayLimit] = packet
        }
        sequence += 1
    }

    mutating func stage(_ event: JSONValue) -> Bool {
        if let count = duringIdentify?.count {
            guard count < Self.replayLimit else { return false }
            duringIdentify?.append(event)
        } else {
            append(event)
        }
        return true
    }

    mutating func finishIdentify() {
        let waiting = duringIdentify ?? []
        duringIdentify = nil
        for event in waiting { append(event) }
    }

    func expired(at now: ContinuousClock.Instant) -> Bool {
        disconnectedAt.map { $0.duration(to: now) >= Self.retention } ?? false
    }

    mutating func detach(at now: ContinuousClock.Instant) {
        socket = nil
        disconnectedAt = now
        isWriting = false
        catchUp = []
    }

    mutating func resume(on socket: HTTPWebSocketConnection, after acknowledged: Int, at now: ContinuousClock.Instant)
        -> Bool
    {
        guard disconnectedAt != nil, !expired(at: now), highestOffered > 0,
            acknowledged >= sequence - journal.count, acknowledged <= highestOffered
        else { return false }
        let missed = (acknowledged..<sequence).map { journal[$0 % Self.replayLimit] }
        guard stage(["t": "RESUMED", "d": [:]]) else { return false }
        catchUp = missed[...]
        self.socket = socket
        disconnectedAt = nil
        cursor = acknowledged
        return true
    }

    mutating func nextPacket() throws -> JSONValue? {
        guard cursor < sequence else { return nil }
        let packet: JSONValue
        if let replayed = catchUp.popFirst() {
            packet = replayed
        } else {
            guard cursor >= sequence - journal.count else { throw APIError.invalid }
            packet = journal[cursor % Self.replayLimit]
        }
        cursor += 1
        highestOffered = max(highestOffered, cursor)
        return packet
    }
}
