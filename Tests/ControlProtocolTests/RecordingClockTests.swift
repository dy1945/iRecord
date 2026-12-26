import XCTest
import ControlProtocol

final class RecordingClockTests: XCTestCase {
    func testAudioAfterPauseLandsWhereVideoContinues() {
        var clock = RecordingClock()
        clock.start(at: 100)
        clock.pause(at: 105)
        clock.resume(at: 115)
        XCTAssertEqual(clock.elapsed(at: 116), 6, accuracy: 1e-9)
        // An audio sample captured at 116 belongs at second 6, like the video.
        XCTAssertEqual(116 - clock.offset(forSampleAt: 116)! - 100, 6, accuracy: 1e-9)
    }

    func testSeveralPausesAddUp() {
        var clock = RecordingClock()
        clock.start(at: 0)
        clock.pause(at: 2); clock.resume(at: 5)
        clock.pause(at: 6); clock.resume(at: 10)
        XCTAssertEqual(clock.offset(forSampleAt: 11)!, 7, accuracy: 1e-9)
        XCTAssertEqual(clock.elapsed(at: 11), 4, accuracy: 1e-9)
    }

    func testSamplesCapturedDuringPauseAreDropped() {
        var clock = RecordingClock()
        clock.start(at: 0)
        XCTAssertEqual(clock.offset(forSampleAt: 1), 0)
        clock.pause(at: 2)
        XCTAssertNil(clock.offset(forSampleAt: 3))
        XCTAssertEqual(clock.elapsed(at: 9), 2, accuracy: 1e-9)
        clock.resume(at: 10)
        XCTAssertNil(clock.offset(forSampleAt: 9.99), "late delivery from the pause")
        XCTAssertNotNil(clock.offset(forSampleAt: 10))
    }

    func testPauseBeforeFirstFrameDoesNotCount() {
        var clock = RecordingClock()
        clock.pause(at: 1)
        clock.start(at: 3)
        clock.resume(at: 4)
        XCTAssertEqual(clock.elapsed(at: 6), 2, accuracy: 1e-9)
    }
}
