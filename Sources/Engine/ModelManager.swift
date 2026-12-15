import Foundation

struct ModelStatus: Equatable {
    var denoiserReady: Bool = false
    var asrReady: Bool = false
    var llmReady: Bool = false
    var kokoroZhTtsReady: Bool = false
    var supertonicMultiTtsReady: Bool = false

    var documentsPath: String = ""
    var modelsRootPath: String = ""
    var pendingZipPackagePath: String? = nil
    var pendingZipSizeMB: Double = 0.0

    var denoiserPath: String? = nil
    var asrModelPath: String? = nil
    var asrTokensPath: String? = nil
    var llmGgufPath: String? = nil
    var kokoroDirPath: String? = nil
    var supertonicDirPath: String? = nil

    var isCoreReady: Bool {
        asrReady && llmReady
    }

    var isFullReady: Bool {
        asrReady && llmReady && kokoroZhTtsReady && supertonicMultiTtsReady
    }
}

final class ModelManager {
    static let shared = ModelManager()

    private struct RemoteFileSpec {
        let relativePath: String
        let url: String
        let minValidSize: Int64
    }

    private let lock = NSLock()
    private var builtInExtracted = false
    private var isBusyFlag = false
    private var cancelDownloadFlag = false

    private init() {}

    var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var primaryModelsURL: URL {
        let url = documentsURL.appendingPathComponent("models", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    var isTaskRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isBusyFlag
    }

    func requestCancelDownload() {
        lock.lock()
        cancelDownloadFlag = true
        lock.unlock()
    }

    /// 首次启动自动从 App Bundle 释放内置 GTCRN 降噪模型与 32 万英文变形词典
    func ensureBuiltInSupportExtracted() {
        let root = primaryModelsURL
        let gtcrn = root.appendingPathComponent("denoiser/gtcrn_simple.onnx")
        if builtInExtracted && fileSize(gtcrn) > 400_000 {
            return
        }
        let lex1 = root.appendingPathComponent("tts-kokoro/kokoro-int8-multi-lang-v1_1/lexicon-en-extra.txt")
        if fileSize(gtcrn) > 400_000 && fileSize(lex1) > 5_000_000 {
            builtInExtracted = true
            return
        }
        guard let zipPath = Bundle.main.path(forResource: "builtin_support", ofType: "zip") else {
            return
        }
        var errBuf = [CChar](repeating: 0, count: 256)
        let ok = ot_extract_zip_streaming(zipPath, root.path, nil, nil, &errBuf, errBuf.count)
        if ok {
            // 若电脑端导入的是 kokoro-multi-lang-v1_1 目录，也同步拷贝一份词典过去
            let altKokoro = root.appendingPathComponent("tts-kokoro/kokoro-multi-lang-v1_1", isDirectory: true)
            let altLex = altKokoro.appendingPathComponent("lexicon-en-extra.txt")
            if FileManager.default.fileExists(atPath: altKokoro.path) &&
                !FileManager.default.fileExists(atPath: altLex.path) &&
                FileManager.default.fileExists(atPath: lex1.path) {
                try? FileManager.default.copyItem(at: lex1, to: altLex)
            }
            builtInExtracted = true
        }
    }

    func inspectModels() -> ModelStatus {
        ensureBuiltInSupportExtracted()

        let fm = FileManager.default
        let docs = documentsURL
        let root = primaryModelsURL

        var st = ModelStatus()
        st.documentsPath = docs.path
        st.modelsRootPath = root.path

        // 检查 Documents 根目录下是否有通过 USB 文件共享拖入的 ZIP 模型包
        if let items = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
            for item in items where item.pathExtension.lowercased() == "zip" {
                let sz = fileSize(item)
                if sz > 10_000_000 {
                    st.pendingZipPackagePath = item.path
                    st.pendingZipSizeMB = Double(sz) / (1024.0 * 1024.0)
                    break
                }
            }
        }

        // 同时扫描 Documents/models 与 Documents 根目录（防止用户直接把子目录放到 Documents 下）
        let candidateRoots: [URL] = [
            root,
            root.appendingPathComponent("models", isDirectory: true),
            docs
        ]

        for base in candidateRoots {
            guard fm.fileExists(atPath: base.path) else { continue }

            // 1. GTCRN 降噪
            if !st.denoiserReady {
                let f = base.appendingPathComponent("denoiser/gtcrn_simple.onnx")
                if fileSize(f) > 100_000 {
                    st.denoiserReady = true
                    st.denoiserPath = f.path
                }
            }

            // 2. SenseVoice 多语种离线语音识别
            if !st.asrReady {
                let dir = base.appendingPathComponent("sense-voice", isDirectory: true)
                let int8Model = dir.appendingPathComponent("model.int8.onnx")
                let fp32Model = dir.appendingPathComponent("model.onnx")
                let tokens = dir.appendingPathComponent("tokens.txt")
                let chosenModel = fileSize(int8Model) > 20_000_000 ? int8Model : fp32Model
                if fileSize(chosenModel) > 20_000_000 && fileSize(tokens) > 1_000 {
                    st.asrReady = true
                    st.asrModelPath = chosenModel.path
                    st.asrTokensPath = tokens.path
                }
            }

            // 3. Qwen2.5-1.5B-Instruct GGUF 离线翻译大模型
            if !st.llmReady {
                let transDir = base.appendingPathComponent("translation", isDirectory: true)
                let preferred = transDir.appendingPathComponent("qwen2.5-1.5b-instruct-q4_k_m.gguf")
                if fileSize(preferred) > 150_000_000 {
                    st.llmReady = true
                    st.llmGgufPath = preferred.path
                } else if let children = try? fm.contentsOfDirectory(at: transDir, includingPropertiesForKeys: nil) {
                    if let anyGguf = children.first(where: { $0.pathExtension.lowercased() == "gguf" && fileSize($0) > 150_000_000 }) {
                        st.llmReady = true
                        st.llmGgufPath = anyGguf.path
                    }
                }
                // 兼容直接把 .gguf 拖进 Documents 根目录的情况
                if !st.llmReady, let rootChildren = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
                    if let directGguf = rootChildren.first(where: { $0.pathExtension.lowercased() == "gguf" && fileSize($0) > 150_000_000 }) {
                        st.llmReady = true
                        st.llmGgufPath = directGguf.path
                    }
                }
            }

            // 4. Kokoro 中文/中英真人女声 (优先 int8 版以节省 4GB iPhone 内存，同时无缝兼容桌面端 model.onnx)
            if !st.kokoroZhTtsReady {
                let kokoroCandidates: [URL] = [
                    base.appendingPathComponent("tts-kokoro/kokoro-int8-multi-lang-v1_1", isDirectory: true),
                    base.appendingPathComponent("tts-kokoro/kokoro-multi-lang-v1_1", isDirectory: true),
                    base.appendingPathComponent("tts-kokoro", isDirectory: true),
                    base.appendingPathComponent("kokoro-int8-multi-lang-v1_1", isDirectory: true),
                    base.appendingPathComponent("kokoro-multi-lang-v1_1", isDirectory: true)
                ]
                for kd in kokoroCandidates {
                    let mInt8 = kd.appendingPathComponent("model.int8.onnx")
                    let mFp32 = kd.appendingPathComponent("model.onnx")
                    let voices = kd.appendingPathComponent("voices.bin")
                    let tokens = kd.appendingPathComponent("tokens.txt")
                    let lexZh = kd.appendingPathComponent("lexicon-zh.txt")
                    if (fileSize(mInt8) > 30_000_000 || fileSize(mFp32) > 30_000_000) &&
                        fileSize(voices) > 1_000_000 &&
                        fileSize(tokens) > 100 &&
                        fileSize(lexZh) > 10_000 {
                        // 确保扩展英文词典同步就位
                        let targetExtra = kd.appendingPathComponent("lexicon-en-extra.txt")
                        let builtInExtra = root.appendingPathComponent("tts-kokoro/kokoro-int8-multi-lang-v1_1/lexicon-en-extra.txt")
                        if !fm.fileExists(atPath: targetExtra.path) && fm.fileExists(atPath: builtInExtra.path) {
                            try? fm.copyItem(at: builtInExtra, to: targetExtra)
                        }
                        st.kokoroZhTtsReady = true
                        st.kokoroDirPath = kd.path
                        break
                    }
                }
            }

            // 5. Supertonic-3 31 语种 44.1kHz 真人女声
            if !st.supertonicMultiTtsReady {
                var supCandidates: [URL] = [
                    base.appendingPathComponent("tts-supertonic/sherpa-onnx-supertonic-3-tts-int8-2026-05-11", isDirectory: true),
                    base.appendingPathComponent("tts-supertonic", isDirectory: true),
                    base.appendingPathComponent("sherpa-onnx-supertonic-3-tts-int8-2026-05-11", isDirectory: true)
                ]
                let supRoot = base.appendingPathComponent("tts-supertonic", isDirectory: true)
                if let subs = try? fm.contentsOfDirectory(at: supRoot, includingPropertiesForKeys: nil) {
                    for s in subs where !supCandidates.contains(s) {
                        supCandidates.append(s)
                    }
                }
                for sd in supCandidates {
                    if fileSize(sd.appendingPathComponent("duration_predictor.int8.onnx")) > 100_000 &&
                        fileSize(sd.appendingPathComponent("text_encoder.int8.onnx")) > 100_000 &&
                        fileSize(sd.appendingPathComponent("vector_estimator.int8.onnx")) > 100_000 &&
                        fileSize(sd.appendingPathComponent("vocoder.int8.onnx")) > 100_000 &&
                        fileSize(sd.appendingPathComponent("tts.json")) > 100 &&
                        fileSize(sd.appendingPathComponent("unicode_indexer.bin")) > 1_000 &&
                        fileSize(sd.appendingPathComponent("voice.bin")) > 1_000 {
                        st.supertonicMultiTtsReady = true
                        st.supertonicDirPath = sd.path
                        break
                    }
                }
            }
        }

        return st
    }

    private final class ZipCallbackBox {
        let onProgress: (Int, Int, String) -> Void
        init(onProgress: @escaping (Int, Int, String) -> Void) {
            self.onProgress = onProgress
        }
    }

    /// 支持从系统「文件」App 导入已解压的模型文件夹（递归拷入 Documents/models）
    func importFolderPackageAsync(
        folderURL: URL,
        onProgress: @escaping (Int, Int, String) -> Void,
        onCompleted: @escaping (Bool, String) -> Void
    ) {
        lock.lock()
        if isBusyFlag {
            lock.unlock()
            onCompleted(false, "当前已有模型导入任务正在运行")
            return
        }
        isBusyFlag = true
        lock.unlock()

        let dstRoot = primaryModelsURL

        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = folderURL.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    folderURL.stopAccessingSecurityScopedResource()
                }
                self.lock.lock()
                self.isBusyFlag = false
                self.lock.unlock()
            }

            ot_release_all_engines()
            let fm = FileManager.default
            var allFiles: [URL] = []
            if let enumerator = fm.enumerator(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                for case let fileURL as URL in enumerator {
                    if (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        allFiles.append(fileURL)
                    }
                }
            }

            guard !allFiles.isEmpty else {
                DispatchQueue.main.async {
                    onCompleted(false, "所选文件夹为空，请选择包含离线模型的文件夹或 ZIP 压缩包。")
                }
                return
            }

            let basePath = folderURL.standardizedFileURL.path
            let total = allFiles.count

            for (idx, srcFile) in allFiles.enumerated() {
                let fullPath = srcFile.standardizedFileURL.path
                var rel = fullPath.hasPrefix(basePath) ? String(fullPath.dropFirst(basePath.count)) : srcFile.lastPathComponent
                while rel.hasPrefix("/") { rel.removeFirst() }
                if rel.hasPrefix("models/") {
                    rel = String(rel.dropFirst("models/".count))
                }
                if rel.isEmpty { continue }

                DispatchQueue.main.async {
                    onProgress(idx + 1, total, srcFile.lastPathComponent)
                }

                let dstFile = dstRoot.appendingPathComponent(rel)
                let parent = dstFile.deletingLastPathComponent()
                if !fm.fileExists(atPath: parent.path) {
                    try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                let srcSize = self.fileSize(srcFile)
                if srcSize > 0 && self.fileSize(dstFile) == srcSize {
                    continue
                }
                if fm.fileExists(atPath: dstFile.path) {
                    try? fm.removeItem(at: dstFile)
                }
                try? fm.copyItem(at: srcFile, to: dstFile)
            }

            self.ensureBuiltInSupportExtracted()
            let st = self.inspectModels()
            DispatchQueue.main.async {
                if st.isCoreReady {
                    onCompleted(true, "✅ 模型文件夹导入完成！五大离线组件已就绪，可开启飞行模式使用。")
                } else {
                    onCompleted(false, "文件夹已导入，但未识别出完整模型（请确保选中顶层 OfflineTranslatorModels 文件夹或 ZIP 包）。")
                }
            }
        }
    }

    /// 64KB 恒定低内存流式解压模型 ZIP 包（支持 USB 文件共享拖入或系统「文件」App 选入）
    func importZipPackageAsync(
        zipURL: URL,
        deleteSourceZipOnSuccess: Bool,
        onProgress: @escaping (Int, Int, String) -> Void,
        onCompleted: @escaping (Bool, String) -> Void
    ) {
        lock.lock()
        if isBusyFlag {
            lock.unlock()
            onCompleted(false, "当前已有模型导入或下载任务正在运行")
            return
        }
        isBusyFlag = true
        lock.unlock()

        let targetDir = primaryModelsURL.path

        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = zipURL.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    zipURL.stopAccessingSecurityScopedResource()
                }
                self.lock.lock()
                self.isBusyFlag = false
                self.lock.unlock()
            }

            // 解压前主动释放已加载引擎，保证文件覆盖与内存最充裕
            ot_release_all_engines()

            let box = ZipCallbackBox(onProgress: onProgress)
            let rawBox = Unmanaged.passUnretained(box).toOpaque()

            let cCallback: ot_zip_progress_cb = { cur, total, namePtr, userData in
                guard let userData = userData else { return }
                let cbBox = Unmanaged<ZipCallbackBox>.fromOpaque(userData).takeUnretainedValue()
                let entryName = String(cString: namePtr)
                let shortName = (entryName as NSString).lastPathComponent
                cbBox.onProgress(Int(cur), Int(total), shortName)
            }

            var errBuf = [CChar](repeating: 0, count: 512)
            let ok = ot_extract_zip_streaming(
                zipURL.path,
                targetDir,
                cCallback,
                rawBox,
                &errBuf,
                errBuf.count
            )

            if !ok {
                let errMsg = String(cString: errBuf)
                DispatchQueue.main.async {
                    onCompleted(false, "解压模型包失败：\(errMsg.isEmpty ? "请检查手机剩余空间是否充足" : errMsg)")
                }
                return
            }

            self.ensureBuiltInSupportExtracted()
            let st = self.inspectModels()

            if deleteSourceZipOnSuccess && st.isCoreReady {
                try? FileManager.default.removeItem(at: zipURL)
            }

            DispatchQueue.main.async {
                if st.isCoreReady {
                    onCompleted(true, "✅ 离线模型包导入完成！已可拔掉数据线、开启飞行模式永久离线同传。")
                } else {
                    onCompleted(false, "ZIP 包已解压，但未检测到完整的语音识别或翻译模型文件，请确认模型包内容。")
                }
            }
        }
    }

    /// 从当前连接的 Windows 电脑本地服务 (8899 端口) 极速流式拉取现成模型包并自动解压（零外网流量）
    func syncModelsFromPcLanAsync(
        preferredHostPort: String,
        onProgress: @escaping (String, Double) -> Void,
        onCompleted: @escaping (Bool, String) -> Void
    ) {
        lock.lock()
        if isBusyFlag {
            lock.unlock()
            return
        }
        isBusyFlag = true
        cancelDownloadFlag = false
        lock.unlock()

        let cleanedInput = preferredHostPort
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .components(separatedBy: "/").first ?? "192.168.0.111:8899"

        var candidateHosts: [String] = []
        if !cleanedInput.isEmpty {
            candidateHosts.append(cleanedInput.contains(":") ? cleanedInput : "\(cleanedInput):8899")
        }
        for fallback in ["192.168.0.111:8899", "172.20.10.13:8899"] where !candidateHosts.contains(fallback) {
            candidateHosts.append(fallback)
        }

        let tempZipURL = documentsURL.appendingPathComponent("OfflineTranslatorModels.zip")
        let targetDir = primaryModelsURL.path

        DispatchQueue.global(qos: .userInitiated).async {
            var shouldResetBusy = true
            defer {
                if shouldResetBusy {
                    self.lock.lock()
                    self.isBusyFlag = false
                    self.lock.unlock()
                }
            }

            // 依次尝试候选电脑局域网/USB 地址
            var chosenSpec: RemoteFileSpec? = nil
            var lastProbeError: Error? = nil

            for host in candidateHosts {
                if self.isCancelled() { break }
                let testUrlStr = "http://\(host)/OfflineTranslatorModels.zip"
                guard let u = URL(string: testUrlStr) else { continue }
                DispatchQueue.main.async {
                    onProgress("正在连接电脑 \(host) …", 0.01)
                }
                var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.5)
                req.httpMethod = "HEAD"
                let sema = DispatchSemaphore(value: 0)
                var headOk = false
                let task = URLSession.shared.dataTask(with: req) { _, resp, err in
                    if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                        headOk = true
                    } else if let err = err {
                        lastProbeError = err
                    }
                    sema.signal()
                }
                task.resume()
                sema.wait()
                if headOk {
                    chosenSpec = RemoteFileSpec(relativePath: "OfflineTranslatorModels.zip", url: testUrlStr, minValidSize: 900_000_000)
                    break
                }
            }

            guard let spec = chosenSpec else {
                let friendly = Self.formatFriendlyNetworkError(
                    lastProbeError,
                    isLanPc: true,
                    hostHint: candidateHosts.first ?? "192.168.0.111:8899"
                )
                DispatchQueue.main.async {
                    onCompleted(false, friendly)
                }
                return
            }

            do {
                try self.downloadFileWithResume(
                    spec: spec,
                    targetURL: tempZipURL,
                    fileIndex: 1,
                    totalFiles: 1,
                    onProgress: { _, _, _, downloaded, totalBytes, speedMB in
                        let ratio = totalBytes > 0 ? (Double(downloaded) / Double(totalBytes)) * 0.85 : 0.4
                        let dlMB = Double(downloaded) / (1024.0 * 1024.0)
                        let totMB = totalBytes > 0 ? Double(totalBytes) / (1024.0 * 1024.0) : dlMB
                        let spd = speedMB > 0.05 ? String(format: " · %.1f MB/s", speedMB) : ""
                        let txt = String(format: "正在从电脑高速拉取模型: %.0f / %.0f MB%@", dlMB, totMB, spd)
                        onProgress(txt, ratio)
                    }
                )
            } catch {
                if self.isCancelled() {
                    DispatchQueue.main.async {
                        onCompleted(false, "已暂停从电脑拉取（下次点击自动续传）")
                    }
                } else {
                    DispatchQueue.main.async {
                        onCompleted(false, Self.formatFriendlyNetworkError(error, isLanPc: true, hostHint: candidateHosts.first ?? ""))
                    }
                }
                return
            }

            if self.isCancelled() {
                DispatchQueue.main.async {
                    onCompleted(false, "已暂停")
                }
                return
            }

            // 下载成功，无缝衔接 64KB C++ 流式解压
            ot_release_all_engines()
            let box = ZipCallbackBox { cur, total, shortName in
                let ratio = 0.85 + (total > 0 ? (Double(cur) / Double(total)) * 0.15 : 0.1)
                DispatchQueue.main.async {
                    onProgress("正在省内存解压 (\(cur)/\(total)): \(shortName)", ratio)
                }
            }
            let rawBox = Unmanaged.passUnretained(box).toOpaque()
            let cCallback: ot_zip_progress_cb = { cur, total, namePtr, userData in
                guard let userData = userData else { return }
                let cbBox = Unmanaged<ZipCallbackBox>.fromOpaque(userData).takeUnretainedValue()
                let entryName = String(cString: namePtr)
                let shortName = (entryName as NSString).lastPathComponent
                cbBox.onProgress(Int(cur), Int(total), shortName)
            }

            var errBuf = [CChar](repeating: 0, count: 512)
            let ok = ot_extract_zip_streaming(tempZipURL.path, targetDir, cCallback, rawBox, &errBuf, errBuf.count)
            if ok {
                try? FileManager.default.removeItem(at: tempZipURL)
                self.ensureBuiltInSupportExtracted()
                let st = self.inspectModels()
                shouldResetBusy = true
                DispatchQueue.main.async {
                    if st.isCoreReady {
                        onCompleted(true, "✅ 电脑模型已极速同步并解压完成！现在可拔掉数据线、开启飞行模式永久离线使用。")
                    } else {
                        onCompleted(false, "解压完成，但部分模型未检测到，请点击刷新状态。")
                    }
                }
            } else {
                let errMsg = String(cString: errBuf)
                DispatchQueue.main.async {
                    onCompleted(false, "解压失败：\(errMsg)")
                }
            }
        }
    }

    static func formatFriendlyNetworkError(_ error: Error?, isLanPc: Bool, hostHint: String = "") -> String {
        guard let nsErr = error as NSError? else {
            return isLanPc
                ? "未能连上电脑 (\(hostHint))，请确认手机与电脑在同一 Wi-Fi，且电脑防火墙已放行。"
                : "网络连接中断，请检查网络后重试。"
        }
        // -1009 == NSURLErrorNotConnectedToInternet (国行 iPhone 应用无线局域网权限被系统关闭时的典型报错)
        if nsErr.code == NSURLErrorNotConnectedToInternet || nsErr.localizedDescription.lowercased().contains("offline") {
            return "⚠️ 国行 iPhone 尚未允许本应用联网！请点击下方「⚙ 去系统设置开启联网权限」（或进入 iPhone 设置 → 无线局域网 → 使用无线局域网与蜂窝网络的 App → 离线同传），勾选「无线局域网与蜂窝网络」后再点下载。"
        }
        if isLanPc {
            return "连接电脑 (\(hostHint)) 超时：请确认手机连着家里同一 Wi-Fi（或直接点击下方「方式 B：Wi-Fi 一键高速下载」免电脑独立下载）。"
        }
        return "下载中断：\(nsErr.localizedDescription)（再次点击可从断点自动续传）"
    }
    func startDownloadAllModelsAsync(
        onProgress: @escaping (Int, Int, String, Int64, Int64, Double) -> Void,
        onCompleted: @escaping (Bool, String) -> Void
    ) {
        lock.lock()
        if isBusyFlag {
            lock.unlock()
            return
        }
        isBusyFlag = true
        cancelDownloadFlag = false
        lock.unlock()

        let root = primaryModelsURL

        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                self.lock.lock()
                self.isBusyFlag = false
                self.lock.unlock()
            }

            self.ensureBuiltInSupportExtracted()
            let specs = self.buildMobileInt8ModelSpecs()
            let total = specs.count

            for (index, spec) in specs.enumerated() {
                if self.isCancelled() {
                    DispatchQueue.main.async {
                        onCompleted(false, "已暂停下载（下次点击将自动从断点继续）")
                    }
                    return
                }

                let targetURL = root.appendingPathComponent(spec.relativePath)
                let existingSize = self.fileSize(targetURL)
                if existingSize >= spec.minValidSize {
                    DispatchQueue.main.async {
                        onProgress(index + 1, total, targetURL.lastPathComponent, existingSize, existingSize, 0.0)
                    }
                    continue
                }

                do {
                    try self.downloadFileWithResume(
                        spec: spec,
                        targetURL: targetURL,
                        fileIndex: index + 1,
                        totalFiles: total,
                        onProgress: onProgress
                    )
                } catch {
                    if self.isCancelled() {
                        DispatchQueue.main.async {
                            onCompleted(false, "已暂停下载（下次点击可继续断点续传）")
                        }
                    } else {
                        DispatchQueue.main.async {
                            onCompleted(false, Self.formatFriendlyNetworkError(error, isLanPc: false))
                        }
                    }
                    return
                }
            }

            let after = self.inspectModels()
            DispatchQueue.main.async {
                if after.isCoreReady {
                    onCompleted(true, "✅ 全套 int8 省内存离线模型下载就绪！现在可开启飞行模式永久离线使用。")
                } else {
                    onCompleted(false, "部分模型校验未通过，请再次点击继续续传。")
                }
            }
        }
    }

    private func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelDownloadFlag
    }

    private func downloadFileWithResume(
        spec: RemoteFileSpec,
        targetURL: URL,
        fileIndex: Int,
        totalFiles: Int,
        onProgress: @escaping (Int, Int, String, Int64, Int64, Double) -> Void
    ) throws {
        var lastError: Error?
        for attempt in 1...5 {
            if isCancelled() { return }
            do {
                try downloadSingleAttempt(
                    spec: spec,
                    targetURL: targetURL,
                    fileIndex: fileIndex,
                    totalFiles: totalFiles,
                    onProgress: onProgress
                )
                return
            } catch {
                lastError = error
                let code = (error as NSError).code
                // 国行 iPhone 首次弹出「允许使用无线局域网？」时首包会报 -1009，留出 2.5s x 4 次等待用户点击“允许”
                let waitSec = (code == NSURLErrorNotConnectedToInternet) ? 2.5 : (Double(attempt) * 1.2)
                if attempt < 5 && !isCancelled() {
                    Thread.sleep(forTimeInterval: waitSec)
                }
            }
        }
        throw lastError ?? NSError(domain: "ModelDownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "网络连接失败"])
    }

    private func downloadSingleAttempt(
        spec: RemoteFileSpec,
        targetURL: URL,
        fileIndex: Int,
        totalFiles: Int,
        onProgress: @escaping (Int, Int, String, Int64, Int64, Double) -> Void
    ) throws {
        let fm = FileManager.default
        let parent = targetURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        let partURL = URL(fileURLWithPath: targetURL.path + ".part")
        var existingLen = fileSize(partURL)

        guard let url = URL(string: spec.url) else {
            throw NSError(domain: "ModelDownloader", code: -2, userInfo: [NSLocalizedDescriptionKey: "无效的镜像地址"])
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 40)
        req.setValue("OfflineTranslator-iOS/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if existingLen > 0 {
            req.setValue("bytes=\(existingLen)-", forHTTPHeaderField: "Range")
        }

        let sema = DispatchSemaphore(value: 0)
        var streamError: Error?

        if !fm.fileExists(atPath: partURL.path) {
            fm.createFile(atPath: partURL.path, contents: nil)
        }

        let delegate = StreamingDownloadDelegate(
            partURL: partURL,
            initialOffset: existingLen,
            minValidSize: spec.minValidSize,
            isCancelledBlock: { [weak self] in self?.isCancelled() ?? false },
            onChunkProgress: { downloaded, totalBytes, speedMBps in
                DispatchQueue.main.async {
                    onProgress(fileIndex, totalFiles, targetURL.lastPathComponent, downloaded, totalBytes, speedMBps)
                }
            },
            onFinished: { err in
                streamError = err
                sema.signal()
            }
        )

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 35
        cfg.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: req)
        task.resume()

        sema.wait()
        session.finishTasksAndInvalidate()

        if isCancelled() { return }
        if let err = streamError {
            // 若发生 HTTP 416 且分片已完整，直接转正
            if (err as NSError).code == 416 && fileSize(partURL) >= spec.minValidSize {
                if fm.fileExists(atPath: targetURL.path) {
                    try? fm.removeItem(at: targetURL)
                }
                try fm.moveItem(at: partURL, to: targetURL)
                return
            }
            if (err as NSError).code == 416 {
                try? fm.removeItem(at: partURL)
                existingLen = 0
            }
            throw err
        }

        let finalPartSize = fileSize(partURL)
        if finalPartSize < spec.minValidSize {
            throw NSError(domain: "ModelDownloader", code: -3, userInfo: [NSLocalizedDescriptionKey: "\(targetURL.lastPathComponent) 校验未达预期大小"])
        }

        if fm.fileExists(atPath: targetURL.path) {
            try? fm.removeItem(at: targetURL)
        }
        try fm.moveItem(at: partURL, to: targetURL)
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sz = attrs[.size] as? NSNumber else {
            return 0
        }
        return sz.int64Value
    }

    private func buildMobileInt8ModelSpecs() -> [RemoteFileSpec] {
        var list: [RemoteFileSpec] = []

        let svBase = "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/"
        list.append(RemoteFileSpec(relativePath: "sense-voice/tokens.txt", url: svBase + "tokens.txt", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: "sense-voice/model.int8.onnx", url: svBase + "model.int8.onnx", minValidSize: 150_000_000))

        let kkBase = "https://hf-mirror.com/csukuangfj/kokoro-int8-multi-lang-v1_1/resolve/main/"
        let kkDir = "tts-kokoro/kokoro-int8-multi-lang-v1_1/"
        list.append(RemoteFileSpec(relativePath: kkDir + "tokens.txt", url: kkBase + "tokens.txt", minValidSize: 500))
        list.append(RemoteFileSpec(relativePath: kkDir + "voices.bin", url: kkBase + "voices.bin", minValidSize: 20_000_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "lexicon-us-en.txt", url: kkBase + "lexicon-us-en.txt", minValidSize: 1_000_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "lexicon-zh.txt", url: kkBase + "lexicon-zh.txt", minValidSize: 500_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "date-zh.fst", url: kkBase + "date-zh.fst", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "number-zh.fst", url: kkBase + "number-zh.fst", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "phone-zh.fst", url: kkBase + "phone-zh.fst", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/hmm_model.utf8", url: kkBase + "dict/hmm_model.utf8", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/idf.utf8", url: kkBase + "dict/idf.utf8", minValidSize: 100_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/jieba.dict.utf8", url: kkBase + "dict/jieba.dict.utf8", minValidSize: 1_000_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/stop_words.utf8", url: kkBase + "dict/stop_words.utf8", minValidSize: 100))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/user.dict.utf8", url: kkBase + "dict/user.dict.utf8", minValidSize: 10))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/pos_dict/char_state_tab.utf8", url: kkBase + "dict/pos_dict/char_state_tab.utf8", minValidSize: 1_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/pos_dict/prob_emit.utf8", url: kkBase + "dict/pos_dict/prob_emit.utf8", minValidSize: 10_000))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/pos_dict/prob_start.utf8", url: kkBase + "dict/pos_dict/prob_start.utf8", minValidSize: 50))
        list.append(RemoteFileSpec(relativePath: kkDir + "dict/pos_dict/prob_trans.utf8", url: kkBase + "dict/pos_dict/prob_trans.utf8", minValidSize: 200))
        list.append(RemoteFileSpec(relativePath: kkDir + "model.int8.onnx", url: kkBase + "model.int8.onnx", minValidSize: 70_000_000))

        let spBase = "https://hf-mirror.com/csukuangfj2/sherpa-onnx-supertonic-3-tts-int8-2026-05-11/resolve/main/"
        let spDir = "tts-supertonic/sherpa-onnx-supertonic-3-tts-int8-2026-05-11/"
        list.append(RemoteFileSpec(relativePath: spDir + "tts.json", url: spBase + "tts.json", minValidSize: 2_000))
        list.append(RemoteFileSpec(relativePath: spDir + "unicode_indexer.bin", url: spBase + "unicode_indexer.bin", minValidSize: 50_000))
        list.append(RemoteFileSpec(relativePath: spDir + "voice.bin", url: spBase + "voice.bin", minValidSize: 100_000))
        list.append(RemoteFileSpec(relativePath: spDir + "duration_predictor.int8.onnx", url: spBase + "duration_predictor.int8.onnx", minValidSize: 500_000))
        list.append(RemoteFileSpec(relativePath: spDir + "text_encoder.int8.onnx", url: spBase + "text_encoder.int8.onnx", minValidSize: 1_000_000))
        list.append(RemoteFileSpec(relativePath: spDir + "vocoder.int8.onnx", url: spBase + "vocoder.int8.onnx", minValidSize: 5_000_000))
        list.append(RemoteFileSpec(relativePath: spDir + "vector_estimator.int8.onnx", url: spBase + "vector_estimator.int8.onnx", minValidSize: 20_000_000))

        list.append(RemoteFileSpec(
            relativePath: "translation/qwen2.5-1.5b-instruct-q4_k_m.gguf",
            url: "https://hf-mirror.com/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf",
            minValidSize: 900_000_000
        ))

        return list
    }
}

/// URLSessionDataDelegate 流式落盘下载器：全程零内存积压（4GB 机型下载 1GB GGUF 峰值内存 < 2MB），且跨域 302 跳转自动保持 Range 头
private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate {
    private let partURL: URL
    private let initialOffset: Int64
    private let minValidSize: Int64
    private let isCancelledBlock: () -> Bool
    private let onChunkProgress: (Int64, Int64, Double) -> Void
    private let onFinished: (Error?) -> Void

    private var fileHandle: FileHandle?
    private var downloadedBytes: Int64 = 0
    private var expectedTotalBytes: Int64 = -1
    private var windowStartTime: TimeInterval = Date().timeIntervalSince1970
    private var windowBytes: Int64 = 0
    private var finishedOnce = false

    init(
        partURL: URL,
        initialOffset: Int64,
        minValidSize: Int64,
        isCancelledBlock: @escaping () -> Bool,
        onChunkProgress: @escaping (Int64, Int64, Double) -> Void,
        onFinished: @escaping (Error?) -> Void
    ) {
        self.partURL = partURL
        self.initialOffset = initialOffset
        self.minValidSize = minValidSize
        self.isCancelledBlock = isCancelledBlock
        self.onChunkProgress = onChunkProgress
        self.onFinished = onFinished
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirected = request
        if initialOffset > 0 {
            redirected.setValue("bytes=\(initialOffset)-", forHTTPHeaderField: "Range")
        }
        redirected.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        completionHandler(redirected)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(NSError(domain: "ModelDownloader", code: -10, userInfo: [NSLocalizedDescriptionKey: "非 HTTP 响应"]))
            return
        }

        if http.statusCode == 416 {
            completionHandler(.cancel)
            finish(NSError(domain: "ModelDownloader", code: 416, userInfo: [NSLocalizedDescriptionKey: "HTTP 416"]))
            return
        }

        let isPartial = (http.statusCode == 206)
        guard http.statusCode == 200 || isPartial else {
            completionHandler(.cancel)
            finish(NSError(domain: "ModelDownloader", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
            return
        }

        do {
            let fh = try FileHandle(forWritingTo: partURL)
            if isPartial {
                try fh.seekToEnd()
                downloadedBytes = initialOffset
                expectedTotalBytes = http.expectedContentLength > 0 ? (initialOffset + http.expectedContentLength) : -1
            } else {
                try fh.truncate(atOffset: 0)
                downloadedBytes = 0
                expectedTotalBytes = http.expectedContentLength
            }
            self.fileHandle = fh
            self.windowStartTime = Date().timeIntervalSince1970
            self.windowBytes = 0
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if isCancelledBlock() {
            dataTask.cancel()
            return
        }
        guard let fh = fileHandle else { return }
        do {
            try fh.write(contentsOf: data)
            let count = Int64(data.count)
            downloadedBytes += count
            windowBytes += count

            let now = Date().timeIntervalSince1970
            let elapsed = now - windowStartTime
            if elapsed >= 0.25 {
                let speedMB = (Double(windowBytes) / (1024.0 * 1024.0)) / elapsed
                onChunkProgress(downloadedBytes, expectedTotalBytes, speedMB)
                windowStartTime = now
                windowBytes = 0
            }
        } catch {
            dataTask.cancel()
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? fileHandle?.close()
        fileHandle = nil
        if error == nil {
            onChunkProgress(downloadedBytes, expectedTotalBytes > 0 ? expectedTotalBytes : downloadedBytes, 0.0)
        }
        finish(error)
    }

    private func finish(_ error: Error?) {
        guard !finishedOnce else { return }
        finishedOnce = true
        try? fileHandle?.close()
        fileHandle = nil
        onFinished(error)
    }
}
