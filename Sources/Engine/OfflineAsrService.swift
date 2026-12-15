import Foundation

enum OfflineAsrService {
    static let sampleRate: Int = 16000
    private static let tagRegex = try? NSRegularExpression(pattern: "<\\|[^|>]+\\|>", options: [])

    static func ensureLoaded() -> Bool {
        let st = ModelManager.shared.inspectModels()
        guard st.asrReady, let modelPath = st.asrModelPath, let tokensPath = st.asrTokensPath else {
            return false
        }
        let threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount)))
        return ot_asr_ensure_loaded(modelPath, tokensPath, st.denoiserPath, threads)
    }

    static func transcribe(samples16k: [Float]) -> String {
        guard samples16k.count >= (sampleRate / 5) else {
            return ""
        }
        guard ensureLoaded() else {
            return ""
        }

        // 1. 80Hz 二阶高通滤波（滤除手持低频震动与空调风噪）
        var filtered = applyHighPass80Hz(samples16k)

        // 2. 峰值与 RMS 快速门限检测
        var peak: Float = 0.0
        var sumSq: Double = 0.0
        for v in filtered {
            let a = abs(v)
            if a > peak { peak = a }
            sumSq += Double(v) * Double(v)
        }
        let rms = Float(sqrt(sumSq / Double(filtered.count)))
        if peak < 0.008 || rms < 0.0022 {
            return ""
        }

        let noisyEnv = isEnvironmentNoisy(filtered)

        // 3. 温和线性增益对齐
        if peak < 0.65 && peak > 0.005 {
            let gain = min(3.8, 0.68 / peak)
            for i in 0..<filtered.count {
                let s = filtered[i] * gain
                filtered[i] = max(-0.98, min(0.98, s))
            }
        }

        let rawPtr: UnsafeMutablePointer<CChar>? = filtered.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return ot_asr_transcribe(base, Int32(buf.count), noisyEnv)
        }
        guard let cStr = rawPtr else { return "" }
        defer { ot_free_cstring(cStr) }

        let rawText = String(cString: cStr)
        let durationSec = Float(samples16k.count) / Float(sampleRate)
        return sanitizeTranscript(rawText, durationSec: durationSec)
    }

    private static func isEnvironmentNoisy(_ samples: [Float]) -> Bool {
        let frameLen = 320 // 20ms @ 16kHz
        let numFrames = samples.count / frameLen
        if numFrames < 6 { return false }

        var frameRms = [Float](repeating: 0, count: numFrames)
        for f in 0..<numFrames {
            let base = f * frameLen
            var sq: Double = 0.0
            for i in 0..<frameLen {
                let v = samples[base + i]
                sq += Double(v) * Double(v)
            }
            frameRms[f] = Float(sqrt(sq / Double(frameLen)))
        }
        frameRms.sort()
        let noiseFloor = frameRms[max(0, (numFrames * 18) / 100)]
        let speechLevel = frameRms[min(numFrames - 1, (numFrames * 88) / 100)]
        return noiseFloor >= 0.019 || (speechLevel / (noiseFloor + 1e-4)) < 3.2
    }

    private static func applyHighPass80Hz(_ input: [Float]) -> [Float] {
        let b0: Float = 0.9780305
        let b1: Float = -1.9560610
        let b2: Float = 0.9780305
        let a1: Float = -1.9555782
        let a2: Float = 0.9565437

        var out = [Float](repeating: 0, count: input.count)
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        for i in 0..<input.count {
            let x0 = input[i]
            let y0 = b0 * x0 + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            out[i] = y0
            x2 = x1
            x1 = x0
            y2 = y1
            y1 = y0
        }
        return out
    }

    private static func sanitizeTranscript(_ raw: String, durationSec: Float) -> String {
        guard !raw.isEmpty else { return "" }
        var cleaned = raw
        if let regex = tagRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        let stripped = cleaned.unicodeScalars.filter { scalar in
            !CharacterSet.punctuationCharacters.contains(scalar) &&
            !CharacterSet.whitespacesAndNewlines.contains(scalar) &&
            !"。，、？！…—·“”‘’（）()[]".unicodeScalars.contains(scalar)
        }
        if stripped.isEmpty { return "" }

        let lower = String(String.UnicodeScalarView(stripped)).lowercased()
        if durationSec < 0.75 {
            if lower == "the" || lower == "thethe" || lower == "a" || lower == "uh" || lower == "um" {
                return ""
            }
        }
        return cleaned
    }
}
