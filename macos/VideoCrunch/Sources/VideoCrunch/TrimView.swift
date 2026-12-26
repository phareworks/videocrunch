import AVFoundation
import AVKit
import SwiftUI

/// Cut and visually crop a single video before encoding: a preview, crop
/// frame, filmstrip and two handles — the trim bar QuickTime and Gifski use.
struct TrimEditor: View {
    let url: URL
    let duration: Double
    let videoWidth: Int
    let videoHeight: Int
    let canCrop: Bool
    @Binding var start: Double
    @Binding var end: Double
    @Binding var cropRect: CropRect
    @Binding var cropAspect: CropAspect
    @Binding var isCropping: Bool

    @State private var player: AVPlayer?
    @State private var looper: RangeLooper?
    /// Where the preview is, shown as a line on the filmstrip.
    @State private var playhead: Double = 0
    @State private var isPlaying: Bool = false
    /// The filmstrip shows only this stretch when zoomed (the Lupe), so a
    /// few seconds of a long video are more than a few pixels wide.
    @State private var window: ClosedRange<Double>?
    /// One frame duration, updated from the video track's nominal frame rate.
    @State private var frameStep: Double = 1.0 / 30.0
    /// Display dimensions resolved from AVURLAsset track naturalSize + preferredTransform.
    @State private var resolvedVideoSize: (width: Int, height: Int)?

    private var effectiveVideoWidth: Int {
        resolvedVideoSize?.width ?? videoWidth
    }

    private var effectiveVideoHeight: Int {
        resolvedVideoSize?.height ?? videoHeight
    }

    private var effectiveMinLength: Double {
        min(TrimTimeline.minimumLength, max(0, duration))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Takes what the window leaves: small on a laptop, larger when there is room.
            ZStack {
                if let player {
                    PlayerView(player: player, showsControls: !(canCrop && isCropping))
                } else {
                    Color.black
                }
                if canCrop && (isCropping || !cropRect.isFullFrame) {
                    GeometryReader { geo in
                        let videoRect = CropRect.videoDisplayRect(
                            in: geo.size,
                            videoWidth: effectiveVideoWidth,
                            videoHeight: effectiveVideoHeight
                        )
                        CropOverlay(
                            videoRect: videoRect,
                            videoWidth: effectiveVideoWidth,
                            videoHeight: effectiveVideoHeight,
                            cropRect: $cropRect,
                            cropAspect: cropAspect,
                            interactive: isCropping
                        )
                    }
                    .allowsHitTesting(isCropping)
                }
            }
            .frame(minHeight: 140, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            if canCrop && isCropping {
                cropPresetBar
            }

            TrimTimeline(url: url, duration: duration, visible: window ?? 0...max(0, duration),
                         start: $start, end: $end, playhead: playhead) { time in
                seek(time)
            }
            .frame(height: 52)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    timeLabelsRow
                    Spacer(minLength: 4)
                    controlButtonsRow
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        timeLabelsRow
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        controlButtonsRow
                        Spacer(minLength: 0)
                    }
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .cardBackground()
        .task(id: url) {
            tearDownPlayer()
            resolvedVideoSize = nil
            let newPlayer = AVPlayer(url: url)
            self.player = newPlayer
            looper = RangeLooper(player: newPlayer, start: start, end: end) { time in
                playhead = time
                isPlaying = newPlayer.rate != 0
            }
            if let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first {
                guard !Task.isCancelled else { return }
                if let fps = try? await track.load(.nominalFrameRate), fps > 1 {
                    frameStep = 1.0 / Double(fps)
                }
                if let naturalSize = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    resolvedVideoSize = CropRect.resolveDisplaySize(
                        naturalSize: naturalSize,
                        preferredTransform: transform,
                        fallbackWidth: videoWidth,
                        fallbackHeight: videoHeight
                    )
                }
            }
        }
        .onDisappear {
            tearDownPlayer()
        }
        .onChange(of: start) { looper?.update(start: start, end: end) }
        .onChange(of: end) { looper?.update(start: start, end: end) }
        .onChange(of: canCrop) {
            if !canCrop { isCropping = false }
        }
    }

    private var timeLabelsRow: some View {
        HStack(spacing: 8) {
            timeLabel(L("trim.start"), start)
            timeLabel(L("trim.end"), end)
            timeLabel(L("trim.length"), max(0, end - start))
        }
    }

    @ViewBuilder
    private var controlButtonsRow: some View {
        if canCrop && isCropping {
            Button {
                togglePlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .accessibilityLabel(L("crop.play_pause"))
            }
            .help(L("crop.play_pause"))
        }
        Button {
            guard shouldHandleShortcut() else { return }
            stepPlayhead(by: -frameStep)
        } label: {
            Image(systemName: "chevron.left")
                .accessibilityLabel(L("trim.step_back"))
        }
        .help(L("trim.step_back_help"))
        .keyboardShortcut(.leftArrow, modifiers: [])
        Button {
            guard shouldHandleShortcut() else { return }
            stepPlayhead(by: frameStep)
        } label: {
            Image(systemName: "chevron.right")
                .accessibilityLabel(L("trim.step_fwd"))
        }
        .help(L("trim.step_fwd_help"))
        .keyboardShortcut(.rightArrow, modifiers: [])
        Button(L("trim.step_back")) {
            guard shouldHandleShortcut() else { return }
            stepPlayhead(by: -1.0)
        }
        .keyboardShortcut(.leftArrow, modifiers: .shift)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
        Button(L("trim.step_fwd")) {
            guard shouldHandleShortcut() else { return }
            stepPlayhead(by: 1.0)
        }
        .keyboardShortcut(.rightArrow, modifiers: .shift)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
        Button {
            guard shouldHandleShortcut() else { return }
            start = min(max(0, playhead), max(0, end - effectiveMinLength))
            Haptics.tap(.alignment)
        } label: {
            Image(systemName: "arrow.right.to.line")
                .accessibilityLabel(L("trim.set_start"))
        }
        .help(L("trim.set_start_help"))
        .keyboardShortcut("i", modifiers: [])
        Button {
            guard shouldHandleShortcut() else { return }
            end = max(min(duration, playhead), min(duration, start + effectiveMinLength))
            Haptics.tap(.alignment)
        } label: {
            Image(systemName: "arrow.left.to.line")
                .accessibilityLabel(L("trim.set_end"))
        }
        .help(L("trim.set_end_help"))
        .keyboardShortcut("o", modifiers: [])
        if window == nil {
            Button {
                zoom(true)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .accessibilityLabel(L("trim.zoom_in"))
            }
            .help(L("trim.zoom_in_help"))
        } else {
            Button {
                zoom(false)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .accessibilityLabel(L("trim.zoom_out"))
            }
            .buttonStyle(.borderedProminent)
            .help(L("trim.zoom_out_help"))
        }
        cropToggleButton
        if start > 0 || end < duration || (canCrop && !cropRect.isFullFrame) {
            Button(L("action.reset")) {
                start = 0
                end = duration
                window = nil
                cropRect = .full
                cropAspect = .free
                isCropping = false
            }
        }
    }

    private func tearDownPlayer() {
        player?.pause()
        isPlaying = false
        looper?.invalidate()
        looper = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func shouldHandleShortcut() -> Bool {
        if let responder = NSApp?.keyWindow?.firstResponder, responder is NSTextView {
            return false
        }
        if NSApp?.modalWindow != nil || NSApp?.keyWindow?.attachedSheet != nil {
            return false
        }
        return true
    }

    @ViewBuilder
    private var cropToggleButton: some View {
        let button = Button {
            guard shouldHandleShortcut() else { return }
            isCropping.toggle()
            Haptics.tap(.generic)
        } label: {
            Image(systemName: "crop")
                .foregroundStyle(!isCropping && canCrop && !cropRect.isFullFrame ? Color.accentColor : .primary)
                .accessibilityLabel(L("crop.toggle"))
        }
        .help(canCrop ? L("crop.toggle_help") : L("crop.disabled_trim_help"))
        .keyboardShortcut("c", modifiers: [])
        .disabled(!canCrop)

        if isCropping && canCrop {
            button.buttonStyle(.borderedProminent)
        } else {
            button
        }
    }

    private var cropPresetBar: some View {
        let dimsText = cropRect.pixelCrop(videoWidth: effectiveVideoWidth, videoHeight: effectiveVideoHeight)?.dimensionsLabel
            ?? "\(effectiveVideoWidth)×\(effectiveVideoHeight)"
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(CropAspect.allCases) { preset in
                        aspectPresetButton(for: preset)
                    }
                }
            }
            Text(dimsText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
            if !cropRect.isFullFrame {
                Button {
                    cropRect = .full
                    cropAspect = .free
                    Haptics.tap(.generic)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .accessibilityLabel(L("crop.reset"))
                }
                .help(L("crop.reset"))
            }
            Button(L("action.done")) {
                isCropping = false
            }
            .buttonStyle(.borderedProminent)
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private func aspectPresetButton(for preset: CropAspect) -> some View {
        let btn = Button(preset.label) {
            cropAspect = preset
            if let ratio = preset.pixelRatio(videoWidth: effectiveVideoWidth, videoHeight: effectiveVideoHeight) {
                cropRect = CropRect.fitted(aspect: ratio, videoWidth: effectiveVideoWidth, videoHeight: effectiveVideoHeight,
                                           centeredIn: cropRect)
                Haptics.tap(.alignment)
            }
        }
        if cropAspect == preset {
            btn.buttonStyle(.borderedProminent)
        } else {
            btn.buttonStyle(.bordered)
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if player.rate != 0 {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    private func seek(_ time: Double) {
        playhead = time
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func stepPlayhead(by delta: Double) {
        player?.pause()
        isPlaying = false
        let next = TrimTimeline.nudgedTime(playhead, delta: delta, bounds: 0...duration)
        seek(next)
    }

    /// Thirty seconds around the selection (more if it is longer), or all.
    private func zoom(_ on: Bool) {
        guard on else { window = nil; return }
        window = TrimTimeline.zoomWindow(start: start, end: end, duration: duration)
    }

    private func timeLabel(_ title: String, _ seconds: Double) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(preciseClock(seconds))
                .monospacedDigit()
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
    }
}

/// Plays only the trimmed part, over and over — what the result will be,
/// as QuickTime and Gifski play a trim.
@MainActor
final class RangeLooper {
    private let player: AVPlayer
    private var start: Double
    private var end: Double
    nonisolated(unsafe) private var observer: Any?
    nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    private var lastReportedTime: Double = -1
    private var lastRate: Float = 0

    /// `onTime` hears where the player is, every 50 ms while playing or after seeks.
    init(player: AVPlayer, start: Double, end: Double, onTime: @escaping @Sendable @MainActor (Double) -> Void = { _ in }) {
        self.player = player
        self.start = start
        self.end = end
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = time.seconds
                let rate = self.player.rate
                if rate != 0 || self.lastRate != 0 || abs(now - self.lastReportedTime) > 0.001 {
                    self.lastReportedTime = now
                    self.lastRate = rate
                    onTime(now)
                }
                self.check(now)
            }
        }
        // An untrimmed end is the file's end, where the player would stop.
        player.actionAtItemEnd = .none
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
    }

    func invalidate() {
        if let observer {
            player.removeTimeObserver(observer)
            self.observer = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func update(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    /// While playing: past the end, or before the start, back to the start.
    /// Paused, the handles may scrub anywhere.
    private func check(_ now: Double) {
        guard player.rate != 0, now >= end || now < start - 0.1 else { return }
        restart()
    }

    private func restart() {
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }
}

/// AppKit's player view (the one QuickTime uses). SwiftUI's VideoPlayer
/// aborted while being created on this system, before any video loaded.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    let showsControls: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = showsControls ? .inline : .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
        view.controlsStyle = showsControls ? .inline : .none
    }
}

/// Interactive (or passive preview) crop rectangle drawn over the aspect-fit video area.
private struct CropOverlay: View {
    private enum HoverOwner: Equatable {
        case none, interior, edgeHorizontal, edgeVertical, corner
    }

    let videoRect: CGRect
    let videoWidth: Int
    let videoHeight: Int
    @Binding var cropRect: CropRect
    let cropAspect: CropAspect
    let interactive: Bool

    @State private var dragStartRect: CropRect? = nil
    @State private var isDragging: Bool = false
    @State private var hoverOwner: HoverOwner = .none

    var body: some View {
        let frame = CGRect(
            x: videoRect.minX + cropRect.x * videoRect.width,
            y: videoRect.minY + cropRect.y * videoRect.height,
            width: max(0, cropRect.width * videoRect.width),
            height: max(0, cropRect.height * videoRect.height)
        )
        let lockedAspect = cropAspect.pixelRatio(videoWidth: videoWidth, videoHeight: videoHeight)
        let pixelCrop = cropRect.pixelCrop(videoWidth: videoWidth, videoHeight: videoHeight)
        let a11yW = pixelCrop?.width ?? videoWidth
        let a11yH = pixelCrop?.height ?? videoHeight
        let keptPct = Int((cropRect.areaFraction * 100).rounded())

        ZStack(alignment: .topLeading) {
            // Dim everything inside the video display area outside `frame`.
            dimmedMask(around: frame)
                .allowsHitTesting(false)

            // Subtle rule-of-thirds guides while adjusting the frame.
            if interactive {
                ruleOfThirds(in: frame)
                    .allowsHitTesting(false)
            }

            // Crisp frame outline.
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .shadow(color: .black.opacity(0.65), radius: 1.5)
                .frame(width: max(1, frame.width), height: max(1, frame.height))
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)

            if !interactive, let pixelCrop {
                let badgeX = min(max(videoRect.minX + 36, frame.maxX - 36),
                                 max(videoRect.minX + 36, videoRect.maxX - 36))
                let badgeY = min(max(videoRect.minY + 14, frame.minY + 14),
                                 max(videoRect.minY + 14, videoRect.maxY - 14))
                Text(pixelCrop.dimensionsLabel)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .position(x: badgeX, y: badgeY)
                    .allowsHitTesting(false)
            }

            if interactive {
                // Interior pan area.
                Color.clear
                    .frame(width: max(1, frame.width), height: max(1, frame.height))
                    .contentShape(Rectangle())
                    .position(x: frame.midX, y: frame.midY)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                if dragStartRect == nil {
                                    dragStartRect = cropRect
                                    isDragging = true
                                }
                                guard let origin = dragStartRect, videoRect.width > 0, videoRect.height > 0 else { return }
                                let dx = Double(value.translation.width / videoRect.width)
                                let dy = Double(value.translation.height / videoRect.height)
                                cropRect = origin.moved(dx: dx, dy: dy)
                            }
                            .onEnded { _ in
                                dragStartRect = nil
                                isDragging = false
                            }
                    )
                    .onHover { inside in
                        setHover(.interior, inside: inside)
                    }

                // Four edge mid-bars.
                edgeHandle(.top, at: CGPoint(x: frame.midX, y: frame.minY), horizontal: true, lockedAspect: lockedAspect)
                edgeHandle(.bottom, at: CGPoint(x: frame.midX, y: frame.maxY), horizontal: true, lockedAspect: lockedAspect)
                edgeHandle(.left, at: CGPoint(x: frame.minX, y: frame.midY), horizontal: false, lockedAspect: lockedAspect)
                edgeHandle(.right, at: CGPoint(x: frame.maxX, y: frame.midY), horizontal: false, lockedAspect: lockedAspect)

                // Four corner L-brackets.
                cornerHandle(.topLeft, at: CGPoint(x: frame.minX, y: frame.minY), lockedAspect: lockedAspect)
                cornerHandle(.topRight, at: CGPoint(x: frame.maxX, y: frame.minY), lockedAspect: lockedAspect)
                cornerHandle(.bottomLeft, at: CGPoint(x: frame.minX, y: frame.maxY), lockedAspect: lockedAspect)
                cornerHandle(.bottomRight, at: CGPoint(x: frame.maxX, y: frame.maxY), lockedAspect: lockedAspect)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("crop.a11y_region_fmt", a11yW, a11yH))
        .accessibilityValue(L("crop.a11y_value_fmt", a11yW, a11yH, keptPct))
        .accessibilityHint(L("crop.a11y_hint"))
        .onDisappear {
            hoverOwner = .none
            NSCursor.arrow.set()
        }
    }

    @ViewBuilder
    private func dimmedMask(around frame: CGRect) -> some View {
        let opacity = interactive ? 0.58 : 0.68
        let topH = max(0, frame.minY - videoRect.minY)
        let bottomH = max(0, videoRect.maxY - frame.maxY)
        let leftW = max(0, frame.minX - videoRect.minX)
        let rightW = max(0, videoRect.maxX - frame.maxX)

        ZStack(alignment: .topLeading) {
            if topH > 0 {
                Rectangle().fill(.black.opacity(opacity))
                    .frame(width: max(0, videoRect.width), height: topH)
                    .position(x: videoRect.midX, y: videoRect.minY + topH / 2)
            }
            if bottomH > 0 {
                Rectangle().fill(.black.opacity(opacity))
                    .frame(width: max(0, videoRect.width), height: bottomH)
                    .position(x: videoRect.midX, y: frame.maxY + bottomH / 2)
            }
            if leftW > 0 {
                Rectangle().fill(.black.opacity(opacity))
                    .frame(width: leftW, height: max(0, frame.height))
                    .position(x: videoRect.minX + leftW / 2, y: frame.midY)
            }
            if rightW > 0 {
                Rectangle().fill(.black.opacity(opacity))
                    .frame(width: rightW, height: max(0, frame.height))
                    .position(x: frame.maxX + rightW / 2, y: frame.midY)
            }
        }
    }

    private func ruleOfThirds(in frame: CGRect) -> some View {
        let guideOpacity = isDragging ? 0.55 : 0.25
        return ZStack(alignment: .topLeading) {
            ForEach([1.0 / 3.0, 2.0 / 3.0], id: \.self) { t in
                Rectangle()
                    .fill(Color.white.opacity(guideOpacity))
                    .frame(width: 0.75, height: max(0, frame.height))
                    .position(x: frame.minX + frame.width * t, y: frame.midY)
                Rectangle()
                    .fill(Color.white.opacity(guideOpacity))
                    .frame(width: max(0, frame.width), height: 0.75)
                    .position(x: frame.midX, y: frame.minY + frame.height * t)
            }
        }
    }

    private func edgeHandle(_ handle: CropHandle, at point: CGPoint, horizontal: Bool,
                            lockedAspect: Double?) -> some View {
        let owner: HoverOwner = horizontal ? .edgeHorizontal : .edgeVertical
        return Capsule()
            .fill(Color.white)
            .frame(width: horizontal ? 18 : 3, height: horizontal ? 3 : 18)
            .shadow(color: .black.opacity(0.6), radius: 1.5)
            .frame(width: horizontal ? 28 : 16, height: horizontal ? 16 : 28)
            .contentShape(Rectangle())
            .position(point)
            .gesture(resizeGesture(for: handle, lockedAspect: lockedAspect))
            .onHover { inside in
                setHover(owner, inside: inside)
            }
    }

    private func cornerHandle(_ handle: CropHandle, at point: CGPoint, lockedAspect: Double?) -> some View {
        CornerBracket(handle: handle)
            .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .square))
            .shadow(color: .black.opacity(0.6), radius: 1.5)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .position(point)
            .gesture(resizeGesture(for: handle, lockedAspect: lockedAspect))
            .onHover { inside in
                setHover(.corner, inside: inside)
            }
    }

    private func resizeGesture(for handle: CropHandle, lockedAspect: Double?) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if dragStartRect == nil {
                    dragStartRect = cropRect
                    isDragging = true
                }
                guard let origin = dragStartRect, videoRect.width > 0, videoRect.height > 0 else { return }
                let dx = Double(value.translation.width / videoRect.width)
                let dy = Double(value.translation.height / videoRect.height)
                cropRect = origin.resized(
                    handle: handle,
                    dx: dx,
                    dy: dy,
                    lockedPixelAspect: lockedAspect,
                    videoWidth: videoWidth,
                    videoHeight: videoHeight
                )
            }
            .onEnded { _ in
                dragStartRect = nil
                isDragging = false
            }
    }

    private func setHover(_ owner: HoverOwner, inside: Bool) {
        if inside {
            hoverOwner = owner
            switch owner {
            case .interior: NSCursor.openHand.set()
            case .edgeHorizontal: NSCursor.resizeUpDown.set()
            case .edgeVertical: NSCursor.resizeLeftRight.set()
            case .corner: NSCursor.crosshair.set()
            case .none: NSCursor.arrow.set()
            }
        } else if hoverOwner == owner {
            hoverOwner = .none
            NSCursor.arrow.set()
        }
    }
}

private struct CornerBracket: Shape {
    let handle: CropHandle

    func path(in rect: CGRect) -> Path {
        let arm: CGFloat = 14
        let midX = rect.midX
        let midY = rect.midY
        var p = Path()
        switch handle {
        case .topLeft:
            p.move(to: CGPoint(x: midX, y: midY + arm))
            p.addLine(to: CGPoint(x: midX, y: midY))
            p.addLine(to: CGPoint(x: midX + arm, y: midY))
        case .topRight:
            p.move(to: CGPoint(x: midX - arm, y: midY))
            p.addLine(to: CGPoint(x: midX, y: midY))
            p.addLine(to: CGPoint(x: midX, y: midY + arm))
        case .bottomLeft:
            p.move(to: CGPoint(x: midX, y: midY - arm))
            p.addLine(to: CGPoint(x: midX, y: midY))
            p.addLine(to: CGPoint(x: midX + arm, y: midY))
        case .bottomRight:
            p.move(to: CGPoint(x: midX - arm, y: midY))
            p.addLine(to: CGPoint(x: midX, y: midY))
            p.addLine(to: CGPoint(x: midX, y: midY - arm))
        default:
            break
        }
        return p
    }
}

/// "1:05", "1:02:07" — the way QuickTime shows times.
func clock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "0:02.4": tenths, for trims a few seconds long.
func preciseClock(_ seconds: Double) -> String {
    let tenths = max(0, Int((seconds * 10).rounded()))
    let m = tenths / 600, s = (tenths % 600) / 10, t = tenths % 10
    return String(format: "%d:%02d.%d", m, s, t)
}

/// Filmstrip with a yellow selection whose ends are dragged.
struct TrimTimeline: View {
    let url: URL
    let duration: Double
    /// The stretch of the video the strip spans: all of it, or the Lupe's.
    let visible: ClosedRange<Double>
    @Binding var start: Double
    @Binding var end: Double
    let playhead: Double
    /// Called with the time under the handle being dragged, or clicked on
    /// the strip, for the preview.
    let scrub: (Double) -> Void

    private enum HoverOwner: Equatable {
        case none, selection, startHandle, endHandle
    }

    @State private var frames: [CGImage] = []
    @State private var dragOrigin: (start: Double, end: Double)?
    @State private var hoverOwner: HoverOwner = .none
    @State private var hitBoundary = false
    static let minimumLength = 0.5
    static let handleWidth: CGFloat = 14
    private let frameCount = 12

    private var effectiveMinLength: Double {
        min(Self.minimumLength, max(0, duration))
    }

    private var isSelectionMovable: Bool {
        start > 0.001 || end < duration - 0.001
    }

    /// Shift the entire `[start, end]` window by `delta`, keeping its length intact inside `0...duration`.
    static func shiftedRange(start: Double, end: Double, delta: Double,
                             duration: Double) -> (start: Double, end: Double) {
        guard duration > 0 else { return (start, end) }
        let minLen = min(minimumLength, max(0, duration))
        let length = min(duration, max(minLen, end - start))
        let maxStart = max(0, duration - length)
        let newStart = min(max(0, start + delta), maxStart)
        return (newStart, min(duration, newStart + length))
    }

    /// Nudge a playhead timestamp by `delta` within `bounds`.
    static func nudgedTime(_ time: Double, delta: Double, bounds: ClosedRange<Double>) -> Double {
        min(bounds.upperBound, max(bounds.lowerBound, time + delta))
    }

    /// What the Lupe shows: the selection with room on both sides, at least
    /// 30 s, inside the video.
    static func zoomWindow(start: Double, end: Double, duration: Double) -> ClosedRange<Double> {
        let length = min(duration, max(30, (end - start) * 3))
        let lo = min(max(0, (start + end) / 2 - length / 2), duration - length)
        return max(0, lo)...(max(0, lo) + length)
    }

    var body: some View {
        GeometryReader { geo in
            // The handles sit outside the selection, so even half a second
            // between them leaves both to grab; the strip leaves them room.
            let h = Self.handleWidth
            let width = max(0, geo.size.width - 2 * h)
            let span = max(visible.upperBound - visible.lowerBound, 0.001)
            let tileWidth = max(0, width / CGFloat(max(1, frames.count)))
            let x = { (t: Double) in
                h + min(width, max(0, width * CGFloat((t - visible.lowerBound) / span)))
            }
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(decorative: frames[i], scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: tileWidth, height: geo.size.height)
                            .clipped()
                    }
                }
                .frame(width: width, height: geo.size.height, alignment: .leading)
                .background(Color.secondary.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named("trim")) { location in
                    scrub(time(location.x, width))
                }
                .offset(x: h)

                // What is cut away is dimmed.
                Rectangle().fill(.black.opacity(0.6))
                    .frame(width: max(0, x(start) - h))
                    .offset(x: h)
                    .allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.6))
                    .frame(width: max(0, width + h - x(end)))
                    .offset(x: x(end))
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: max(0, x(end) - x(start) + 2 * h))
                    .offset(x: x(start) - h)
                    .allowsHitTesting(false)

                // Dragging inside a trimmed selection slides the whole window across the clip;
                // tapping still seeks the playhead.
                Color.clear
                    .frame(width: max(0, x(end) - x(start)), height: geo.size.height)
                    .contentShape(Rectangle())
                    .offset(x: x(start))
                    .onTapGesture(coordinateSpace: .named("trim")) { location in
                        scrub(time(location.x, width))
                    }
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named("trim"))
                            .onChanged { value in
                                guard isSelectionMovable else { return }
                                if dragOrigin == nil {
                                    dragOrigin = (start, end)
                                }
                                guard let origin = dragOrigin else { return }
                                let delta = Double(value.translation.width / max(width, 1)) * span
                                let shifted = Self.shiftedRange(start: origin.start, end: origin.end,
                                                                delta: delta, duration: duration)
                                start = shifted.start
                                end = shifted.end
                                checkBoundary(shifted.start <= 0.001 || shifted.end >= duration - 0.001)
                                scrub(shifted.start)
                            }
                            .onEnded { _ in
                                dragOrigin = nil
                                hitBoundary = false
                            }
                    )
                    .onHover { inside in
                        setHover(.selection, inside: inside && isSelectionMovable)
                    }
                    .onChange(of: isSelectionMovable) {
                        if !isSelectionMovable && hoverOwner == .selection {
                            hoverOwner = .none
                            NSCursor.arrow.set()
                        }
                    }

                if visible.contains(playhead) {
                    Rectangle().fill(.white)
                        .frame(width: 2)
                        .shadow(radius: 1)
                        .offset(x: x(playhead) - 1)
                        .allowsHitTesting(false)
                }

                handle(at: x(start) - h, label: L("trim.start"), owner: .startHandle, drag: { location in
                    let raw = time(location + h / 2, width)
                    let maxStart = max(0, end - effectiveMinLength)
                    let clamped = min(max(0, raw), maxStart)
                    checkBoundary(raw <= 0 || raw >= maxStart)
                    start = clamped
                    scrub(start)
                }, endDrag: { hitBoundary = false })
                handle(at: x(end), label: L("trim.end"), owner: .endHandle, drag: { location in
                    let raw = time(location - h / 2, width)
                    let minEnd = min(duration, start + effectiveMinLength)
                    let clamped = max(min(duration, raw), minEnd)
                    checkBoundary(raw >= duration || raw <= minEnd)
                    end = clamped
                    scrub(end)
                }, endDrag: { hitBoundary = false })
            }
            .coordinateSpace(name: "trim")
        }
        .task(id: visible) {
            let loaded = await Self.filmstrip(url: url, range: visible, count: frameCount)
            if !Task.isCancelled {
                frames = loaded
            }
        }
        .onDisappear {
            hoverOwner = .none
            NSCursor.arrow.set()
        }
    }

    /// The time at `location` in the strip's coordinates (handle room included).
    private func time(_ location: CGFloat, _ width: CGFloat) -> Double {
        let fraction = Double(min(max(location - Self.handleWidth, 0), width) / max(width, 1))
        return visible.lowerBound + fraction * (visible.upperBound - visible.lowerBound)
    }

    private func setHover(_ owner: HoverOwner, inside: Bool) {
        if inside {
            hoverOwner = owner
            switch owner {
            case .selection: NSCursor.openHand.set()
            case .startHandle, .endHandle: NSCursor.resizeLeftRight.set()
            case .none: NSCursor.arrow.set()
            }
        } else if hoverOwner == owner {
            hoverOwner = .none
            NSCursor.arrow.set()
        }
    }

    private func checkBoundary(_ atEdge: Bool) {
        if atEdge && !hitBoundary {
            hitBoundary = true
            Haptics.tap(.alignment)
        } else if !atEdge {
            hitBoundary = false
        }
    }

    private func handle(at x: CGFloat, label: String, owner: HoverOwner,
                        drag: @escaping (CGFloat) -> Void,
                        endDrag: @escaping () -> Void = {}) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.yellow)
            .frame(width: Self.handleWidth)
            .overlay(Capsule().fill(.black.opacity(0.45)).frame(width: 3, height: 16))
            .offset(x: x)
            .gesture(
                DragGesture(coordinateSpace: .named("trim"))
                    .onChanged { value in drag(value.location.x) }
                    .onEnded { _ in endDrag() }
            )
            .accessibilityElement()
            .accessibilityLabel(label)
            .onHover { inside in
                setHover(owner, inside: inside)
            }
    }

    nonisolated static func filmstrip(url: URL, range: ClosedRange<Double>, count: Int) async -> [CGImage] {
        guard count > 0, range.upperBound >= range.lowerBound else { return [] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 136)
        let span = max(range.upperBound - range.lowerBound, 0.001)
        let tolerance = CMTime(seconds: span / Double(count * 4),
                               preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = (0..<count).map { i in
            let seconds = range.lowerBound
                + (range.upperBound - range.lowerBound) * (Double(i) + 0.5) / Double(count)
            return CMTime(seconds: seconds, preferredTimescale: 600)
        }
        var collected: [(Double, CGImage)] = []
        collected.reserveCapacity(count)
        for await result in generator.images(for: times) {
            if Task.isCancelled { break }
            if case .success(let requestedTime, let image, _) = result {
                collected.append((requestedTime.seconds, image))
            }
        }
        return collected.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
