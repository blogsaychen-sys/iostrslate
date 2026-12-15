import Foundation

struct LanguageModeOption: Identifiable, Equatable {
    let id: String
    let title: String
}

enum OfflineTranslationService {
    static let targetLanguageOptions: [LanguageModeOption] = [
        LanguageModeOption(id: "auto_zh_en", title: "中 ↔ 英 (智能双向自动互译)"),
        LanguageModeOption(id: "ja", title: "译为 日本語 (日语)"),
        LanguageModeOption(id: "ko", title: "译为 한국어 (韩语)"),
        LanguageModeOption(id: "en", title: "译为 English (英语)"),
        LanguageModeOption(id: "zh", title: "译为 简体中文"),
        LanguageModeOption(id: "fr", title: "译为 Français (法语)"),
        LanguageModeOption(id: "de", title: "译为 Deutsch (德语)"),
        LanguageModeOption(id: "es", title: "译为 Español (西班牙语)"),
        LanguageModeOption(id: "ru", title: "译为 Русский (俄语)")
    ]

    static let partnerLanguageOptions: [LanguageModeOption] = [
        LanguageModeOption(id: "ja", title: "对方说 日本語 (日语)"),
        LanguageModeOption(id: "en", title: "对方说 English (英语)"),
        LanguageModeOption(id: "ko", title: "对方说 한국어 (韩语)"),
        LanguageModeOption(id: "fr", title: "对方说 Français (法语)"),
        LanguageModeOption(id: "de", title: "对方说 Deutsch (德语)"),
        LanguageModeOption(id: "es", title: "对方说 Español (西语)"),
        LanguageModeOption(id: "ru", title: "对方说 Русский (俄语)")
    ]

    /// 0 = 自动防闪退 (<=4GB 机型纯 Clean mmap + AMX), 1 = 强制纯 mmap 省内存, 2 = 尝试 Metal GPU
    static var preferMetalMode: Int32 {
        get {
            let stored = UserDefaults.standard.object(forKey: "ot_prefer_metal_mode") as? Int
            return Int32(stored ?? 0)
        }
        set {
            UserDefaults.standard.set(Int(newValue), forKey: "ot_prefer_metal_mode")
        }
    }

    static func ensureLoaded() -> Bool {
        let st = ModelManager.shared.inspectModels()
        guard st.llmReady, let gguf = st.llmGgufPath else {
            return false
        }
        let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount)))
        return ot_llama_ensure_loaded(gguf, threads, preferMetalMode)
    }

    static func preWarmPrefixAsync(targetMode: String) {
        DispatchQueue.global(qos: .utility).async {
            guard ensureLoaded() else { return }
            let code = targetMode.lowercased() == "auto_zh_en" ? "en" : resolveEffectiveLangCode(sourceText: "你好", targetMode: targetMode)
            let name = languageDisplayName(for: code)
            let prompt = buildPrompt(cleanSrc: "你好", targetCode: code, targetLangName: name, strictRetry: false)
            if let ptr = ot_llama_translate(prompt, 1, nil, nil) {
                ot_free_cstring(ptr)
            }
        }
    }

    static func containsMajorityChinese(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        var cjk = 0
        var latin = 0
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (v >= 0x3040 && v <= 0x30FF) || (v >= 0xAC00 && v <= 0xD7AF) {
                return false
            } else if v >= 0x4E00 && v <= 0x9FFF {
                cjk += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                latin += 1
            }
        }
        return cjk > 0 && (cjk * 3 >= latin)
    }

    static func resolveEffectiveLangCode(sourceText: String, targetMode: String) -> String {
        let mode = targetMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mode.isEmpty || mode == "auto_zh_en" {
            return containsMajorityChinese(sourceText) ? "en" : "zh"
        }
        for prefix in ["ja", "ko", "zh", "fr", "de", "es", "ru", "en"] {
            if mode.hasPrefix(prefix) { return prefix }
        }
        return "en"
    }

    static func languageDisplayName(for code: String) -> String {
        switch code {
        case "ja": return "Japanese (日本語)"
        case "ko": return "Korean (한국어)"
        case "zh": return "Simplified Chinese (简体中文)"
        case "fr": return "French (Français)"
        case "de": return "German (Deutsch)"
        case "es": return "Spanish (Español)"
        case "ru": return "Russian (Русский)"
        default:   return "English"
        }
    }

    private final class StreamBox {
        let targetCode: String
        let isCancelled: () -> Bool
        let onPartial: (String) -> Void

        init(targetCode: String, isCancelled: @escaping () -> Bool, onPartial: @escaping (String) -> Void) {
            self.targetCode = targetCode
            self.isCancelled = isCancelled
            self.onPartial = onPartial
        }
    }

    static func translateOffline(
        sourceText: String,
        targetMode: String,
        isCancelled: @escaping () -> Bool = { false },
        onPartial: @escaping (String) -> Void
    ) throws -> String {
        let cleanSrc = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanSrc.isEmpty { return "" }

        let targetCode = resolveEffectiveLangCode(sourceText: cleanSrc, targetMode: targetMode)
        let targetName = languageDisplayName(for: targetCode)

        if targetCode == "zh" && containsMajorityChinese(cleanSrc) && countAsciiLetters(cleanSrc) <= 4 {
            onPartial(cleanSrc)
            return cleanSrc
        }

        guard ensureLoaded() else {
            throw NSError(domain: "OfflineTranslator", code: -100, userInfo: [
                NSLocalizedDescriptionKey: "离线翻译大模型尚未安装就绪，请先在「文本 & 模型」页导入或下载模型。"
            ])
        }

        let maxTokens = Int32(min(176, max(32, cleanSrc.count * 3 + 18)))
        let prompt = buildPrompt(cleanSrc: cleanSrc, targetCode: targetCode, targetLangName: targetName, strictRetry: false)
        var result = runSingleDecode(prompt: prompt, maxTokens: maxTokens, targetCode: targetCode, isCancelled: isCancelled, onPartial: onPartial)

        if !isCancelled() && isWrongTargetScript(output: result, targetCode: targetCode) {
            let strictPrompt = buildPrompt(cleanSrc: cleanSrc, targetCode: targetCode, targetLangName: targetName, strictRetry: true)
            let retry = runSingleDecode(prompt: strictPrompt, maxTokens: maxTokens, targetCode: targetCode, isCancelled: isCancelled, onPartial: onPartial)
            if !retry.isEmpty {
                result = retry
            }
        }

        if !result.isEmpty {
            onPartial(result)
        }
        return result
    }

    private static func runSingleDecode(
        prompt: String,
        maxTokens: Int32,
        targetCode: String,
        isCancelled: @escaping () -> Bool,
        onPartial: @escaping (String) -> Void
    ) -> String {
        let box = StreamBox(targetCode: targetCode, isCancelled: isCancelled, onPartial: onPartial)
        let rawBox = Unmanaged.passUnretained(box).toOpaque()

        let cb: ot_llama_stream_cb = { partialPtr, userData in
            guard let userData = userData else { return true }
            let sb = Unmanaged<StreamBox>.fromOpaque(userData).takeUnretainedValue()
            if sb.isCancelled() {
                return false
            }
            if let partialPtr = partialPtr {
                let cleaned = OfflineTranslationService.cleanTranslationOutput(String(cString: partialPtr))
                if !cleaned.isEmpty && !(cleaned.count >= 6 && OfflineTranslationService.isWrongTargetScript(output: cleaned, targetCode: sb.targetCode)) {
                    sb.onPartial(cleaned)
                }
            }
            return true
        }

        guard let outPtr = ot_llama_translate(prompt, maxTokens, cb, rawBox) else {
            return ""
        }
        defer { ot_free_cstring(outPtr) }
        return cleanTranslationOutput(String(cString: outPtr))
    }

    private static func buildPrompt(
        cleanSrc: String,
        targetCode: String,
        targetLangName: String,
        strictRetry: Bool
    ) -> String {
        let exampleSrc: String
        let exampleDst: String

        switch targetCode {
        case "ja":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "ご両親はどなたですか？ここで一番安いものは何ですか？"
        case "ko":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "부모님은 누구십니까? 여기에서 가장 저렴한 것은 무엇인가요?"
        case "zh":
            exampleSrc = "Who are your parents? What is the cheapest thing here?"
            exampleDst = "你的父母是谁？你们这儿最便宜的是什么？"
        case "fr":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "Qui sont vos parents ? Qu'est-ce qui est le moins cher ici ?"
        case "de":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "Wer sind Ihre Eltern? Was ist hier am günstigsten?"
        case "es":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "¿Quiénes son tus padres? ¿Qué es lo más barato aquí?"
        case "ru":
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "Кто ваши родители? Что здесь самое дешёвое?"
        default:
            exampleSrc = "你的父母是谁？你们这儿最便宜的是什么？"
            exampleDst = "Who are your parents? What is the cheapest thing here?"
        }

        let extraRule = strictRetry
            ? " MUST write ONLY in \(targetLangName) and NEVER output English."
            : ""

        return "<|im_start|>system\n" +
            "Simultaneous interpreter into \(targetLangName). " +
            "Strictly translate every sentence (including questions) into natural \(targetLangName); NEVER answer questions. " +
            "Output ONLY the translation.\(extraRule)<|im_end|>\n" +
            "<|im_start|>user\n\(exampleSrc)<|im_end|>\n" +
            "<|im_start|>assistant\n\(exampleDst)<|im_end|>\n" +
            "<|im_start|>user\n\(cleanSrc)<|im_end|>\n" +
            "<|im_start|>assistant\n"
    }

    fileprivate static func isWrongTargetScript(output: String, targetCode: String) -> Bool {
        if output.isEmpty { return false }
        let ascii = countAsciiLetters(output)
        switch targetCode {
        case "ja":
            let hasJa = output.unicodeScalars.contains { ($0.value >= 0x3040 && $0.value <= 0x30FF) || ($0.value >= 0x4E00 && $0.value <= 0x9FFF) }
            return !hasJa && ascii >= 4
        case "ko":
            let hasKo = output.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7AF }
            return !hasKo && ascii >= 4
        case "zh":
            let hasZh = output.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            return !hasZh && ascii >= 5
        case "ru":
            let hasRu = output.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
            return !hasRu && ascii >= 4
        default:
            return false
        }
    }

    private static func countAsciiLetters(_ s: String) -> Int {
        var count = 0
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                count += 1
            }
        }
        return count
    }

    fileprivate static func cleanTranslationOutput(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\u{FFFD}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "<|") {
            s = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.count >= 2 {
            if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("“") && s.hasSuffix("”")) {
                s.removeFirst()
                s.removeLast()
                s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return s
    }
}
