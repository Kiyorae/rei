import Foundation
import ReiCore
import ReiMilky
import ReiOneBot
import ReiProtocol
import Testing

private struct UnexpectedFailure: Error, LocalizedError, Sendable {
    var errorDescription: String? { "Injected server failure" }
}

private struct FailingOneBotAssetResolver: AssetResolver {
    private let stubAsset = Asset(id: "asset", name: "asset.bin", byteCount: 3, source: .inline)
    var conversionFailure: (any Error)?
    var rangeFailure: (any Error)?
    var readFailure: (any Error)?

    func reference(for asset: Asset, version: OneBotVersion) async -> AssetReference {
        AssetReference(identifier: asset.id, url: "http://127.0.0.1/assets/\(asset.id)")
    }

    func asset(forIdentifier identifier: String, kind: ReiOneBot.AssetKind) async -> Asset? {
        stubAsset
    }

    func asset(forReference reference: String, url: String?, kind: ReiOneBot.AssetKind) async -> Asset? {
        stubAsset
    }

    func store(data: Data, name: String) async -> Asset? {
        nil
    }

    func data(for asset: Asset) async -> Data? {
        Data("abc".utf8)
    }

    func data(for asset: Asset, range: Range<Int64>) async throws -> Data {
        if let rangeFailure { throw rangeFailure }
        return Data(repeating: 0, count: Int(range.upperBound - range.lowerBound))
    }

    func read(from url: URL, headers: [String: String]) async throws -> Data {
        if let readFailure { throw readFailure }
        return Data()
    }

    func convertAudio(_ asset: Asset, to format: String) async throws -> Asset {
        if let conversionFailure { throw conversionFailure }
        return asset
    }
}

private struct FailingMilkyAssetResolver: MilkyAssetResolver {
    let failure: any Error

    func resource(for asset: Asset) async -> MilkyResource {
        MilkyResource(resourceID: asset.id, tempURL: "http://127.0.0.1/assets/\(asset.id)")
    }

    func ingest(uri: String, kind: ReiMilky.AssetKind) async -> Asset? {
        Asset(id: "asset", name: "file.txt", byteCount: 3, source: .inline)
    }

    func displayName(for userID: String) async -> String { userID }

    func replyReference(messageID: String) async -> MilkyReplyReference? { nil }

    func messageID(forSeq seq: Int64, in chat: Chat) async -> String? { nil }

    func fileHash(for asset: Asset) async throws -> String {
        throw failure
    }
}

@Suite("Adapter Failure Classification")
struct AdapterFailureTests {
    private func makeOneBot(
        _ version: OneBotVersion,
        resolver: FailingOneBotAssetResolver
    ) async throws -> OneBotProtocolImplementation {
        let store = try ReiStore()
        try await store.save(User(id: "10001", name: "Bot"))
        let platform = PlatformService(store: store)
        await platform.registerBot(id: "10001")
        return OneBotProtocolImplementation(
            version: version,
            selfID: "10001",
            platform: platform,
            assetResolver: resolver
        )
    }

    private func makeMilky(resolver: FailingMilkyAssetResolver) async throws -> MilkyProtocolImplementation {
        let store = try ReiStore()
        try await store.save(User(id: "10001", name: "Bot"))
        try await store.save(User(id: "10002", name: "Alice"))
        let platform = PlatformService(store: store)
        await platform.registerBot(id: "10001")
        return MilkyProtocolImplementation(
            selfID: "10001",
            platform: platform,
            assetResolver: resolver
        )
    }

    @Test("OneBot marks unclassified failures as internal and excludes cancellation")
    func oneBotUnexpectedAndCancellation() async throws {
        let unexpected = try await makeOneBot(
            .v12,
            resolver: FailingOneBotAssetResolver(readFailure: UnexpectedFailure())
        )
        let failed = await unexpected.handle(
            call: ProtocolCall(
                name: "upload_file",
                parameters: ["type": "url", "name": "x", "url": "https://example.test/file"]
            ))
        #expect(failed.retcode == 20002)
        #expect(failed.isInternalFailure)

        let cancelled = try await makeOneBot(
            .v11,
            resolver: FailingOneBotAssetResolver(conversionFailure: CancellationError())
        )
        let cancelledReply = await cancelled.handle(
            call: ProtocolCall(
                name: "get_record",
                parameters: ["file": "asset", "out_format": "m4a"]
            ))
        #expect(cancelledReply.retcode == 1000)
        #expect(!cancelledReply.isInternalFailure)
    }

    @Test("OneBot distinguishes conversion input errors from converter failures")
    func oneBotConversionFailures() async throws {
        let failures: [(MediaConversionError, Bool)] = [
            (.unsupportedFormat("imaginary"), false), (.missingAttachment, false), (.invalidAudio, false),
            (.converterUnavailable, true), (.storageFailure, true), (.timedOut, true), (.failed(1), true),
        ]
        for (failure, expectedInternal) in failures {
            let adapter = try await makeOneBot(.v11, resolver: FailingOneBotAssetResolver(conversionFailure: failure))
            let reply = await adapter.handle(
                call: ProtocolCall(name: "get_record", parameters: ["file": "asset", "out_format": "m4a"]))
            #expect(reply.retcode == 1000)
            #expect(reply.isInternalFailure == expectedInternal)
        }
    }

    @Test("OneBot keeps parameter, domain, segment, network and client-file failures non-internal")
    func oneBotExpectedFailures() async throws {
        let adapter = try await makeOneBot(
            .v12,
            resolver: FailingOneBotAssetResolver(readFailure: CocoaError(.fileReadCorruptFile))
        )
        let invalidParameter = await adapter.handle(
            call: ProtocolCall(
                name: "send_message",
                parameters: ["detail_type": "private", "user_id": "10002"]
            ))
        #expect(invalidParameter.retcode == 10003)
        #expect(!invalidParameter.isInternalFailure)

        let missingUser = await adapter.handle(
            call: ProtocolCall(name: "get_user_info", parameters: ["user_id": "missing"])
        )
        #expect(missingUser.retcode == 35000)
        #expect(!missingUser.isInternalFailure)

        let unsupportedSegment = await adapter.handle(
            call: ProtocolCall(
                name: "send_message",
                parameters: [
                    "detail_type": "private",
                    "user_id": "10002",
                    "message": [["type": "invented", "data": [:]]],
                ]
            ))
        #expect(unsupportedSegment.retcode == 10005)
        #expect(!unsupportedSegment.isInternalFailure)

        let unsupportedAction = await adapter.handle(
            call: ProtocolCall(name: "not_an_action", parameters: [:])
        )
        #expect(unsupportedAction.retcode == 10002)
        #expect(!unsupportedAction.isInternalFailure)

        let clientFile = await adapter.handle(
            call: ProtocolCall(
                name: "upload_file",
                parameters: ["type": "path", "name": "x", "path": "/missing/file"]
            ))
        #expect(clientFile.retcode == 32000)
        #expect(!clientFile.isInternalFailure)

        let network = try await makeOneBot(
            .v12,
            resolver: FailingOneBotAssetResolver(readFailure: URLError(.badServerResponse))
        )
        let networkReply = await network.handle(
            call: ProtocolCall(
                name: "upload_file",
                parameters: ["type": "url", "name": "x", "url": "https://example.test/file"]
            ))
        #expect(networkReply.retcode == 33000)
        #expect(!networkReply.isInternalFailure)
    }

    @Test("OneBot marks storage and internal file I/O failures as internal")
    func oneBotInternalFileFailures() async throws {
        let storage = try await makeOneBot(.v12, resolver: FailingOneBotAssetResolver())
        let upload = await storage.handle(
            call: ProtocolCall(
                name: "upload_file",
                parameters: ["type": "data", "name": "x", "data": "YWJj"]
            ))
        #expect(upload.retcode == 32000)
        #expect(upload.isInternalFailure)

        let io = try await makeOneBot(
            .v12,
            resolver: FailingOneBotAssetResolver(rangeFailure: CocoaError(.fileReadCorruptFile))
        )
        let read = await io.handle(
            call: ProtocolCall(
                name: "get_file_fragmented",
                parameters: ["stage": "transfer", "file_id": "asset", "offset": 0, "size": 3]
            ))
        #expect(read.retcode == 32000)
        #expect(read.isInternalFailure)
    }

    @Test("Milky marks unexpected failures as internal and excludes cancellation")
    func milkyUnexpectedAndCancellation() async throws {
        let failures: [(any Error, Bool)] = [
            (UnexpectedFailure(), true), (CocoaError(.fileReadCorruptFile), true),
            (CancellationError(), false), (CocoaError(.userCancelled), false),
        ]
        for (failure, expectedInternal) in failures {
            let adapter = try await makeMilky(resolver: FailingMilkyAssetResolver(failure: failure))
            let reply = await adapter.handle(
                call: ProtocolCall(
                    name: "upload_private_file",
                    parameters: [
                        "user_id": 10002,
                        "file_uri": "base64://YWJj",
                        "file_name": "file.txt",
                    ]
                ))
            #expect(reply.retcode == -404)
            #expect(reply.isInternalFailure == expectedInternal)
        }
    }

    @Test("Milky keeps parameter, domain and route failures non-internal")
    func milkyExpectedFailures() async throws {
        let adapter = try await makeMilky(
            resolver: FailingMilkyAssetResolver(failure: UnexpectedFailure())
        )
        let invalidParameter = await adapter.handle(
            call: ProtocolCall(name: "send_group_message", parameters: [:])
        )
        #expect(invalidParameter.retcode == -400)
        #expect(!invalidParameter.isInternalFailure)

        let missingUser = await adapter.handle(
            call: ProtocolCall(name: "get_user_profile", parameters: ["user_id": 10003])
        )
        #expect(missingUser.retcode == -404)
        #expect(!missingUser.isInternalFailure)

        let unknownRoute = await adapter.handle(
            call: ProtocolCall(name: "not_an_api", parameters: [:])
        )
        #expect(unknownRoute.retcode == -404)
        #expect(unknownRoute.httpStatus == 404)
        #expect(!unknownRoute.isInternalFailure)
    }
}
