import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

enum WizardStep {
    case scanning
    case candidateSelection
    case options
    case encoding
    case completed
}

@MainActor
class WizardViewModel: ObservableObject {
    /// What was opened — files and folders, scanned together.
    @Published var targetURLs: [URL] = []
    /// Opened while an encode runs; offered once it is done.
    @Published var queuedURLs: [URL] = []
    /// Shown in the selection list, e.g. when adding files failed.
    @Published var notice: String?
    /// Opened while a scan runs; added when it is done.
    var scanBacklog: [URL] = []
    @Published var currentStep: WizardStep = .scanning
    @Published var errorMessage: String?

    // Step 1: Scan Results
    @Published var candidates: [Candidate] = []
    @Published var selectedIds: Set<String> = []
    @Published var scanSummary: ScanSummary?
    @Published var isScanning: Bool = false
    @Published var scanProgressText: String = L("scan.progress.reading")

    // Step 2 & 3: Options
    @Published var targetCodec: String = "hevc"
    /// The codec the savings estimate was computed for.
    @Published var scannedCodec: String = "hevc"
    /// The sound as recorded unless the user asks for loudness levelling.
    @Published var audioMode: String = "standard"
    /// Target short-side pixels (`0` keeps the original resolution).
    @Published var scaleHeight: Int = 0
    /// Compatibility wrapper for the legacy 1080p toggle and quick-action helpers.
    var scaleTo1080p: Bool {
        get { scaleHeight == 1080 }
        set { scaleHeight = newValue ? 1080 : 0 }
    }
    /// 48–60 fps footage at half the rate (slow motion is never touched).
    @Published var halveFrameRate: Bool = false
    /// Letterbox/pillarbox bars cut away, where the encode finds any.
    @Published var cropBars: Bool = false
    /// 0: the quality search decides the size. Otherwise every video comes
    /// in under this many MB (fit.py), for a mail or a chat.
    @Published var sizeLimitMB: Int = 0
    /// Quality vs. compression balance when encoding in quality mode (`sizeLimitMB == 0`).
    @Published var qualityBalance: QualityBalance = .balanced
    /// Fixed MB presets offered in size-limit mode.
    static let sizePresets = [10, 25, 50, 100]
    /// The limit the last run had, for the last page's wording.
    @Published var lastRunSizeLimitMB: Int = 0
    @Published var moveToTrash: Bool = false
    @Published var minSSIMOverride: Double? = nil

    /// Explicit retry floor overrides the balance preset's SSIM target.
    var effectiveMinSSIM: Double? {
        minSSIMOverride ?? qualityBalance.minSSIM
    }
    /// Trim and visual crop for a single selected video.
    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 0
    @Published var cropRect: CropRect = .full
    @Published var cropAspect: CropAspect = .free
    @Published var isCropping: Bool = false
    var trimId: String?
    /// Video re-encode or GIF; the GIF needs the single video the trim is for.
    @Published var outputMode: OutputMode = .video {
        didSet {
            if outputMode == .trimOnly {
                isCropping = false
            }
        }
    }
    @Published var customPresets: [EncodePreset] = []
    @Published var mergeOrder: [String] = []
    @Published var lastRunWasMerge: Bool = false
    @Published var lastRunWasTrimOnly: Bool = false
    @Published var lastRunMergeClipCount: Int = 0
    @Published var lifetimeStats = LifetimeStats(totalSavedBytes: 0, encodedCount: 0)
    @Published var recentEncodes: [RecentEncodeEntry] = []
    @Published var gifWidth: Int = 480
    @Published var gifFPS: Int = 15
    @Published var gifQuality: Double = 90
    /// Playback speed: 0.5 slow motion, 2 twice as fast.
    @Published var gifSpeed: Double = 1
    @Published var gifEstimate: GifEstimate?
    @Published var isEstimatingGif = false
    /// The finished GIF (or why there is none), for the last step.
    @Published var gifResult: GifResult?
    var estimateWork: DispatchWorkItem?
    var estimateGeneration = 0
    /// Where the last run's output starts in its source (and optional crop), for the comparison.
    var lastRunTrim: (path: String, start: Double)?
    var lastRunCrop: (path: String, crop: String)?

    // Step 4: Encoding — consolidated into one `@Published` snapshot so each
    // `parseBatchOutput` batch fires at most one `objectWillChange` notification.
    @Published var batchProgress = BatchProgress()

    var workers: [Int: WorkerStatus] {
        get { batchProgress.workers }
        set { batchProgress.workers = newValue }
    }
    var completedFiles: [CompletedWorkerItem] {
        get { batchProgress.completedFiles }
        set { batchProgress.completedFiles = newValue }
    }
    var liveSavedBytes: Int64 {
        get { batchProgress.liveSavedBytes }
        set { batchProgress.liveSavedBytes = newValue }
    }
    var completedCount: Int {
        get { batchProgress.completed }
        set { batchProgress.completed = newValue }
    }
    var failedCount: Int {
        get { batchProgress.failed }
        set { batchProgress.failed = newValue }
    }

    @Published var totalToEncode: Int = 0
    @Published var logs: [String] = []
    @Published var isEncoding: Bool = false
    @Published var wasCancelled: Bool = false
    @Published var encodeStartedAt: Date? = nil
    var activeProgressStartedAt: Date? = nil
    var lastProgressSample: (date: Date, fraction: Double, remaining: Double)? = nil

    // Step 2: Candidate selection focus
    @Published var focusedCandidateId: String? = nil

    // Step 5: Completed
    @Published var batchResults: [BatchItemResult] = []
    @Published var actualSavedBytes: Int64 = 0
    @Published var retryEligibleCandidates: [Candidate] = []
    @Published var suggestedFloor: Double? = nil

    // Preview
    /// The file a preview is being made for, while it runs.
    @Published var previewingId: String?
    @Published var previewError: String?

    // Preferences
    @Published var appLanguage: String = "" {
        didSet {
            guard !isApplyingPersistedPrefs else { return }
            L10n.languageOverride = appLanguage.isEmpty ? nil : appLanguage
            defaults?.set(appLanguage, forKey: Self.appLanguageKey)
        }
    }
    @Published var notificationsEnabled: Bool = true {
        didSet {
            guard !isApplyingPersistedPrefs else { return }
            Notifier.isEnabled = notificationsEnabled
            defaults?.set(notificationsEnabled, forKey: Self.notificationsEnabledKey)
        }
    }
    @Published var hapticsEnabled: Bool = true {
        didSet {
            guard !isApplyingPersistedPrefs else { return }
            Haptics.isEnabled = hapticsEnabled
            defaults?.set(hapticsEnabled, forKey: Self.hapticsEnabledKey)
        }
    }
    @Published var customOutputFolder: URL? = nil
    @Published var grantedFolderCount: Int = 0
    private var isApplyingPersistedPrefs = false
    var pendingSandboxedReplace = false

    // Media Inspector
    struct InspectedTarget: Identifiable {
        let url: URL
        var id: String { url.path }
    }
    @Published var inspectedTarget: InspectedTarget? = nil
    @Published var inspection: MediaInspection? = nil
    @Published var isInspecting: Bool = false
    @Published var inspectionError: String? = nil
    var inspectGeneration = 0
    var scanGeneration = 0

    var activeRunID: UUID?
    var activeRunToken: RunCancelToken?
    var currentProcess: Process?
    var scanProcess: Process?
    var gifEstimateProcess: Process?
    var previewProcess: Process?
    var inspectProcess: Process?
    var previewTempDirs: Set<URL> = []
    var activeFileListURLs: Set<URL> = []
    var activeKillWork: DispatchWorkItem?
    let defaults: UserDefaults?
    let sandboxAccess: SandboxAccessManager
    private static let customPresetsKey = "videocrunch.customPresets"
    private static let lastSettingsKey = "videocrunch.lastSettings"
    private static let appLanguageKey = "videocrunch.appLanguage"
    private static let notificationsEnabledKey = "videocrunch.notificationsEnabled"
    private static let hapticsEnabledKey = "videocrunch.hapticsEnabled"
    var scriptDir: URL
    /// Replaces the scan.py run when set — tests feed `scanFinished` directly.
    var scanner: ((_ urls: [URL], _ adding: Bool) -> Void)?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.sandboxAccess = SandboxAccessManager(defaults: defaults)
        self.scriptDir = AppRuntime.resolveScriptDir()
        self.customOutputFolder = sandboxAccess.customOutputFolderURL
        self.grantedFolderCount = sandboxAccess.grantedFolderCount
        loadPersistedState()
    }

    func setRepoPath(_ path: String) {
        self.scriptDir = URL(fileURLWithPath: path)
    }

    func chooseCustomOutputFolder() {
        let panel = NSOpenPanel()
        panel.title = L("settings.output.title")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let existing = customOutputFolder {
            panel.directoryURL = existing
        }
        if panel.runModal() == .OK, let url = panel.url {
            sandboxAccess.setCustomOutputFolder(url)
            customOutputFolder = sandboxAccess.customOutputFolderURL
        }
    }

    func clearCustomOutputFolder() {
        sandboxAccess.setCustomOutputFolder(nil)
        customOutputFolder = nil
    }

    func clearGrantedFolders() {
        sandboxAccess.clearGrantedFolders()
        grantedFolderCount = sandboxAccess.grantedFolderCount
    }

    /// Everything opened — Dock, Finder, Quick Action, drop, ⌘O — lands here.
    /// What happens depends on where the wizard is: before a selection it
    /// starts over, during one it adds, during an encode it waits.
    func open(_ urls: [URL]) {
        let known = Set(targetURLs + queuedURLs + scanBacklog)
        let fresh = urls.map(\.standardizedFileURL).filter { !known.contains($0) }
        guard !fresh.isEmpty else { return }
        switch currentStep {
        case .encoding:
            queuedURLs += fresh
        case .scanning where isScanning:
            scanBacklog += fresh
        case .candidateSelection, .options:
            targetURLs += fresh
            runScan(fresh, adding: true)
        default:  // empty start, failed scan, finished run
            startScan(for: fresh)
        }
    }

    func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .folder]
        if panel.runModal() == .OK {
            for url in panel.urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    sandboxAccess.registerGrantedFolder(url)
                }
            }
            grantedFolderCount = sandboxAccess.grantedFolderCount
            open(panel.urls)
        }
    }

    /// Resets all per-run, selection, edit, trim, crop, merge, GIF, and helper
    /// state before starting fresh or scanning a new target set.
    func resetRunState() {
        terminateHelperProcesses()
        cleanupPreviewTempDirs()
        cleanupActiveFileLists()
        scanBacklog = []
        scanSummary = nil
        candidates = []
        selectedIds = []
        focusedCandidateId = nil
        batchResults = []
        gifResult = nil
        errorMessage = nil
        notice = nil
        previewingId = nil
        previewError = nil

        trimId = nil
        trimStart = 0
        trimEnd = 0
        cropRect = .full
        cropAspect = .free
        isCropping = false
        lastRunTrim = nil
        lastRunCrop = nil

        outputMode = .video
        mergeOrder = []
        lastRunWasMerge = false
        lastRunWasTrimOnly = false
        lastRunMergeClipCount = 0
        lastRunSizeLimitMB = 0

        gifWidth = 480
        gifFPS = 15
        gifQuality = 90
        gifSpeed = 1
        gifEstimate = nil
        isEstimatingGif = false

        batchProgress = BatchProgress()
        totalToEncode = 0
        actualSavedBytes = 0
        retryEligibleCandidates = []
        suggestedFloor = nil
        logs = []
        wasCancelled = false
        encodeStartedAt = nil
        activeProgressStartedAt = nil
        lastProgressSample = nil
        pendingSandboxedReplace = false
        scanProgressText = L("scan.progress.reading")

        restoreDefaultOrRememberedSettings()
    }

    /// Back to the empty start screen after a finished run.
    func startOver() {
        targetURLs = []
        resetRunState()
        currentStep = .scanning
    }

    /// Scan what was queued during the encode, as a new run.
    func scanQueued() {
        let urls = queuedURLs
        queuedURLs = []
        startScan(for: urls)
    }

    func startScan(for urls: [URL]) {
        self.targetURLs = urls
        resetRunState()
        self.currentStep = .scanning
        runScan(urls, adding: false)
    }

    // MARK: - Selection & Estimates

    /// Expected wall time for the selection, from past runs; nil when any
    /// selected file's class has no history (a partial number misleads).
    var selectedRuntimeSec: Double? {
        if isTrimOnly { return nil }
        let selection = selectedCandidates
        guard !selection.isEmpty else { return nil }
        let times = selection.compactMap { c in c.estimated_runtime_sec.map { $0 * keptFraction(c) } }
        guard times.count == selection.count else { return nil }
        let parallel = Double(min(max(scanSummary?.parallel_workers ?? 1, 1), selection.count))
        return max(times.max() ?? 0, times.reduce(0, +) / parallel)
    }

    var selectedCandidates: [Candidate] {
        candidates.filter { selectedIds.contains($0.id) }
    }

    var selectedTotalMB: Double {
        selectedCandidates.reduce(0.0) { $0 + $1.size_mb }
    }

    /// The one selected video, when the selection allows trimming.
    var trimTarget: Candidate? {
        let selection = selectedCandidates
        guard selection.count == 1, let c = selection.first, (c.duration_sec ?? 0) > 1 else { return nil }
        return c
    }

    var isTrimmed: Bool {
        // Only once the options page has set the range up for this video.
        guard let c = trimTarget, c.id == trimId, let duration = c.duration_sec else { return false }
        return trimStart > 0.05 || trimEnd < duration - 0.05
    }

    /// Share of a file the encode keeps: all of it, unless trimmed.
    private func keptFraction(_ c: Candidate) -> Double {
        guard isTrimmed, c.id == trimTarget?.id, let duration = c.duration_sec, duration > 0 else { return 1 }
        return max(0, min(1, (trimEnd - trimStart) / duration))
    }

    /// Trim-only mode (stream copy passthrough without re-encoding).
    var isTrimOnly: Bool {
        outputMode == .trimOnly && trimTarget != nil
    }

    var canCropCurrentTarget: Bool {
        guard let c = trimTarget, !isTrimOnly else { return false }
        return c.width >= 2 && c.height >= 2
    }

    var activePixelCrop: CropRect.PixelCrop? {
        guard canCropCurrentTarget, let c = trimTarget, c.id == trimId else { return nil }
        return cropRect.pixelCrop(videoWidth: c.width, videoHeight: c.height)
    }

    var activeCropArgument: String? {
        activePixelCrop?.ffmpegValue
    }

    var isCropped: Bool {
        activeCropArgument != nil
    }

    private func cropAreaFraction(_ c: Candidate) -> Double {
        guard isCropped, c.id == trimTarget?.id else { return 1 }
        return cropRect.areaFraction
    }

    /// Largest short-side resolution (in pixels) among the selected videos.
    var maxSelectedShortSide: Int {
        if selectedCandidates.count == 1, let pc = activePixelCrop {
            return min(pc.width, pc.height)
        }
        return selectedCandidates.map(\.shortSide).max() ?? 0
    }

    /// Menu label for keeping the original resolution (`scaleHeight == 0`).
    var originalResolutionLabel: String {
        if selectedCandidates.count == 1 {
            if let pc = activePixelCrop {
                return L("options.resolution.original_dims_fmt", pc.dimensionsLabel)
            }
            if let dims = selectedCandidates[0].dimensionsString {
                return L("options.resolution.original_dims_fmt", dims)
            }
        }
        return L("options.resolution.keep_original")
    }

    /// True when every selected video with known dimensions is vertical (portrait).
    var isSelectionPortrait: Bool {
        let known = selectedCandidates.filter { $0.width > 0 && $0.height > 0 }
        return !known.isEmpty && known.allSatisfy(\.isPortrait)
    }

    /// Menu label for a resolution preset, flipping W×H when the selection is portrait.
    func resolutionPresetLabel(_ preset: ResolutionPreset) -> String {
        preset.label(portrait: isSelectionPortrait)
    }

    /// Downscaling to `targetHeight` only applies when at least one selected video is larger.
    func canDownscale(to targetHeight: Int) -> Bool {
        guard !selectedCandidates.isEmpty else { return true }
        return maxSelectedShortSide > targetHeight
    }

    /// Largest effective source size (in MB) among the selected videos.
    var maxSelectedVideoMB: Double {
        selectedCandidates.map { $0.size_mb * keptFraction($0) }.max() ?? 0
    }

    /// A size preset only shrinks if at least one selected video is larger than `mb`.
    func isSizeLimitUseful(_ mb: Int) -> Bool {
        guard !selectedCandidates.isEmpty else { return true }
        return maxSelectedVideoMB > Double(mb)
    }

    /// Largest preset that actually shrinks the selection (e.g. 25 MB for a 41 MB video).
    func defaultSizeLimitMB() -> Int {
        Self.sizePresets.last { isSizeLimitUseful($0) } ?? Self.sizePresets[0]
    }

    /// Two-way switch between quality mode (`0`) and a fixed MB ceiling (`> 0`).
    var isSizeLimitMode: Bool {
        get { sizeLimitMB > 0 }
        set {
            if newValue {
                if sizeLimitMB == 0 || !isSizeLimitUseful(sizeLimitMB) {
                    sizeLimitMB = defaultSizeLimitMB()
                }
            } else {
                sizeLimitMB = 0
            }
        }
    }

    /// Baseline saved percentage before applying `qualityBalance`, factoring in `scaleHeight`.
    private func baseSavedPct(_ c: Candidate) -> Double {
        let short = c.shortSide
        guard scaleHeight > 0, short > 0, scaleHeight < short else {
            return c.estimated_saved_pct
        }
        if scaleHeight == 1080 {
            return c.estimated_saved_pct_1080 ?? c.estimated_saved_pct
        }
        if let p1080 = c.estimated_saved_pct_1080, short > 1080 {
            if scaleHeight > 1080 {
                let t = Double(short - scaleHeight) / Double(short - 1080)
                return c.estimated_saved_pct + (p1080 - c.estimated_saved_pct) * t
            }
            let rem1080 = max(0, 1.0 - p1080 / 100.0)
            return (1.0 - rem1080 * (Double(scaleHeight) / 1080.0)) * 100.0
        }
        let rem = max(0, 1.0 - c.estimated_saved_pct / 100.0)
        return (1.0 - rem * (Double(scaleHeight) / Double(short))) * 100.0
    }

    /// Live projected output size (MB) of one candidate under the current options.
    func estimatedAfterMB(for c: Candidate) -> Double {
        estimatedAfterMB(c, halving: nil)
    }

    /// Expected size of one file's result, with downscale, frame rate, crop and trim.
    private func estimatedAfterMB(_ c: Candidate, halving: Bool? = nil) -> Double {
        if isTrimOnly {
            return c.size_mb * keptFraction(c)
        }
        if sizeLimitMB > 0 {
            // What fits, or the file as it is when it already does.
            return min(c.size_mb * keptFraction(c) * cropAreaFraction(c), Double(sizeLimitMB))
        }
        let pct = min(90, max(0, baseSavedPct(c) * qualityBalance.savingsFactor))
        let rate = (halving ?? halveFrameRate) ? (c.half_fps_size_factor ?? 1) : 1
        return c.size_mb * keptFraction(c) * cropAreaFraction(c) * (1 - pct / 100) * rate
    }

    /// Some of the selection is 48–60 fps.
    var canHalveFrameRate: Bool {
        selectedCandidates.contains { $0.half_fps_size_factor != nil }
    }

    /// What halving the frame rate adds to the saving, with the other settings as they are.
    var halfFrameRateExtraSavedMB: Double {
        selectedCandidates.reduce(0.0) { sum, c in
            sum + estimatedAfterMB(c, halving: false) - estimatedAfterMB(c, halving: true)
        }
    }

    /// Follows the 1080p switch and the trim.
    var selectedEstimatedSavedMB: Double {
        selectedCandidates.reduce(0.0) { sum, c in sum + (c.size_mb - estimatedAfterMB(c)) }
    }

    /// What switching the 1080p downscale on adds to the selection's saving.
    var downscaleExtraSavedMB: Double {
        selectedCandidates.reduce(0.0) { sum, c in
            sum + max(0, (c.estimated_saved_mb_1080 ?? c.estimated_saved_mb) - c.estimated_saved_mb)
        }
    }

    var selectedTotalAfterMB: Double {
        selectedCandidates.reduce(0.0) { $0 + estimatedAfterMB($1) }
    }

    var cancelledCount: Int {
        batchResults.filter { $0.status == "cancelled" }.count
    }

    var skippedCount: Int {
        batchResults.filter { $0.status == "skipped" }.count
    }

    var hasTallCandidates: Bool {
        selectedCandidates.contains { $0.canDownscale }
    }

    var tallCandidatesCount: Int {
        selectedCandidates.filter { $0.canDownscale }.count
    }

    var recommendedIds: Set<String> {
        Set(candidates.filter(\.isRecommended).map(\.id))
    }

    func selectRecommended() {
        selectedIds = recommendedIds
    }

    /// Not ticked because they only pay off downscaled to 1080p.
    var downscaleOnlyUnselected: [Candidate] {
        candidates.filter { $0.recommended_1080 == true && !selectedIds.contains($0.id) }
    }

    /// Selected files that are worth it only with the downscale on.
    var selectedNeedingDownscale: Int {
        selectedCandidates.filter { $0.recommended_1080 == true }.count
    }

    /// Takes the downscale-only files along and turns the downscale on.
    func takeDownscaleOnly() {
        selectedIds.formUnion(downscaleOnlyUnselected.map(\.id))
        scaleTo1080p = true
    }

    func selectAll() {
        selectedIds = Set(candidates.map { $0.id })
    }

    func deselectAll() {
        selectedIds.removeAll()
    }

    func toggleSelection(for id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    // MARK: - Step Navigation

    func proceedToOptions() {
        if selectedIds.isEmpty { return }
        // A different single video starts untrimmed and uncropped.
        if let c = trimTarget, c.id != trimId {
            trimId = c.id
            trimStart = 0
            trimEnd = c.duration_sec ?? 0
            cropRect = .full
            cropAspect = .free
            isCropping = false
        }
        let selectedSet = Set(selectedCandidates.map(\.id))
        mergeOrder = mergeOrder.filter { selectedSet.contains($0) }
            + selectedCandidates.map(\.id).filter { !mergeOrder.contains($0) }
        if trimTarget == nil && (outputMode == .trimOnly || outputMode == .gif) {
            outputMode = .video
        }
        if outputMode == .merge && !canMerge {
            outputMode = .video
        }
        currentStep = .options
    }

    var canGoBack: Bool {
        switch currentStep {
        case .options, .candidateSelection: return true
        case .scanning: return errorMessage != nil
        default: return false
        }
    }

    func goBack() {
        switch currentStep {
        case .options: backToCandidates()
        case .candidateSelection, .scanning: startOver()
        default: break
        }
    }

    func backToCandidates() {
        currentStep = .candidateSelection
    }

    // MARK: - Presets & Persisted Settings

    var allPresets: [EncodePreset] {
        EncodePreset.builtIn + customPresets
    }

    var matchingPreset: EncodePreset? {
        allPresets.first {
            $0.matches(codec: targetCodec, balance: qualityBalance, sizeLimitMB: sizeLimitMB,
                       scaleHeight: scaleHeight, audioMode: audioMode,
                       halveFrameRate: halveFrameRate, cropBars: cropBars, moveToTrash: moveToTrash)
        }
    }

    func applyPreset(_ preset: EncodePreset) {
        Haptics.tap(.generic)
        targetCodec = preset.targetCodec
        qualityBalance = QualityBalance(rawValue: preset.qualityBalance) ?? .balanced
        sizeLimitMB = preset.sizeLimitMB
        scaleHeight = preset.scaleHeight
        audioMode = preset.audioMode
        halveFrameRate = preset.halveFrameRate
        cropBars = preset.cropBars
        moveToTrash = preset.moveToTrash
        persistCurrentSettings()
    }

    func saveCurrentAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = currentSettingsSnapshot(id: "custom.\(UUID().uuidString)", name: trimmed, isBuiltIn: false)
        if let existing = customPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            customPresets[existing] = EncodePreset(
                id: customPresets[existing].id, name: trimmed, isBuiltIn: false,
                targetCodec: preset.targetCodec, qualityBalance: preset.qualityBalance,
                sizeLimitMB: preset.sizeLimitMB, scaleHeight: preset.scaleHeight,
                audioMode: preset.audioMode, halveFrameRate: preset.halveFrameRate,
                cropBars: preset.cropBars, moveToTrash: preset.moveToTrash
            )
        } else {
            customPresets.append(preset)
        }
        persistCustomPresets()
        persistCurrentSettings()
    }

    func deleteCustomPreset(id: String) {
        customPresets.removeAll { $0.id == id }
        persistCustomPresets()
    }

    func resetSettingsToDefaults() {
        applyPreset(EncodePreset.builtIn[0])
    }

    func persistCurrentSettings() {
        guard let defaults else { return }
        let snapshot = currentSettingsSnapshot(id: "last", name: "Zuletzt", isBuiltIn: false)
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.lastSettingsKey)
        }
    }

    private func currentSettingsSnapshot(id: String, name: String, isBuiltIn: Bool) -> EncodePreset {
        EncodePreset(
            id: id, name: name, isBuiltIn: isBuiltIn,
            targetCodec: targetCodec, qualityBalance: qualityBalance.rawValue,
            sizeLimitMB: sizeLimitMB, scaleHeight: scaleHeight,
            audioMode: audioMode, halveFrameRate: halveFrameRate,
            cropBars: cropBars, moveToTrash: moveToTrash
        )
    }

    private func persistCustomPresets() {
        guard let defaults, let data = try? JSONEncoder().encode(customPresets) else { return }
        defaults.set(data, forKey: Self.customPresetsKey)
    }

    private func loadPersistedState() {
        guard let defaults else { return }
        isApplyingPersistedPrefs = true
        let savedLang = defaults.string(forKey: Self.appLanguageKey) ?? ""
        appLanguage = savedLang
        L10n.languageOverride = savedLang.isEmpty ? nil : savedLang

        let savedNotif = defaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true
        notificationsEnabled = savedNotif
        Notifier.isEnabled = savedNotif

        let savedHaptics = defaults.object(forKey: Self.hapticsEnabledKey) as? Bool ?? true
        hapticsEnabled = savedHaptics
        Haptics.isEnabled = savedHaptics
        isApplyingPersistedPrefs = false

        if let data = defaults.data(forKey: Self.customPresetsKey),
           let saved = try? JSONDecoder().decode([EncodePreset].self, from: data) {
            customPresets = saved
        }
        if let data = defaults.data(forKey: Self.lastSettingsKey),
           let last = try? JSONDecoder().decode(EncodePreset.self, from: data) {
            applyPreset(last)
        }
        refreshLifetimeStats()
    }

    func resetLocalStats() {
        LifetimeStats.resetExtra(defaults: defaults)
        refreshLifetimeStats()
    }

    var primaryInspectableURL: URL? {
        switch currentStep {
        case .candidateSelection:
            let id = focusedCandidateId ?? selectedCandidates.first?.id ?? candidates.first?.id
            return id.map { URL(fileURLWithPath: $0) }
        case .options:
            guard let target = trimTarget ?? selectedCandidates.first else { return nil }
            return URL(fileURLWithPath: target.file_path)
        case .encoding:
            let path = workers.values.first(where: { $0.status == "running" })?.path
                ?? selectedCandidates.first?.file_path
            return path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        case .completed:
            let path = batchResults.first(where: { $0.status == "success" })?.path ?? batchResults.first?.path
            return path.map { URL(fileURLWithPath: $0) }
        case .scanning:
            return targetURLs.first
        }
    }

    func inspectPrimary() {
        guard let url = primaryInspectableURL else { return }
        inspect(url)
    }

    var revealableURLs: [URL] {
        if currentStep == .completed {
            if let gif = gifResult?.output_path, FileManager.default.fileExists(atPath: gif) {
                return [URL(fileURLWithPath: gif)]
            }
            let encoded = batchResults
                .filter { $0.status == "success" }
                .compactMap(\.output_path)
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            if !encoded.isEmpty { return encoded }
        }
        if let inspectable = primaryInspectableURL, FileManager.default.fileExists(atPath: inspectable.path) {
            return [inspectable]
        }
        return targetURLs
    }

    func revealCurrentInFinder() {
        let urls = revealableURLs
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func refreshLifetimeStats() {
        guard defaults != nil else { return }
        lifetimeStats = LifetimeStats.load(defaults: defaults)
        recentEncodes = LifetimeStats.loadRecent(limit: 3)
    }

    private func restoreDefaultOrRememberedSettings() {
        minSSIMOverride = nil
        if let defaults,
           let data = defaults.data(forKey: Self.lastSettingsKey),
           let last = try? JSONDecoder().decode(EncodePreset.self, from: data) {
            targetCodec = last.targetCodec
            qualityBalance = QualityBalance(rawValue: last.qualityBalance) ?? .balanced
            sizeLimitMB = last.sizeLimitMB
            scaleHeight = last.scaleHeight
            audioMode = last.audioMode
            halveFrameRate = last.halveFrameRate
            cropBars = last.cropBars
            moveToTrash = last.moveToTrash
        } else {
            targetCodec = "hevc"
            qualityBalance = .balanced
            sizeLimitMB = 0
            scaleHeight = 0
            audioMode = "standard"
            halveFrameRate = false
            cropBars = false
            moveToTrash = false
        }
    }

    // MARK: - Lossless Concat Merge

    var orderedMergeCandidates: [Candidate] {
        let byId = Dictionary(uniqueKeysWithValues: selectedCandidates.map { ($0.id, $0) })
        var seen = Set<String>()
        var ordered: [Candidate] = []
        for id in mergeOrder {
            if let c = byId[id], seen.insert(id).inserted {
                ordered.append(c)
            }
        }
        for c in selectedCandidates where seen.insert(c.id).inserted {
            ordered.append(c)
        }
        return ordered
    }

    var mergeIncompatibilityReason: String? {
        let items = selectedCandidates
        guard items.count >= 2 else {
            return L("vm.merge.need_two")
        }
        let codecs = Set(items.map { $0.codec.lowercased() }.filter { !$0.isEmpty })
        if codecs.count > 1 || codecs.isEmpty {
            let names = codecs.map { $0.uppercased() }.sorted().joined(separator: ", ")
            return L("vm.merge.diff_codecs_fmt", names.isEmpty ? L("vm.merge.unknown") : names)
        }
        let dims = Set(items.map { "\($0.width)×\($0.height)" })
        if dims.count > 1 || items.contains(where: { $0.width <= 0 || $0.height <= 0 }) {
            return L("vm.merge.diff_resolutions_fmt", dims.sorted().joined(separator: ", "))
        }
        return nil
    }

    var canMerge: Bool { mergeIncompatibilityReason == nil }
    var isMerge: Bool { outputMode == .merge && canMerge }

    func moveMergeClip(id: String, offset: Int) {
        var order = orderedMergeCandidates.map(\.id)
        guard let idx = order.firstIndex(of: id) else { return }
        let target = idx + offset
        guard order.indices.contains(target) else { return }
        order.swapAt(idx, target)
        mergeOrder = order
    }

    /// Audio, frame rate, manual crop and bars, the same for the run and its preview.
    /// "none" is the audio picker's third choice: original sound, left out.
    var editArguments: [String] {
        var args = ["--audio-mode", audioMode == "none" ? "standard" : audioMode]
        if audioMode == "none" { args.append("--no-audio") }
        if halveFrameRate && canHalveFrameRate { args.append("--half-fps") }
        if let crop = activeCropArgument {
            args.append(contentsOf: ["--crop", crop])
        } else if cropBars {
            args.append("--crop-bars")
        }
        return args
    }

    /// Runtime environment for bundled helpers/Python or dev Homebrew setup.
    nonisolated static func toolEnvironment() -> [String: String] {
        AppRuntime.toolEnvironment()
    }

    /// Last non-empty line of a script's stderr, without ANSI colours or the
    /// carriage-return progress counter.
    nonisolated static func lastMessage(_ data: Data) -> String? {
        ProcessRunner.lastMessage(data)
    }

    /// Colours and cursor moves (batch.py redraws its table in place).
    nonisolated static func stripANSI(_ text: String) -> String {
        ProcessRunner.stripANSI(text)
    }

    func resolvePythonPath() -> String {
        AppRuntime.resolvePythonPath(scriptDir: scriptDir)
    }
}
