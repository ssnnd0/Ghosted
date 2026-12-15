import Foundation

/// BLAKE2s (RFC 7693) with optional key and output length up to 32 bytes, plus the HMAC and HKDF
/// constructions WireGuard builds on it. CryptoKit has no BLAKE2, so this is written out.
///
/// Verified against Python's `hashlib.blake2s` for sizes 0...200 bytes, with and without a key, at
/// both 16- and 32-byte outputs (see `BLAKE2sTests`, which embeds known-answer values).
public enum BLAKE2s {
    private static let iv: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]

    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    ]

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

    private static func compress(_ h: inout [UInt32], _ block: ArraySlice<UInt8>, counter: UInt64, last: Bool) {
        var m = [UInt32](repeating: 0, count: 16)
        let base = block.startIndex
        for i in 0..<16 {
            let o = base + i * 4
            m[i] = UInt32(block[o]) | UInt32(block[o + 1]) << 8 | UInt32(block[o + 2]) << 16 | UInt32(block[o + 3]) << 24
        }
        var v = h + iv
        v[12] ^= UInt32(truncatingIfNeeded: counter)
        v[13] ^= UInt32(truncatingIfNeeded: counter >> 32)
        if last { v[14] = ~v[14] }

        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = rotr(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d];      v[b] = rotr(v[b] ^ v[c], 12)
            v[a] = v[a] &+ v[b] &+ y; v[d] = rotr(v[d] ^ v[a], 8)
            v[c] = v[c] &+ v[d];      v[b] = rotr(v[b] ^ v[c], 7)
        }
        for round in 0..<10 {
            let s = sigma[round]
            g(0, 4, 8, 12, m[s[0]], m[s[1]])
            g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]])
            g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]])
            g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]])
            g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }

    /// - Parameters:
    ///   - key: optional MAC key, at most 32 bytes.
    ///   - outputLength: 1...32.
    public static func hash(_ data: [UInt8], key: [UInt8] = [], outputLength: Int = 32) -> [UInt8] {
        precondition((1...32).contains(outputLength) && key.count <= 32)
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt32(key.count << 8) ^ UInt32(outputLength)

        var message = data
        if !key.isEmpty { message = key + [UInt8](repeating: 0, count: 64 - key.count) + data }

        var counter: UInt64 = 0
        var offset = 0
        // Every block except the last is full; the last one (possibly empty message) is padded.
        while message.count - offset > 64 {
            counter += 64
            compress(&h, message[offset..<offset + 64], counter: counter, last: false)
            offset += 64
        }
        let remaining = Array(message[offset...])
        counter += UInt64(remaining.count)
        let padded = remaining + [UInt8](repeating: 0, count: 64 - remaining.count)
        compress(&h, padded[0..<64], counter: counter, last: true)

        var out = [UInt8]()
        out.reserveCapacity(32)
        for word in h {
            out.append(UInt8(truncatingIfNeeded: word))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return Array(out[0..<outputLength])
    }

    /// HMAC with BLAKE2s-256 (block size 64), as used by WireGuard's KDF.
    public static func hmac(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? hash(key) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        let inner = hash(k.map { $0 ^ 0x36 } + data)
        return hash(k.map { $0 ^ 0x5c } + inner)
    }

    /// WireGuard's `KDF_n`: HKDF with HMAC-BLAKE2s, returning `count` (1...3) 32-byte outputs.
    public static func kdf(key: [UInt8], input: [UInt8], count: Int) -> [[UInt8]] {
        precondition((1...3).contains(count))
        let prk = hmac(key: key, data: input)
        var outputs = [[UInt8]]()
        var previous = [UInt8]()
        for i in 1...count {
            previous = hmac(key: prk, data: previous + [UInt8(i)])
            outputs.append(previous)
        }
        return outputs
    }
}
