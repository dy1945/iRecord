import XCTest
import CoreGraphics
import ControlProtocol

final class ScreenshotCropLayoutTests: XCTestCase {
    private typealias Display = ScreenshotCropLayout.Display
    private let retina = Display(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
    private let external = Display(frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), scale: 1)

    func testSelectionUsesItsOwnDisplaysScaleWhateverTheOrder() throws {
        let onExternal = CGRect(x: 1600, y: 100, width: 400, height: 300)
        let onRetina = CGRect(x: 100, y: 100, width: 400, height: 300)
        for displays in [[retina, external], [external, retina]] {
            let low = try XCTUnwrap(ScreenshotCropLayout.make(selection: onExternal, displays: displays))
            XCTAssertEqual([low.width, low.height], [400, 300])
            XCTAssertEqual(low.pieces.map(\.destination), [CGRect(x: 0, y: 0, width: 400, height: 300)])
            XCTAssertEqual(low.pieces.map(\.source), [CGRect(x: 88, y: 680, width: 400, height: 300)])

            let high = try XCTUnwrap(ScreenshotCropLayout.make(selection: onRetina, displays: displays))
            XCTAssertEqual([high.width, high.height], [800, 600])
            XCTAssertEqual(high.pieces.map(\.destination), [CGRect(x: 0, y: 0, width: 800, height: 600)])
        }
    }

    func testSpanningSelectionFillsTheCanvasAtTheHigherScale() throws {
        let layout = try XCTUnwrap(ScreenshotCropLayout.make(
            selection: CGRect(x: 1412, y: 100, width: 200, height: 100), displays: [external, retina]))
        XCTAssertEqual([layout.width, layout.height], [400, 200])
        XCTAssertEqual(layout.pieces.map(\.source.size), [CGSize(width: 100, height: 100), CGSize(width: 200, height: 200)])
        XCTAssertEqual(layout.pieces.map(\.destination),
                       [CGRect(x: 200, y: 0, width: 200, height: 200), CGRect(x: 0, y: 0, width: 200, height: 200)])
    }

    func testShorterDisplayKeepsItsVerticalPosition() throws {
        let tall = Display(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 1)
        let short = Display(frame: CGRect(x: 1920, y: 0, width: 1280, height: 720), scale: 1)
        let layout = try XCTUnwrap(ScreenshotCropLayout.make(
            selection: tall.frame.union(short.frame), displays: [tall, short]))
        XCTAssertEqual(layout.pieces[1].destination, CGRect(x: 1920, y: 0, width: 1280, height: 720))
    }

    func testSelectionOffEveryDisplay() {
        XCTAssertNil(ScreenshotCropLayout.make(selection: CGRect(x: -500, y: 0, width: 100, height: 100),
                                               displays: [retina, external]))
    }
}
