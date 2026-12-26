import XCTest
@testable import VideoCrunch

/// Trimming a few seconds out of a long video.
final class TrimTimelineTests: XCTestCase {

    func testTheLupeShowsHalfAMinuteAroundTheSelection() {
        // 2 s at 2:30 in a 5-minute video: 30 s wide, the selection centred.
        let w = TrimTimeline.zoomWindow(start: 150, end: 152, duration: 300)
        XCTAssertEqual(w.upperBound - w.lowerBound, 30, accuracy: 0.001)
        XCTAssertEqual((w.lowerBound + w.upperBound) / 2, 151, accuracy: 0.001)
    }

    func testTheLupeStaysInsideTheVideo() {
        let atStart = TrimTimeline.zoomWindow(start: 0, end: 2, duration: 300)
        XCTAssertEqual(atStart.lowerBound, 0)
        let atEnd = TrimTimeline.zoomWindow(start: 298, end: 300, duration: 300)
        XCTAssertEqual(atEnd.upperBound, 300, accuracy: 0.001)
    }

    func testALongSelectionKeepsRoomAroundIt() {
        let w = TrimTimeline.zoomWindow(start: 100, end: 140, duration: 300)
        XCTAssertEqual(w.upperBound - w.lowerBound, 120, accuracy: 0.001)
    }

    func testAShortVideoIsShownWhole() {
        let w = TrimTimeline.zoomWindow(start: 2, end: 4, duration: 11)
        XCTAssertEqual(w, 0...11)
    }

    func testTimesShowTenths() {
        XCTAssertEqual(preciseClock(2.44), "0:02.4")
        XCTAssertEqual(preciseClock(151.06), "2:31.1")
    }

    func testShiftedRangeMovesSelectionPreservingLength() {
        let moved = TrimTimeline.shiftedRange(start: 20, end: 35, delta: 12.5, duration: 100)
        XCTAssertEqual(moved.start, 32.5, accuracy: 0.001)
        XCTAssertEqual(moved.end, 47.5, accuracy: 0.001)
    }

    func testShiftedRangeClampsAtClipBoundsWithoutShrinking() {
        let atStart = TrimTimeline.shiftedRange(start: 5, end: 15, delta: -20, duration: 100)
        XCTAssertEqual(atStart.start, 0, accuracy: 0.001)
        XCTAssertEqual(atStart.end, 10, accuracy: 0.001)

        let atEnd = TrimTimeline.shiftedRange(start: 80, end: 90, delta: 30, duration: 100)
        XCTAssertEqual(atEnd.start, 90, accuracy: 0.001)
        XCTAssertEqual(atEnd.end, 100, accuracy: 0.001)

        let full = TrimTimeline.shiftedRange(start: 0, end: 100, delta: 15, duration: 100)
        XCTAssertEqual(full.start, 0, accuracy: 0.001)
        XCTAssertEqual(full.end, 100, accuracy: 0.001)
    }

    func testNudgedTimeStepsAndClamps() {
        XCTAssertEqual(TrimTimeline.nudgedTime(10.0, delta: 1.0 / 30.0, bounds: 0...60), 10.0 + 1.0 / 30.0, accuracy: 0.0001)
        XCTAssertEqual(TrimTimeline.nudgedTime(0.02, delta: -1.0, bounds: 0...60), 0, accuracy: 0.0001)
        XCTAssertEqual(TrimTimeline.nudgedTime(59.8, delta: 1.0, bounds: 0...60), 60, accuracy: 0.0001)
    }

    func testCropRectFullFrameAndEvenPixelRounding() {
        XCTAssertTrue(CropRect.full.isFullFrame)
        XCTAssertNil(CropRect.full.pixelCrop(videoWidth: 1920, videoHeight: 1080))

        let almostFull = CropRect(x: 0.0002, y: 0.0002, width: 0.9996, height: 0.9996)
        XCTAssertTrue(almostFull.isFullFrame)
        XCTAssertNil(almostFull.pixelCrop(videoWidth: 1920, videoHeight: 1080))

        let odd = CropRect(x: 0.1003, y: 0.2503, width: 0.5003, height: 0.5003)
        let pc = odd.pixelCrop(videoWidth: 1920, videoHeight: 1080)
        XCTAssertNotNil(pc)
        if let pc {
            XCTAssertEqual(pc.x % 2, 0)
            XCTAssertEqual(pc.y % 2, 0)
            XCTAssertEqual(pc.width % 2, 0)
            XCTAssertEqual(pc.height % 2, 0)
            XCTAssertLessThanOrEqual(pc.x + pc.width, 1920)
            XCTAssertLessThanOrEqual(pc.y + pc.height, 1080)
            XCTAssertEqual(pc.ffmpegValue, "\(pc.width):\(pc.height):\(pc.x):\(pc.y)")
        }
    }

    func testCropRectMoveClampsInsideBoundsWithoutShrinking() {
        let box = CropRect(x: 0.2, y: 0.3, width: 0.4, height: 0.5)
        let topLeftClamped = box.moved(dx: -0.9, dy: -0.9)
        XCTAssertEqual(topLeftClamped, CropRect(x: 0, y: 0, width: 0.4, height: 0.5))

        let bottomRightClamped = box.moved(dx: 0.9, dy: 0.9)
        XCTAssertEqual(bottomRightClamped.x, 0.6, accuracy: 0.0001)
        XCTAssertEqual(bottomRightClamped.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(bottomRightClamped.width, 0.4, accuracy: 0.0001)
        XCTAssertEqual(bottomRightClamped.height, 0.5, accuracy: 0.0001)
    }

    func testCropRectFreeAndLockedAspectResizeAndFit() {
        let box = CropRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let shrunk = box.resized(handle: .topLeft, dx: 0.9, dy: 0.9,
                                 lockedPixelAspect: nil, videoWidth: 1920, videoHeight: 1080)
        XCTAssertEqual(shrunk.width, CropRect.minimumSpan, accuracy: 0.0001)
        XCTAssertEqual(shrunk.height, CropRect.minimumSpan, accuracy: 0.0001)

        // Fit 1:1 inside a 1920x1080 landscape frame -> 1080x1080 centered.
        let square = CropRect.fitted(aspect: 1.0, videoWidth: 1920, videoHeight: 1080)
        let pc = square.pixelCrop(videoWidth: 1920, videoHeight: 1080)
        XCTAssertEqual(pc?.width, 1080)
        XCTAssertEqual(pc?.height, 1080)
        XCTAssertEqual(pc?.x, 420)
        XCTAssertEqual(pc?.y, 0)

        // Resizing bottomRight with locked 1:1 preserves pixel 1:1 aspect ratio.
        let resizedSquare = square.resized(handle: .bottomRight, dx: -0.1, dy: -0.2,
                                           lockedPixelAspect: 1.0, videoWidth: 1920, videoHeight: 1080)
        let resizedRatio = (resizedSquare.width * 1920) / (resizedSquare.height * 1080)
        XCTAssertEqual(resizedRatio, 1.0, accuracy: 0.001)

        // Resizing left edge with locked 9:16 on 1920x1080 preserves 9:16 and stays in [0, 1].
        let portrait = CropRect.fitted(aspect: 9.0 / 16.0, videoWidth: 1920, videoHeight: 1080)
        let edgeResized = portrait.resized(handle: .left, dx: 0.05, dy: 0,
                                           lockedPixelAspect: 9.0 / 16.0, videoWidth: 1920, videoHeight: 1080)
        let edgeRatio = (edgeResized.width * 1920) / (edgeResized.height * 1080)
        XCTAssertEqual(edgeRatio, 9.0 / 16.0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(edgeResized.x, 0)
        XCTAssertGreaterThanOrEqual(edgeResized.y, 0)
        XCTAssertLessThanOrEqual(edgeResized.x + edgeResized.width, 1.0001)
        XCTAssertLessThanOrEqual(edgeResized.y + edgeResized.height, 1.0001)
    }

    func testVideoDisplayRectLetterboxAndPillarbox() {
        let pillar = CropRect.videoDisplayRect(in: CGSize(width: 800, height: 400),
                                               videoWidth: 1080, videoHeight: 1920)
        XCTAssertEqual(pillar.height, 400, accuracy: 0.01)
        XCTAssertEqual(pillar.width, 225, accuracy: 0.01)
        XCTAssertEqual(pillar.minX, 287.5, accuracy: 0.01)

        let letter = CropRect.videoDisplayRect(in: CGSize(width: 400, height: 400),
                                               videoWidth: 1920, videoHeight: 1080)
        XCTAssertEqual(letter.width, 400, accuracy: 0.01)
        XCTAssertEqual(letter.height, 225, accuracy: 0.01)
        XCTAssertEqual(letter.minY, 87.5, accuracy: 0.01)
    }
}
