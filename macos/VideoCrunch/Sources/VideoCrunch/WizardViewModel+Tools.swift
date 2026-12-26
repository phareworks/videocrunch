import Foundation

extension WizardViewModel {
    // MARK: - Scanning

    /// Runs scan.py over `urls`. `adding` keeps the current selection and
    /// appends what is new instead of replacing the list.
    func runScan(_ urls: [URL], adding: Bool) {
        scanGeneration += 1
        let generation = scanGeneration
        if !adding {
            ProcessRunner.terminate(&scanProcess)
        }
        self.isScanning = true
        if let scanner {
            scanner(urls, adding)
            return
        }
        let python = self.resolvePythonPath()
        let scanScript = self.scriptDir.appendingPathComponent("scan.py").path
        let codec = self.targetCodec
        if !adding {
            self.scannedCodec = codec
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = [scanScript] + urls.map(\.path) + ["--json", "--codec", codec]
        proc.environment = WizardViewModel.toolEnvironment()
        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe
        if !adding {
            scanProcess = proc
        }

        ProcessRunner.runCaptured(proc, stdoutPipe: pipe, stderrPipe: errPipe) { [weak self] status, data, errData, launchError in
            let response = (launchError == nil && status == 0)
                ? (try? JSONDecoder().decode(ScanResponse.self, from: data))
                : nil
            let errMessage: String? = {
                if let launchError {
                    return L("vm.scan_start_error_fmt", launchError.localizedDescription)
                }
                if status != 0 {
                    return ProcessRunner.lastMessage(errData) ?? L("vm.scan_failed")
                }
                if response == nil {
                    return L("vm.scan_unreadable")
                }
                return nil
            }()

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.scanProcess === proc { self.scanProcess = nil }
                guard generation == self.scanGeneration else { return }
                if let response {
                    self.scanFinished(response, adding: adding)
                } else {
                    self.scanFailed(errMessage ?? L("vm.scan_failed"), adding: adding)
                }
            }
        }
    }

    func scanFinished(_ response: ScanResponse, adding: Bool) {
        isScanning = false
        if adding {
            let known = Set(candidates.map(\.id))
            let added = response.results.filter { !known.contains($0.id) }
            candidates += added
            selectedIds.formUnion(added.filter(\.isRecommended).map(\.id))
            notice = added.isEmpty ? L("vm.nothing_new") : nil
        } else {
            candidates = response.results
            scanSummary = response.summary
            focusedCandidateId = nil
            // A single video opened on its own is meant to be worked on, even
            // where the recommendation would leave it unticked.
            selectedIds = response.results.count == 1
                ? Set(response.results.map(\.id))
                : Set(response.results.filter(\.isRecommended).map(\.id))
            currentStep = .candidateSelection
        }
        let backlog = scanBacklog
        scanBacklog = []
        if !backlog.isEmpty {
            open(backlog)
        }
    }

    func scanFailed(_ message: String, adding: Bool) {
        isScanning = false
        if adding {
            notice = message
        } else {
            errorMessage = message
        }
        scanBacklog = []
    }

    // MARK: - GIF Estimation

    /// GIF mode is on and there is one video to make it from.
    var isGif: Bool {
        outputMode == .gif && trimTarget != nil
    }

    /// The part of the video the GIF shows: the trim, set up on the options page.
    var gifRange: (start: Double, end: Double)? {
        guard let c = trimTarget, let duration = c.duration_sec else { return nil }
        return c.id == trimId ? (trimStart, trimEnd) : (0, duration)
    }

    /// Changes whenever the expected GIF size would.
    var gifEstimateKey: String {
        guard isGif, let range = gifRange else { return "" }
        return String(format: "%d-%d-%.0f-%.2f-%.2f-%.2f-%@", gifWidth, gifFPS, gifQuality, gifSpeed,
                      range.start, range.end, activeCropArgument ?? "")
    }

    func gifArguments(for c: Candidate, range: (start: Double, end: Double)) -> [String] {
        var args = [
            scriptDir.appendingPathComponent("gif.py").path, c.file_path,
            "--ss", String(format: "%.3f", range.start), "--to", String(format: "%.3f", range.end),
            "--width", String(gifWidth), "--fps", String(gifFPS), "--quality", String(Int(gifQuality)),
            "--speed", String(gifSpeed),
        ]
        if let crop = activeCropArgument {
            args.append(contentsOf: ["--crop", crop])
        }
        return args
    }

    /// Re-estimates the GIF size half a second after the last change — the
    /// trim handles fire on every pixel they move.
    func requestGifEstimate() {
        estimateWork?.cancel()
        estimateGeneration += 1
        ProcessRunner.terminate(&gifEstimateProcess)
        guard isGif, let c = trimTarget, let range = gifRange, range.end > range.start else {
            gifEstimate = nil
            isEstimatingGif = false
            return
        }
        let generation = estimateGeneration
        let args = gifArguments(for: c, range: range) + ["--estimate"]
        let python = resolvePythonPath()
        isEstimatingGif = true
        let work = DispatchWorkItem { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: python)
            proc.arguments = args
            proc.environment = WizardViewModel.toolEnvironment()
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice

            DispatchQueue.main.async {
                guard let self, generation == self.estimateGeneration else { return }
                self.gifEstimateProcess = proc
            }

            var estimate: GifEstimate?
            if (try? proc.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                estimate = try? JSONDecoder().decode(GifEstimate.self, from: data)
            }
            let finalEstimate = estimate
            DispatchQueue.main.async {
                guard let self else { return }
                if self.gifEstimateProcess === proc { self.gifEstimateProcess = nil }
                guard generation == self.estimateGeneration else { return }
                self.gifEstimate = finalEstimate
                self.isEstimatingGif = false
            }
        }
        estimateWork = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: - Preview

    /// Encodes the hardest few seconds of `candidate` with the current
    /// settings (videocrunch.py --preview) and hands back what to compare.
    func makePreview(for candidate: Candidate, completion: @escaping @Sendable @MainActor (Comparison) -> Void) {
        guard previewingId == nil else { return }
        ProcessRunner.terminate(&previewProcess)
        previewingId = candidate.id
        previewError = nil
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("videocrunch-preview-\(UUID().uuidString)")
        previewTempDirs.insert(dir)
        var args = [scriptDir.appendingPathComponent("videocrunch.py").path, candidate.file_path,
                    "--preview", dir.path, "--codec", targetCodec] + editArguments
        let effectiveShortSide: Int = {
            if candidate.id == trimTarget?.id, let pc = activePixelCrop {
                return min(pc.width, pc.height)
            }
            return candidate.shortSide
        }()
        if scaleHeight > 0 && effectiveShortSide > scaleHeight {
            args += ["--scale-height", String(scaleHeight)]
        }
        if isTrimmed, candidate.id == trimTarget?.id {
            args += ["--ss", String(format: "%.3f", trimStart), "--to", String(format: "%.3f", trimEnd)]
        }
        if let floor = effectiveMinSSIM {
            args += ["--min-ssim", String(floor)]
        }
        let python = resolvePythonPath()
        let name = candidate.filename
        let previewCrop = (candidate.id == trimTarget?.id) ? activeCropArgument : nil

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = args
        proc.environment = WizardViewModel.toolEnvironment()
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        previewProcess = proc

        ProcessRunner.runCaptured(proc, stdoutPipe: nil, stderrPipe: errPipe) { [weak self] _, _, errData, launchError in
            let result: PreviewResult? = {
                guard launchError == nil,
                      let data = try? Data(contentsOf: dir.appendingPathComponent("preview.json")) else {
                    return nil
                }
                return try? JSONDecoder().decode(PreviewResult.self, from: data)
            }()
            let errDetail = ProcessRunner.lastMessage(errData)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.previewProcess === proc { self.previewProcess = nil }
                self.previewingId = nil
                guard let result else {
                    if let errDetail, !errDetail.isEmpty {
                        self.previewError = "\(L("vm.preview.failed_fmt", name)) (\(errDetail))"
                    } else {
                        self.previewError = L("vm.preview.failed_fmt", name)
                    }
                    return
                }
                let verdict = result.meets_target ? L("vm.preview.meets_target")
                                                  : L("vm.preview.below_target")
                completion(Comparison(
                    source: URL(fileURLWithPath: result.source),
                    encoded: URL(fileURLWithPath: result.preview),
                    crop: previewCrop,
                    title: L("vm.preview.title_fmt", name),
                    note: L("vm.preview.note_fmt", result.quality, result.ssim, verdict, result.saved_pct)))
            }
        }
    }

    // MARK: - Media Inspector

    func inspect(_ url: URL) {
        inspectGeneration += 1
        let generation = inspectGeneration
        ProcessRunner.terminate(&inspectProcess)
        inspectedTarget = InspectedTarget(url: url)
        inspection = nil
        inspectionError = nil
        isInspecting = true

        let python = resolvePythonPath()
        let script = scriptDir.appendingPathComponent("inspect_media.py").path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = [script, url.path, "--json"]
        proc.environment = WizardViewModel.toolEnvironment()

        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe
        inspectProcess = proc

        ProcessRunner.runCaptured(proc, stdoutPipe: pipe, stderrPipe: errPipe) { [weak self] status, data, errData, launchError in
            let decoded: MediaInspection?
            let errText: String?
            if let launchError {
                decoded = nil
                errText = launchError.localizedDescription
            } else if status == 0 {
                decoded = try? JSONDecoder().decode(MediaInspection.self, from: data)
                errText = decoded == nil ? L("vm.inspect.decode_error") : nil
            } else {
                decoded = nil
                errText = ProcessRunner.lastMessage(errData) ?? L("vm.inspect.failed")
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.inspectProcess === proc { self.inspectProcess = nil }
                guard generation == self.inspectGeneration else { return }
                self.isInspecting = false
                self.inspection = decoded
                self.inspectionError = errText
            }
        }
    }

    func closeInspector() {
        inspectGeneration += 1
        ProcessRunner.terminate(&inspectProcess)
        isInspecting = false
        inspectedTarget = nil
    }
}
