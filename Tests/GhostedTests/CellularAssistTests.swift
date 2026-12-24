import Testing
import Foundation
@testable import GhostedCore

@Suite struct CellularAssistTests {
    @Test func blocksOnlyWithoutWifiOnCellular() {
        #expect(CellularAssist.blocksLoopback(.init(wifi: false, cellular: true)))
        #expect(!CellularAssist.blocksLoopback(.init(wifi: true, cellular: true)))
        #expect(!CellularAssist.blocksLoopback(.init(wifi: true, cellular: false)))
        #expect(!CellularAssist.blocksLoopback(.init(wifi: false, cellular: false)))
    }

    @Test func shortcutLinkEncodesTheName() {
        let url = CellularAssist.runURL(CellularAssist.dataOffShortcut)
        #expect(url?.absoluteString == "shortcuts://run-shortcut?name=Ghosted%20Data%20Off")
    }
}

@Suite struct DirectLinkTests {
    typealias I = LocalInterface

    @Test func prefersWifiOverHotspot() {
        let picked = DirectLink.pick(from: [I(name: "bridge100", address: "172.20.10.1"), I(name: "en0", address: "192.168.1.5")])
        #expect(picked?.name == "en0")
    }

    @Test func usesHotspotBridgeOnCellular() {
        let picked = DirectLink.pick(from: [I(name: "pdp_ip0", address: "10.20.30.40"), I(name: "bridge100", address: "172.20.10.1")])
        #expect(picked?.address == "172.20.10.1")
    }

    @Test func rejectsCellularLinkLocalAndLoopback() {
        #expect(DirectLink.pick(from: [I(name: "pdp_ip0", address: "10.0.0.2"), I(name: "lo0", address: "127.0.0.1"),
                                       I(name: "en0", address: "169.254.3.4"), I(name: "utun3", address: "10.7.0.10")]) == nil)
    }
}
