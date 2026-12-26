import CryptoKit
import Foundation

/// Pure-Swift implementation of NaCl's `crypto_core_hsalsa20` and `crypto_box_beforenm`
/// (`HSalsa20(X25519(secretKey, peerPublicKey), 0^16)`), matching Orca desktop's `nacl.box.before`.
public enum NaClBoxKeyAgreement {
    // "expand 32-byte k" in little-endian UInt32 words
    private static let sigma0: UInt32 = 0x6170_7865
    private static let sigma1: UInt32 = 0x3320_646e
    private static let sigma2: UInt32 = 0x7962_2d32
    private static let sigma3: UInt32 = 0x6b20_6574

    /// Computes `nacl.box.before(peerPublicKey, privateKey)` returning a 32-byte shared key.
    public static func deriveSharedKey(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> Data {
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey)
        let rawDH = sharedSecret.withUnsafeBytes { Data($0) }
        return hsalsa20(key: rawDH, input: Data(repeating: 0, count: 16))
    }

    /// Standard NaCl HSalsa20 core function (32-byte key, 16-byte input -> 32-byte output).
    public static func hsalsa20(key: Data, input: Data) -> Data {
        precondition(key.count == 32, "HSalsa20 requires a 32-byte key")
        precondition(input.count == 16, "HSalsa20 requires a 16-byte input")

        let k = key.withUnsafeBytes { ptr in
            (0..<8).map { i in loadLE32(ptr, offset: i * 4) }
        }
        let n = input.withUnsafeBytes { ptr in
            (0..<4).map { i in loadLE32(ptr, offset: i * 4) }
        }

        var x0 = sigma0
        var x1 = k[0]
        var x2 = k[1]
        var x3 = k[2]
        var x4 = k[3]
        var x5 = sigma1
        var x6 = n[0]
        var x7 = n[1]
        var x8 = n[2]
        var x9 = n[3]
        var x10 = sigma2
        var x11 = k[4]
        var x12 = k[5]
        var x13 = k[6]
        var x14 = k[7]
        var x15 = sigma3

        for _ in 0..<10 {
            // Column rounds
            x4  ^= rotl(x0  &+ x12, 7);  x8  ^= rotl(x4  &+ x0,  9)
            x12 ^= rotl(x8  &+ x4,  13); x0  ^= rotl(x12 &+ x8,  18)

            x9  ^= rotl(x5  &+ x1,  7);  x13 ^= rotl(x9  &+ x5,  9)
            x1  ^= rotl(x13 &+ x9,  13); x5  ^= rotl(x1  &+ x13, 18)

            x14 ^= rotl(x10 &+ x6,  7);  x2  ^= rotl(x14 &+ x10, 9)
            x6  ^= rotl(x2  &+ x14, 13); x10 ^= rotl(x6  &+ x2,  18)

            x3  ^= rotl(x15 &+ x11, 7);  x7  ^= rotl(x3  &+ x15, 9)
            x11 ^= rotl(x7  &+ x3,  13); x15 ^= rotl(x11 &+ x7,  18)

            // Row rounds
            x1  ^= rotl(x0  &+ x3,  7);  x2  ^= rotl(x1  &+ x0,  9)
            x3  ^= rotl(x2  &+ x1,  13); x0  ^= rotl(x3  &+ x2,  18)

            x6  ^= rotl(x5  &+ x4,  7);  x7  ^= rotl(x6  &+ x5,  9)
            x4  ^= rotl(x7  &+ x6,  13); x5  ^= rotl(x4  &+ x7,  18)

            x11 ^= rotl(x10 &+ x9,  7);  x8  ^= rotl(x11 &+ x10, 9)
            x9  ^= rotl(x8  &+ x11, 13); x10 ^= rotl(x9  &+ x8,  18)

            x12 ^= rotl(x15 &+ x14, 7);  x13 ^= rotl(x12 &+ x15, 9)
            x14 ^= rotl(x13 &+ x12, 13); x15 ^= rotl(x14 &+ x13, 18)
        }

        let words: [UInt32] = [x0, x5, x10, x15, x6, x7, x8, x9]
        var out = Data(capacity: 32)
        for word in words {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        return out
    }

    @inline(__always)
    private static func rotl(_ v: UInt32, _ shift: UInt32) -> UInt32 {
        (v << shift) | (v >> (32 - shift))
    }

    @inline(__always)
    private static func loadLE32(_ ptr: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
        UInt32(ptr[offset])
            | (UInt32(ptr[offset + 1]) << 8)
            | (UInt32(ptr[offset + 2]) << 16)
            | (UInt32(ptr[offset + 3]) << 24)
    }
}
