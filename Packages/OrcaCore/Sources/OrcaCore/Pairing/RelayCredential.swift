import CryptoKit
import Foundation

/// Minted long-lived Relay resume credential installed via `pairing.provisionRelay`.
public struct MintedResumeCredential: Equatable, Sendable {
    public let token: String
    public let hash: String
    public let reqId: String

    public init(token: String, hash: String, reqId: String) {
        self.token = token
        self.hash = hash
        self.reqId = reqId
    }
}

/// Helpers for Orca Cloud Relay credentials, canonical HTTPS origins, and WebSocket connect URLs.
/// Wire-compatible with Orca Desktop's `relay-credential-hash.ts` and `relay-e2ee-link.ts`.
public enum RelayCredential {
    public static let relayHostIdLength = 16
    public static let relayTokenLength = 43

    /// Encodes bytes as unpadded RFC 4648 base64url (`-`, `_`, no `=`).
    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Computes Orca Relay's credential hash: `base64urlNoPad(SHA256(utf8(token)))`.
    /// Note: SHA-256 is computed over the UTF-8 bytes of the serialized base64url token string,
    /// matching Orca's `relay-credential-hash.ts`.
    public static func hashToken(_ token: String) -> String {
        let digest = Data(SHA256.hash(data: Data(token.utf8)))
        return base64URLEncode(digest)
    }

    /// Mints a fresh 32-byte random resume token (43-char base64url), its SHA-256 hash,
    /// and an idempotent installation request ID (`ow-...`).
    public static func mintResumeCredential() -> MintedResumeCredential {
        let token = base64URLEncode(OrcaE2EEv2Session.randomBytes(count: 32))
        let hash = hashToken(token)
        let reqId = makeRequestId(prefix: "ow")
        return MintedResumeCredential(token: token, hash: hash, reqId: reqId)
    }

    /// Generates a compact random request ID suitable for `installReqId` / `resumeConfirmReqId`.
    public static func makeRequestId(prefix: String = "ow") -> String {
        "\(prefix)-\(base64URLEncode(OrcaE2EEv2Session.randomBytes(count: 16)))"
    }

    /// Validates that `value` is an unpadded base64url string of exact `expectedLength`.
    public static func isValidBase64URL(_ value: String, expectedLength: Int) -> Bool {
        guard value.count == expectedLength else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            let isUpper = (v >= 0x41 && v <= 0x5A)
            let isLower = (v >= 0x61 && v <= 0x7A)
            let isDigit = (v >= 0x30 && v <= 0x39)
            let isDashOrUnderscore = (v == 0x2D || v == 0x5F)
            if !(isUpper || isLower || isDigit || isDashOrUnderscore) {
                return false
            }
        }
        return true
    }

    /// Validates that `raw` is a canonical `https://` origin (`https://host` or `https://host:port`,
    /// lowercase scheme/host, no path/slash/query/fragment/credentials, no default `:443`).
    public static func canonicalHTTPSOrigin(_ raw: String) -> String? {
        guard raw.hasPrefix("https://"),
              let components = URLComponents(string: raw),
              components.scheme == "https",
              let host = components.host,
              !host.isEmpty,
              host == host.lowercased(),
              components.user == nil,
              components.password == nil,
              components.path.isEmpty,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }

        if let port = components.port {
            guard port >= 1, port <= 65535, port != 443 else { return nil }
            let reconstructed = "https://\(host):\(port)"
            return reconstructed == raw ? reconstructed : nil
        } else {
            let reconstructed = "https://\(host)"
            return reconstructed == raw ? reconstructed : nil
        }
    }

    /// Converts a canonical `https://` relay origin and 16-char `relayHostId` into
    /// `wss://<origin>/v1/connect/<relayHostId>`.
    public static func relayConnectWebSocketURL(baseUrl: String, relayHostId: String) -> URL? {
        guard let origin = canonicalHTTPSOrigin(baseUrl),
              isValidBase64URL(relayHostId, expectedLength: relayHostIdLength) else {
            return nil
        }
        let wsOrigin = "wss://" + origin.dropFirst("https://".count)
        return URL(string: "\(wsOrigin)/v1/connect/\(relayHostId)")
    }
}
