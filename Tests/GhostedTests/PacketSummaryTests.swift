import Testing
import Foundation
@testable import GhostedCore

@Suite("Packet summary")
struct PacketSummaryTests {
    private func tcp(flags: UInt8) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 40)
        p[0] = 0x45; p[9] = 6
        p[12...15] = [10, 7, 0, 10]
        p[16...19] = [10, 7, 0, 1]
        p[20] = 0xC4; p[21] = 0x12            // source port 50194
        p[22] = 0xF2; p[23] = 0x7E            // destination port 62078
        p[33] = flags
        return p
    }

    @Test func describesASyn() {
        #expect(PacketSummary.describe(tcp(flags: 0x02)) == "10.7.0.10:50194>10.7.0.1:62078 TCP SYN")
    }

    @Test func describesSynAck() {
        #expect(PacketSummary.describe(tcp(flags: 0x12)).hasSuffix("TCP SYN+ACK"))
    }

    @Test func showsPayloadSize() {
        var packet = tcp(flags: 0x18)
        packet[32] = 0x50                      // 20-byte TCP header
        packet += [UInt8](repeating: 1, count: 24)
        #expect(PacketSummary.describe(packet).hasSuffix("TCP ACK+PSH 24B"))
    }

    @Test func doesNotReadTCPFromLaterFragments() {
        var packet = tcp(flags: 0x18)
        packet[7] = 0x08                       // fragment offset 8
        #expect(PacketSummary.describe(packet).hasSuffix("TCP fragment"))
    }

    @Test func handlesOddInput() {
        #expect(PacketSummary.describe([]) == "empty")
        #expect(PacketSummary.describe([0x60, 0, 0]) == "IPv6")
        #expect(PacketSummary.describe([0x45, 0, 0]) == "not IP")
    }
}
