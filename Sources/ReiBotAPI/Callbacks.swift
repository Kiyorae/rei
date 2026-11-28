import CommonCrypto
import CryptoKit
import Foundation
import ReiCore
import ReiTransport
import Security

extension BotAPI {
    func verifyCallback(_ client: HTTPWebhookClient) async throws {
        let challenge = UUID().uuidString
        let timestamp = String(Int(Date.now.timeIntervalSince1970))
        let payload: JSONValue
        if kind == .qqOfficial {
            payload = ["op": 13, "d": ["plain_token": .string(challenge), "event_ts": .string(timestamp)]]
        } else {
            payload = [
                "type": "url_verification", "challenge": .string(challenge),
                "token": .string(settings.verificationToken),
            ]
        }
        let delivery = try callbackPacket(payload)
        let reply = try await JSONValue.decode(from: client.challenge(delivery.body, headers: delivery.headers))
        if kind == .qqOfficial {
            guard reply["plain_token"] == .string(challenge), let hex = reply["signature"]?.stringValue,
                hex.utf8.count == 128, let signature = Data(hexString: hex),
                try signingKey().publicKey.isValidSignature(signature, for: Data((timestamp + challenge).utf8))
            else { throw APIError.unauthorized }
        } else if reply["challenge"] != .string(challenge) {
            throw APIError.unauthorized
        }
    }

    func callbackPacket(_ payload: JSONValue) throws -> (body: Data, headers: HTTPHeaders) {
        let body = try payload.encoded()
        let timestamp = String(Int(Date.now.timeIntervalSince1970))
        if kind == .qqOfficial {
            let signature = try signingKey().signature(for: Data(timestamp.utf8) + body)
            return (
                body,
                HTTPHeaders([
                    ("X-Signature-Timestamp", timestamp), ("X-Signature-Ed25519", signature.hexString),
                    ("X-Bot-Appid", appID),
                ])
            )
        }
        guard !settings.encryptKey.isEmpty else { return (body, HTTPHeaders()) }
        let encrypted = try encryptedBody(body)
        let nonce = UUID().uuidString
        let signature = Data(SHA256.hash(data: Data((timestamp + nonce + settings.encryptKey).utf8) + encrypted))
            .hexString
        return (
            encrypted,
            HTTPHeaders([
                ("X-Lark-Request-Timestamp", timestamp), ("X-Lark-Request-Nonce", nonce),
                ("X-Lark-Signature", signature),
            ])
        )
    }

    private func signingKey() throws -> Curve25519.Signing.PrivateKey {
        let bytes = Array(settings.accessToken.utf8)
        guard !bytes.isEmpty else { throw APIError.unauthorized }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data((0..<32).map { bytes[$0 % bytes.count] }))
    }

    private func encryptedBody(_ body: Data) throws -> Data {
        let key = Array(SHA256.hash(data: Data(settings.encryptKey.utf8)))
        var iv = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        guard SecRandomCopyBytes(kSecRandomDefault, iv.count, &iv) == errSecSuccess else {
            throw APIError.internalError
        }
        let capacity = body.count + kCCBlockSizeAES128
        var encrypted = [UInt8](repeating: 0, count: capacity)
        var written = 0
        let status = body.withUnsafeBytes { bytes in
            CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count,
                iv, bytes.baseAddress, bytes.count, &encrypted, capacity, &written)
        }
        guard status == kCCSuccess else { throw APIError.internalError }
        let payload: JSONValue = [
            "encrypt": .string((Data(iv) + Data(encrypted.prefix(written))).base64EncodedString())
        ]
        return try payload.encoded()
    }
}

extension Data {
    fileprivate var hexString: String { map { String(format: "%02x", $0) }.joined() }

    fileprivate init?(hexString: String) {
        var remaining = hexString[...]
        self.init()
        while !remaining.isEmpty {
            let pair = remaining.prefix(2)
            guard pair.utf8.count == 2, let byte = UInt8(pair, radix: 16) else { return nil }
            append(byte)
            remaining = remaining.dropFirst(2)
        }
    }
}
