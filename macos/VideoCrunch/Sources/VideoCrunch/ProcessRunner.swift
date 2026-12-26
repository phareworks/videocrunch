import Foundation
import os

/// Thread-safe cancellation token checked before and immediately after `Process.run()`.
final class RunCancelToken: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }
}

/// Turns a pipe's chunks into whole lines. A read can stop mid-line, and
/// batch.py ends its redraws with "\r" as often as with "\n". Splitting on
/// bytes is safe for UTF-8: 0x0A and 0x0D never occur inside a character.
/// Thread-safe via `OSAllocatedUnfairLock` so `readabilityHandler` and post-exit
/// EOF draining never race on `pending`.
final class LineBuffer: Sendable {
    private struct State: Sendable {
        var pending = Data()
        var stored = Data()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var stored: Data {
        state.withLock { $0.stored }
    }

    func store(_ data: Data) {
        state.withLock { $0.stored = data }
    }

    func lines(after data: Data) -> [String] {
        state.withLock { state in
            state.pending.append(data)
            var lines: [String] = []
            while let end = state.pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let raw = state.pending.subdata(in: state.pending.startIndex..<end)
                state.pending = state.pending.subdata(in: (end + 1)..<state.pending.endIndex)
                let line = ProcessRunner.stripANSI(String(decoding: raw, as: UTF8.self))
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.append(line)
                }
            }
            return lines
        }
    }

    /// Emits any trailing unterminated line remaining in the buffer at EOF.
    func flush() -> [String] {
        state.withLock { state in
            guard !state.pending.isEmpty else { return [] }
            let raw = state.pending
            state.pending.removeAll()
            let line = ProcessRunner.stripANSI(String(decoding: raw, as: UTF8.self))
            return line.trimmingCharacters(in: .whitespaces).isEmpty ? [] : [line]
        }
    }
}

/// Utilities for running Python helper processes safely without pipe deadlocks.
enum ProcessRunner {
    /// Last non-empty line of a script's stderr, without ANSI colours or the
    /// carriage-return progress counter.
    static func lastMessage(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return stripANSI(text)
            .components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }

    /// Colours and cursor moves (batch.py redraws its table in place).
    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }

    /// Terminates the process stored in `slot` if running and clears the slot.
    static func terminate(_ slot: inout Process?) {
        guard let proc = slot else { return }
        slot = nil
        if proc.isRunning {
            proc.terminate()
        }
    }

    /// Sends SIGTERM, waits up to `graceSeconds`, and escalates to SIGKILL if still running.
    static func terminateAndWait(_ proc: Process, graceSeconds: TimeInterval) {
        guard proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(max(0, graceSeconds))
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }
    }

    /// Runs a process capturing stdout and stderr concurrently to avoid 64 KB pipe deadlocks.
    static func runCaptured(
        _ proc: Process,
        stdoutPipe: Pipe?,
        stderrPipe: Pipe,
        completion: @escaping @Sendable (_ exitStatus: Int32, _ stdout: Data, _ stderr: Data, _ launchError: Error?) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let errBuffer = LineBuffer()
            let errReader = DispatchGroup()
            do {
                try proc.run()
                errReader.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { errReader.leave() }
                    errBuffer.store(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                }
                let stdoutData = stdoutPipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
                proc.waitUntilExit()
                errReader.wait()
                completion(proc.terminationStatus, stdoutData, errBuffer.stored, nil)
            } catch {
                completion(-1, Data(), Data(), error)
            }
        }
    }

    /// Runs a streaming event process (`batch.py` / `fit.py` / `concat.py` / `gif.py`),
    /// forwarding stdout lines via `onStdoutLines`, stderr lines via `onStderrLines`,
    /// cleaning up `resultPath` and `cleanupURLs`, and invoking `onFinish` with the
    /// result JSON payload (or `nil` if absent) or `onError` on launch failure.
    static func runEventStream(
        _ proc: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        cancelToken: RunCancelToken,
        resultPath: String,
        cleanupURLs: [URL],
        onStdoutLines: @escaping @Sendable ([String]) -> Void,
        onStderrLines: @escaping @Sendable ([String]) -> Void,
        onCancelledBeforeStart: @escaping @Sendable () -> Void,
        onFinish: @escaping @Sendable (_ trailingStdoutLines: [String], _ resultData: Data?) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        let lineBuffer = LineBuffer()
        let errBuffer = LineBuffer()
        let errGroup = DispatchGroup()

        DispatchQueue.global(qos: .userInitiated).async {
            let removeCleanup = {
                for url in cleanupURLs {
                    try? FileManager.default.removeItem(at: url)
                }
            }

            stdoutHandle.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                let lines = lineBuffer.lines(after: data)
                guard !lines.isEmpty else { return }
                onStdoutLines(lines)
            }

            errGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { errGroup.leave() }
                let errData = stderrHandle.readDataToEndOfFile()
                if !errData.isEmpty {
                    let errLines = errBuffer.lines(after: errData) + errBuffer.flush()
                    if !errLines.isEmpty {
                        onStderrLines(errLines)
                    }
                }
            }

            do {
                guard !cancelToken.isCancelled else {
                    stdoutHandle.readabilityHandler = nil
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    errGroup.wait()
                    try? FileManager.default.removeItem(atPath: resultPath)
                    removeCleanup()
                    onCancelledBeforeStart()
                    return
                }
                try proc.run()
                if cancelToken.isCancelled && proc.isRunning {
                    proc.terminate()
                }
                proc.waitUntilExit()

                // Drain trailing stdout bytes and flush any unterminated line before clearing handler.
                var tailLines: [String] = []
                let eofData = stdoutHandle.availableData
                if !eofData.isEmpty {
                    tailLines.append(contentsOf: lineBuffer.lines(after: eofData))
                }
                let remainingData = stdoutHandle.readDataToEndOfFile()
                if !remainingData.isEmpty {
                    tailLines.append(contentsOf: lineBuffer.lines(after: remainingData))
                }
                tailLines.append(contentsOf: lineBuffer.flush())
                stdoutHandle.readabilityHandler = nil

                errGroup.wait()

                let data = try? Data(contentsOf: URL(fileURLWithPath: resultPath))
                try? FileManager.default.removeItem(atPath: resultPath)
                removeCleanup()
                onFinish(tailLines, data)
            } catch {
                stdoutHandle.readabilityHandler = nil
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
                errGroup.wait()
                try? FileManager.default.removeItem(atPath: resultPath)
                removeCleanup()
                onError(error)
            }
        }
    }
}
