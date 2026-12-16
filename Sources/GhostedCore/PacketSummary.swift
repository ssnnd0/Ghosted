import Foundation

/// A one-line description of an IPv4 packet, for diagnostics ("10.7.0.10:50210>10.7.0.1:62078 TCP SYN").
/// Used to show what actually went through the loopback tunnel when a connection fails.
public enum PacketSummary {
    public static func describe(_ packet: [UInt8]) -> String {
        guard let first = packet.first else { return "empty" }
        guard first >> 4 == 4, packet.count >= 20 else { return first >> 4 == 6 ? "IPv6" : "not IP" }
        let headerLength = Int(first & 0x0F) * 4
        let source = address(packet, at: 12)
        let destination = address(packet, at: 16)
        let proto = packet[9]
        switch proto {
        case 6:
            guard packet.count >= headerLength + 14 else { return "\(source)>\(destination) TCP (truncated)" }
            let sport = Int(packet[headerLength]) << 8 | Int(packet[headerLength + 1])
            let dport = Int(packet[headerLength + 2]) << 8 | Int(packet[headerLength + 3])
            // Only the first fragment starts with a TCP header.
            let fragmentOffset = (Int(packet[6] & 0x1F) << 8) | Int(packet[7])
            guard fragmentOffset == 0 else {
                return "\(source)>\(destination) TCP fragment"
            }
            let dataOffset = max(20, Int(packet[headerLength + 12] >> 4) * 4)
            let payload = max(0, packet.count - headerLength - dataOffset)
            let size = payload > 0 ? " \(payload)B" : ""
            return "\(source):\(sport)>\(destination):\(dport) TCP \(flags(packet[headerLength + 13]))\(size)"
        case 17:
            return "\(source)>\(destination) UDP"
        case 1:
            return "\(source)>\(destination) ICMP"
        default:
            return "\(source)>\(destination) proto \(proto)"
        }
    }

    /// TCP flag names, e.g. "SYN", "SYN+ACK", "RST".
    public static func flags(_ byte: UInt8) -> String {
        let names: [(UInt8, String)] = [(0x02, "SYN"), (0x10, "ACK"), (0x04, "RST"), (0x01, "FIN"), (0x08, "PSH")]
        let set = names.filter { byte & $0.0 != 0 }.map(\.1)
        return set.isEmpty ? "none" : set.joined(separator: "+")
    }

    private static func address(_ packet: [UInt8], at offset: Int) -> String {
        "\(packet[offset]).\(packet[offset + 1]).\(packet[offset + 2]).\(packet[offset + 3])"
    }
}
