import CryptoKit
import Foundation

public enum OrcaE2EETransport: String, Codable, Sendable {
    case direct
    case relay
}

public enum OrcaE2EEDirection: UInt8, Sendable {
    case mobileToDesktop = 0
    case desktopToMobile = 1
}

public enum OrcaE2EEPayloadKind: UInt8, Sendable {
    case text = 0
    case binary = 1
}

public enum OrcaE2EEError: Error, LocalizedError, Equatable, Sendable {
    case invalidPublicKey
    case invalidClientNonce
    case notReady
    case unexpectedReady
    case hostKeyMismatch
    case unsupportedCipher
    case authenticationRejected(code: String?)
    case decryptionFailed
    case encryptionFailed

    public var errorDescription: String? {
        switch self {
        case .invalidPublicKey:
            return "Invalid 32-byte host public key"
        case .invalidClientNonce:
            return "Invalid 32-byte client nonce"
        case .notReady:
            return "E2EE v2 handshake has not completed"
        case .unexpectedReady:
            return "Server sent an unexpected or malformed e2ee_ready frame"
        case .hostKeyMismatch:
            return "Server identity key does not match the paired host key"
        case .unsupportedCipher:
            return "Server did not select aes-256-gcm"
        case .authenticationRejected(let code):
            return code.map { "Authentication rejected (\($0))" } ?? "Authentication rejected"
        case .decryptionFailed:
            return "Failed to decrypt or authenticate E2EE v2 frame"
        case .encryptionFailed:
            return "Failed to encrypt E2EE v2 frame"
        }
    }
}

public enum OrcaE2EEAuthReply: Equatable, Sendable {
    case authenticated
    case rejected(type: String?, code: String?)
    case invalid
}

/// Wire-compatible implementation of Orca's `PairedE2EEV2ClientSession` using native Apple CryptoKit
/// (`Curve25519` + `HSalsa20` + `HKDF-SHA256` + `AES-256-GCM`).
public final class OrcaE2EEv2Session: @unchecked Sendable {
    public static let protocolName = "orca-mobile-e2ee"
    public static let transcriptDomain = "orca-mobile-e2ee/v2/transcript"
    private static let saltLabel = Data("orca-mobile-e2ee/v2/salt\0".utf8)
    private static let infoLabel = Data("orca-mobile-e2ee/v2/session\0".utf8)
    private static let frameVersion: UInt8 = 2
    private static let aesGcmIVLength = 12
    private static let aesGcmTagLength = 16

    public struct KeySchedule: Sendable {
        public let mobileToDesktopKey: SymmetricKey
        public let desktopToMobileKey: SymmetricKey
        public let sessionId: Data
        public let transcriptHash: Data
    }

    private let clientPrivateKey: Curve25519.KeyAgreement.PrivateKey
    private let pinnedDesktopPublicKey: Curve25519.KeyAgreement.PublicKey
    private let clientNonce: Data
    private let transport: OrcaE2EETransport
    private let relayHostId: String?

    private var schedule: KeySchedule?
    private var outboundCounter: UInt64 = 0
    private var inboundCounter: UInt64 = 0

    public var isReady: Bool { schedule != nil }

    public var transcriptHashB64: String? {
        schedule?.transcriptHash.base64EncodedString()
    }

    public init(
        desktopPublicKeyB64: String,
        transport: OrcaE2EETransport = .direct,
        relayHostId: String? = nil,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey = .init(),
        clientNonce: Data? = nil
    ) throws {
        guard let pkData = Self.decodeCanonicalBase64(desktopPublicKeyB64, expectedLength: 32) else {
            throw OrcaE2EEError.invalidPublicKey
        }
        let nonce: Data
        if let provided = clientNonce {
            guard provided.count == 32 else { throw OrcaE2EEError.invalidClientNonce }
            nonce = provided
        } else {
            nonce = Self.randomBytes(count: 32)
        }
        self.clientPrivateKey = clientPrivateKey
        self.pinnedDesktopPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pkData)
        self.clientNonce = nonce
        self.transport = transport
        self.relayHostId = relayHostId
    }

    /// Generates the exact JSON `e2ee_hello` v2 frame offering `aes-256-gcm`.
    public func helloText() -> String {
        var context: [String: JSONValue] = [
            "protocol": .string(Self.protocolName),
            "initiator": .string("mobile"),
            "responder": .string("desktop"),
            "transport": .string(transport.rawValue)
        ]
        if let relayHostId {
            context["relayHostId"] = .string(relayHostId)
        }
        let hello: JSONValue = .object([
            "type": .string("e2ee_hello"),
            "v": .int(2),
            "clientPublicKeyB64": .string(clientPrivateKey.publicKey.rawRepresentation.base64EncodedString()),
            "clientNonceB64": .string(clientNonce.base64EncodedString()),
            "capabilities": .object([
                "framing": .array([.int(2)]),
                "payloadKinds": .array([.string("text"), .string("binary")]),
                "ciphers": .array([.string("aes-256-gcm")])
            ]),
            "context": .object(context)
        ])
        return CanonicalJSON.encode(hello)
    }

    /// Validates the server's `e2ee_ready` JSON text and derives the v2 key schedule.
    public func acceptReadyText(_ readyText: String) throws {
        guard let data = readyText.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let ready) = json else {
            throw OrcaE2EEError.unexpectedReady
        }

        let expectedReadyKeys: Set<String> = [
            "type", "v", "desktopPublicKeyB64", "clientNonceB64",
            "desktopNonceB64", "selection", "context"
        ]
        guard Set(ready.keys) == expectedReadyKeys,
              ready["type"]?.stringValue == "e2ee_ready",
              ready["v"]?.intValue == 2,
              ready["clientNonceB64"]?.stringValue == clientNonce.base64EncodedString() else {
            throw OrcaE2EEError.unexpectedReady
        }

        // Validate selection
        guard case .object(let selection) = ready["selection"],
              Set(selection.keys) == ["framing", "payloadKinds", "cipher"],
              selection["framing"]?.intValue == 2,
              selection["payloadKinds"]?.arrayValue?.compactMap(\.stringValue) == ["text", "binary"] else {
            throw OrcaE2EEError.unexpectedReady
        }
        guard selection["cipher"]?.stringValue == "aes-256-gcm" else {
            throw OrcaE2EEError.unsupportedCipher
        }

        // Validate context matches hello
        guard case .object(let ctx) = ready["context"],
              ctx["protocol"]?.stringValue == Self.protocolName,
              ctx["initiator"]?.stringValue == "mobile",
              ctx["responder"]?.stringValue == "desktop",
              ctx["transport"]?.stringValue == transport.rawValue,
              ctx["relayHostId"]?.stringValue == relayHostId else {
            throw OrcaE2EEError.unexpectedReady
        }
        let expectedCtxKeys: Set<String> = transport == .relay
            ? ["protocol", "initiator", "responder", "transport", "relayHostId"]
            : ["protocol", "initiator", "responder", "transport"]
        guard Set(ctx.keys) == expectedCtxKeys else {
            throw OrcaE2EEError.unexpectedReady
        }

        guard let desktopPKB64 = ready["desktopPublicKeyB64"]?.stringValue,
              let desktopPKBytes = Self.decodeCanonicalBase64(desktopPKB64, expectedLength: 32),
              let desktopNonceB64 = ready["desktopNonceB64"]?.stringValue,
              let desktopNonceBytes = Self.decodeCanonicalBase64(desktopNonceB64, expectedLength: 32) else {
            throw OrcaE2EEError.unexpectedReady
        }

        guard desktopPKBytes == pinnedDesktopPublicKey.rawRepresentation else {
            throw OrcaE2EEError.hostKeyMismatch
        }

        let transcript = Self.encodeTranscript(
            clientPublicKey: clientPrivateKey.publicKey.rawRepresentation,
            clientNonce: clientNonce,
            ciphers: ["aes-256-gcm"],
            desktopPublicKey: desktopPKBytes,
            desktopNonce: desktopNonceBytes,
            selectedCipher: "aes-256-gcm",
            transport: transport,
            relayHostId: relayHostId
        )

        let sharedSecret = try NaClBoxKeyAgreement.deriveSharedKey(
            privateKey: clientPrivateKey,
            peerPublicKey: pinnedDesktopPublicKey
        )

        self.schedule = Self.deriveKeySchedule(
            sharedSecret: sharedSecret,
            transcript: transcript,
            clientNonce: clientNonce,
            desktopNonce: desktopNonceBytes
        )
    }

    /// Seals the `e2ee_auth` v2 token frame (counter 0).
    public func sealTokenAuth(
        deviceToken: String,
        clientCapabilities: [String]? = nil
    ) throws -> String {
        guard let transcriptHashB64 else {
            throw OrcaE2EEError.notReady
        }
        var payload: [String: JSONValue] = [
            "type": .string("e2ee_auth"),
            "v": .int(2),
            "transcriptHashB64": .string(transcriptHashB64),
            "deviceToken": .string(deviceToken)
        ]
        if let caps = clientCapabilities, !caps.isEmpty {
            payload["clientCapabilities"] = .array(caps.map { .string($0) })
        }
        return try sealText(CanonicalJSON.encode(.object(payload)))
    }

    /// Classifies the decrypted plaintext of the server's auth reply.
    public func classifyAuthReply(_ plaintext: String) -> OrcaE2EEAuthReply {
        guard let expectedHash = transcriptHashB64,
              let data = plaintext.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let reply) = json else {
            return .invalid
        }
        if Set(reply.keys) == ["type", "v", "transcriptHashB64"],
           reply["type"]?.stringValue == "e2ee_authenticated",
           reply["v"]?.intValue == 2,
           reply["transcriptHashB64"]?.stringValue == expectedHash {
            return .authenticated
        }
        let typeStr = reply["type"]?.stringValue
        let errCode = reply["error"]?["code"]?.stringValue
        return .rejected(type: typeStr, code: errCode)
    }

    /// Encrypts a UTF-8 text payload into a base64-encoded AES-256-GCM v2 frame.
    public func sealText(_ plaintext: String) throws -> String {
        let frame = try seal(Data(plaintext.utf8), payloadKind: .text)
        return frame.base64EncodedString()
    }

    /// Decrypts a base64-encoded AES-256-GCM v2 text frame.
    public func openText(_ frameB64: String) throws -> String {
        guard let frame = Self.decodeCanonicalBase64(frameB64) else {
            throw OrcaE2EEError.decryptionFailed
        }
        let plaintext = try open(frame, payloadKind: .text)
        guard let str = String(data: plaintext, encoding: .utf8) else {
            throw OrcaE2EEError.decryptionFailed
        }
        return str
    }

    /// Encrypts a binary payload into an AES-256-GCM v2 frame.
    public func sealBinary(_ plaintext: Data) throws -> Data {
        try seal(plaintext, payloadKind: .binary)
    }

    /// Decrypts a binary AES-256-GCM v2 frame.
    public func openBinary(_ frame: Data) throws -> Data {
        try open(frame, payloadKind: .binary)
    }

    // MARK: - Low-level AES-256-GCM Framing

    private func seal(_ plaintext: Data, payloadKind: OrcaE2EEPayloadKind) throws -> Data {
        guard let schedule else { throw OrcaE2EEError.notReady }
        let counter = outboundCounter
        let iv = Self.encodeAesGcmIV(
            sessionId: schedule.sessionId,
            direction: .mobileToDesktop,
            payloadKind: payloadKind,
            counter: counter
        )
        let aad = Self.encodeHeader(
            sessionId: schedule.sessionId,
            direction: .mobileToDesktop,
            payloadKind: payloadKind,
            counter: counter
        )
        let nonce = try AES.GCM.Nonce(data: iv)
        let sealed = try AES.GCM.seal(plaintext, using: schedule.mobileToDesktopKey, nonce: nonce, authenticating: aad)
        // Orca wire layout: [12-byte iv][16-byte tag][ciphertext]
        var frame = Data(capacity: Self.aesGcmIVLength + Self.aesGcmTagLength + sealed.ciphertext.count)
        frame.append(iv)
        frame.append(sealed.tag)
        frame.append(sealed.ciphertext)
        outboundCounter &+= 1
        return frame
    }

    private func open(_ frame: Data, payloadKind: OrcaE2EEPayloadKind) throws -> Data {
        guard let schedule else { throw OrcaE2EEError.notReady }
        guard frame.count >= Self.aesGcmIVLength + Self.aesGcmTagLength else {
            throw OrcaE2EEError.decryptionFailed
        }
        let counter = inboundCounter
        let expectedIV = Self.encodeAesGcmIV(
            sessionId: schedule.sessionId,
            direction: .desktopToMobile,
            payloadKind: payloadKind,
            counter: counter
        )
        let receivedIV = frame.prefix(Self.aesGcmIVLength)
        guard receivedIV == expectedIV else {
            throw OrcaE2EEError.decryptionFailed
        }
        let tag = frame.subdata(in: Self.aesGcmIVLength..<(Self.aesGcmIVLength + Self.aesGcmTagLength))
        let ciphertext = frame.subdata(in: (Self.aesGcmIVLength + Self.aesGcmTagLength)..<frame.count)
        let aad = Self.encodeHeader(
            sessionId: schedule.sessionId,
            direction: .desktopToMobile,
            payloadKind: payloadKind,
            counter: counter
        )
        do {
            let nonce = try AES.GCM.Nonce(data: expectedIV)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: schedule.desktopToMobileKey, authenticating: aad)
            inboundCounter &+= 1
            return plaintext
        } catch {
            throw OrcaE2EEError.decryptionFailed
        }
    }

    // MARK: - Key Schedule & Transcript Encoding

    public static func deriveKeySchedule(
        sharedSecret: Data,
        transcript: Data,
        clientNonce: Data,
        desktopNonce: Data
    ) -> KeySchedule {
        let transcriptHash = Data(SHA256.hash(data: transcript))
        var saltInput = Data(capacity: saltLabel.count + 64)
        saltInput.append(saltLabel)
        saltInput.append(clientNonce)
        saltInput.append(desktopNonce)
        let salt = Data(SHA256.hash(data: saltInput))

        var info = Data(capacity: infoLabel.count + 32)
        info.append(infoLabel)
        info.append(transcriptHash)

        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret),
            salt: salt,
            info: info,
            outputByteCount: 96
        )
        let raw = derived.withUnsafeBytes { Data($0) }
        return KeySchedule(
            mobileToDesktopKey: SymmetricKey(data: raw.subdata(in: 0..<32)),
            desktopToMobileKey: SymmetricKey(data: raw.subdata(in: 32..<64)),
            sessionId: raw.subdata(in: 64..<96),
            transcriptHash: transcriptHash
        )
    }

    public static func encodeTranscript(
        clientPublicKey: Data,
        clientNonce: Data,
        ciphers: [String]?,
        desktopPublicKey: Data,
        desktopNonce: Data,
        selectedCipher: String?,
        transport: OrcaE2EETransport,
        relayHostId: String?
    ) -> Data {
        func contextFields(prefix: String) -> [(String, Data)] {
            [
                ("\(prefix).context.protocol", Data(protocolName.utf8)),
                ("\(prefix).context.initiator", Data("mobile".utf8)),
                ("\(prefix).context.responder", Data("desktop".utf8)),
                ("\(prefix).context.transport", Data(transport.rawValue.utf8)),
                ("\(prefix).context.relay-host-id", Data((relayHostId ?? "").utf8))
            ]
        }

        var fields: [(String, Data)] = [
            ("domain", Data(transcriptDomain.utf8)),
            ("mobile-to-desktop.type", Data("e2ee_hello".utf8)),
            ("mobile-to-desktop.version", encodeBE32(2)),
            ("mobile-to-desktop.client-public-key", clientPublicKey),
            ("mobile-to-desktop.client-nonce", clientNonce),
            ("mobile-to-desktop.capabilities.framing", encodeNumberList([2])),
            ("mobile-to-desktop.capabilities.payload-kinds", encodeStringList(["text", "binary"]))
        ]
        if let ciphers {
            fields.append(("mobile-to-desktop.capabilities.ciphers", encodeStringList(ciphers)))
        }
        fields.append(contentsOf: contextFields(prefix: "mobile-to-desktop"))
        fields.append(contentsOf: [
            ("desktop-to-mobile.type", Data("e2ee_ready".utf8)),
            ("desktop-to-mobile.version", encodeBE32(2)),
            ("desktop-to-mobile.desktop-public-key", desktopPublicKey),
            ("desktop-to-mobile.client-nonce-echo", clientNonce),
            ("desktop-to-mobile.desktop-nonce", desktopNonce),
            ("desktop-to-mobile.selection.framing", encodeBE32(2)),
            ("desktop-to-mobile.selection.payload-kinds", encodeStringList(["text", "binary"]))
        ])
        if let selectedCipher {
            fields.append(("desktop-to-mobile.selection.cipher", Data(selectedCipher.utf8)))
        }
        fields.append(contentsOf: contextFields(prefix: "desktop-to-mobile"))

        var out = Data()
        for (name, value) in fields {
            let nameBytes = Data(name.utf8)
            out.append(encodeBE32(UInt32(nameBytes.count)))
            out.append(nameBytes)
            out.append(encodeBE32(UInt32(value.count)))
            out.append(value)
        }
        return out
    }

    public static func encodeAesGcmIV(
        sessionId: Data,
        direction: OrcaE2EEDirection,
        payloadKind: OrcaE2EEPayloadKind,
        counter: UInt64
    ) -> Data {
        var iv = Data(count: aesGcmIVLength)
        iv[0] = sessionId[0]
        iv[1] = sessionId[1]
        iv[2] = frameVersion
        iv[3] = (direction.rawValue << 1) | payloadKind.rawValue
        writeBE64(counter, into: &iv, at: 4)
        return iv
    }

    public static func encodeHeader(
        sessionId: Data,
        direction: OrcaE2EEDirection,
        payloadKind: OrcaE2EEPayloadKind,
        counter: UInt64
    ) -> Data {
        var header = Data(capacity: 42)
        header.append(sessionId)
        header.append(direction.rawValue)
        header.append(payloadKind.rawValue)
        var counterBytes = Data(count: 8)
        writeBE64(counter, into: &counterBytes, at: 0)
        header.append(counterBytes)
        return header
    }

    // MARK: - Helpers

    private static func encodeBE32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    private static func writeBE64(_ value: UInt64, into data: inout Data, at offset: Int) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { bytes in
            for i in 0..<8 {
                data[offset + i] = bytes[i]
            }
        }
    }

    private static func encodeNumberList(_ values: [UInt32]) -> Data {
        var out = encodeBE32(UInt32(values.count))
        for v in values {
            out.append(encodeBE32(v))
        }
        return out
    }

    private static func encodeStringList(_ values: [String]) -> Data {
        var out = encodeBE32(UInt32(values.count))
        for s in values {
            let bytes = Data(s.utf8)
            out.append(encodeBE32(UInt32(bytes.count)))
            out.append(bytes)
        }
        return out
    }

    public static func decodeCanonicalBase64(_ value: String, expectedLength: Int? = nil) -> Data? {
        guard let data = Data(base64Encoded: value),
              data.base64EncodedString() == value else {
            return nil
        }
        if let expectedLength, data.count != expectedLength {
            return nil
        }
        return data
    }

    public static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        // Fallback using Swift's SystemRandomNumberGenerator
        var rng = SystemRandomNumberGenerator()
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(bytes)
    }
}
