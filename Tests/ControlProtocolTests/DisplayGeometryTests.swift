import XCTest
@testable import ControlProtocol

final class DisplayGeometryTests: XCTestCase {
    private let displays = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                            CGRect(x: 1440, y: -200, width: 1920, height: 1080)]

    func testPicksTheDisplayShowingMost() {
        XCTAssertEqual(DisplayGeometry.mostOverlapping(CGRect(x: 100, y: 100, width: 800, height: 600), among: displays), 0)
        XCTAssertEqual(DisplayGeometry.mostOverlapping(CGRect(x: 1300, y: 100, width: 800, height: 600), among: displays), 1)
        XCTAssertEqual(DisplayGeometry.mostOverlapping(CGRect(x: 800, y: 100, width: 800, height: 600), among: displays), 0)
    }

    func testNoneWhenOffScreen() {
        XCTAssertNil(DisplayGeometry.mostOverlapping(CGRect(x: 9000, y: 0, width: 10, height: 10), among: displays))
        XCTAssertNil(DisplayGeometry.mostOverlapping(CGRect(x: 0, y: 0, width: 10, height: 10), among: []))
    }
}
