import Foundation

extension WizardViewModel {
    // MARK: - Run Entry Points

    func startEncoding() {
        guard !selectedIds.isEmpty else { return }
        lastRunWasMerge = false
        lastRunWasTrimOnly = false
        if isGif {
            startGif()
            return
        }
        if isMerge {
            startMerge()
            return
        }
        let targetDirs = customOutputFolder.map { [$0] }
            ?? selectedCandidates.map { URL(fileURLWithPath: $0.file_path).deletingLastPathComponent() }
        if AppRuntime.isSandboxed {
            guard sandboxAccess.ensureWriteAccess(for: targetDirs) else {
                grantedFolderCount = sandboxAccess.grantedFolderCount
                return
            }
            grantedFolderCount = sandboxAccess.grantedFolderCount
        }
        lastRunWasTrimOnly = isTrimOnly
        if !isTrimOnly {
            persistCurrentSettings()
        }
        beginRun(total: selectedIds.count)

        let toProcess = selectedCandidates.map { $0.file_path }
        let tempDir = FileManager.default.temporaryDirectory
        let resultJsonPath = tempDir.appendingPathComponent("videocrunch_batch_\(UUID().uuidString).json").path
        // One path per line: --files splits on commas, and names contain them.
        let fileListURL = tempDir.appendingPathComponent("videocrunch_files_\(UUID().uuidString).txt")
        do {
            try toProcess.map { $0 + "\n" }.joined().write(to: fileListURL, atomically: true, encoding: .utf8)
        } catch {
            isEncoding = false
            errorMessage = L("vm.run.file_list_error_fmt", error.localizedDescription)
            return
        }

        // Trimming and cropping never replace the original.
        let trim = isTrimmed ? (start: trimStart, end: trimEnd) : nil
        lastRunTrim = trim.flatMap { t in trimTarget.map { (path: $0.file_path, start: t.start) } }
        lastRunCrop = activeCropArgument.flatMap { crop in trimTarget.map { (path: $0.file_path, crop: crop) } }

        lastRunSizeLimitMB = sizeLimitMB
        if sizeLimitMB > 0 && !isTrimOnly {
            // Under a size: fit.py picks bitrate and resolution itself.
            var args = [
                scriptDir.appendingPathComponent("fit.py").path,
                "--files-from", fileListURL.path,
                "--max-mb", String(sizeLimitMB),
                "--codec", targetCodec,
                "--json-out", resultJsonPath,
                "--events"
            ] + editArguments
            if let outDir = customOutputFolder {
                args.append(contentsOf: ["--output-dir", outDir.path])
            }
            if let trim {
                args.append(contentsOf: ["--ss", String(format: "%.3f", trim.start),
                                         "--to", String(format: "%.3f", trim.end)])
            }
            launchWithEvents(args, script: "fit.py", resultPath: resultJsonPath, cleanupURLs: [fileListURL]) { [weak self] data in
                self?.finishBatch(report: data.flatMap { try? JSONDecoder().decode(BatchReport.self, from: $0) })
            }
            return
        }

        var args = [
            scriptDir.appendingPathComponent("batch.py").path,
            "--files-from", fileListURL.path,
            "--codec", targetCodec,
            "--json-out", resultJsonPath,
            "--events"
        ] + editArguments
        if let outDir = customOutputFolder {
            args.append(contentsOf: ["--output-dir", outDir.path])
        }
        if isTrimOnly {
            args.append(contentsOf: ["--video-mode", "copy"])
        } else {
            if scaleHeight > 0 && maxSelectedShortSide > scaleHeight {
                args.append(contentsOf: ["--scale-height", String(scaleHeight)])
            }
            if let floor = effectiveMinSSIM {
                args.append(contentsOf: ["--min-ssim", String(floor)])
            }
        }
        if moveToTrash && !isTrimmed && !isCropped && !isTrimOnly && customOutputFolder == nil {
            if AppRuntime.isSandboxed {
                pendingSandboxedReplace = true
            } else {
                args.append("--replace")
            }
        }
        if let trim {
            args.append(contentsOf: ["--ss", String(format: "%.3f", trim.start),
                                     "--to", String(format: "%.3f", trim.end)])
        }

        launchWithEvents(args, script: "batch.py", resultPath: resultJsonPath, cleanupURLs: [fileListURL]) { [weak self] data in
            self?.finishBatch(report: data.flatMap { try? JSONDecoder().decode(BatchReport.self, from: $0) })
        }
    }

    func startMerge() {
        let clips = orderedMergeCandidates
        guard clips.count >= 2 else { return }
        let targetDirs = customOutputFolder.map { [$0] }
            ?? clips.prefix(1).map { URL(fileURLWithPath: $0.file_path).deletingLastPathComponent() }
        if AppRuntime.isSandboxed {
            guard sandboxAccess.ensureWriteAccess(for: targetDirs) else {
                grantedFolderCount = sandboxAccess.grantedFolderCount
                return
            }
            grantedFolderCount = sandboxAccess.grantedFolderCount
        }
        lastRunWasMerge = true
        lastRunWasTrimOnly = false
        lastRunMergeClipCount = clips.count
        lastRunSizeLimitMB = 0
        lastRunTrim = nil
        lastRunCrop = nil
        beginRun(total: 1)

        let tempDir = FileManager.default.temporaryDirectory
        let resultJsonPath = tempDir.appendingPathComponent("videocrunch_merge_\(UUID().uuidString).json").path
        let fileListURL = tempDir.appendingPathComponent("videocrunch_merge_files_\(UUID().uuidString).txt")
        do {
            try clips.map { $0.file_path + "\n" }.joined().write(to: fileListURL, atomically: true, encoding: .utf8)
        } catch {
            isEncoding = false
            errorMessage = L("vm.run.file_list_error_fmt", error.localizedDescription)
            return
        }

        var args = [
            scriptDir.appendingPathComponent("concat.py").path,
            "--files-from", fileListURL.path,
            "--json-out", resultJsonPath,
            "--events",
        ]
        if let outDir = customOutputFolder {
            args.append(contentsOf: ["--output-dir", outDir.path])
        }
        launchWithEvents(args, script: "concat.py", resultPath: resultJsonPath, cleanupURLs: [fileListURL]) { [weak self] data in
            self?.finishBatch(report: data.flatMap { try? JSONDecoder().decode(BatchReport.self, from: $0) })
        }
    }

    func startGif() {
        guard let c = trimTarget, let range = gifRange else { return }
        let targetDirs = customOutputFolder.map { [$0] }
            ?? [URL(fileURLWithPath: c.file_path).deletingLastPathComponent()]
        if AppRuntime.isSandboxed {
            guard sandboxAccess.ensureWriteAccess(for: targetDirs) else {
                grantedFolderCount = sandboxAccess.grantedFolderCount
                return
            }
            grantedFolderCount = sandboxAccess.grantedFolderCount
        }
        lastRunSizeLimitMB = 0
        beginRun(total: 1)
        lastRunTrim = nil
        lastRunCrop = nil
        let resultPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("videocrunch_gif_\(UUID().uuidString).json").path
        var args = gifArguments(for: c, range: range) + ["--json-out", resultPath, "--events"]
        if let outDir = customOutputFolder {
            args.append(contentsOf: ["--output-dir", outDir.path])
        }
        launchWithEvents(args, script: "gif.py", resultPath: resultPath) { [weak self] data in
            self?.finishGif(data.flatMap { try? JSONDecoder().decode(GifResult.self, from: $0) })
        }
    }

    /// Clears the encode page for a run of `total` files.
    func beginRun(total: Int) {
        pendingSandboxedReplace = false
        currentStep = .encoding
        isEncoding = true
        logs = []
        batchProgress = BatchProgress()
        totalToEncode = total
        wasCancelled = false
        encodeStartedAt = Date()
        activeProgressStartedAt = nil
        lastProgressSample = nil
        DockProgress.show(0)
        batchResults = []
        gifResult = nil
        suggestedFloor = nil
        retryEligibleCandidates = []
    }

    /// Runs a script that speaks batch.py's --events, feeding the encode
    /// page; `finish` gets its --json-out file once it exits (nil if none).
    func launchWithEvents(
        _ args: [String],
        script: String,
        resultPath: String,
        cleanupURLs: [URL] = [],
        finish: @escaping @Sendable @MainActor (Data?) -> Void
    ) {
        activeKillWork?.cancel()
        activeKillWork = nil
        let runID = UUID()
        let cancelToken = RunCancelToken()
        activeRunID = runID
        activeRunToken = cancelToken
        for url in cleanupURLs {
            activeFileListURLs.insert(url)
        }
        let cmdSummary = "$ " + ([script] + args.dropFirst()).joined(separator: " ")
        logs.append(cmdSummary)
        let python = resolvePythonPath()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = args
        proc.environment = WizardViewModel.toolEnvironment()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        // Assign synchronously on @MainActor before dispatching so immediate cancel sees it.
        currentProcess = proc

        ProcessRunner.runEventStream(
            proc,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            cancelToken: cancelToken,
            resultPath: resultPath,
            cleanupURLs: cleanupURLs,
            onStdoutLines: { [weak self] lines in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.activeRunID == runID else { return }
                    self.parseBatchOutput(lines)
                }
            },
            onStderrLines: { [weak self] errLines in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.activeRunID == runID else { return }
                    self.appendLogs(errLines)
                }
            },
            onCancelledBeforeStart: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    for url in cleanupURLs {
                        self.activeFileListURLs.remove(url)
                    }
                    if self.activeRunID == runID {
                        self.activeRunID = nil
                        self.activeRunToken = nil
                        self.currentProcess = nil
                        self.isEncoding = false
                    }
                }
            },
            onFinish: { [weak self] tailLines, data in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    for url in cleanupURLs {
                        self.activeFileListURLs.remove(url)
                    }
                    guard self.activeRunID == runID else { return }
                    self.activeRunID = nil
                    self.activeRunToken = nil
                    self.activeKillWork?.cancel()
                    self.activeKillWork = nil
                    if !tailLines.isEmpty {
                        self.parseBatchOutput(tailLines)
                    }
                    self.isEncoding = false
                    self.currentProcess = nil
                    finish(data)
                }
            },
            onError: { [weak self] error in
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    for url in cleanupURLs {
                        self.activeFileListURLs.remove(url)
                    }
                    guard self.activeRunID == runID else { return }
                    self.activeRunID = nil
                    self.activeRunToken = nil
                    self.activeKillWork?.cancel()
                    self.activeKillWork = nil
                    self.currentProcess = nil
                    self.isEncoding = false
                    self.errorMessage = L("vm.run.exec_error_fmt", script, message)
                }
            }
        )
    }

    // MARK: - Logs, Cancellation & Cleanup

    func appendLogs(_ newLines: [String]) {
        guard !newLines.isEmpty else { return }
        logs.append(contentsOf: newLines)
        if logs.count > 500 {
            logs.removeFirst(logs.count - 500)
        }
    }

    func cancelEncoding() {
        wasCancelled = true
        activeRunToken?.cancel()
        activeRunToken = nil
        let proc = currentProcess
        if let proc, proc.isRunning {
            proc.terminate()
            let killWork = DispatchWorkItem { [weak proc] in
                guard let proc, proc.isRunning else { return }
                kill(proc.processIdentifier, SIGKILL)
            }
            activeKillWork?.cancel()
            activeKillWork = killWork
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5, execute: killWork)
        }
        currentProcess = nil
        isEncoding = false
        cleanupActiveFileLists()
        logs.append(L("vm.run.cancelled_log"))
    }

    /// Sends SIGTERM to the active encode process (if any), waits up to `graceSeconds`,
    /// then escalates to SIGKILL before tearing down helper processes and temp files.
    func terminateForQuit(graceSeconds: TimeInterval = 1.5) {
        wasCancelled = true
        activeRunToken?.cancel()
        activeRunToken = nil
        activeKillWork?.cancel()
        activeKillWork = nil
        if let proc = currentProcess {
            ProcessRunner.terminateAndWait(proc, graceSeconds: graceSeconds)
        }
        currentProcess = nil
        isEncoding = false
        cleanupForTermination()
    }

    func cleanupForTermination() {
        terminateHelperProcesses()
        cleanupPreviewTempDirs()
        cleanupActiveFileLists()
    }

    func terminateHelperProcesses() {
        estimateWork?.cancel()
        estimateWork = nil
        estimateGeneration += 1
        scanGeneration += 1
        inspectGeneration += 1
        ProcessRunner.terminate(&scanProcess)
        ProcessRunner.terminate(&gifEstimateProcess)
        ProcessRunner.terminate(&previewProcess)
        ProcessRunner.terminate(&inspectProcess)
    }

    func cleanupPreviewTempDirs() {
        let fm = FileManager.default
        for dir in previewTempDirs {
            try? fm.removeItem(at: dir)
        }
        previewTempDirs.removeAll()
    }

    func cleanupActiveFileLists() {
        let fm = FileManager.default
        for url in activeFileListURLs {
            try? fm.removeItem(at: url)
        }
        activeFileListURLs.removeAll()
    }

    // MARK: - Event Parsing & ETA

    func parseBatchOutput(_ lines: [String], at now: Date = Date()) {
        defer { DockProgress.show(isEncoding ? overallFraction : nil) }
        var next = batchProgress
        var hasEvent = false
        var newLogs: [String] = []
        for line in lines {
            guard let event = BatchEvent.decode(line) else {
                // Anything else is a message (a traceback, a warning): keep it.
                newLogs.append(line)
                continue
            }
            next.apply(event)
            hasEvent = true
        }
        if !newLogs.isEmpty {
            appendLogs(newLogs)
        }
        // Single published snapshot update per batch instead of 5 separate bursts.
        if hasEvent && next != batchProgress {
            batchProgress = next
        }
        recordProgressSample(at: now)
    }

    /// Whole-batch progress: finished files plus the running files' share.
    var overallFraction: Double {
        let total = max(totalToEncode, 1)
        let finished = completedCount + failedCount
        let running = workers.values
            .filter { $0.status == "running" }
            .reduce(0.0) { $0 + $1.fileFraction }
        return min(1, (Double(finished) + running) / Double(total))
    }

    /// Time left, counting down cleanly from smoothed progress updates so a
    /// brief pause between phases never inflates the remaining estimate upward.
    func remainingSeconds(at now: Date) -> Double? {
        guard isEncoding else { return nil }
        if let sample = lastProgressSample {
            let staleness = max(0, now.timeIntervalSince(sample.date))
            let remaining = sample.remaining - staleness
            return remaining >= 1 ? remaining : nil
        }
        guard let start = encodeStartedAt else { return nil }
        let elapsed = now.timeIntervalSince(start)
        let fraction = overallFraction
        guard elapsed > 10, fraction > 0.05 else { return nil }
        return elapsed * (1 - fraction) / fraction
    }

    private func recordProgressSample(at now: Date) {
        let fraction = overallFraction
        guard isEncoding, fraction > 0.01, fraction < 1.0 else { return }
        if activeProgressStartedAt == nil {
            // If progress jumps significantly on the very first sample, anchor to
            // encodeStartedAt so we don't divide a large fraction by a few seconds.
            activeProgressStartedAt = (fraction < 0.15) ? now : (encodeStartedAt ?? now)
        }
        guard let activeStart = activeProgressStartedAt else { return }
        if let prev = lastProgressSample, fraction <= prev.fraction + 0.004 {
            return
        }
        let elapsed = now.timeIntervalSince(activeStart)
        guard elapsed > 4, fraction > 0.04 else { return }
        let rawRemaining = elapsed * (1 - fraction) / fraction
        let smoothed: Double
        if let prev = lastProgressSample {
            if fraction - prev.fraction < 0.12 {
                let decayed = max(0, prev.remaining - max(0, now.timeIntervalSince(prev.date)))
                smoothed = 0.35 * rawRemaining + 0.65 * decayed
            } else {
                smoothed = rawRemaining
            }
        } else {
            smoothed = rawRemaining
        }
        lastProgressSample = (date: now, fraction: fraction, remaining: smoothed)
    }

    // MARK: - Active Job Metadata for Encode Stage

    func candidate(forPath path: String) -> Candidate? {
        if !path.isEmpty, let match = candidates.first(where: { $0.file_path == path }) {
            return match
        }
        if totalToEncode == 1 {
            return selectedCandidates.first
        }
        return nil
    }

    var activeTargetSummary: String {
        if isGif {
            return L("vm.target.gif_fmt", gifFPS, gifWidth)
        }
        if lastRunWasMerge || isMerge {
            let count = lastRunMergeClipCount > 0 ? lastRunMergeClipCount : orderedMergeCandidates.count
            return L("vm.target.merge_fmt", count)
        }
        if lastRunWasTrimOnly || isTrimOnly {
            return L("vm.target.stream_copy")
        }
        if lastRunSizeLimitMB > 0 || sizeLimitMB > 0 {
            let limit = lastRunSizeLimitMB > 0 ? lastRunSizeLimitMB : sizeLimitMB
            return L("vm.target.size_limit_fmt", limit, targetCodec.uppercased())
        }
        var parts = [targetCodec.uppercased(), qualityBalance.label]
        if scaleHeight > 0 {
            parts.append("\(scaleHeight)p")
        }
        if halveFrameRate && canHalveFrameRate {
            parts.append("30 fps")
        }
        return parts.joined(separator: " · ")
    }

    var activeAudioSummary: String? {
        if isGif || lastRunWasMerge || isMerge {
            return nil
        }
        if lastRunWasTrimOnly || isTrimOnly {
            return L("vm.audio.copy")
        }
        switch audioMode {
        case "enhanced": return L("vm.audio.enhanced")
        case "none": return L("vm.audio.none")
        default: return L("vm.audio.copy")
        }
    }

    // MARK: - Completion & Retry

    private func finishBatch(report: BatchReport?) {
        let shouldTrashOriginals = pendingSandboxedReplace
        pendingSandboxedReplace = false
        if shouldTrashOriginals && !wasCancelled {
            let initialResults = report?.results ?? []
            let hasReport = report != nil
            Task.detached(priority: .utility) {
                var updated = initialResults
                var replaceErrors: [String] = []
                for i in updated.indices {
                    guard updated[i].status == "success",
                          let srcPath = updated[i].path,
                          let outPath = updated[i].output_path else { continue }
                    let srcURL = URL(fileURLWithPath: srcPath)
                    let outURL = URL(fileURLWithPath: outPath)
                    switch SandboxAccessManager.replaceOriginalWithTrashResult(original: srcURL, encoded: outURL) {
                    case .success(let replaced):
                        updated[i].output_path = replaced.path
                    case .failure(let error):
                        let msg = error.localizedDescription
                        replaceErrors.append(msg)
                        if let existing = updated[i].reason, !existing.isEmpty {
                            updated[i].reason = "\(existing) · \(msg)"
                        } else {
                            updated[i].reason = msg
                        }
                    }
                }
                let finalResults = updated
                let finalErrors = replaceErrors
                await MainActor.run {
                    if !finalErrors.isEmpty {
                        self.notice = finalErrors.first
                        self.appendLogs(finalErrors)
                    }
                    self.finalizeCompletedBatch(results: finalResults, hasReport: hasReport)
                }
            }
            return
        }
        finalizeCompletedBatch(results: report?.results ?? [], hasReport: report != nil)
    }

    private func finalizeCompletedBatch(results: [BatchItemResult], hasReport: Bool) {
        self.batchResults = results
        self.actualSavedBytes = self.batchResults.reduce(0) { $0 + ($1.saved_bytes ?? 0) }
        // The report is final: it also knows a file the events never
        // finished (batch.py killed mid-run).
        if hasReport {
            self.completedCount = self.batchResults.filter { $0.status == "success" }.count
            self.failedCount = self.batchResults.filter { $0.status == "failed" }.count
        }

        let failedWithSSIM = self.batchResults.filter { ($0.status == "failed") && ($0.ssim != nil) }
        if !failedWithSSIM.isEmpty {
            let ssims = failedWithSSIM.compactMap { $0.ssim }
            if let lowest = ssims.min() {
                self.suggestedFloor = (lowest * 100).rounded() / 100.0 - 0.01
                let failedPaths = Set(failedWithSSIM.compactMap { $0.path })
                self.retryEligibleCandidates = candidates.filter { failedPaths.contains($0.file_path) }
            }
        }

        self.currentStep = .completed

        if defaults != nil {
            if lastRunSizeLimitMB > 0 || lastRunWasTrimOnly {
                LifetimeStats.recordExtra(savedBytes: actualSavedBytes, count: completedCount, defaults: defaults)
            }
            refreshLifetimeStats()
        }

        if completedCount > 0 && !wasCancelled {
            Haptics.tap(.levelChange)
        }

        DockProgress.show(nil)
        let title = wasCancelled ? L("vm.notify.cancelled_title") : L("vm.notify.done_title")
        let body: String
        if wasCancelled {
            body = L("vm.notify.cancelled_body_fmt", completedCount, totalToEncode)
        } else if lastRunWasTrimOnly && completedCount > 0 {
            body = L("vm.notify.trimmed_body")
        } else if lastRunWasMerge && completedCount > 0 {
            body = L("vm.notify.merged_body")
        } else {
            body = L("vm.notify.done_body_fmt", completedCount, totalToEncode, formatBytes(max(0, actualSavedBytes)))
        }
        Notifier.notify(title: title, body: body)
    }

    private func finishGif(_ result: GifResult?) {
        gifResult = result ?? GifResult(status: wasCancelled ? "cancelled" : "failed",
                                        output_path: nil, size_bytes: nil, width: nil, height: nil,
                                        frames: nil, reason: wasCancelled ? L("encoding.cancelled") : L("vm.gif.no_result"),
                                        encoder: nil)
        completedCount = gifResult?.isSuccess == true ? 1 : 0
        failedCount = 1 - completedCount
        currentStep = .completed
        if result?.isSuccess == true {
            Haptics.tap(.levelChange)
        }
        DockProgress.show(nil)
        if let result, result.isSuccess, let path = result.output_path {
            Notifier.notify(title: L("vm.gif.notify_title"),
                            body: L("vm.gif.notify_body_fmt", URL(fileURLWithPath: path).lastPathComponent, formatBytes(result.size_bytes ?? 0)))
        }
    }

    func retryFailedWithNewFloor() {
        guard let floor = suggestedFloor else { return }
        self.minSSIMOverride = floor
        self.selectedIds = Set(retryEligibleCandidates.map { $0.id })
        self.startEncoding()
    }
}
