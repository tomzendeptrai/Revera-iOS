// SPDX-License-Identifier: GPL-3.0-only
// Exact Swift port of Revera's PatternedBlowfish.kt using CommonCrypto Blowfish-CBC NoPadding.

import Foundation
import CommonCrypto

public enum PatternedBlowfishError: LocalizedError {
    case invalidSpec(String)
    case unalignedOffset
    case cryptoFailure(CCCryptorStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidSpec(let m): return "transform: \(m)"
        case .unalignedOffset: return "transform: unaligned range"
        case .cryptoFailure(let st): return "transform: Blowfish error \(st)"
        }
    }
}

public enum PatternedBlowfish {
    public static func validate(_ spec: FileTransformSpec) throws -> (key: [UInt8], iv: [UInt8]) {
        guard spec.algorithm == "blowfish-cbc-pattern" else {
            throw PatternedBlowfishError.invalidSpec("unknown algorithm \(spec.algorithm)")
        }
        guard let key = hexBytes(spec.keyHex), key.count >= 4, key.count <= 56 else {
            throw PatternedBlowfishError.invalidSpec("invalid Blowfish key")
        }
        guard let iv = hexBytes(spec.ivHex), iv.count == 8 else {
            throw PatternedBlowfishError.invalidSpec("invalid CBC IV")
        }
        guard spec.segmentBytes >= 8, spec.segmentBytes <= 65_536, spec.segmentBytes % 8 == 0 else {
            throw PatternedBlowfishError.invalidSpec("invalid segment size")
        }
        guard spec.every >= 1, spec.every <= 1024, spec.offset >= 0, spec.offset < spec.every else {
            throw PatternedBlowfishError.invalidSpec("invalid pattern")
        }
        return (key, iv)
    }

    /// Decrypts a buffer whose first byte corresponds to `alignedStreamOffset` (must be divisible by `spec.segmentBytes`).
    /// Only complete segments whose absolute index satisfies `index % every == offset` are Blowfish-CBC decrypted.
    public static func decryptAligned(_ input: Data, spec: FileTransformSpec, alignedStreamOffset: Int64 = 0) throws -> Data {
        let (key, iv) = try validate(spec)
        let segSize = spec.segmentBytes
        guard alignedStreamOffset >= 0, alignedStreamOffset % Int64(segSize) == 0 else {
            throw PatternedBlowfishError.unalignedOffset
        }
        var output = Data(capacity: input.count)
        var segIndex = alignedStreamOffset / Int64(segSize)
        var cursor = 0
        let total = input.count

        while cursor < total {
            let remaining = total - cursor
            let chunkLen = min(segSize, remaining)
            let chunk = input.subdata(in: cursor..<(cursor + chunkLen))
            if chunkLen == segSize && Int(segIndex % Int64(spec.every)) == spec.offset {
                output.append(try decryptSegment(chunk, key: key, iv: iv))
            } else {
                output.append(chunk)
            }
            cursor += chunkLen
            segIndex += 1
        }
        return output
    }

    private static func decryptSegment(_ segment: Data, key: [UInt8], iv: [UInt8]) throws -> Data {
        var out = Data(count: segment.count)
        var outMoved: size_t = 0
        let status: CCCryptorStatus = segment.withUnsafeBytes { srcRaw in
            out.withUnsafeMutableBytes { dstRaw in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmBlowfish),
                    CCOptions(0), // CBC + NoPadding
                    key, key.count,
                    iv,
                    srcRaw.baseAddress, segment.count,
                    dstRaw.baseAddress, segment.count,
                    &outMoved
                )
            }
        }
        guard status == kCCSuccess else { throw PatternedBlowfishError.cryptoFailure(status) }
        out.count = outMoved
        return out
    }

    private static func hexBytes(_ hex: String) -> [UInt8]? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }
}
