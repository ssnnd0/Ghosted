import Testing
import Foundation
@testable import GhostedCore

private func bytes(_ hex: String) -> [UInt8] {
    var out = [UInt8](); var i = hex.startIndex
    while i < hex.endIndex {
        let j = hex.index(i, offsetBy: 2)
        out.append(UInt8(hex[i..<j], radix: 16)!); i = j
    }
    return out
}
private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
private func pattern(_ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) } }

/// Expected values were produced with Python's hashlib.blake2s and hmac, not with this code.
@Suite("BLAKE2s")
struct BLAKE2sTests {
    @Test("Unkeyed hashes match hashlib across block boundaries")
    func unkeyed() {
        let cases: [(len: Int, key: Int, hash: String)] = [
        (len: 0, key: 0, hash: "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9"),
        (len: 1, key: 0, hash: "6b821f55cab354e67d82cd1ae7c29b69dbdfc28072eb2e0e375e9ad798fedc70"),
        (len: 63, key: 0, hash: "09b00532b122d13b57d7ac541ad072bdf2811eefa4b092c881f8d550ddc18d41"),
        (len: 64, key: 0, hash: "0c736ac5cf5b56f4817ca60a259904ed52d12627d9a229706c54c682652ba9f1"),
        (len: 65, key: 0, hash: "d6d4450df251e3801775ffeebb90f8c6b7652c3baec55a1afdfa0d7c1e017d99"),
        (len: 128, key: 0, hash: "9d311d9173e3948ddf703fe64e1b2d365135991fff447f0b956f4c13e5eadd02"),
        (len: 200, key: 0, hash: "7f6fc3d4df80ff409737dd5732373b70b623017a905035eff1530aba1ba8a2a3"),
        ]
        for c in cases { #expect(hex(BLAKE2s.hash(pattern(c.len))) == c.hash, "length \(c.len)") }
    }

    @Test("Keyed 16-byte MACs match hashlib")
    func keyed() {
        let cases: [(len: Int, keyLen: Int, mac: String)] = [
        (len: 0, keyLen: 32, mac: "0012118997248a3e9609c905b514f67a"),
        (len: 5, keyLen: 16, mac: "ce651e51e3dfe42349c6744b9cbbb396"),
        (len: 64, keyLen: 32, mac: "04b47abe21ef3a52fbc816eaac82d064"),
        (len: 130, keyLen: 32, mac: "d26611867b35f2548a5b6a4c1b3ffff2"),
        ]
        for c in cases {
            #expect(hex(BLAKE2s.hash(pattern(c.len), key: pattern(c.keyLen), outputLength: 16)) == c.mac, "length \(c.len)")
        }
    }

    @Test("HMAC-BLAKE2s matches Python's hmac")
    func hmacKnownAnswers() {
        let cases: [(keyLen: Int, len: Int, mac: String)] = [
        (keyLen: 32, len: 0, mac: "d21a234f5496748b2ea5b9f2bca120633ef1770c55ca051f0493e0e6cde95a7e"),
        (keyLen: 32, len: 40, mac: "cc6c1d918229116bfbdda001f7e56a092d75578df57ceb883ce2341481d4e7ef"),
        (keyLen: 64, len: 10, mac: "5a640f08f8466a0e350a9fa0f8853605abb47b5521925cd75549cc6534cb1d97"),
        (keyLen: 100, len: 70, mac: "632a0acadade218d595a5715aa8e27a5c4f0b746dadf1c42b5e05b137071b5c3"),
        ]
        for c in cases { #expect(hex(BLAKE2s.hmac(key: pattern(c.keyLen), data: pattern(c.len))) == c.mac) }
    }

    @Test("KDF3 outputs chain as WireGuard defines them")
    func kdf() {
        let out = BLAKE2s.kdf(key: pattern(32), input: pattern(32), count: 3).map(hex)
        #expect(out == ["461703195b7b372f1c8740e42693edd47491d29d08da8dd892cda6e0e9c3328d", "f2d5c6418b7b046066c6412dc3075546d72de00bc3d23e3d3a649c6cdf88d884", "9da313ab4d0468133eded8bf6b70404b1bed9cd70ec9217c8773ce70495aa32f"])
        #expect(BLAKE2s.kdf(key: pattern(32), input: pattern(32), count: 1).map(hex) == [out[0]])
    }
}
