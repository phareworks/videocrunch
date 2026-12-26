import Foundation
import SwiftUI

// MARK: - Core Models

struct Candidate: Identifiable, Codable, Hashable {
    var id: String { file_path }
    let file_path: String
    let size_mb: Double
    let codec: String
    let width: Int
    let height: Int
    let bitrate_mbps: Double
    let duration_sec: Double?
    let estimated_saved_mb: Double
    let estimated_saved_pct: Double
    /// Same file with the 1080p downscale on; nil when it is already 1080p.
    let estimated_saved_mb_1080: Double?
    let estimated_saved_pct_1080: Double?
    /// 48–60 fps: the result's size with the frame rate halved, as a factor; nil otherwise.
    var half_fps_size_factor: Double? = nil
    /// Encode time from past runs of this resolution class; nil without history.
    let estimated_runtime_sec: Double?
    /// Ticked before the user does anything; `advice` says why not.
    let recommended: Bool?
    /// Only worth it with the 1080p downscale.
    let recommended_1080: Bool?
    let advice: String?
    let confidence: String
    let source: String
    let reason: String

    var filename: String {
        URL(fileURLWithPath: file_path).lastPathComponent
    }

    /// scan.py's reason repeats codec, resolution and bitrate before " — ";
    /// the row already shows those as chips.
    var reasonDetail: String {
        reason.components(separatedBy: " — ").last ?? reason
    }

    /// "1080p" names the short side, so a vertical 1080x1920 video is 1080p.
    var resolutionString: String {
        let short = width > 0 && height > 0 ? min(width, height) : height
        return short > 0 ? "\(short)p" : L("unit.resolution_unknown")
    }

    /// Short side in pixels (for portrait videos this is `width`, for landscape `height`).
    var shortSide: Int {
        width > 0 && height > 0 ? min(width, height) : max(width, height)
    }

    /// Exact dimensions as "<width>×<height>", or nil when unknown.
    var dimensionsString: String? {
        width > 0 && height > 0 ? "\(width)×\(height)" : nil
    }

    /// True when the video is vertical (portrait orientation).
    var isPortrait: Bool {
        width > 0 && height > 0 && height > width
    }

    var sizeFormatted: String {
        formatMB(size_mb)
    }

    var savedFormatted: String {
        formatMB(estimated_saved_mb)
    }

    /// Older scan.py output has no recommendation: then everything counts.
    var isRecommended: Bool {
        recommended ?? true
    }

    var canDownscale: Bool {
        estimated_saved_mb_1080 != nil
    }
}

struct ScanSummary: Codable {
    let total_files: Int
    let total_estimated_saved_mb: Double
    let history_based: Int
    let parallel_workers: Int?
}

struct ScanResponse: Codable {
    let summary: ScanSummary
    let results: [Candidate]
}

/// What kind of output to produce for the selection.
enum OutputMode: Hashable {
    case video, trimOnly, gif, merge
}

/// A named encoding profile (built-in or user-saved) and remembered settings snapshot.
struct EncodePreset: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var isBuiltIn: Bool
    var targetCodec: String
    var qualityBalance: String
    var sizeLimitMB: Int
    var scaleHeight: Int
    var audioMode: String
    var halveFrameRate: Bool
    var cropBars: Bool
    var moveToTrash: Bool

    static var builtIn: [EncodePreset] {
        [
            EncodePreset(
                id: "builtin.archive",
                name: L("options.preset.builtin.archive"),
                isBuiltIn: true,
                targetCodec: "hevc",
                qualityBalance: QualityBalance.balanced.rawValue,
                sizeLimitMB: 0,
                scaleHeight: 0,
                audioMode: "standard",
                halveFrameRate: false,
                cropBars: false,
                moveToTrash: false
            ),
            EncodePreset(
                id: "builtin.compact1080",
                name: L("options.preset.builtin.compact1080"),
                isBuiltIn: true,
                targetCodec: "hevc",
                qualityBalance: QualityBalance.compact.rawValue,
                sizeLimitMB: 0,
                scaleHeight: 1080,
                audioMode: "standard",
                halveFrameRate: false,
                cropBars: true,
                moveToTrash: false
            ),
            EncodePreset(
                id: "builtin.mail25",
                name: L("options.preset.builtin.mail25"),
                isBuiltIn: true,
                targetCodec: "hevc",
                qualityBalance: QualityBalance.balanced.rawValue,
                sizeLimitMB: 25,
                scaleHeight: 0,
                audioMode: "standard",
                halveFrameRate: false,
                cropBars: false,
                moveToTrash: false
            ),
            EncodePreset(
                id: "builtin.highQuality",
                name: L("options.preset.builtin.high_quality"),
                isBuiltIn: true,
                targetCodec: "hevc",
                qualityBalance: QualityBalance.high.rawValue,
                sizeLimitMB: 0,
                scaleHeight: 0,
                audioMode: "standard",
                halveFrameRate: false,
                cropBars: false,
                moveToTrash: false
            ),
        ]
    }

    func matches(codec: String, balance: QualityBalance, sizeLimitMB: Int, scaleHeight: Int,
                 audioMode: String, halveFrameRate: Bool, cropBars: Bool, moveToTrash: Bool) -> Bool {
        targetCodec == codec
            && qualityBalance == balance.rawValue
            && self.sizeLimitMB == sizeLimitMB
            && self.scaleHeight == scaleHeight
            && self.audioMode == audioMode
            && self.halveFrameRate == halveFrameRate
            && self.cropBars == cropBars
            && self.moveToTrash == moveToTrash
    }
}

/// Trade-off between visual fidelity and file size reduction in quality mode.
enum QualityBalance: String, CaseIterable, Hashable {
    case high
    case balanced
    case compact

    var label: String {
        switch self {
        case .high: return L("options.balance.high")
        case .balanced: return L("options.balance.balanced")
        case .compact: return L("options.balance.compact")
        }
    }

    /// Override passed as `--min-ssim` to batch.py / videocrunch.py (nil uses default 0.980).
    var minSSIM: Double? {
        switch self {
        case .high: return 0.988
        case .balanced: return nil
        case .compact: return 0.960
        }
    }

    /// Relative multiplier applied to the heuristic savings percentage for live UI estimation.
    var savingsFactor: Double {
        switch self {
        case .high: return 0.85
        case .balanced: return 1.0
        case .compact: return 1.15
        }
    }
}

/// Standard target resolution presets keyed by short-side pixels (`--scale-height`).
struct ResolutionPreset: Identifiable, Hashable {
    let height: Int
    let name: String
    let longSide: Int
    var id: Int { height }

    func label(portrait: Bool = false) -> String {
        let dims = portrait ? "\(height)×\(longSide)" : "\(longSide)×\(height)"
        return "\(name) (\(dims))"
    }

    var label: String { label(portrait: false) }

    static let all: [ResolutionPreset] = [
        ResolutionPreset(height: 2160, name: "4K UHD", longSide: 3840),
        ResolutionPreset(height: 1440, name: "2K QHD", longSide: 2560),
        ResolutionPreset(height: 1080, name: "Full HD", longSide: 1920),
        ResolutionPreset(height: 720, name: "HD Ready", longSide: 1280),
    ]
}

/// `gif.py --estimate`: the expected GIF, from a short sample.
struct GifEstimate: Codable, Equatable {
    let estimated_bytes: Int64
    let width: Int
    let height: Int
    let frames: Int
    let encoder: String
}

/// `gif.py --json-out`: the GIF that was made, or why not.
struct GifResult: Codable, Equatable {
    let status: String
    let output_path: String?
    let size_bytes: Int64?
    let width: Int?
    let height: Int?
    let frames: Int?
    let reason: String?
    let encoder: String?

    var isSuccess: Bool { status == "success" }
}

struct PreviewResult: Codable {
    let quality: Int
    let ssim: Double
    let meets_target: Bool
    let saved_pct: Double
    let source: String
    let preview: String
}

// MARK: - Formatting Helpers

func formatMB(_ mb: Double) -> String {
    if mb >= 1024 {
        return String(format: "%.2f GB", mb / 1024.0)
    }
    return String(format: "%.1f MB", mb)
}

func formatBytes(_ bytes: Int64) -> String {
    let mb = Double(bytes) / (1024.0 * 1024.0)
    return formatMB(mb)
}

func formatLiveSpeed(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard trimmed.hasSuffix("x"),
          let val = Double(trimmed.dropLast()),
          val > 0 else { return nil }
    return String(format: "%.1f×", val)
}

func formatLiveBitrate(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let kbps: Double?
    if let suffix = ["mbits/s", "mb/s", "m"].first(where: { trimmed.hasSuffix($0) }),
       let val = Double(trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)) {
        kbps = val * 1000.0
    } else if let suffix = ["kbits/s", "kb/s", "k"].first(where: { trimmed.hasSuffix($0) }),
              let val = Double(trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)) {
        kbps = val
    } else {
        kbps = nil
    }
    guard let kbps, kbps > 0 else { return nil }
    if kbps >= 1000 {
        return L("unit.mbps", kbps / 1000.0)
    }
    return L("unit.kbps", Int(kbps.rounded()))
}
