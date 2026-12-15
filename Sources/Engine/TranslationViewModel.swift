import Combine
import Foundation
import UIKit

enum SessionMode: Equatable {
    case idle
    case continuousLive
    case faceSelfListening
    case facePartnerListening
}

@MainActor
final class TranslationViewModel: ObservableObject {
    @Published var sessionMode: SessionMode = .idle
    @Published var statusBannerText: String = "离线引擎待命 · 飞行模式零流量可用"
    @Published var audioLevel: Float = 0.0
    @Published var isInSpeech: Bool = false

    @Published var liveOriginalText: String = ""
    @Published var liveTranslatedText: String = ""
    @Published var liveTargetLangCode: String = "en"
    @Published var isTranslatingLive: Bool = false
    @Published var isPartnerTurnLive: Bool = false

    @Published var history: [TranscriptItem] = []

    // 偏好设置
    @Published var targetLangMode: String {
        didSet {
            UserDefaults.standard.set(targetLangMode, forKey: "ot_target_lang")
            OfflineTranslationService.preWarmPrefixAsync(targetMode: targetLangMode)
        }
    }
    @Published var facePartnerLang: String {
        didSet {
            UserDefaults.standard.set(facePartnerLang, forKey: "ot_partner_lang")
            OfflineTranslationService.preWarmPrefixAsync(targetMode: facePartnerLang)
        }
    }
    @Published var facePartnerFlipped: Bool {
        didSet { UserDefaults.standard.set(facePartnerFlipped, forKey: "ot_partner_flip") }
    }
    @Published var femaleTtsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(femaleTtsEnabled, forKey: "ot_tts_enabled")
            if !femaleTtsEnabled {
                OfflineTtsPlayerService.shared.stopSpeaking()
            }
        }
    }
    @Published var femaleVoiceId: String {
        didSet { UserDefaults.standard.set(femaleVoiceId, forKey: "ot_voice_id") }
    }
    @Published var femaleTtsSpeed: Float {
        didSet { UserDefaults.standard.set(femaleTtsSpeed, forKey: "ot_tts_speed") }
    }
    @Published var vadPauseSplitMs: Int {
        didSet {
            UserDefaults.standard.set(vadPauseSplitMs, forKey: "ot_vad_pause_ms")
            segmenter.setPauseSplitMs(vadPauseSplitMs)
        }
    }

    // 文本翻译与模型管理状态
    @Published var manualInputText: String = ""
    @Published var manualTranslatedText: String = ""
    @Published var manualTranslatedLang: String = "en"
    @Published var manualLatencyMs: Int64 = 0
    @Published var isManualTranslating: Bool = false

    @Published var modelStatus: ModelStatus = ModelStatus()
    @Published var pcLanAddress: String = "192.168.0.111:8899"
    @Published var isImportingOrDownloading: Bool = false
    @Published var progressFraction: Double = 0.0
    @Published var progressDetailText: String = ""
    @Published var toastMessage: String? = nil

    // 4GB iPhone 实时安全内存看板
    @Published var physicalRamGBText: String = ""
    @Published var availableSafeMemoryMB: Int = 0
    @Published var isLowRamModeActive: Bool = true

    private let segmenter = IosMicSegmenter()
    private let pipelineQueue = DispatchQueue(label: "com.wintoolbox.translator.ios.pipeline", qos: .userInitiated)
    private final class PipelineSyncState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var queuedCount = 0

        func setCancelled(_ val: Bool) {
            lock.lock()
            cancelled = val
            lock.unlock()
        }

        func isCancelled() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func tryAcquireSlot(limit: Int = 3) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if queuedCount >= limit { return false }
            queuedCount += 1
            return true
        }

        func releaseSlot() {
            lock.lock()
            queuedCount = max(0, queuedCount - 1)
            lock.unlock()
        }
    }

    private let syncState = PipelineSyncState()

    private var memoryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private let historyKey = "ot_bilingual_history_v1"

    init() {
        let defaults = UserDefaults.standard
        self.targetLangMode = defaults.string(forKey: "ot_target_lang") ?? "auto_zh_en"
        self.facePartnerLang = defaults.string(forKey: "ot_partner_lang") ?? "ja"
        self.facePartnerFlipped = defaults.object(forKey: "ot_partner_flip") as? Bool ?? true
        self.femaleTtsEnabled = defaults.object(forKey: "ot_tts_enabled") as? Bool ?? true
        self.femaleVoiceId = defaults.string(forKey: "ot_voice_id") ?? "auto_female"
        let spd = defaults.float(forKey: "ot_tts_speed")
        self.femaleTtsSpeed = spd > 0.5 ? spd : 1.05
        let pause = defaults.integer(forKey: "ot_vad_pause_ms")
        self.vadPauseSplitMs = pause >= 450 ? pause : 880

        loadHistory()
        bindSegmenterCallbacks()
        setupMemoryProtectionObserver()
        refreshMemoryStats()
        refreshModelStatus()
    }

    private func bindSegmenterCallbacks() {
        segmenter.setPauseSplitMs(vadPauseSplitMs)

        segmenter.onAudioLevel = { [weak self] level, speech in
            guard let self = self else { return }
            self.audioLevel = level
            self.isInSpeech = speech
        }

        segmenter.onError = { [weak self] msg in
            guard let self = self else { return }
            self.sessionMode = .idle
            self.statusBannerText = "已就绪"
            self.showToast(msg)
        }
    }

    private func setupMemoryProtectionObserver() {
        let totalGB = Double(ot_get_physical_ram_bytes()) / (1024.0 * 1024.0 * 1024.0)
        self.physicalRamGBText = String(format: "%.1f GB", totalGB)
        self.isLowRamModeActive = ot_is_low_ram_device()

        // 收到 iOS 系统内存告警时，立即释放后台空闲 TTS 词典确保 4GB 机型零闪退
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in
                ot_trim_memory(0)
                Task { @MainActor in
                    self?.refreshMemoryStats()
                    self?.showToast("已自动执行 4GB 机型智能内存回收，保障同传稳定运行")
                }
            }
            .store(in: &cancellables)

        // 切入后台且未在同传监听时，主动回收 TTS 内存
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                guard let self = self else { return }
                if self.sessionMode == .idle {
                    ot_trim_memory(0)
                }
            }
            .store(in: &cancellables)

        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMemoryStats()
            }
        }
    }

    func refreshMemoryStats() {
        let availMB = Int(ot_get_available_memory_bytes() / (1024 * 1024))
        self.availableSafeMemoryMB = availMB
    }

    func refreshModelStatus() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let st = ModelManager.shared.inspectModels()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.modelStatus = st
                // 若发现 USB 刚刚拖入了 OfflineTranslatorModels.zip 且核心模型尚未就绪，自动提醒或可在界面一键解压
                if st.isCoreReady {
                    OfflineTranslationService.preWarmPrefixAsync(targetMode: self.targetLangMode)
                }
            }
        }
    }

    // MARK: - 实时同传与面对面对话控制

    func toggleContinuousLive() {
        if sessionMode == .continuousLive {
            stopSession()
            return
        }
        let st = ModelManager.shared.inspectModels()
        modelStatus = st
        guard st.isCoreReady else {
            showToast("请先在「文本 & 模型」页导入或下载离线语音与翻译模型")
            return
        }

        stopSession(stopTts: false)
        setCancelled(false)
        sessionMode = .continuousLive
        statusBannerText = "🎙️ 离线实时同传监听中 · 开口即译"
        UIApplication.shared.isIdleTimerDisabled = true

        segmenter.onSpeechSegmentReady = { [weak self] pcm in
            guard let self = self else { return }
            self.enqueueSpeechSegment(
                samples16k: pcm,
                targetMode: self.targetLangMode,
                isPartnerTurn: false,
                speakerLabel: "实时同传"
            )
        }
        segmenter.onSingleTurnFinished = nil
        segmenter.start(continuous: true)
    }

    func toggleFaceToFaceTurn(isPartner: Bool) {
        let desired: SessionMode = isPartner ? .facePartnerListening : .faceSelfListening
        if sessionMode == desired && segmenter.isRunning {
            segmenter.finishSingleTurnNow()
            sessionMode = .idle
            statusBannerText = "正在离线识别与翻译..."
            return
        }

        let st = ModelManager.shared.inspectModels()
        modelStatus = st
        guard st.isCoreReady else {
            showToast("请先在「文本 & 模型」页导入或下载离线模型")
            return
        }

        stopSession(stopTts: true)
        setCancelled(false)
        sessionMode = desired
        statusBannerText = isPartner
            ? "🗣️ 请对方说外语 (说完自动停或再点结束)"
            : "🎙️ 请直接说中文 (说完自动停或再点结束)"
        UIApplication.shared.isIdleTimerDisabled = true

        let turnTargetLang = isPartner ? "zh" : facePartnerLang
        let speakerLabel = isPartner ? "对方发言" : "我方发言"

        segmenter.onSpeechSegmentReady = { [weak self] pcm in
            guard let self = self else { return }
            self.sessionMode = .idle
            self.statusBannerText = "正在离线流式直译..."
            self.enqueueSpeechSegment(
                samples16k: pcm,
                targetMode: turnTargetLang,
                isPartnerTurn: isPartner,
                speakerLabel: speakerLabel
            )
        }
        segmenter.onSingleTurnFinished = { [weak self] in
            guard let self = self else { return }
            if self.sessionMode == desired {
                self.sessionMode = .idle
                self.statusBannerText = "面对面对话就绪"
            }
        }
        segmenter.start(continuous: false)
    }

    func stopSession(stopTts: Bool = true) {
        setCancelled(true)
        segmenter.stop()
        if stopTts {
            OfflineTtsPlayerService.shared.stopSpeaking()
        }
        sessionMode = .idle
        audioLevel = 0.0
        isInSpeech = false
        statusBannerText = "离线引擎待命 · 飞行模式零流量可用"
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func enqueueSpeechSegment(
        samples16k: [Float],
        targetMode: String,
        isPartnerTurn: Bool,
        speakerLabel: String
    ) {
        guard syncState.tryAcquireSlot(limit: 3) else {
            return
        }

        let ttsEnabledSnapshot = femaleTtsEnabled
        let voiceIdSnapshot = femaleVoiceId
        let speedSnapshot = femaleTtsSpeed
        let syncRef = syncState

        pipelineQueue.async { [weak self] in
            defer {
                syncRef.releaseSlot()
            }
            guard let self = self else { return }

            let t0 = ProcessInfo.processInfo.systemUptime
            let recognized = OfflineAsrService.transcribe(samples16k: samples16k)
            let srcText = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !srcText.isEmpty else {
                DispatchQueue.main.async {
                    if self.sessionMode == .idle {
                        self.statusBannerText = "未检测到清晰语音，请继续说话"
                    }
                }
                return
            }

            let effectiveLang = OfflineTranslationService.resolveEffectiveLangCode(sourceText: srcText, targetMode: targetMode)

            DispatchQueue.main.async {
                self.liveOriginalText = srcText
                self.liveTranslatedText = "正在离线流式翻译…"
                self.liveTargetLangCode = effectiveLang
                self.isTranslatingLive = true
                self.isPartnerTurnLive = isPartnerTurn
            }

            syncRef.setCancelled(false)
            do {
                let translated = try OfflineTranslationService.translateOffline(
                    sourceText: srcText,
                    targetMode: targetMode,
                    isCancelled: { syncRef.isCancelled() },
                    onPartial: { [weak self] partial in
                        DispatchQueue.main.async {
                            guard let self = self else { return }
                            self.liveTranslatedText = partial
                        }
                    }
                )

                let finalTrans = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalTrans.isEmpty else { return }
                let latencyMs = Int64((ProcessInfo.processInfo.systemUptime - t0) * 1000)

                if ttsEnabledSnapshot {
                    OfflineTtsPlayerService.shared.speakOnce(
                        text: finalTrans,
                        langHint: effectiveLang,
                        voiceId: voiceIdSnapshot,
                        speed: speedSnapshot
                    )
                }

                let item = TranscriptItem(
                    speakerLabel: speakerLabel,
                    originalText: srcText,
                    translatedText: finalTrans,
                    targetLangCode: effectiveLang,
                    latencyMs: latencyMs,
                    isPartnerTurn: isPartnerTurn
                )

                DispatchQueue.main.async {
                    self.liveTranslatedText = finalTrans
                    self.isTranslatingLive = false
                    self.prependHistoryItem(item)
                    self.refreshMemoryStats()
                    if self.sessionMode == .idle {
                        self.statusBannerText = "离线翻译完成 (\(latencyMs) ms)"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isTranslatingLive = false
                    self.showToast(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - 文本离线互译与真人女声重读

    func translateManualText() {
        let clean = manualInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            showToast("请输入或粘贴需要离线翻译的文字")
            return
        }
        let st = ModelManager.shared.inspectModels()
        modelStatus = st
        guard st.llmReady else {
            showToast("请先导入或下载离线翻译大模型")
            return
        }

        isManualTranslating = true
        manualTranslatedText = "正在离线翻译…"
        let modeSnapshot = targetLangMode
        let ttsSnapshot = femaleTtsEnabled
        let voiceSnapshot = femaleVoiceId
        let speedSnapshot = femaleTtsSpeed

        pipelineQueue.async { [weak self] in
            guard let self = self else { return }
            let t0 = ProcessInfo.processInfo.systemUptime
            let code = OfflineTranslationService.resolveEffectiveLangCode(sourceText: clean, targetMode: modeSnapshot)
            do {
                let out = try OfflineTranslationService.translateOffline(
                    sourceText: clean,
                    targetMode: modeSnapshot,
                    onPartial: { partial in
                        DispatchQueue.main.async {
                            self.manualTranslatedText = partial
                            self.manualTranslatedLang = code
                        }
                    }
                )
                let lat = Int64((ProcessInfo.processInfo.systemUptime - t0) * 1000)
                if ttsSnapshot && !out.isEmpty {
                    OfflineTtsPlayerService.shared.speakOnce(
                        text: out,
                        langHint: code,
                        voiceId: voiceSnapshot,
                        speed: speedSnapshot
                    )
                }
                DispatchQueue.main.async {
                    self.manualTranslatedText = out
                    self.manualTranslatedLang = code
                    self.manualLatencyMs = lat
                    self.isManualTranslating = false
                    self.refreshMemoryStats()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isManualTranslating = false
                    self.showToast(error.localizedDescription)
                }
            }
        }
    }

    func replayTranslation(text: String, langCode: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != "正在离线流式翻译…" else {
            showToast("暂无可重读的译文")
            return
        }
        OfflineTtsPlayerService.shared.speakImmediate(
            text: clean,
            langHint: langCode,
            voiceId: femaleVoiceId,
            speed: femaleTtsSpeed
        )
    }

    func replayLatest() {
        if !liveTranslatedText.isEmpty && !isTranslatingLive {
            replayTranslation(text: liveTranslatedText, langCode: liveTargetLangCode)
        } else if let first = history.first {
            replayTranslation(text: first.translatedText, langCode: first.targetLangCode)
        } else {
            showToast("暂无历史译文可重读")
        }
    }

    func previewVoice() {
        let sampleText: String
        let sampleLang: String
        if femaleVoiceId == "jp_kr_f1" || femaleVoiceId == "jp_kr_f2" || targetLangMode == "ja" {
            sampleText = "こんにちは、オフライン同時通訳の女性音声テストです。"
            sampleLang = "ja"
        } else if targetLangMode == "ko" {
            sampleText = "안녕하세요, 오프라인 실시간 통역 여성 음성입니다."
            sampleLang = "ko"
        } else if femaleVoiceId == "af_maple" || targetLangMode == "en" {
            sampleText = "Hello! Offline simultaneous translation with natural female voice is ready."
            sampleLang = "en"
        } else {
            sampleText = "您好，苹果离线实时同传女声已就绪，飞行模式下也能流畅播报。"
            sampleLang = "zh"
        }
        OfflineTtsPlayerService.shared.speakImmediate(
            text: sampleText,
            langHint: sampleLang,
            voiceId: femaleVoiceId,
            speed: femaleTtsSpeed
        )
    }

    // MARK: - 模型 ZIP 解压导入与镜像断点续传

    func importDetectedUsbZip() {
        guard let zipPath = modelStatus.pendingZipPackagePath else {
            showToast("未在应用文件共享根目录发现 ZIP 模型包")
            return
        }
        importZipFromURL(URL(fileURLWithPath: zipPath), deleteAfterSuccess: true)
    }

    func importArchiveOrFolderFromURL(_ url: URL) {
        var isDir: ObjCBool = false
        let scoped = url.startAccessingSecurityScopedResource()
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if scoped { url.stopAccessingSecurityScopedResource() }

        if exists && isDir.boolValue {
            guard !isImportingOrDownloading else { return }
            stopSession()
            isImportingOrDownloading = true
            progressFraction = 0.0
            progressDetailText = "正在导入已解压的模型文件夹…"

            ModelManager.shared.importFolderPackageAsync(
                folderURL: url,
                onProgress: { [weak self] cur, total, name in
                    guard let self = self else { return }
                    self.progressFraction = total > 0 ? Double(cur) / Double(total) : 0.0
                    self.progressDetailText = "正在导入 (\(cur)/\(total)): \(name)"
                },
                onCompleted: { [weak self] _, msg in
                    guard let self = self else { return }
                    self.isImportingOrDownloading = false
                    self.progressDetailText = msg
                    self.refreshModelStatus()
                    self.refreshMemoryStats()
                    self.showToast(msg)
                }
            )
        } else {
            importZipFromURL(url, deleteAfterSuccess: false)
        }
    }

    func importZipFromURL(_ url: URL, deleteAfterSuccess: Bool) {
        guard !isImportingOrDownloading else { return }
        stopSession()
        isImportingOrDownloading = true
        progressFraction = 0.0
        progressDetailText = "正在准备 64KB 省内存流式解压…"

        ModelManager.shared.importZipPackageAsync(
            zipURL: url,
            deleteSourceZipOnSuccess: deleteAfterSuccess,
            onProgress: { [weak self] cur, total, name in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.progressFraction = total > 0 ? Double(cur) / Double(total) : 0.0
                    self.progressDetailText = "正在解压 (\(cur)/\(total)): \(name)"
                }
            },
            onCompleted: { [weak self] ok, msg in
                guard let self = self else { return }
                self.isImportingOrDownloading = false
                self.progressDetailText = msg
                self.refreshModelStatus()
                self.refreshMemoryStats()
                self.showToast(msg)
            }
        )
    }

    func startOrStopPcLanSync() {
        if isImportingOrDownloading {
            ModelManager.shared.requestCancelDownload()
            return
        }
        stopSession()
        isImportingOrDownloading = true
        progressFraction = 0.02
        progressDetailText = "正在连接电脑局域网直传服务…"

        ModelManager.shared.syncModelsFromPcLanAsync(
            preferredHostPort: pcLanAddress,
            onProgress: { [weak self] text, ratio in
                guard let self = self else { return }
                self.progressDetailText = text
                self.progressFraction = min(1.0, max(0.0, ratio))
            },
            onCompleted: { [weak self] _, msg in
                guard let self = self else { return }
                self.isImportingOrDownloading = false
                self.progressDetailText = msg
                self.refreshModelStatus()
                self.refreshMemoryStats()
                self.showToast(msg)
            }
        )
    }

    func openAppSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    func startOrStopOnlineDownload() {
        if isImportingOrDownloading {
            ModelManager.shared.requestCancelDownload()
            return
        }
        stopSession()
        isImportingOrDownloading = true
        progressFraction = 0.0
        progressDetailText = "正在连接国内高速镜像 (hf-mirror.com)…"

        ModelManager.shared.startDownloadAllModelsAsync(
            onProgress: { [weak self] idx, total, fileName, downloaded, totalBytes, speedMB in
                guard let self = self else { return }
                let fileRatio = totalBytes > 0 ? Double(downloaded) / Double(totalBytes) : 0.0
                self.progressFraction = (Double(idx - 1) + fileRatio) / Double(max(1, total))
                let dlMB = Double(downloaded) / (1024.0 * 1024.0)
                let totMB = totalBytes > 0 ? Double(totalBytes) / (1024.0 * 1024.0) : dlMB
                let spdStr = speedMB > 0.05 ? String(format: " · %.1f MB/s", speedMB) : ""
                self.progressDetailText = String(format: "[%d/%d] %@ (%.1f / %.1f MB)%@", idx, total, fileName, dlMB, totMB, spdStr)
            },
            onCompleted: { [weak self] _, msg in
                guard let self = self else { return }
                self.isImportingOrDownloading = false
                self.progressDetailText = msg
                self.refreshModelStatus()
                self.refreshMemoryStats()
                self.showToast(msg)
            }
        )
    }

    // MARK: - 历史记录与工具

    func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    private func prependHistoryItem(_ item: TranscriptItem) {
        history.insert(item, at: 0)
        if history.count > 60 {
            history.removeLast(history.count - 60)
        }
        if let encoded = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(encoded, forKey: historyKey)
        }
    }

    private func loadHistory() {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let items = try? JSONDecoder().decode([TranscriptItem].self, from: data) else {
            return
        }
        self.history = items
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { [weak self] in
            if self?.toastMessage == msg {
                self?.toastMessage = nil
            }
        }
    }

    nonisolated private func setCancelled(_ val: Bool) {
        syncState.setCancelled(val)
    }

    nonisolated private func isCancelled() -> Bool {
        syncState.isCancelled()
    }
}
