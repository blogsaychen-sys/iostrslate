import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct MainTabView: View {
    @EnvironmentObject var vm: TranslationViewModel
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                LiveSimultaneousView(switchToModelsTab: { selectedTab = 2 })
                    .tabItem {
                        Label("实时同传", systemImage: "waveform.circle.fill")
                    }
                    .tag(0)

                FaceToFaceDialogView(switchToModelsTab: { selectedTab = 2 })
                    .tabItem {
                        Label("面对面对话", systemImage: "person.2.wave.2.fill")
                    }
                    .tag(1)

                TextAndModelsView()
                    .tabItem {
                        Label("文本 & 模型", systemImage: "cpu.fill")
                    }
                    .tag(2)
            }
            .accentColor(Color(red: 0.24, green: 0.68, blue: 1.0))

            if let toast = vm.toastMessage {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        Capsule()
                            .fill(Color(red: 0.12, green: 0.16, blue: 0.24).opacity(0.96))
                            .overlay(Capsule().stroke(Color.cyan.opacity(0.45), lineWidth: 1))
                    )
                    .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
                    .padding(.top, 8)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: vm.toastMessage)
    }
}

// MARK: - Tab 1: 实时同传

struct LiveSimultaneousView: View {
    @EnvironmentObject var vm: TranslationViewModel
    var switchToModelsTab: () -> Void
    @State private var showVoiceSettings = false

    var body: some View {
        NavigationView {
            ZStack {
                Color(red: 0.06, green: 0.08, blue: 0.12).ignoresSafeArea()

                VStack(spacing: 10) {
                    // 顶部离线状态与未安装模型快捷引导
                    statusHeaderCard

                    // 目标语言与音色快捷栏
                    controlsRow

                    if showVoiceSettings {
                        voiceAndVadPanel
                    }

                    // 实时流式双语字幕主卡片
                    liveCaptionCard

                    // 历史双语同传记录列表
                    historyListSection

                    // 底部主控按钮栏
                    bottomActionRow
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var statusHeaderCard: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(vm.sessionMode == .continuousLive ? Color.green : (vm.modelStatus.isCoreReady ? Color.cyan : Color.orange))
                    .frame(width: 9, height: 9)

                Text(vm.statusBannerText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()

                Text("余量 \(vm.availableSafeMemoryMB)MB")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(vm.availableSafeMemoryMB > 320 ? Color.green.opacity(0.9) : Color.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(6)
            }

            // 实时麦克风音量电平条
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(vm.isInSpeech ? Color.green : Color.cyan.opacity(0.7))
                        .frame(width: max(4, geo.size.width * CGFloat(min(1.0, max(0.0, vm.audioLevel)))))
                        .animation(.linear(duration: 0.06), value: vm.audioLevel)
                }
            }
            .frame(height: 5)

            if !vm.modelStatus.isCoreReady {
                Button(action: switchToModelsTab) {
                    HStack {
                        Image(systemName: "arrow.down.doc.fill")
                        Text(vm.modelStatus.pendingZipPackagePath != nil
                             ? "检测到已传入 USB 模型包，点击一键解压启用离线同传"
                             : "尚未导入离线模型，点击前往「文本 & 模型」页一键部署")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.orange)
                    .cornerRadius(8)
                }
            }
        }
        .padding(10)
        .background(Color(red: 0.11, green: 0.14, blue: 0.20))
        .cornerRadius(12)
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(OfflineTranslationService.targetLanguageOptions) { opt in
                    Button(action: { vm.targetLangMode = opt.id }) {
                        HStack {
                            Text(opt.title)
                            if vm.targetLangMode == opt.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 13))
                    Text(currentTargetTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color(red: 0.15, green: 0.22, blue: 0.34))
                .cornerRadius(9)
            }

            Toggle(isOn: $vm.femaleTtsEnabled) {
                Text("女声播报")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
            }
            .toggleStyle(SwitchToggleStyle(tint: .cyan))
            .fixedSize()

            Spacer(minLength: 2)

            Button(action: { withAnimation { showVoiceSettings.toggle() } }) {
                Image(systemName: showVoiceSettings ? "slider.horizontal.3" : "gearshape.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.cyan)
                    .padding(8)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(8)
            }
        }
    }

    private var voiceAndVadPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("女声音色：")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)

                Menu {
                    ForEach(OfflineTtsPlayerService.voiceOptions) { v in
                        Button(action: { vm.femaleVoiceId = v.id }) {
                            HStack {
                                Text(v.displayName)
                                if vm.femaleVoiceId == v.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(OfflineTtsPlayerService.findVoiceOption(vm.femaleVoiceId).displayName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10))
                    }
                    .foregroundColor(.cyan)
                }

                Spacer()

                Button(action: { vm.previewVoice() }) {
                    Text("🔊 试听")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.cyan.opacity(0.3))
                        .cornerRadius(6)
                }
            }

            HStack(spacing: 8) {
                Text(String(format: "语速 %.2fx", vm.femaleTtsSpeed))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.gray)
                    .frame(width: 78, alignment: .leading)
                Slider(value: $vm.femaleTtsSpeed, in: 0.80...1.40, step: 0.05)
                    .accentColor(.cyan)
            }

            HStack(spacing: 6) {
                Text("断句停顿：")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                vadPresetButton(title: "快节奏 0.58s", ms: 580)
                vadPresetButton(title: "标准整句 0.88s", ms: 880)
                vadPresetButton(title: "长句 1.25s", ms: 1250)
            }
        }
        .padding(10)
        .background(Color(red: 0.11, green: 0.14, blue: 0.21))
        .cornerRadius(10)
    }

    private func vadPresetButton(title: String, ms: Int) -> some View {
        let selected = abs(vm.vadPauseSplitMs - ms) < 120
        return Button(action: { vm.vadPauseSplitMs = ms }) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .bold : .regular))
                .foregroundColor(selected ? .black : .white.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(selected ? Color.cyan : Color.white.opacity(0.08))
                .cornerRadius(6)
        }
    }

    private var liveCaptionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(vm.liveOriginalText.isEmpty ? "实时识别原文（断网飞行模式可用）" : vm.liveOriginalText)
                    .font(.system(size: 14))
                    .foregroundColor(vm.liveOriginalText.isEmpty ? .gray : .white.opacity(0.85))
                    .lineLimit(3)
                Spacer()
            }

            Divider().background(Color.white.opacity(0.12))

            Button(action: { vm.replayLatest() }) {
                HStack(alignment: .top) {
                    Text(vm.liveTranslatedText.isEmpty ? "点击下方「开始离线同传」开口说话，此处流式刷新译文（点击任意译文可随时重读）" : vm.liveTranslatedText)
                        .font(.system(size: vm.liveTranslatedText.isEmpty ? 14 : 19, weight: .bold))
                        .foregroundColor(vm.liveTranslatedText.isEmpty ? .gray.opacity(0.8) : Color(red: 0.38, green: 0.86, blue: 1.0))
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                    Spacer()
                }
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 13)
                .fill(Color(red: 0.10, green: 0.15, blue: 0.24))
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(vm.isTranslatingLive ? Color.cyan : Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private var historyListSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("双语同传纪要 (\(vm.history.count)) · 点击卡片重读")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.gray)
                Spacer()
                if !vm.history.isEmpty {
                    Button(action: { vm.clearHistory() }) {
                        Text("清空")
                            .font(.system(size: 12))
                            .foregroundColor(.red.opacity(0.85))
                    }
                }
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(vm.history) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("\(item.timeLabel) · \(item.speakerLabel)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray)
                                Spacer()
                                Text("\(item.latencyMs) ms")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.gray.opacity(0.8))

                                Button(action: {
                                    UIPasteboard.general.string = "\(item.originalText)\n\(item.translatedText)"
                                    vm.showToast("已复制该条双语字幕")
                                }) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 12))
                                        .foregroundColor(.gray)
                                }
                            }

                            Text(item.originalText)
                                .font(.system(size: 13))
                                .foregroundColor(.white.opacity(0.82))

                            Text(item.translatedText)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(Color(red: 0.42, green: 0.88, blue: 1.0))
                        }
                        .padding(10)
                        .background(Color(red: 0.11, green: 0.13, blue: 0.19))
                        .cornerRadius(10)
                        .onTapGesture {
                            vm.replayTranslation(text: item.translatedText, langCode: item.targetLangCode)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var bottomActionRow: some View {
        HStack(spacing: 10) {
            Button(action: { vm.toggleContinuousLive() }) {
                HStack(spacing: 8) {
                    Image(systemName: vm.sessionMode == .continuousLive ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 20))
                    Text(vm.sessionMode == .continuousLive ? "停止实时同传" : "开始离线实时同传")
                        .font(.system(size: 16, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    vm.sessionMode == .continuousLive
                        ? Color.red.opacity(0.88)
                        : Color(red: 0.12, green: 0.54, blue: 0.94)
                )
                .cornerRadius(12)
            }

            Button(action: { vm.replayLatest() }) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                    Text("重读")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.cyan)
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(Color(red: 0.13, green: 0.18, blue: 0.27))
                .cornerRadius(12)
            }
        }
    }

    private var currentTargetTitle: String {
        OfflineTranslationService.targetLanguageOptions.first(where: { $0.id == vm.targetLangMode })?.title ?? "中 ↔ 英"
    }
}

// MARK: - Tab 2: 面对面 180° 分屏对话

struct FaceToFaceDialogView: View {
    @EnvironmentObject var vm: TranslationViewModel
    var switchToModelsTab: () -> Void

    private var latestSelfToPartnerItem: TranscriptItem? {
        vm.history.first(where: { !$0.isPartnerTurn })
    }

    private var latestPartnerToSelfItem: TranscriptItem? {
        vm.history.first(where: { $0.isPartnerTurn })
    }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.07, blue: 0.11).ignoresSafeArea()

            VStack(spacing: 10) {
                // 上半屏：对方外语视角（支持 180° 倒置翻转平放桌面）
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("FOREIGN PARTNER VIEW")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.cyan.opacity(0.8))
                        Spacer()
                        Button(action: {
                            let txt = (!vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty)
                                ? vm.liveTranslatedText
                                : (latestSelfToPartnerItem?.translatedText ?? "")
                            vm.replayTranslation(text: txt, langCode: vm.facePartnerLang)
                        }) {
                            Label("Replay", systemImage: "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.cyan)
                                .cornerRadius(8)
                        }
                    }

                    Spacer(minLength: 4)

                    Text(partnerDisplayTranslation)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(5)

                    Text(partnerDisplayOriginal)
                        .font(.system(size: 13))
                        .foregroundColor(.gray)
                        .lineLimit(2)

                    Spacer(minLength: 4)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.10, green: 0.16, blue: 0.26))
                .cornerRadius(16)
                .rotationEffect(.degrees(vm.facePartnerFlipped ? 180 : 0))

                // 中间控制条：对方语种选择 + 180° 翻转开关
                HStack(spacing: 10) {
                    Menu {
                        ForEach(OfflineTranslationService.partnerLanguageOptions) { opt in
                            Button(action: { vm.facePartnerLang = opt.id }) {
                                HStack {
                                    Text(opt.title)
                                    if vm.facePartnerLang == opt.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.wave.2")
                            Text(OfflineTranslationService.partnerLanguageOptions.first(where: { $0.id == vm.facePartnerLang })?.title ?? "对方说日语")
                                .font(.system(size: 13, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(red: 0.15, green: 0.21, blue: 0.32))
                        .cornerRadius(9)
                    }

                    Spacer()

                    Button(action: { withAnimation { vm.facePartnerFlipped.toggle() } }) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(vm.facePartnerFlipped ? "上半屏已180°倒置" : "上半屏正向显示")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(vm.facePartnerFlipped ? .black : .cyan)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(vm.facePartnerFlipped ? Color.cyan : Color.white.opacity(0.1))
                        .cornerRadius(9)
                    }
                }

                // 下半屏：我方中文视角
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(vm.statusBannerText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.cyan)
                        Spacer()
                        Button(action: {
                            let txt = (vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty)
                                ? vm.liveTranslatedText
                                : (latestPartnerToSelfItem?.translatedText ?? "")
                            vm.replayTranslation(text: txt, langCode: "zh")
                        }) {
                            Text("🔁 重读中文")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.cyan)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.08))
                                .cornerRadius(7)
                        }
                    }

                    Spacer(minLength: 2)

                    Text(selfDisplayTranslation)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(Color(red: 0.45, green: 0.92, blue: 0.72))
                        .lineLimit(4)

                    Text(selfDisplayOriginal)
                        .font(.system(size: 13))
                        .foregroundColor(.gray)
                        .lineLimit(2)

                    Spacer(minLength: 2)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.10, green: 0.14, blue: 0.20))
                .cornerRadius(16)

                // 底部双向说话大按钮
                HStack(spacing: 12) {
                    Button(action: { vm.toggleFaceToFaceTurn(isPartner: false) }) {
                        VStack(spacing: 4) {
                            Image(systemName: vm.sessionMode == .faceSelfListening ? "stop.fill" : "mic.fill")
                                .font(.system(size: 20))
                            Text(vm.sessionMode == .faceSelfListening ? "说完点击结束" : "🎙️ 我说中文")
                                .font(.system(size: 15, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(vm.sessionMode == .faceSelfListening ? Color.red : Color(red: 0.12, green: 0.52, blue: 0.92))
                        .cornerRadius(13)
                    }

                    Button(action: { vm.toggleFaceToFaceTurn(isPartner: true) }) {
                        VStack(spacing: 4) {
                            Image(systemName: vm.sessionMode == .facePartnerListening ? "stop.fill" : "waveform")
                                .font(.system(size: 20))
                            Text(vm.sessionMode == .facePartnerListening ? "说完点击结束" : "🗣️ 对方说外语")
                                .font(.system(size: 15, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(vm.sessionMode == .facePartnerListening ? Color.orange : Color(red: 0.16, green: 0.62, blue: 0.46))
                        .cornerRadius(13)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var partnerDisplayTranslation: String {
        if !vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty {
            return vm.liveTranslatedText
        }
        return latestSelfToPartnerItem?.translatedText ?? "Tap \"🎙️ 我说中文\" to speak — translation appears here for your partner."
    }

    private var partnerDisplayOriginal: String {
        if !vm.isPartnerTurnLive && !vm.liveOriginalText.isEmpty {
            return vm.liveOriginalText
        }
        return latestSelfToPartnerItem?.originalText ?? ""
    }

    private var selfDisplayTranslation: String {
        if vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty {
            return vm.liveTranslatedText
        }
        return latestPartnerToSelfItem?.translatedText ?? "点击右下角「🗣️ 对方说外语」，对方的话将实时离线译成中文并朗读。"
    }

    private var selfDisplayOriginal: String {
        if vm.isPartnerTurnLive && !vm.liveOriginalText.isEmpty {
            return vm.liveOriginalText
        }
        return latestPartnerToSelfItem?.originalText ?? ""
    }
}

// MARK: - Tab 3: 文本离线互译 & 4GB 省内存模型管理

struct TextAndModelsView: View {
    @EnvironmentObject var vm: TranslationViewModel
    @State private var showZipFilePicker = false

    var body: some View {
        NavigationView {
            ZStack {
                Color(red: 0.06, green: 0.08, blue: 0.12).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        textTranslateCard
                        memoryGuardCard
                        modelDeploymentCard
                    }
                    .padding(14)
                }
            }
            .navigationTitle("离线文本互译 & 模型部署")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $showZipFilePicker,
                allowedContentTypes: [UTType.zip],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    vm.importZipFromURL(first, deleteAfterSuccess: false)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var textTranslateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("⚡ 离线文本秒译 & 真人女声朗读")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("粘贴") {
                    if let str = UIPasteboard.general.string {
                        vm.manualInputText = str
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.cyan)

                if !vm.manualInputText.isEmpty {
                    Button("清空") {
                        vm.manualInputText = ""
                        vm.manualTranslatedText = ""
                    }
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                }
            }

            TextEditor(text: $vm.manualInputText)
                .frame(height: 82)
                .padding(6)
                .background(Color.black.opacity(0.32))
                .cornerRadius(8)
                .foregroundColor(.white)

            HStack(spacing: 10) {
                Button(action: {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    vm.translateManualText()
                }) {
                    HStack {
                        Image(systemName: "bolt.fill")
                        Text(vm.isManualTranslating ? "正在离线直译…" : "立即离线翻译并朗读")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.13, green: 0.54, blue: 0.94))
                    .cornerRadius(9)
                }
                .disabled(vm.isManualTranslating)

                if !vm.manualTranslatedText.isEmpty {
                    Button(action: {
                        vm.replayTranslation(text: vm.manualTranslatedText, langCode: vm.manualTranslatedLang)
                    }) {
                        Text("🔁 重读")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(9)
                    }
                }
            }

            if !vm.manualTranslatedText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(vm.manualTranslatedText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(red: 0.42, green: 0.88, blue: 1.0))

                    HStack {
                        Text("耗时 \(vm.manualLatencyMs) ms · 100% 本地推理")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        Spacer()
                        Button("复制译文") {
                            UIPasteboard.general.string = vm.manualTranslatedText
                            vm.showToast("已复制译文")
                        }
                        .font(.system(size: 12))
                        .foregroundColor(.cyan)
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.25))
                .cornerRadius(8)
            }
        }
        .padding(13)
        .background(Color(red: 0.11, green: 0.14, blue: 0.20))
        .cornerRadius(13)
    }

    private var memoryGuardCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundColor(.green)
                Text("iPhone 内存防闪退引擎 (\(vm.physicalRamGBText) 机型)")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("释放缓存") {
                    ot_trim_memory(0)
                    vm.refreshMemoryStats()
                    vm.showToast("已释放后台空闲语音合成缓存")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.cyan)
            }

            Text(vm.isLowRamModeActive
                 ? "已自动启用 4GB 机型专属「Clean mmap 零脏页映射 + 双核女声互斥单驻留」模式，当前可用安全内存余量：\(vm.availableSafeMemoryMB) MB。"
                 : "当前设备内存充裕，可用安全内存余量：\(vm.availableSafeMemoryMB) MB。")
                .font(.system(size: 12))
                .foregroundColor(.gray)
        }
        .padding(13)
        .background(Color(red: 0.10, green: 0.15, blue: 0.19))
        .cornerRadius(13)
    }

    private var modelDeploymentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("📦 四大离线模型就绪看板")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: { vm.refreshModelStatus() }) {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.cyan)
                }
            }

            engineRow(title: "1. GTCRN 离线神经网络语音降噪", ready: vm.modelStatus.denoiserReady, note: "App 内置")
            engineRow(title: "2. SenseVoice 多语种离线识别 (中/英/日/韩/粤)", ready: vm.modelStatus.asrReady, note: "228 MB")
            engineRow(title: "3. Qwen2.5-1.5B-Instruct 多语流式直译大模型", ready: vm.modelStatus.llmReady, note: "1.04 GB · mmap")
            engineRow(title: "4. Kokoro v1.1 温婉中文/中英真人女声 (24kHz)", ready: vm.modelStatus.kokoroZhTtsReady, note: "未安装时系统女声兜底")
            engineRow(title: "5. Supertonic-3 日/韩/英/法 31 国真人女声 (44.1kHz)", ready: vm.modelStatus.supertonicMultiTtsReady, note: "139 MB")

            if let zipPath = vm.modelStatus.pendingZipPackagePath {
                Button(action: { vm.importDetectedUsbZip() }) {
                    HStack {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                        Text(String(format: "检测到已传入 USB 模型包 (%.0f MB) · 点击一键解压", vm.modelStatus.pendingZipSizeMB))
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.green)
                    .cornerRadius(10)
                }
                .disabled(vm.isImportingOrDownloading)
                .accessibilityHint(zipPath)
            }

            if vm.isImportingOrDownloading || !vm.progressDetailText.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    if vm.isImportingOrDownloading {
                        ProgressView(value: vm.progressFraction)
                            .accentColor(.cyan)
                    }
                    Text(vm.progressDetailText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.cyan)
                }
                .padding(8)
                .background(Color.black.opacity(0.28))
                .cornerRadius(8)
            }

            VStack(spacing: 9) {
                Button(action: { showZipFilePicker = true }) {
                    HStack {
                        Image(systemName: "folder.fill.badge.plus")
                        Text("方式 A：从 iPhone「文件」App 选择模型 ZIP 包导入")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color(red: 0.16, green: 0.24, blue: 0.36))
                    .cornerRadius(10)
                }
                .disabled(vm.isImportingOrDownloading)

                Button(action: { vm.startOrStopOnlineDownload() }) {
                    HStack {
                        Image(systemName: vm.isImportingOrDownloading ? "pause.circle.fill" : "icloud.and.arrow.down.fill")
                        Text(vm.isImportingOrDownloading
                             ? "暂停下载 (支持下次断点续传)"
                             : "方式 B：Wi-Fi 一键高速下载全套 int8 省内存模型 (免电脑)")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(vm.isImportingOrDownloading ? Color.orange : Color(red: 0.14, green: 0.56, blue: 0.44))
                    .cornerRadius(10)
                }
            }

            Text("💡 零流量 USB 秒传提示：在 Windows 电脑运行一键打包脚本生成 OfflineTranslatorModels.zip 后，通过 iTunes / Apple Devices / 爱思助手「文件共享 → 离线同传」拖入，上方即会出现绿色一键解压按钮。")
                .font(.system(size: 11))
                .foregroundColor(.gray)
                .padding(.top, 2)
        }
        .padding(13)
        .background(Color(red: 0.11, green: 0.14, blue: 0.20))
        .cornerRadius(13)
    }

    private func engineRow(title: String, ready: Bool, note: String) -> some View {
        HStack {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundColor(ready ? .green : .orange)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
            Spacer()
            Text(ready ? "已就绪" : note)
                .font(.system(size: 11))
                .foregroundColor(ready ? .green : .gray)
        }
    }
}
