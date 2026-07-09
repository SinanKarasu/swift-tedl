import XCTest
@testable import TEDLKit

final class TEDLKitTests: XCTestCase {

    func testEmptyGraphBuilds() {
        let g = RoutingGraph()
        XCTAssertTrue(g.nodes.isEmpty)
    }

    func testSimpleWireParse() {
        let src = """
        WIRE DVM1-HI, PP-1 {}
        WIRE DVM1-LO, PP-2 {}
        """
        let wires = TEDLWireParser.parse(text: src, fileName: "test")
        XCTAssertEqual(wires.count, 2)
    }
}
