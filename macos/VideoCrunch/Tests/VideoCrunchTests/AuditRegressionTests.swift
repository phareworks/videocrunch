import CoreGraphics
import XCTest
@testable import VideoCrunch

final class AuditRegressionTests: XCTestCase {
    @MainActor
    func testResetRunStateClearsTrimCropMergeGifAndSizeLimit() {
        let vm = WizardViewModel()
        vm.candidates = [candidate("/v/a.mov", width: 1920, height: 1080)]
        vm.selectedIds = ["/v/a.mov"]
        vm.proceedToOptions()
        vm.trimStart = 2.0
        vm.trimEnd = 8.0
        vm.cropRect = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        vm.cropAspect = .ratio1x1
        vm.isCropping = true
        vm.outputMode = .gif
        vm.gifWidth = 640
        vm.gifFPS = 25
        vm.gifQuality = 70
        vm.gifSpeed = 2.0
        vm.mergeOrder = ["/v/a.mov"]
        vm.sizeLimitMB = 25
        vm.lastRunSizeLimitMB = 25
        vm.lastRunWasMerge = true
        vm.lastRunWasTrimOnly = true
        vm.lastRunMergeClipCount = 3
        vm.notice = "warn"
        vm.errorMessage = "err"

        vm.resetRunState()

        XCTAssertTrue(vm.candidates.isEmpty)
        XCTAssertTrue(vm.selectedIds.isEmpty)
        XCTAssertEqual(vm.trimStart, 0)
        XCTAssertEqual(vm.trimEnd, 0)
        XCTAssertTrue(vm.cropRect.isFullFrame)
        XCTAssertEqual(vm.cropAspect, .free)
        XCTAssertFalse(vm.isCropping)
        XCTAssertEqual(vm.outputMode, .video)
        XCTAssertEqual(vm.gifWidth, 480)
        XCTAssertEqual(vm.gifFPS, 15)
        XCTAssertEqual(vm.gifQuality, 90)
        XCTAssertEqual(vm.gifSpeed, 1.0)
        XCTAssertTrue(vm.mergeOrder.isEmpty)
        XCTAssertEqual(vm.sizeLimitMB, 0)
        XCTAssertEqual(vm.lastRunSizeLimitMB, 0)
        XCTAssertFalse(vm.lastRunWasMerge)
        XCTAssertFalse(vm.lastRunWasTrimOnly)
        XCTAssertEqual(vm.lastRunMergeClipCount, 0)
        XCTAssertNil(vm.notice)
        XCTAssertNil(vm.errorMessage)
    }

    func testCropRectResolveDisplaySizeAppliesRotationTransformAndFallback() {
        let rotated = CGAffineTransform(rotationAngle: .pi / 2)
        let dims = CropRect.resolveDisplaySize(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: rotated,
            fallbackWidth: 1920,
            fallbackHeight: 1080
        )
        XCTAssertEqual(dims.width, 1080)
        XCTAssertEqual(dims.height, 1920)

        let invalid = CropRect.resolveDisplaySize(
            naturalSize: .zero,
            preferredTransform: .identity,
            fallbackWidth: 1280,
            fallbackHeight: 720
        )
        XCTAssertEqual(invalid.width, 1280)
        XCTAssertEqual(invalid.height, 720)
    }

    func testFrameGrabberValidatesCropFilterString() {
        XCTAssertTrue(FrameGrabber.isValidCropFilter("960:540:480:270"))
        XCTAssertFalse(FrameGrabber.isValidCropFilter("960:540:0:0,drawtext=text=hi"))
        XCTAssertFalse(FrameGrabber.isValidCropFilter("960:540:0"))
        XCTAssertFalse(FrameGrabber.isValidCropFilter("-1:540:0:0"))
        XCTAssertFalse(FrameGrabber.isValidCropFilter(""))
    }

    func testCLIArgParserHonorsFileExistsDoubleDashAndKnownFlags() {
        let existing: Set<String> = ["-weird.mov", "/tmp/video.mov", "-after-dash.mov"]
        let args = [
            "-NSRequiresAquaSystemAppearance", "YES",
            "-psn_0_12345",
            "-weird.mov",
            "/tmp/video.mov",
            "-AppleLanguages", "(en)",
            "--",
            "-after-dash.mov",
            "-literal-after-dash.mov",
        ]
        let parsed = AppDelegate.parseCLIFilePaths(args, fileExists: { existing.contains($0) })
        XCTAssertEqual(parsed, ["-weird.mov", "/tmp/video.mov", "-after-dash.mov", "-literal-after-dash.mov"])
    }

    func testCLIArgParserDoesNotSwallowFileAfterUnknownFlag() {
        let parsed = AppDelegate.parseCLIFilePaths(["-unknown", "/tmp/clip.mov"], fileExists: { $0 == "/tmp/clip.mov" })
        XCTAssertEqual(parsed, ["/tmp/clip.mov"])
    }

    func testShortVideoTrimShiftedRangeStaysWithinDuration() {
        let shifted = TrimTimeline.shiftedRange(start: 0, end: 0.3, delta: 0.1, duration: 0.3)
        XCTAssertEqual(shifted.start, 0, accuracy: 0.001)
        XCTAssertEqual(shifted.end, 0.3, accuracy: 0.001)
    }
}
