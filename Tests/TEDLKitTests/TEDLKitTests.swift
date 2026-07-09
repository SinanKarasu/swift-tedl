import XCTest
@testable import TEDLKit

final class TEDLKitTests: XCTestCase {

    func testEmptyGraphBuilds() {
        let g = RoutingGraph()
        XCTAssertTrue(g.vertices.isEmpty)
    }

    func testSimpleWireParse() {
        let src = """
        WIRE DEVICE DVM1 HI TO INTERFACE_CONNECTOR PP-1 $
        WIRE DEVICE DVM1 LO TO INTERFACE_CONNECTOR PP-2 $
        """
        let wires = TEDLWireParser.parse(text: src)
        XCTAssertEqual(wires.count, 2)
    }

    func testWireEndpointTypes() {
        let src = "WIRE DEVICE OHM1 SRC-HI TO UUT_CONNECTOR P1-A $"
        let wires = TEDLWireParser.parse(text: src)
        XCTAssertEqual(wires.count, 1)
        if case .devicePort(let dev, let port) = wires[0].from {
            XCTAssertEqual(dev, "OHM1")
            XCTAssertEqual(port, "SRC-HI")
        } else {
            XCTFail("Expected devicePort endpoint")
        }
    }
}
