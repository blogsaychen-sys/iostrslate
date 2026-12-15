import AVFoundation
import Foundation

final class IosMicSegmenter {
    static let targetSampleRate: Double = 16000.0
    private let frameSamples = 512      // 32ms @ 16kHz
    private let preRollSamples = 5120   // 320ms 环形预卷

    private let stateQueue = DispatchQueue(label: "com.wintoolbox.translator.ios.vad", qos: .userInteractive)
    private var audioEngine: AVAudioEngine?
    private var converter: AVAudioConverter?

    private var isRunningFlag = false
    private var continuousMode = true
    private var forceFlushTurn = false
    private var pauseSplitMs: Int = 880

    // VAD 内部状态（仅在 stateQueue 访问）
    private var pendingSamples: [Float] = []
    private var preRollRing = [Float](repeating: 0, count: 5120)
    private var preRollWritePos = 0
    private var preRollFilled = 0

    private let maxUtteranceSamples = 16000 * 21
    private var utteranceBuf: [Float] = []
    private var inSpeech = false
    private var rollingPeakRms: Float = 0.0
    private var noiseFloor: Float = 0.0032
    private var trailingSilenceSamples = 0
    private var speechActiveSamples = 0

    // 85Hz 高通滤波器状态
    private var hpX1: Float = 0, hpX2: Float = 0, hpY1: Float = 0, hpY2: Float = 0

    var onAudioLevel: ((Float, Bool) -> Void)?
    var onSpeechSegmentReady: (([Float]) -> Void)?
    var onSingleTurnFinished: (() -> Void)?
    var onError: ((String) -> Void)?

    var isRunning: Bool {
        stateQueue.sync { isRunningFlag }
    }

    func setPauseSplitMs(_ ms: Int) {
        stateQueue.async {
            self.pauseSplitMs = max(480, min(1600, ms))
        }
    }

    func finishSingleTurnNow() {
        stateQueue.async {
            self.forceFlushTurn = true
        }
    }

    func start(continuous: Bool) {
        stop()

        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard let self = self else { return }
            if !granted {
                DispatchQueue.main.async {
                    self.onError?("未获得麦克风权限，请在 iPhone「设置 → 隐私与安全性 → 麦克风」中允许「离线同传」。")
                }
                return
            }
            self.stateQueue.async {
                self.startEngineOnQueue(continuous: continuous)
            }
        }
    }

    func stop() {
        stateQueue.sync {
            stopEngineOnQueue()
        }
    }

    private func startEngineOnQueue(continuous: Bool) {
        stopEngineOnQueue()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            )
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true, options: [])
        } catch {
            DispatchQueue.main.async {
                self.onError?("初始化音频会话失败：\(error.localizedDescription)")
            }
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            DispatchQueue.main.async {
                self.onError?("无法读取 iPhone 麦克风硬件格式")
            }
            return
        }

        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ), let audioConverter = AVAudioConverter(from: hwFormat, to: outFormat) else {
            DispatchQueue.main.async {
                self.onError?("创建 16kHz 硬件重采样器失败")
            }
            return
        }

        resetVadState()
        self.continuousMode = continuous
        self.forceFlushTurn = false
        self.converter = audioConverter
        self.audioEngine = engine
        self.isRunningFlag = true

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.handleHardwareBuffer(buffer, outFormat: outFormat)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            stopEngineOnQueue()
            DispatchQueue.main.async {
                self.onError?("启动麦克风采集失败：\(error.localizedDescription)")
            }
        }
    }

    private func stopEngineOnQueue() {
        isRunningFlag = false
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
        }
        audioEngine = nil
        converter = nil
        resetVadState()
    }

    private func resetVadState() {
        pendingSamples.removeAll(keepingCapacity: true)
        utteranceBuf.removeAll(keepingCapacity: false)
        preRollWritePos = 0
        preRollFilled = 0
        inSpeech = false
        rollingPeakRms = 0.0
        noiseFloor = 0.0032
        trailingSilenceSamples = 0
        speechActiveSamples = 0
        hpX1 = 0; hpX2 = 0; hpY1 = 0; hpY2 = 0
    }

    private func handleHardwareBuffer(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        stateQueue.async { [weak self] in
            guard let self = self, self.isRunningFlag, let conv = self.converter else { return }

            let ratio = Self.targetSampleRate / buffer.format.sampleRate
            let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
            guard let convertedBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: max(64, outCapacity)) else {
                return
            }

            var provided = false
            var convErr: NSError?
            let status = conv.convert(to: convertedBuf, error: &convErr) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, convErr == nil,
                  let chData = convertedBuf.floatChannelData,
                  convertedBuf.frameLength > 0 else {
                return
            }

            let count = Int(convertedBuf.frameLength)
            let ptr = chData[0]
            self.pendingSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))

            while self.pendingSamples.count >= self.frameSamples && self.isRunningFlag {
                let frame = Array(self.pendingSamples.prefix(self.frameSamples))
                self.pendingSamples.removeFirst(self.frameSamples)
                self.processFrame16k(frame)
            }
        }
    }

    private func processFrame16k(_ frame: [Float]) {
        // 硬件女声外放期间 + 180ms 声学余音门控内：物理丢弃外放回声，绝不循环自激
        if OfflineTtsPlayerService.shared.isPlaybackOrEchoGuardActive {
            inSpeech = false
            utteranceBuf.removeAll(keepingCapacity: true)
            rollingPeakRms = 0
            trailingSilenceSamples = 0
            speechActiveSamples = 0
            preRollFilled = 0
            DispatchQueue.main.async { [weak self] in
                self?.onAudioLevel?(0.0, false)
            }
            return
        }

        let b0: Float = 0.976682, b1: Float = -1.953364, b2: Float = 0.976682
        let a1: Float = -1.952820, a2: Float = 0.953908

        var hpSumSq: Double = 0.0
        for s in frame {
            let y0 = b0 * s + b1 * hpX1 + b2 * hpX2 - a1 * hpY1 - a2 * hpY2
            hpX2 = hpX1
            hpX1 = s
            hpY2 = hpY1
            hpY1 = y0
            hpSumSq += Double(y0) * Double(y0)
        }

        let hpRms = Float(sqrt(hpSumSq / Double(frame.count)))
        let uiLevel = min(1.0, hpRms * 11.5)

        if !inSpeech && hpRms < 0.022 {
            let clamped = max(0.0015, min(0.015, hpRms))
            noiseFloor = noiseFloor * 0.92 + clamped * 0.08
        }

        let onsetThreshold = max(0.0118, noiseFloor * 2.65)
        let minSpeechSamples = (16000 * 260) / 1000

        if !inSpeech {
            if hpRms >= onsetThreshold {
                inSpeech = true
                rollingPeakRms = hpRms
                trailingSilenceSamples = 0
                speechActiveSamples = frame.count
                utteranceBuf.removeAll(keepingCapacity: true)
                utteranceBuf.reserveCapacity(16000 * 8)

                if preRollFilled > 0 {
                    let start = (preRollWritePos - preRollFilled + preRollSamples) % preRollSamples
                    for i in 0..<preRollFilled {
                        utteranceBuf.append(preRollRing[(start + i) % preRollSamples])
                    }
                }
                utteranceBuf.append(contentsOf: frame)
            } else {
                for s in frame {
                    preRollRing[preRollWritePos] = s
                    preRollWritePos = (preRollWritePos + 1) % preRollSamples
                    if preRollFilled < preRollSamples {
                        preRollFilled += 1
                    }
                }
                if !continuousMode && forceFlushTurn {
                    forceFlushTurn = false
                    stopEngineOnQueue()
                    DispatchQueue.main.async { [weak self] in
                        self?.onAudioLevel?(0.0, false)
                        self?.onSingleTurnFinished?()
                    }
                    return
                }
            }
        } else {
            rollingPeakRms = max(hpRms, rollingPeakRms * 0.965)
            if utteranceBuf.count + frame.count <= maxUtteranceSamples {
                utteranceBuf.append(contentsOf: frame)
            }

            let releaseThreshold = max(
                noiseFloor * 1.95,
                max(0.0070, min(0.019, rollingPeakRms * 0.15))
            )

            if hpRms >= releaseThreshold {
                trailingSilenceSamples = 0
                speechActiveSamples += frame.count
            } else {
                trailingSilenceSamples += frame.count
                if hpRms < 0.018 {
                    let clamped = max(0.0015, min(0.014, hpRms))
                    noiseFloor = noiseFloor * 0.97 + clamped * 0.03
                }
            }

            let effectivePauseMs = continuousMode ? pauseSplitMs : max(980, pauseSplitMs + 150)
            let pauseSplitSamples = (16000 * effectivePauseMs) / 1000
            let softSplitSamples = 16000 * (pauseSplitMs >= 1100 ? 16 : 13)
            let clausePauseSamples = (16000 * 420) / 1000
            let hardSplitSamples = 16000 * (continuousMode ? 19 : 21)

            let manualFlush = (!continuousMode && forceFlushTurn)
            if manualFlush { forceFlushTurn = false }

            let pauseReached = trailingSilenceSamples >= pauseSplitSamples
            let softSplitReached = continuousMode && utteranceBuf.count >= softSplitSamples && trailingSilenceSamples >= clausePauseSamples
            let hardSplitReached = utteranceBuf.count >= hardSplitSamples || utteranceBuf.count >= maxUtteranceSamples

            if manualFlush || pauseReached || softSplitReached || hardSplitReached {
                var readySegment: [Float]? = nil
                if speechActiveSamples >= minSpeechSamples && utteranceBuf.count >= minSpeechSamples {
                    readySegment = utteranceBuf
                }

                inSpeech = false
                utteranceBuf.removeAll(keepingCapacity: continuousMode)
                rollingPeakRms = 0
                trailingSilenceSamples = 0
                speechActiveSamples = 0
                preRollFilled = 0

                if let seg = readySegment {
                    DispatchQueue.main.async { [weak self] in
                        self?.onSpeechSegmentReady?(seg)
                    }
                }

                if !continuousMode {
                    stopEngineOnQueue()
                    DispatchQueue.main.async { [weak self] in
                        self?.onAudioLevel?(0.0, false)
                        self?.onSingleTurnFinished?()
                    }
                    return
                }
            }
        }

        let currentInSpeech = inSpeech
        DispatchQueue.main.async { [weak self] in
            self?.onAudioLevel?(uiLevel, currentInSpeech)
        }
    }
}
