import Foundation
import zlib

/// Decodes Orca's optional E2EE v2 compressed binary frames (`0x7a` header + gzip member).
public enum OrcaCompressedFrame {
    private static let frameKindByte: UInt8 = 0x7A
    private static let headerBytes = 6
    private static let maxAllowedInflatedBytes = 16 * 1024 * 1024

    public enum Inflated: Sendable {
        case text(String)
        case binary(Data)
    }

    /// Returns `nil` if `frame` is not a `0x7a` compressed frame; throws on corrupt compressed payloads.
    public static func inflateIfCompressed(_ frame: Data) throws -> Inflated? {
        guard frame.count >= headerBytes, frame[frame.startIndex] == frameKindByte else {
            return nil
        }
        let kindByte = frame[frame.startIndex + 1]
        guard kindByte == 1 || kindByte == 2 else { return nil }

        let claimedLen = Int(
            UInt32(frame[frame.startIndex + 2])
            | (UInt32(frame[frame.startIndex + 3]) << 8)
            | (UInt32(frame[frame.startIndex + 4]) << 16)
            | (UInt32(frame[frame.startIndex + 5]) << 24)
        )
        guard claimedLen >= 0, claimedLen <= maxAllowedInflatedBytes else {
            throw OrcaE2EEError.decryptionFailed
        }

        let gzipped = frame.subdata(in: (frame.startIndex + headerBytes)..<frame.endIndex)
        let inflated = try gunzip(gzipped, expectedLength: claimedLen)
        guard inflated.count == claimedLen else {
            throw OrcaE2EEError.decryptionFailed
        }
        if kindByte == 1 {
            guard let text = String(data: inflated, encoding: .utf8) else {
                throw OrcaE2EEError.decryptionFailed
            }
            return .text(text)
        } else {
            return .binary(inflated)
        }
    }

    public static func gunzip(_ data: Data, expectedLength: Int) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        // 16 + MAX_WBITS enables gzip header decoding
        let initStatus = inflateInit2_(&stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw OrcaE2EEError.decryptionFailed
        }
        defer { inflateEnd(&stream) }

        let outputCapacity = max(expectedLength + 64, 1024)
        var output = Data(count: outputCapacity)
        var totalOut = 0

        let status: Int32 = data.withUnsafeBytes { srcPtr in
            guard let srcBase = srcPtr.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: srcBase)
            stream.avail_in = uInt(data.count)

            while true {
                if totalOut >= output.count {
                    if output.count >= maxAllowedInflatedBytes {
                        return Z_BUF_ERROR
                    }
                    output.count = min(output.count * 2, maxAllowedInflatedBytes)
                }
                let currentCount = output.count
                let stepStatus: Int32 = output.withUnsafeMutableBytes { dstPtr in
                    guard let dstBase = dstPtr.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = dstBase.advanced(by: totalOut)
                    stream.avail_out = uInt(currentCount - totalOut)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                totalOut = Int(stream.total_out)
                if stepStatus == Z_STREAM_END {
                    return Z_STREAM_END
                }
                if stepStatus != Z_OK {
                    return stepStatus
                }
            }
        }

        guard status == Z_STREAM_END else {
            throw OrcaE2EEError.decryptionFailed
        }
        output.count = totalOut
        return output
    }
}
