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
