import Foundation

struct PassAttempt: Identifiable, Equatable {
    let pass: Int
    let q: Int?
    let savedPct: Double?
    let ssim: Double?
    let metric: String?
    var verdict: String
    var note: String?

    var id: String { "\(pass)-\(q ?? -1)" }
}

struct CompletedWorkerItem: Identifiable, Equatable {
    let id: String
    let file: String
    let path: String
    let status: String
    let quality: Int?
    let ssim: Double?
    let savedPct: Double?
    let savedBytes: Int64?
}

struct WorkerStatus: Identifiable, Equatable {
    let id: Int
    var file: String
    var status: String
    var progress: Int
    var q: Int
    var path: String = ""
    var phase: String = "prepare"
    var pass: Int = 0
    var speed: String? = nil
    var bitrate: String? = nil
    var lastPassSpeed: String? = nil
    var lastPassBitrate: String? = nil
    var detail: String? = nil
    var detailCode: String? = nil
    var expectedPasses: Int = 2
    var analysisNotes: [String] = []
    var passHistory: [PassAttempt] = []
    var maxFileFraction: Double = 0

    /// Overall progress fraction across prepare, passes, quality checks and finalization.
    var rawFileFraction: Double {
        guard status == "running" else { return 1 }
        if phase == "gif" {
            // One pass that gif.py measures in frames itself.
            return min(0.99, max(0, Double(progress) / 100.0))
        }
        if phase == "prepare" && pass == 0 {
            return 0
        }
        if detailCode == "integrity_verified" {
            return 0.99
        }
        let step = min(1.0, max(0.0, Double(progress) / 100.0))
        if phase == "finalize" {
            let floor: Double = pass >= 3
                ? (expectedPasses <= 1 ? 0.975 : 0.965)
                : 0.88
            return min(0.99, floor + (0.99 - floor) * step)
        }
        if expectedPasses <= 1 {
            switch pass {
            case ...1:
                if detailCode == "finalizing" { return 0.87 }
                if phase == "check" { return 0.80 + 0.06 * step }
                if phase == "encode" { return 0.80 * step }
                return 0
            case 2:
                if detailCode == "finalizing" { return 0.96 }
                if phase == "check" { return 0.935 + 0.02 * step }
                if phase == "encode" { return 0.88 + 0.055 * step }
                return 0.88
            default:
                if detailCode == "finalizing" { return 0.975 }
                if phase == "check" { return 0.97 + 0.005 * step }
                return min(0.97, 0.96 + 0.01 * step)
            }
        }
        switch pass {
        case ...1:
            if detailCode == "finalizing" { return 0.445 }
            if phase == "check" { return 0.40 + 0.04 * step }
            if phase == "encode" { return 0.40 * step }
            return 0
        case 2:
            if detailCode == "finalizing" { return 0.875 }
            if phase == "check" { return 0.82 + 0.05 * step }
            if phase == "encode" { return 0.45 + 0.37 * step }
            return 0.45
        default:
            if detailCode == "finalizing" { return 0.965 }
            if phase == "check" { return min(0.96, 0.94 + 0.02 * step) }
            if phase == "encode" { return min(0.94, 0.88 + 0.06 * step) }
            return 0.88
        }
    }

    var fileFraction: Double {
        guard status == "running" else { return 1 }
        return min(0.99, max(maxFileFraction, rawFileFraction))
    }
}

/// One line of `batch.py --events`.
struct BatchEvent: Decodable {
    let v: Int?
    let event: String
    let worker: Int?
    let file: String?
    let name: String?
    let status: String?
    let phase: String?
    let pass: Int?
    let q: Int?
    let quality: Int?
    let percent: Int?
    let speed: String?
    let bitrate: String?
    let detail: String?
    let detail_code: String?
    let detail_args: [String: String]?
    let expected_passes: Int?
    let saved_pct: Double?
    let saved_bytes: Int64?
    let ssim: Double?
    let metric: String?
    let verdict: String?
    let note: String?
    let succeeded: Int?
    let failed: Int?
    let output_path: String?
    let dropped: [String]?
    let dolby_vision: DolbyVision?
    let duration: Double?

    private enum CodingKeys: String, CodingKey {
        case v, event, worker, file, name, status, phase, pass, q, quality, percent
        case speed, bitrate, detail, detail_code, detail_args, expected_passes
        case saved_pct, saved_bytes, ssim, metric, verdict, note, succeeded, failed
        case output_path, dropped, dolby_vision, duration
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v)
        event = try c.decode(String.self, forKey: .event)
        worker = try c.decodeIfPresent(Int.self, forKey: .worker)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        phase = try c.decodeIfPresent(String.self, forKey: .phase)
        pass = try c.decodeIfPresent(Int.self, forKey: .pass)
        q = try c.decodeIfPresent(Int.self, forKey: .q)
        quality = try c.decodeIfPresent(Int.self, forKey: .quality)
        percent = try c.decodeIfPresent(Int.self, forKey: .percent)
        speed = try c.decodeIfPresent(String.self, forKey: .speed)
        bitrate = try c.decodeIfPresent(String.self, forKey: .bitrate)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        detail_code = try c.decodeIfPresent(String.self, forKey: .detail_code)
        expected_passes = try c.decodeIfPresent(Int.self, forKey: .expected_passes)
        saved_pct = try c.decodeIfPresent(Double.self, forKey: .saved_pct)
        saved_bytes = try c.decodeIfPresent(Int64.self, forKey: .saved_bytes)
        ssim = try c.decodeIfPresent(Double.self, forKey: .ssim)
        metric = try c.decodeIfPresent(String.self, forKey: .metric)
        verdict = try c.decodeIfPresent(String.self, forKey: .verdict)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        succeeded = try c.decodeIfPresent(Int.self, forKey: .succeeded)
        failed = try c.decodeIfPresent(Int.self, forKey: .failed)
        output_path = try c.decodeIfPresent(String.self, forKey: .output_path)
        dropped = try c.decodeIfPresent([String].self, forKey: .dropped)
        dolby_vision = try c.decodeIfPresent(DolbyVision.self, forKey: .dolby_vision)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)

        if c.contains(.detail_args),
           let argsContainer = try? c.nestedContainer(keyedBy: DynamicKey.self, forKey: .detail_args) {
            var map: [String: String] = [:]
            for key in argsContainer.allKeys {
                if let str = try? argsContainer.decode(String.self, forKey: key) {
                    map[key.stringValue] = str
                } else if let intVal = try? argsContainer.decode(Int.self, forKey: key) {
                    map[key.stringValue] = String(intVal)
                } else if let dblVal = try? argsContainer.decode(Double.self, forKey: key) {
                    map[key.stringValue] = String(dblVal)
                } else if let boolVal = try? argsContainer.decode(Bool.self, forKey: key) {
                    map[key.stringValue] = boolVal ? "1" : "0"
                }
            }
            detail_args = map
        } else {
            detail_args = nil
        }
    }

    static func decode(_ line: String) -> BatchEvent? {
        guard line.hasPrefix("{"), let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BatchEvent.self, from: data)
    }
}

/// The live state of a batch, built from its events.
struct BatchProgress: Equatable {
    static let maxCompletedFiles = 100

    var workers: [Int: WorkerStatus] = [:]
    var completed = 0
    var failed = 0
    var completedFiles: [CompletedWorkerItem] = []
    var liveSavedBytes: Int64 = 0
    private var completedSeq = 0
    private var lastProbeNoteByWorker: [Int: String] = [:]

    static func localizedDetail(code: String?, args: [String: String]?, fallback: String?) -> String? {
        guard let code else { return fallback }
        switch code {
        case "bitrate_analysis":
            guard let avg = args?["avg"], !avg.isEmpty else { return fallback }
            return args?["vbr"] == "1"
                ? L("encoding.detail.bitrate_vbr_fmt", avg)
                : L("encoding.detail.bitrate_fmt", avg)
        case "audio_loudness":
            guard let lufs = args?["lufs"], !lufs.isEmpty else { return fallback }
            return L("encoding.detail.audio_loudness_fmt", lufs)
        case "hotspots":
            guard let raw = args?["count"], let count = Int(raw) else { return fallback }
            return L("encoding.detail.hotspots_fmt", count)
        case "bitrate_ladder":
            return L("encoding.detail.bitrate_ladder")
        case "presearch_start":
            guard let sec = args?["sec"], !sec.isEmpty else { return fallback }
            return L("encoding.detail.presearch_start_fmt", sec)
        case "presearch_probe":
            guard let q = args?["q"], !q.isEmpty,
                  let ssim = args?["ssim"], !ssim.isEmpty else { return fallback }
            return L("encoding.detail.presearch_probe_fmt", q, ssim)
        case "fit_attempt":
            guard let rawAttempt = args?["attempt"], let attempt = Int(rawAttempt),
                  let rawMax = args?["max_tries"], let maxTries = Int(rawMax),
                  let rawKbps = args?["kbps"], let kbps = Int(rawKbps),
                  let rawHeight = args?["height"], let height = Int(rawHeight) else { return fallback }
            return L("encoding.detail.fit_attempt_fmt", attempt, maxTries, kbps, height)
        case "concat_copy":
            guard let raw = args?["count"], let count = Int(raw) else { return fallback }
            return L("encoding.detail.concat_copy_fmt", count)
        case "concat_reencode":
            guard let raw = args?["count"], let count = Int(raw) else { return fallback }
            return L("encoding.detail.concat_reencode_fmt", count)
        case "copy_mode":
            return L("encoding.detail.copy_mode")
        case "finalizing":
            return L("encoding.detail.finalizing")
        case "verifying_integrity":
            return L("encoding.detail.verifying_integrity")
        case "integrity_verified":
            return L("encoding.detail.integrity_verified")
        default:
            return fallback
        }
    }

    private func fallbackWorker(id: Int, event e: BatchEvent) -> WorkerStatus {
        let inferredName = e.file.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
        return WorkerStatus(
            id: id,
            file: e.name ?? inferredName ?? "",
            status: "running",
            progress: 0,
            q: 0,
            path: e.file ?? ""
        )
    }

    mutating func apply(_ e: BatchEvent) {
        switch e.event {
        case "file_start":
            guard let wid = e.worker else { return }
            lastProbeNoteByWorker[wid] = nil
            workers[wid] = WorkerStatus(id: wid, file: e.name ?? "", status: "running",
                                        progress: 0, q: 0, path: e.file ?? "")
        case "progress":
            guard let wid = e.worker else { return }
            var w = workers[wid] ?? fallbackWorker(id: wid, event: e)
            let nextPass = e.pass ?? w.pass
            if nextPass != w.pass {
                w.lastPassSpeed = nil
                w.lastPassBitrate = nil
            }
            w.phase = e.phase ?? w.phase
            w.pass = nextPass
            w.progress = e.percent ?? w.progress
            if let expected = e.expected_passes {
                w.expectedPasses = max(1, expected)
            } else if e.detail_code == "copy_mode" {
                w.expectedPasses = 1
            }
            if let q = e.q { w.q = q }
            let isFinalizingPhase = w.phase == "finalize"
                || e.detail_code == "finalizing"
                || e.detail_code == "verifying_integrity"
                || e.detail_code == "integrity_verified"
            if w.phase == "encode" && !isFinalizingPhase {
                w.speed = e.speed
                w.bitrate = e.bitrate
                if let speed = e.speed { w.lastPassSpeed = speed }
                if let bitrate = e.bitrate { w.lastPassBitrate = bitrate }
            } else {
                w.speed = nil
                w.bitrate = nil
            }
            let renderedDetail = Self.localizedDetail(code: e.detail_code, args: e.detail_args, fallback: e.detail)
            w.detail = renderedDetail
            w.detailCode = e.detail_code
            if w.phase == "prepare", let detail = renderedDetail, !detail.isEmpty {
                if e.detail_code == "presearch_probe" {
                    if let prevProbe = lastProbeNoteByWorker[wid],
                       let idx = w.analysisNotes.firstIndex(of: prevProbe) {
                        w.analysisNotes[idx] = detail
                    } else if !w.analysisNotes.contains(detail) {
                        w.analysisNotes.append(detail)
                    }
                    lastProbeNoteByWorker[wid] = detail
                } else if !w.analysisNotes.contains(detail) {
                    w.analysisNotes.append(detail)
                }
                if w.analysisNotes.count > 6 { w.analysisNotes.removeFirst() }
            }
            w.maxFileFraction = max(w.maxFileFraction, w.rawFileFraction)
            workers[wid] = w
        case "pass_result":
            guard let wid = e.worker else { return }
            var w = workers[wid] ?? fallbackWorker(id: wid, event: e)
            let passNumber = e.pass ?? max(w.pass, 1)
            let attempt = PassAttempt(
                pass: passNumber,
                q: e.q,
                savedPct: e.saved_pct,
                ssim: e.ssim,
                metric: e.metric,
                verdict: e.verdict ?? "evaluated",
                note: e.note
            )
            if let idx = w.passHistory.firstIndex(where: { $0.id == attempt.id }) {
                w.passHistory[idx] = attempt
            } else if let idx = w.passHistory.firstIndex(where: {
                $0.pass == passNumber && ($0.q == nil || attempt.q == nil)
            }) {
                let existing = w.passHistory[idx]
                w.passHistory[idx] = PassAttempt(
                    pass: passNumber,
                    q: attempt.q ?? existing.q,
                    savedPct: attempt.savedPct ?? existing.savedPct,
                    ssim: attempt.ssim ?? existing.ssim,
                    metric: attempt.metric ?? existing.metric,
                    verdict: attempt.verdict,
                    note: attempt.note ?? existing.note
                )
            } else {
                w.passHistory.append(attempt)
            }
            workers[wid] = w
        case "file_done":
            guard let wid = e.worker else { return }
            lastProbeNoteByWorker[wid] = nil
            // batch.py counts a skipped file as handled, not as a failure.
            let status = e.status ?? "failed"
            if status == "success" || status == "skipped" { completed += 1 } else { failed += 1 }
            if status == "success" {
                liveSavedBytes += max(0, e.saved_bytes ?? 0)
            }
            let existing = workers[wid]
            let filePath = e.file ?? existing?.path ?? ""
            completedSeq += 1
            let fileName = (existing?.file.isEmpty == false ? existing?.file : nil)
                ?? (filePath.isEmpty ? L("encoding.file_index_fmt", completedSeq) : URL(fileURLWithPath: filePath).lastPathComponent)
            let resolvedQuality = e.quality ?? e.q ?? ((existing?.q ?? 0) > 0 ? existing?.q : nil)
            completedFiles.append(CompletedWorkerItem(
                id: "\(completedSeq)-\(filePath.isEmpty ? "\(wid)" : filePath)",
                file: fileName,
                path: filePath,
                status: status,
                quality: resolvedQuality,
                ssim: e.ssim,
                savedPct: e.saved_pct,
                savedBytes: e.saved_bytes
            ))
            if completedFiles.count > Self.maxCompletedFiles {
                completedFiles.removeFirst(completedFiles.count - Self.maxCompletedFiles)
            }
            guard var w = existing else { return }
            w.status = status == "success" ? "done" : status
            w.progress = 100
            w.maxFileFraction = 1
            w.speed = nil
            w.bitrate = nil
            w.lastPassSpeed = nil
            w.lastPassBitrate = nil
            w.detail = nil
            w.detailCode = nil
            workers[wid] = w
        case "summary":
            completed = e.succeeded ?? completed
            failed = e.failed ?? failed
        default:
            break
        }
    }
}

struct BatchItemResult: Codable, Identifiable {
    let id: String
    let filename: String?
    let path: String?
    let status: String?
    let quality: Int?
    let ssim: Double?
    let saved_pct: Double?
    let saved_bytes: Int64?
    let duration: Double?
    var reason: String?
    /// Source tracks that could not come along, as videocrunch named them.
    let dropped: [String]?
    let dolby_vision: DolbyVision?
    /// Where the encode landed (for the before/after comparison).
    var output_path: String?

    private enum CodingKeys: String, CodingKey {
        case filename, path, status, quality, ssim, saved_pct, saved_bytes
        case duration, reason, dropped, dolby_vision, output_path
    }

    init(id: String? = nil, filename: String?, path: String?, status: String?,
         quality: Int?, ssim: Double?, saved_pct: Double?, saved_bytes: Int64?,
         duration: Double?, reason: String?, dropped: [String]?,
         dolby_vision: DolbyVision?, output_path: String?) {
        self.id = id ?? path ?? filename ?? UUID().uuidString
        self.filename = filename
        self.path = path
        self.status = status
        self.quality = quality
        self.ssim = ssim
        self.saved_pct = saved_pct
        self.saved_bytes = saved_bytes
        self.duration = duration
        self.reason = reason
        self.dropped = dropped
        self.dolby_vision = dolby_vision
        self.output_path = output_path
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filename = try c.decodeIfPresent(String.self, forKey: .filename)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        quality = try c.decodeIfPresent(Int.self, forKey: .quality)
        ssim = try c.decodeIfPresent(Double.self, forKey: .ssim)
        saved_pct = try c.decodeIfPresent(Double.self, forKey: .saved_pct)
        saved_bytes = try c.decodeIfPresent(Int64.self, forKey: .saved_bytes)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        dropped = try c.decodeIfPresent([String].self, forKey: .dropped)
        dolby_vision = try c.decodeIfPresent(DolbyVision.self, forKey: .dolby_vision)
        output_path = try c.decodeIfPresent(String.self, forKey: .output_path)
        id = path ?? filename ?? UUID().uuidString
    }
}

/// A Dolby Vision source and the HDR format its re-encode keeps.
struct DolbyVision: Codable, Equatable {
    let profile: String
    let kept_as: String?
}

struct BatchReport: Codable {
    let videocrunch: Int?
    let results: [BatchItemResult]?
}
