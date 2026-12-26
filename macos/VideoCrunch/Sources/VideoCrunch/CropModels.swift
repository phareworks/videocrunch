import CoreGraphics
import Foundation

/// Aspect ratio presets for the visual video cropper.
enum CropAspect: String, CaseIterable, Identifiable, Hashable {
    case free
    case original
    case ratio16x9
    case ratio9x16
    case ratio1x1
    case ratio4x3
    case ratio4x5

    var id: String { rawValue }

    var label: String {
        switch self {
        case .free: return L("crop.aspect.free")
        case .original: return L("crop.aspect.original")
        case .ratio16x9: return "16:9"
        case .ratio9x16: return "9:16"
        case .ratio1x1: return "1:1"
        case .ratio4x3: return "4:3"
        case .ratio4x5: return "4:5"
        }
    }

    /// Target width / height in display pixels, or `nil` for unconstrained resizing.
    func pixelRatio(videoWidth: Int, videoHeight: Int) -> Double? {
        switch self {
        case .free:
            return nil
        case .original:
            guard videoWidth > 0, videoHeight > 0 else { return nil }
            return Double(videoWidth) / Double(videoHeight)
        case .ratio16x9: return 16.0 / 9.0
        case .ratio9x16: return 9.0 / 16.0
        case .ratio1x1: return 1.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio4x5: return 4.0 / 5.0
        }
    }
}

/// Draggable edges and corners on the visual crop rectangle.
enum CropHandle: CaseIterable, Hashable {
    case topLeft, topRight, bottomLeft, bottomRight
    case top, bottom, left, right
}

/// Normalized crop rectangle in `[0, 1]` display coordinates (top-left origin).
struct CropRect: Equatable, Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = CropRect(x: 0, y: 0, width: 1, height: 1)
    static let minimumSpan: Double = 0.05

    struct PixelCrop: Equatable, Hashable {
        let width: Int
        let height: Int
        let x: Int
        let y: Int

        var ffmpegValue: String { "\(width):\(height):\(x):\(y)" }
        var dimensionsLabel: String { "\(width)×\(height)" }
    }

    var isFullFrame: Bool {
        x <= 0.001 && y <= 0.001 && width >= 0.999 && height >= 0.999
    }

    var areaFraction: Double {
        max(0, min(1, width * height))
    }

    /// Convert to even-aligned pixel coordinates for ffmpeg's `crop=W:H:X:Y` filter,
    /// returning `nil` when the rectangle covers the whole frame.
    func pixelCrop(videoWidth: Int, videoHeight: Int) -> PixelCrop? {
        guard !isFullFrame, videoWidth >= 2, videoHeight >= 2 else { return nil }
        let rawX = Int((x * Double(videoWidth)).rounded())
        let rawY = Int((y * Double(videoHeight)).rounded())
        let rawW = Int((width * Double(videoWidth)).rounded())
        let rawH = Int((height * Double(videoHeight)).rounded())

        let evenX = max(0, min(rawX, videoWidth - 2)) & ~1
        let evenY = max(0, min(rawY, videoHeight - 2)) & ~1
        let evenW = max(2, min(rawW, videoWidth - evenX)) & ~1
        let evenH = max(2, min(rawH, videoHeight - evenY)) & ~1

        let fullW = videoWidth & ~1
        let fullH = videoHeight & ~1
        if evenX == 0 && evenY == 0 && evenW == fullW && evenH == fullH {
            return nil
        }
        return PixelCrop(width: evenW, height: evenH, x: evenX, y: evenY)
    }

    func ffmpegString(videoWidth: Int, videoHeight: Int) -> String? {
        pixelCrop(videoWidth: videoWidth, videoHeight: videoHeight)?.ffmpegValue
    }

    /// Fit a rectangle with pixel aspect `aspect` inside `current` (or the whole frame when untrimmed),
    /// centered on `current`'s midpoint.
    static func fitted(aspect: Double, videoWidth: Int, videoHeight: Int,
                       centeredIn current: CropRect = .full) -> CropRect {
        guard aspect > 0, videoWidth > 0, videoHeight > 0 else { return current }
        let videoAR = Double(videoWidth) / Double(videoHeight)
        let normRatio = aspect / videoAR
        let container = current.isFullFrame ? CropRect.full : current

        var w = container.width
        var h = w / normRatio
        if h > container.height {
            h = container.height
            w = h * normRatio
        }
        if w < minimumSpan {
            w = minimumSpan
            h = w / normRatio
        }
        if h < minimumSpan {
            h = minimumSpan
            w = h * normRatio
        }
        if w > 1 {
            w = 1
            h = w / normRatio
        }
        if h > 1 {
            h = 1
            w = h * normRatio
        }

        let cx = container.x + container.width / 2
        let cy = container.y + container.height / 2
        let nx = min(max(0, cx - w / 2), max(0, 1 - w))
        let ny = min(max(0, cy - h / 2), max(0, 1 - h))
        return CropRect(x: nx, y: ny, width: w, height: h)
    }

    func moved(dx: Double, dy: Double) -> CropRect {
        let nx = min(max(0, x + dx), max(0, 1 - width))
        let ny = min(max(0, y + dy), max(0, 1 - height))
        return CropRect(x: nx, y: ny, width: width, height: height)
    }

    func resized(handle: CropHandle, dx: Double, dy: Double,
                 lockedPixelAspect: Double?, videoWidth: Int, videoHeight: Int) -> CropRect {
        guard let aspect = lockedPixelAspect, aspect > 0, videoWidth > 0, videoHeight > 0 else {
            return resizedFree(handle: handle, dx: dx, dy: dy)
        }
        let videoAR = Double(videoWidth) / Double(videoHeight)
        let normRatio = aspect / videoAR
        return resizedLocked(handle: handle, dx: dx, dy: dy, normRatio: normRatio)
    }

    private func resizedFree(handle: CropHandle, dx: Double, dy: Double) -> CropRect {
        var left = x
        var right = x + width
        var top = y
        var bottom = y + height

        switch handle {
        case .topLeft:
            left = min(max(0, x + dx), right - Self.minimumSpan)
            top = min(max(0, y + dy), bottom - Self.minimumSpan)
        case .topRight:
            right = max(min(1, x + width + dx), left + Self.minimumSpan)
            top = min(max(0, y + dy), bottom - Self.minimumSpan)
        case .bottomLeft:
            left = min(max(0, x + dx), right - Self.minimumSpan)
            bottom = max(min(1, y + height + dy), top + Self.minimumSpan)
        case .bottomRight:
            right = max(min(1, x + width + dx), left + Self.minimumSpan)
            bottom = max(min(1, y + height + dy), top + Self.minimumSpan)
        case .top:
            top = min(max(0, y + dy), bottom - Self.minimumSpan)
        case .bottom:
            bottom = max(min(1, y + height + dy), top + Self.minimumSpan)
        case .left:
            left = min(max(0, x + dx), right - Self.minimumSpan)
        case .right:
            right = max(min(1, x + width + dx), left + Self.minimumSpan)
        }

        return CropRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private func resizedLocked(handle: CropHandle, dx: Double, dy: Double, normRatio: Double) -> CropRect {
        let minHBase = max(Self.minimumSpan, Self.minimumSpan / max(normRatio, 1e-6))
        let minWBase = max(Self.minimumSpan, Self.minimumSpan * normRatio)

        switch handle {
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let sx: Double = (handle == .topLeft || handle == .bottomLeft) ? -1 : 1
            let sy: Double = (handle == .topLeft || handle == .topRight) ? -1 : 1
            let ax = (sx < 0) ? (x + width) : x
            let ay = (sy < 0) ? (y + height) : y
            let maxW = (sx < 0) ? ax : (1 - ax)
            let maxH = (sy < 0) ? ay : (1 - ay)

            let rawW = width + sx * dx
            let rawH = height + sy * dy
            let targetH = abs(dx) >= abs(dy) * normRatio ? (rawW / normRatio) : rawH

            let maxPossibleH = min(maxH, maxW / normRatio)
            let minPossibleH = min(maxPossibleH, minHBase)
            let h = min(maxPossibleH, max(minPossibleH, targetH))
            let w = h * normRatio
            let nx = (sx < 0) ? (ax - w) : ax
            let ny = (sy < 0) ? (ay - h) : ay
            return CropRect(x: max(0, nx), y: max(0, ny), width: w, height: h)

        case .left, .right:
            let isLeft = (handle == .left)
            let ax = isLeft ? (x + width) : x
            let cy = y + height / 2
            let maxW = isLeft ? ax : (1 - ax)
            let maxPossibleW = min(maxW, normRatio)
            let minPossibleW = min(maxPossibleW, minWBase)
            let rawW = isLeft ? (width - dx) : (width + dx)
            let w = min(maxPossibleW, max(minPossibleW, rawW))
            let h = w / normRatio
            let nx = isLeft ? (ax - w) : ax
            let ny = min(max(0, cy - h / 2), max(0, 1 - h))
            return CropRect(x: max(0, nx), y: ny, width: w, height: h)

        case .top, .bottom:
            let isTop = (handle == .top)
            let ay = isTop ? (y + height) : y
            let cx = x + width / 2
            let maxH = isTop ? ay : (1 - ay)
            let maxPossibleH = min(maxH, 1.0 / normRatio)
            let minPossibleH = min(maxPossibleH, minHBase)
            let rawH = isTop ? (height - dy) : (height + dy)
            let h = min(maxPossibleH, max(minPossibleH, rawH))
            let w = h * normRatio
            let nx = min(max(0, cx - w / 2), max(0, 1 - w))
            let ny = isTop ? (ay - h) : ay
            return CropRect(x: nx, y: max(0, ny), width: w, height: h)
        }
    }

    /// Computes true display dimensions after applying a track's `preferredTransform`,
    /// falling back to `(fallbackWidth, fallbackHeight)` when invalid.
    static func resolveDisplaySize(naturalSize: CGSize, preferredTransform: CGAffineTransform,
                                   fallbackWidth: Int, fallbackHeight: Int) -> (width: Int, height: Int) {
        let transformed = naturalSize.applying(preferredTransform)
        let w = Int(abs(transformed.width).rounded())
        let h = Int(abs(transformed.height).rounded())
        if w >= 2 && h >= 2 {
            return (w, h)
        }
        return (fallbackWidth, fallbackHeight)
    }

    /// Aspect-fit video frame inside `container`, matching `AVPlayerView.videoGravity = .resizeAspect`.
    static func videoDisplayRect(in container: CGSize, videoWidth: Int, videoHeight: Int) -> CGRect {
        guard container.width > 0, container.height > 0, videoWidth > 0, videoHeight > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let videoAR = CGFloat(videoWidth) / CGFloat(videoHeight)
        let boxAR = container.width / container.height
        if videoAR > boxAR {
            let h = container.width / videoAR
            return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
        } else {
            let w = container.height * videoAR
            return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
        }
    }
}
