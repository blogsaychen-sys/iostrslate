import AVFoundation
import Foundation

struct FemaleVoiceOption: Identifiable, Equatable {
    let id: String
    let displayName: String
    let kokoroSid: Int32
    let supertonicSid: Int32
}

final class OfflineTtsPlayerService: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = OfflineTtsPlayerService()

    static let voiceOptions: [FemaleVoiceOption] = [
        FemaleVoiceOption(id: "auto_female", displayName: "智能多语女声 (中日韩英自动切换)", kokoroSid: 45, supertonicSid: 0),
        FemaleVoiceOption(id: "jp_kr_f1", displayName: "凛音 · 日韩英清澈女声 (F1)", kokoroSid: 47, supertonicSid: 0),
        FemaleVoiceOption(id: "jp_kr_f2", displayName: "美咲 · 日韩英柔和女声 (F2)", kokoroSid: 46, supertonicSid: 1),
        FemaleVoiceOption(id: "zf_001", displayName: "晓清 · 自然温婉女声 (中英)", kokoroSid: 45, supertonicSid: 0),
        FemaleVoiceOption(id: "zf_002", displayName: "晓甜 · 清脆甜美女声 (中英)", kokoroSid: 46, supertonicSid: 1),
        FemaleVoiceOption(id: "zf_004", displayName: "晓雅 · 知性播音女声 (中英)", kokoroSid: 47, supertonicSid: 2),
        FemaleVoiceOption(id: "zf_018", displayName: "晓悦 · 柔和亲切女声 (中英)", kokoroSid: 52, supertonicSid: 3),
        FemaleVoiceOption(id: "af_maple", displayName: "Maple · 美式流利女声 (EN)", kokoroSid: 8, supertonicSid: 0)
    ]

    /// 硬件播音结束后的极短声学余音隔离窗口 (180ms)
    private let postPlaybackTailSec: TimeInterval = 0.18

    private let workerQueue = DispatchQueue(label: "com.wintoolbox.translator.ios.tts", qos: .userInitiated)
    private let stateLock = NSLock()

    private var requestSerial: Int = 0
    private var activelyPlaying: Bool = false
    private var lastPlaybackEndedTime: TimeInterval = 0
    private var activePlayer: AVAudioPlayer?
    private let fallbackSynth = AVSpeechSynthesizer()

    private var lastAutoSpokenNorm: String = ""
    private var lastAutoSpokenTime: TimeInterval = 0

    private override init() {
        super.init()
        fallbackSynth.delegate = self
    }

    static func findVoiceOption(_ id: String) -> FemaleVoiceOption {
        voiceOptions.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) ?? voiceOptions[0]
    }

    /// 供麦克风断句器实时查询：当前扬声器是否正在发声或处于 180ms 余音隔离期内
    var isPlaybackOrEchoGuardActive: Bool {
        stateLock.lock()
        let playing = activelyPlaying
        let endedAt = lastPlaybackEndedTime
        stateLock.unlock()

        if playing { return true }
        let elapsed = ProcessInfo.processInfo.systemUptime - endedAt
        return elapsed >= 0 && elapsed < postPlaybackTailSec
    }

    /// 实时同传自动播报：同一句译文严格只朗读一遍（3.5 秒内防重复触发）
    func speakOnce(text: String, langHint: String, voiceId: String, speed: Float) {
        let clean = sanitizeForSpeech(text)
        guard !clean.isEmpty else { return }

        let norm = normalizeForDedup(clean)
        let now = ProcessInfo.processInfo.systemUptime

        stateLock.lock()
        if !norm.isEmpty && norm == lastAutoSpokenNorm && (now - lastAutoSpokenTime) < 3.5 {
            stateLock.unlock()
            return
        }
        lastAutoSpokenNorm = norm
        lastAutoSpokenTime = now
        stateLock.unlock()

        enqueueSpeak(cleanText: clean, langHint: langHint, voiceId: voiceId, speed: speed, immediateInterrupt: false)
    }

    /// 点击译文 / 点击「🔁 重读」按钮 / 试听音色：立即中断当前声音并完整重读一遍
    func speakImmediate(text: String, langHint: String, voiceId: String, speed: Float) {
        let clean = sanitizeForSpeech(text)
        guard !clean.isEmpty else { return }
        stopSpeaking()
        enqueueSpeak(cleanText: clean, langHint: langHint, voiceId: voiceId, speed: speed, immediateInterrupt: true)
    }

    func stopSpeaking() {
        stateLock.lock()
        requestSerial += 1
        let player = activePlayer
        activePlayer = nil
        if activelyPlaying {
            activelyPlaying = false
            lastPlaybackEndedTime = ProcessInfo.processInfo.systemUptime
        }
        stateLock.unlock()

        player?.stop()
        if fallbackSynth.isSpeaking {
            DispatchQueue.main.async { [weak self] in
                self?.fallbackSynth.stopSpeaking(at: .immediate)
            }
        }
    }

    private func enqueueSpeak(
        cleanText: String,
        langHint: String,
        voiceId: String,
        speed: Float,
        immediateInterrupt: Bool
    ) {
        stateLock.lock()
        requestSerial += 1
        let ticket = requestSerial
        stateLock.unlock()

        if immediateInterrupt {
            stopActiveOutputOnly()
        }

        workerQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.isTicketCurrent(ticket) else { return }

            let clampedSpeed = max(0.75, min(1.50, speed))
            let detectedLang = Self.detectEffectiveTtsLang(text: cleanText, langHint: langHint)
            let voice = Self.findVoiceOption(voiceId)
            let st = ModelManager.shared.inspectModels()
            let threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount)))

            var pcm = OtGeneratedPcm(samples: nil, sampleCount: 0, sampleRate: 0)
            var synthOk = false

            // 1. 中文优先走 Kokoro v1.1 温婉中文真人女声
            if detectedLang == "zh", st.kokoroZhTtsReady, let kokoroDir = st.kokoroDirPath {
                synthOk = ot_tts_synthesize_kokoro(kokoroDir, cleanText, voice.kokoroSid, clampedSpeed, threads, &pcm)
            }

            // 2. 日/韩/英/法/德/西/俄 走 Supertonic-3 44.1kHz 31 语种真人女声
            if !synthOk, detectedLang != "zh", st.supertonicMultiTtsReady, let supDir = st.supertonicDirPath {
                let supLang = Self.mapSupertonicLang(detectedLang)
                synthOk = ot_tts_synthesize_supertonic(supDir, cleanText, supLang, voice.supertonicSid, clampedSpeed, threads, &pcm)
            }

            // 3. 交叉兜底：若目标引擎未就绪则尝试另一本地神经网络引擎
            if !synthOk, st.supertonicMultiTtsReady, let supDir = st.supertonicDirPath, detectedLang != "zh" {
                synthOk = ot_tts_synthesize_supertonic(supDir, cleanText, "en", voice.supertonicSid, clampedSpeed, threads, &pcm)
            }
            if !synthOk, st.kokoroZhTtsReady, let kokoroDir = st.kokoroDirPath {
                synthOk = ot_tts_synthesize_kokoro(kokoroDir, cleanText, voice.kokoroSid, clampedSpeed, threads, &pcm)
            }

            defer {
                ot_free_generated_pcm(&pcm)
            }

            guard self.isTicketCurrent(ticket) else { return }

            if synthOk, let samplePtr = pcm.samples, pcm.sampleCount > 0, pcm.sampleRate > 0 {
                let wavData = Self.encodeNormalizedWavData(
                    samples: samplePtr,
                    count: Int(pcm.sampleCount),
                    sampleRate: Int(pcm.sampleRate)
                )
                self.playWavDataSingleShot(wavData, ticket: ticket)
            } else {
                // 4. 4GB 机型极端内存水位或尚未导入 TTS 模型时，无缝兜底至 iOS 本地离线女声（绝不闪退、绝不静音）
                self.playSystemOfflineVoiceFallback(text: cleanText, langCode: detectedLang, speed: clampedSpeed, ticket: ticket)
            }
        }
    }

    private func isTicketCurrent(_ ticket: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ticket == requestSerial
    }

    private func stopActiveOutputOnly() {
        stateLock.lock()
        let player = activePlayer
        activePlayer = nil
        if activelyPlaying {
            activelyPlaying = false
            lastPlaybackEndedTime = ProcessInfo.processInfo.systemUptime
        }
        stateLock.unlock()
        player?.stop()
    }

    private func configurePlaybackAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
            try? session.setActive(true)
        }
    }

    private func playWavDataSingleShot(_ wavData: Data, ticket: Int) {
        guard !wavData.isEmpty, isTicketCurrent(ticket) else { return }
        configurePlaybackAudioSessionIfNeeded()

        do {
            let player = try AVAudioPlayer(data: wavData)
            player.delegate = self
            player.numberOfLoops = 0 // 严格只播放一遍
            player.volume = 1.0
            player.prepareToPlay()

            stopActiveOutputOnly()
            guard isTicketCurrent(ticket) else { return }

            stateLock.lock()
            activePlayer = player
            activelyPlaying = true
            stateLock.unlock()

            if !player.play() {
                markPlaybackEnded(for: player)
            }
        } catch {
            stateLock.lock()
            activelyPlaying = false
            stateLock.unlock()
        }
    }

    private func playSystemOfflineVoiceFallback(text: String, langCode: String, speed: Float, ticket: Int) {
        guard isTicketCurrent(ticket) else { return }
        configurePlaybackAudioSessionIfNeeded()

        let bcp47: String
        switch langCode {
        case "zh": bcp47 = "zh-CN"
        case "ja": bcp47 = "ja-JP"
        case "ko": bcp47 = "ko-KR"
        case "fr": bcp47 = "fr-FR"
        case "de": bcp47 = "de-DE"
        case "es": bcp47 = "es-ES"
        case "ru": bcp47 = "ru-RU"
        default:   bcp47 = "en-US"
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isTicketCurrent(ticket) else { return }
            if self.fallbackSynth.isSpeaking {
                self.fallbackSynth.stopSpeaking(at: .immediate)
            }
            let utt = AVSpeechUtterance(string: text)
            utt.voice = AVSpeechSynthesisVoice(language: bcp47)
            utt.rate = max(0.38, min(0.62, AVSpeechUtteranceDefaultSpeechRate * speed))
            self.stateLock.lock()
            self.activelyPlaying = true
            self.stateLock.unlock()
            self.fallbackSynth.speak(utt)
        }
    }

    // MARK: - AVAudioPlayerDelegate & AVSpeechSynthesizerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        markPlaybackEnded(for: player)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        markPlaybackEnded(for: player)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        stateLock.lock()
        activelyPlaying = false
        lastPlaybackEndedTime = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        stateLock.lock()
        activelyPlaying = false
        lastPlaybackEndedTime = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
    }

    private func markPlaybackEnded(for player: AVAudioPlayer) {
        stateLock.lock()
        if activePlayer === player {
            activePlayer = nil
        }
        activelyPlaying = false
        lastPlaybackEndedTime = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
    }

    // MARK: - 峰值柔化归一化 + 8ms 首尾淡入淡出 + 内存 WAV 封装

    private static func encodeNormalizedWavData(samples: UnsafePointer<Float>, count: Int, sampleRate: Int) -> Data {
        var peak: Float = 0.0
        for i in 0..<count {
            let a = abs(samples[i])
            if a > peak { peak = a }
        }
        let scale: Float = peak > 0.01 ? min(1.6, 0.80 / peak) : 1.0
        let fadeSamples = min(count / 4, max(1, (sampleRate * 8) / 1000))

        let pcmByteCount = count * 2
        var data = Data(capacity: 44 + pcmByteCount)

        // 标准 44 字节 RIFF WAVE PCM 16-bit 单声道头
        let riffSize = UInt32(36 + pcmByteCount)
        let sr = UInt32(sampleRate)
        let byteRate = sr * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let dataChunkSize = UInt32(pcmByteCount)

        data.append(contentsOf: "RIFF".utf8)
        appendLE(&data, riffSize)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(&data, UInt32(16))
        appendLE(&data, UInt16(1)) // PCM
        appendLE(&data, UInt16(1)) // Mono
        appendLE(&data, sr)
        appendLE(&data, byteRate)
        appendLE(&data, blockAlign)
        appendLE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(&data, dataChunkSize)

        var pcm16 = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            var env: Float = 1.0
            if i < fadeSamples {
                env = Float(i) / Float(fadeSamples)
            } else if i > count - fadeSamples {
                env = Float(count - i) / Float(fadeSamples)
            }
            let clamped = max(-0.98, min(0.98, samples[i] * scale * env))
            pcm16[i] = Int16(clamped * 32767.0).littleEndian
        }

        pcm16.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self),
                count: pcmByteCount
            ))
        }
        return data
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { raw in
            data.append(contentsOf: raw)
        }
    }

    static func detectEffectiveTtsLang(text: String, langHint: String) -> String {
        var hasJa = false
        var hasKo = false
        var hasRu = false
        var cjkCount = 0
        var latinCount = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x3040 && v <= 0x30FF {
                hasJa = true
            } else if v >= 0xAC00 && v <= 0xD7AF {
                hasKo = true
            } else if v >= 0x0400 && v <= 0x04FF {
                hasRu = true
            } else if v >= 0x4E00 && v <= 0x9FFF {
                cjkCount += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                latinCount += 1
            }
        }

        if hasJa { return "ja" }
        if hasKo { return "ko" }
        if hasRu { return "ru" }

        let hint = langHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cjkCount > 0 {
            return hint.hasPrefix("ja") ? "ja" : "zh"
        }
        for code in ["fr", "de", "es", "ru", "ja", "ko"] where hint.hasPrefix(code) {
            return code
        }
        if latinCount > 0 { return "en" }
        return hint.isEmpty ? "en" : hint
    }

    private static func mapSupertonicLang(_ lang: String) -> String {
        switch lang {
        case "ja", "ko", "en", "fr", "de", "es", "ru", "pt", "it":
            return lang
        default:
            return "en"
        }
    }

    private func sanitizeForSpeech(_ raw: String) -> String {
        var s = raw
        if let regex = try? NSRegularExpression(pattern: "<\\|[^|>]+\\|>", options: []) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: " ")
        }
        s = s.replacingOccurrences(of: "*", with: "")
             .replacingOccurrences(of: "#", with: "")
             .replacingOccurrences(of: "`", with: "")
        let components = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        s = components.joined(separator: " ")
        if s.count > 360 {
            s = String(s.prefix(360))
        }
        return s
    }

    private func normalizeForDedup(_ s: String) -> String {
        let filtered = s.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.punctuationCharacters.contains(scalar) &&
            !CharacterSet.whitespacesAndNewlines.contains(scalar) &&
            !"。，、？！…—·“”‘’".unicodeScalars.contains(scalar)
        }
        return String(String.UnicodeScalarView(filtered))
    }
}
