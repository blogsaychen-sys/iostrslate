import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - 全局视觉主题与毛玻璃卡片样式

private enum AppTheme {
    static let bgGradient = LinearGradient(
        colors: [
            Color(red: 0.04, green: 0.07, blue: 0.14),
            Color(red: 0.03, green: 0.05, blue: 0.09),
            Color(red: 0.02, green: 0.03, blue: 0.06)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardFill = Color(red: 0.09, green: 0.13, blue: 0.21).opacity(0.92)
    static let cardElevatedFill = Color(red: 0.11, green: 0.17, blue: 0.28).opacity(0.95)
    static let cardBorder = LinearGradient(
        colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let primaryAccent = Color(red: 0.22, green: 0.78, blue: 1.0)
    static let primaryGradient = LinearGradient(
        colors: [Color(red: 0.10, green: 0.56, blue: 0.98), Color(red: 0.16, green: 0.76, blue: 0.96)],
        startPoint: .leading,
        endPoint: .trailing
    )
    static let emeraldGradient = LinearGradient(
        colors: [Color(red: 0.08, green: 0.65, blue: 0.48), Color(red: 0.15, green: 0.78, blue: 0.58)],
        startPoint: .leading,
        endPoint: .trailing
    )
    static let dangerGradient = LinearGradient(
        colors: [Color(red: 0.92, green: 0.24, blue: 0.32), Color(red: 0.82, green: 0.16, blue: 0.26)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

private struct GlassCardModifier: ViewModifier {
    var elevated: Bool = false
    var highlightBorder: Bool = false
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(elevated ? AppTheme.cardElevatedFill : AppTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        highlightBorder
                            ? LinearGradient(colors: [AppTheme.primaryAccent, Color.cyan.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : AppTheme.cardBorder,
                        lineWidth: highlightBorder ? 1.4 : 1.0
                    )
            )
            .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 5)
    }
}

private extension View {
    func glassCard(elevated: Bool = false, highlight: Bool = false, radius: CGFloat = 18) -> some View {
        modifier(GlassCardModifier(elevated: elevated, highlightBorder: highlight, cornerRadius: radius))
    }
}

// MARK: - 根标签容器 (100% 铺满全面屏)

struct MainTabView: View {
    @EnvironmentObject var vm: TranslationViewModel
    @State private var selectedTab: Int = 0

    init() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        tabAppearance.backgroundColor = UIColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 0.88)
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppTheme.bgGradient.ignoresSafeArea()

            TabView(selection: $selectedTab) {
                LiveSimultaneousView(switchToModelsTab: { selectedTab = 2 })
                    .tabItem {
                        Label("实时同传", systemImage: "waveform.circle.fill")
                    }
                    .tag(0)

                FaceToFaceDialogView()
                    .tabItem {
                        Label("面对面对话", systemImage: "person.2.wave.2.fill")
                    }
                    .tag(1)

                TextAndModelsView()
                    .tabItem {
                        Label("文本 & 模型", systemImage: "sparkles.rectangle.stack.fill")
                    }
                    .tag(2)
            }
            .tint(AppTheme.primaryAccent)

            if let toast = vm.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(AppTheme.primaryAccent)
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(
                    Capsule()
                        .fill(Color(red: 0.10, green: 0.15, blue: 0.25).opacity(0.97))
                        .overlay(Capsule().stroke(AppTheme.primaryAccent.opacity(0.45), lineWidth: 1))
                )
                .shadow(color: .black.opacity(0.4), radius: 12, x: 0, y: 6)
                .padding(.top, 8)
                .padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(99)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.22), value: vm.toastMessage)
    }
}

// MARK: - Tab 1: 🌐 实时同传 (全面屏旗舰工作台)

struct LiveSimultaneousView: View {
    @EnvironmentObject var vm: TranslationViewModel
    var switchToModelsTab: () -> Void
    @State private var showVoiceSettings = false

    var body: some View {
        ZStack {
            AppTheme.bgGradient.ignoresSafeArea()

            VStack(spacing: 12) {
                // 1. 顶部品牌与实时电平状态卡片
                topHeaderAndMeterCard

                // 2. 语种与音色设置条
                controlsToolbar

                if showVoiceSettings {
                    voiceAndVadDrawer
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }

                // 3. 实时流式双语字幕核心舞台
                liveStageCard

                // 4. 双语同传历史时间轴
                historyTimelineSection

                // 5. 底部悬浮大触控栏
                bottomControlDock
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }

    private var topHeaderAndMeterCard: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill((vm.sessionMode == .continuousLive ? Color.green : AppTheme.primaryAccent).opacity(0.2))
                        .frame(width: 28, height: 28)
                    Circle()
                        .fill(vm.sessionMode == .continuousLive ? Color.green : (vm.modelStatus.isCoreReady ? AppTheme.primaryAccent : Color.orange))
                        .frame(width: 10, height: 10)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("离线实时同传")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                        Text("v2.0")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.black)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(AppTheme.primaryAccent))
                    }
                    Text(vm.statusBannerText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 10))
                    Text("\(vm.availableSafeMemoryMB) MB")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .foregroundColor(vm.availableSafeMemoryMB > 300 ? Color(red: 0.35, green: 0.95, blue: 0.68) : Color.orange)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.07)))
            }

            // 声波动态能量条
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.07))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: vm.isInSpeech
                                    ? [Color(red: 0.16, green: 0.90, blue: 0.62), AppTheme.primaryAccent]
                                    : [AppTheme.primaryAccent.opacity(0.6), Color.cyan.opacity(0.4)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, geo.size.width * CGFloat(min(1.0, max(0.0, vm.audioLevel)))))
                        .animation(.linear(duration: 0.06), value: vm.audioLevel)
                }
            }
            .frame(height: 6)

            if !vm.modelStatus.isCoreReady {
                Button(action: switchToModelsTab) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("离线模型尚未就绪，点击前往一键启用")
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.orange))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassCard(radius: 16)
    }

    private var controlsToolbar: some View {
        HStack(spacing: 10) {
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
                HStack(spacing: 6) {
                    Image(systemName: "globe.asia.australia.fill")
                        .font(.system(size: 14))
                        .foregroundColor(AppTheme.primaryAccent)
                    Text(currentTargetTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .glassCard(elevated: true, radius: 12)
            }

            Spacer(minLength: 4)

            Button(action: { vm.femaleTtsEnabled.toggle() }) {
                HStack(spacing: 5) {
                    Image(systemName: vm.femaleTtsEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 12.5))
                    Text(vm.femaleTtsEnabled ? "女声开" : "静音")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundColor(vm.femaleTtsEnabled ? Color(red: 0.35, green: 0.95, blue: 0.72) : .white.opacity(0.55))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .glassCard(radius: 12)
            }

            Button(action: { withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { showVoiceSettings.toggle() } }) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(showVoiceSettings ? .black : AppTheme.primaryAccent)
                    .frame(width: 38, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(showVoiceSettings ? AppTheme.primaryAccent : Color.white.opacity(0.08))
                    )
            }
        }
    }

    private var voiceAndVadDrawer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("女声音色")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))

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
                    HStack(spacing: 4) {
                        Text(OfflineTtsPlayerService.findVoiceOption(vm.femaleVoiceId).displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10))
                    }
                    .foregroundColor(AppTheme.primaryAccent)
                }

                Spacer()

                Button(action: { vm.previewVoice() }) {
                    Label("试听", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(AppTheme.primaryAccent))
                }
            }

            HStack(spacing: 10) {
                Text(String(format: "播报语速 %.2fx", vm.femaleTtsSpeed))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .frame(width: 105, alignment: .leading)
                Slider(value: $vm.femaleTtsSpeed, in: 0.80...1.40, step: 0.05)
                    .tint(AppTheme.primaryAccent)
            }

            HStack(spacing: 8) {
                Text("断句灵敏度")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))
                Spacer()
                vadChip(title: "快节奏 0.58s", ms: 580)
                vadChip(title: "标准 0.88s", ms: 880)
                vadChip(title: "长句 1.25s", ms: 1250)
            }
        }
        .padding(14)
        .glassCard(elevated: true, radius: 16)
    }

    private func vadChip(title: String, ms: Int) -> some View {
        let selected = abs(vm.vadPauseSplitMs - ms) < 120
        return Button(action: { vm.vadPauseSplitMs = ms }) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .bold : .medium))
                .foregroundColor(selected ? .black : .white.opacity(0.8))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(selected ? AppTheme.primaryAccent : Color.white.opacity(0.08))
                )
        }
    }

    private var liveStageCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("识别原文")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.07)))

                Spacer()

                if !vm.liveTranslatedText.isEmpty {
                    Button(action: {
                        UIPasteboard.general.string = "\(vm.liveOriginalText)\n\(vm.liveTranslatedText)"
                        vm.showToast("已复制当前双语字幕")
                    }) {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                    }
                }
            }

            Text(vm.liveOriginalText.isEmpty ? "等待开口说话（全程 100% 本地离线识别）…" : vm.liveOriginalText)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(vm.liveOriginalText.isEmpty ? .white.opacity(0.38) : .white.opacity(0.88))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider().background(Color.white.opacity(0.10))

            Button(action: { vm.replayLatest() }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("实时译文")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(AppTheme.primaryAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.primaryAccent.opacity(0.15)))

                        if !vm.liveTranslatedText.isEmpty {
                            Text("轻点译文可随时重读")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.42))
                        }
                        Spacer()
                    }

                    Text(vm.liveTranslatedText.isEmpty
                         ? "点击底部「开始离线实时同传」，译文将在此处毫秒级流式刷新并由真人女声播报"
                         : vm.liveTranslatedText)
                        .font(.system(size: vm.liveTranslatedText.isEmpty ? 14 : 20, weight: .bold))
                        .foregroundColor(vm.liveTranslatedText.isEmpty ? .white.opacity(0.40) : Color(red: 0.44, green: 0.90, blue: 1.0))
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(15)
        .glassCard(elevated: true, highlight: vm.isTranslatingLive || vm.sessionMode == .continuousLive, radius: 18)
    }

    private var historyTimelineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("双语同传记录 (\(vm.history.count))", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.62))
                Spacer()
                if !vm.history.isEmpty {
                    Button(action: { vm.clearHistory() }) {
                        Text("清空记录")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.45))
                    }
                }
            }
            .padding(.horizontal, 2)

            if vm.history.isEmpty {
                VStack(spacing: 8) {
                    Spacer(minLength: 10)
                    Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.system(size: 26))
                        .foregroundColor(.white.opacity(0.20))
                    Text("暂无同传记录 · 开启飞行模式也能随时随地翻译")
                        .font(.system(size: 12.5))
                        .foregroundColor(.white.opacity(0.35))
                    Spacer(minLength: 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassCard(radius: 16)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(vm.history) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(item.timeLabel) · \(item.speakerLabel)")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white.opacity(0.48))
                                    Spacer()
                                    Text("\(item.latencyMs) ms")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.4))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.06)))

                                    Button(action: {
                                        UIPasteboard.general.string = "\(item.originalText)\n\(item.translatedText)"
                                        vm.showToast("已复制该条双语记录")
                                    }) {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 12))
                                            .foregroundColor(.white.opacity(0.55))
                                            .padding(.leading, 4)
                                    }
                                }

                                Text(item.originalText)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(.white.opacity(0.82))

                                Text(item.translatedText)
                                    .font(.system(size: 16.5, weight: .bold))
                                    .foregroundColor(Color(red: 0.45, green: 0.89, blue: 1.0))
                            }
                            .padding(13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(radius: 15)
                            .onTapGesture {
                                vm.replayTranslation(text: item.translatedText, langCode: item.targetLangCode)
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var bottomControlDock: some View {
        HStack(spacing: 12) {
            Button(action: { vm.toggleContinuousLive() }) {
                HStack(spacing: 9) {
                    Image(systemName: vm.sessionMode == .continuousLive ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 22, weight: .bold))
                    Text(vm.sessionMode == .continuousLive ? "停止实时同传" : "开始离线实时同传")
                        .font(.system(size: 16.5, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(vm.sessionMode == .continuousLive ? AppTheme.dangerGradient : AppTheme.primaryGradient)
                )
                .shadow(
                    color: (vm.sessionMode == .continuousLive ? Color.red : Color.cyan).opacity(0.32),
                    radius: 10, x: 0, y: 5
                )
            }

            Button(action: { vm.replayLatest() }) {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .bold))
                    Text("重读")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundColor(AppTheme.primaryAccent)
                .frame(width: 64, height: 52)
                .glassCard(elevated: true, radius: 16)
            }
        }
    }

    private var currentTargetTitle: String {
        OfflineTranslationService.targetLanguageOptions.first(where: { $0.id == vm.targetLangMode })?.title ?? "中 ↔ 英"
    }
}

// MARK: - Tab 2: 🤝 面对面 180° 分屏对话

struct FaceToFaceDialogView: View {
    @EnvironmentObject var vm: TranslationViewModel

    private var latestSelfToPartnerItem: TranscriptItem? {
        vm.history.first(where: { !$0.isPartnerTurn })
    }

    private var latestPartnerToSelfItem: TranscriptItem? {
        vm.history.first(where: { $0.isPartnerTurn })
    }

    var body: some View {
        ZStack {
            AppTheme.bgGradient.ignoresSafeArea()

            VStack(spacing: 12) {
                // 上半屏：外国友人视角（可一键 180° 平顺翻转）
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("PARTNER VIEW", systemImage: "globe")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundColor(AppTheme.primaryAccent)
                        Spacer()
                        Button(action: {
                            let txt = (!vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty)
                                ? vm.liveTranslatedText
                                : (latestSelfToPartnerItem?.translatedText ?? "")
                            vm.replayTranslation(text: txt, langCode: vm.facePartnerLang)
                        }) {
                            Label("Replay", systemImage: "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(AppTheme.primaryAccent))
                        }
                    }

                    Spacer(minLength: 4)

                    Text(partnerDisplayTranslation)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(5)

                    if !partnerDisplayOriginal.isEmpty {
                        Text(partnerDisplayOriginal)
                            .font(.system(size: 13.5))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassCard(elevated: true, highlight: vm.sessionMode == .facePartnerListening, radius: 22)
                .rotationEffect(.degrees(vm.facePartnerFlipped ? 180 : 0))

                // 中央悬浮控制条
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
                        HStack(spacing: 6) {
                            Image(systemName: "person.wave.2.fill")
                                .foregroundColor(AppTheme.primaryAccent)
                            Text(OfflineTranslationService.partnerLanguageOptions.first(where: { $0.id == vm.facePartnerLang })?.title ?? "对方说日语")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(.white)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.6))
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .glassCard(radius: 12)
                    }

                    Spacer()

                    Button(action: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            vm.facePartnerFlipped.toggle()
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(vm.facePartnerFlipped ? "已 180° 倒置" : "正向显示")
                                .font(.system(size: 12.5, weight: .bold))
                        }
                        .foregroundColor(vm.facePartnerFlipped ? .black : AppTheme.primaryAccent)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(vm.facePartnerFlipped ? AppTheme.primaryAccent : Color.white.opacity(0.08))
                        )
                    }
                }

                // 下半屏：我方中文视角
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(vm.statusBannerText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(red: 0.38, green: 0.94, blue: 0.72))
                            .lineLimit(1)
                        Spacer()
                        Button(action: {
                            let txt = (vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty)
                                ? vm.liveTranslatedText
                                : (latestPartnerToSelfItem?.translatedText ?? "")
                            vm.replayTranslation(text: txt, langCode: "zh")
                        }) {
                            Label("重读中文", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(AppTheme.primaryAccent)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                    }

                    Spacer(minLength: 4)

                    Text(selfDisplayTranslation)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(Color(red: 0.42, green: 0.94, blue: 0.74))
                        .lineLimit(5)

                    if !selfDisplayOriginal.isEmpty {
                        Text(selfDisplayOriginal)
                            .font(.system(size: 13.5))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassCard(highlight: vm.sessionMode == .faceSelfListening, radius: 22)

                // 底部双向大按钮
                HStack(spacing: 12) {
                    Button(action: { vm.toggleFaceToFaceTurn(isPartner: false) }) {
                        HStack(spacing: 8) {
                            Image(systemName: vm.sessionMode == .faceSelfListening ? "stop.fill" : "mic.fill")
                                .font(.system(size: 18, weight: .bold))
                            Text(vm.sessionMode == .faceSelfListening ? "点击结束" : "我说中文")
                                .font(.system(size: 16, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(vm.sessionMode == .faceSelfListening ? AppTheme.dangerGradient : AppTheme.primaryGradient)
                        )
                    }

                    Button(action: { vm.toggleFaceToFaceTurn(isPartner: true) }) {
                        HStack(spacing: 8) {
                            Image(systemName: vm.sessionMode == .facePartnerListening ? "stop.fill" : "waveform")
                                .font(.system(size: 18, weight: .bold))
                            Text(vm.sessionMode == .facePartnerListening ? "点击结束" : "对方说外语")
                                .font(.system(size: 16, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(vm.sessionMode == .facePartnerListening ? AppTheme.dangerGradient : AppTheme.emeraldGradient)
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }

    private var partnerDisplayTranslation: String {
        if !vm.isPartnerTurnLive && !vm.liveTranslatedText.isEmpty {
            return vm.liveTranslatedText
        }
        return latestSelfToPartnerItem?.translatedText ?? "将手机平放桌面，点击左下角「我说中文」开口即译。"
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
        return latestPartnerToSelfItem?.translatedText ?? "点击右下角「对方说外语」，自动离线译为中文并朗读。"
    }

    private var selfDisplayOriginal: String {
        if vm.isPartnerTurnLive && !vm.liveOriginalText.isEmpty {
            return vm.liveOriginalText
        }
        return latestPartnerToSelfItem?.originalText ?? ""
    }
}

// MARK: - Tab 3: ⚡ 文本互译 & 离线引擎管理 (无顶部遮挡全面屏版)

struct TextAndModelsView: View {
    @EnvironmentObject var vm: TranslationViewModel
    @State private var showZipFilePicker = false
    @State private var showManageTools = false

    var body: some View {
        ZStack {
            AppTheme.bgGradient.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 自定义安全区内精致大标题（绝不与刘海或卡片重叠）
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("文本互译 & 离线引擎")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundColor(.white)
                            Text("100% 本地神经网络驱动 · 飞行模式零流量")
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.55))
                        }
                        Spacer()
                        Button(action: { vm.refreshModelStatus() }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(AppTheme.primaryAccent)
                                .frame(width: 36, height: 36)
                                .glassCard(radius: 12)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 2)

                    // 1. 离线文本秒译大卡片
                    textTranslateCard

                    // 2. 4GB 机型防闪退内存护盾卡片
                    memoryShieldCard

                    // 3. 五大离线模型状态与导入管理卡片
                    modelEnginesCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .fileImporter(
            isPresented: $showZipFilePicker,
            allowedContentTypes: [UTType.zip, UTType.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                vm.importArchiveOrFolderFromURL(first)
            }
        }
    }

    private var textTranslateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("离线文本秒译 & 女声朗读", systemImage: "bolt.horizontal.circle.fill")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: {
                    if let str = UIPasteboard.general.string {
                        vm.manualInputText = str
                    }
                }) {
                    Text("粘贴")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(AppTheme.primaryAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AppTheme.primaryAccent.opacity(0.14)))
                }

                if !vm.manualInputText.isEmpty {
                    Button(action: {
                        vm.manualInputText = ""
                        vm.manualTranslatedText = ""
                    }) {
                        Text("清空")
                            .font(.system(size: 12.5))
                            .foregroundColor(.white.opacity(0.55))
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.32))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )

                if vm.manualInputText.isEmpty {
                    Text("在此输入或粘贴任意中/英/日/韩/法/德/西/俄语文本，断网秒译并朗读…")
                        .font(.system(size: 13.5))
                        .foregroundColor(.white.opacity(0.32))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                }

                TextEditor(text: $vm.manualInputText)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 14.5))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.clear)
            }
            .frame(height: 96)

            HStack(spacing: 10) {
                Button(action: {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    vm.translateManualText()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                        Text(vm.isManualTranslating ? "正在离线直译…" : "立即离线翻译并朗读")
                            .font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AppTheme.primaryGradient)
                    )
                }
                .disabled(vm.isManualTranslating)

                if !vm.manualTranslatedText.isEmpty {
                    Button(action: {
                        vm.replayTranslation(text: vm.manualTranslatedText, langCode: vm.manualTranslatedLang)
                    }) {
                        Label("重读", systemImage: "speaker.wave.2.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(AppTheme.primaryAccent)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.white.opacity(0.08))
                            )
                    }
                }
            }

            if !vm.manualTranslatedText.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(vm.manualTranslatedText)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 0.44, green: 0.90, blue: 1.0))

                    HStack {
                        Text("推理耗时 \(vm.manualLatencyMs) ms · 本地离线引擎")
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.45))
                        Spacer()
                        Button("复制译文") {
                            UIPasteboard.general.string = vm.manualTranslatedText
                            vm.showToast("已复制译文")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AppTheme.primaryAccent)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.26))
                )
            }
        }
        .padding(16)
        .glassCard(elevated: true, radius: 18)
    }

    private var memoryShieldCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 16))
                    .foregroundColor(Color(red: 0.25, green: 0.92, blue: 0.65))
                Text("4GB 内存防闪退护盾 (\(vm.physicalRamGBText))")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: {
                    ot_trim_memory(0)
                    vm.refreshMemoryStats()
                    vm.showToast("已释放后台空闲语音缓存")
                }) {
                    Text("释放缓存")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AppTheme.primaryAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
            }

            Text("已启用 Clean mmap 零脏页映射与双核女声互斥驻留，当前距离系统内存上限仍有 \(vm.availableSafeMemoryMB) MB 安全余量。")
                .font(.system(size: 12.5))
                .foregroundColor(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .glassCard(radius: 18)
    }

    private var modelEnginesCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("离线神经网络组件看板", systemImage: "cpu.fill")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text(vm.modelStatus.isCoreReady ? "全部就绪" : "待导入")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(vm.modelStatus.isCoreReady ? Color(red: 0.28, green: 0.94, blue: 0.66) : .orange)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(
                            (vm.modelStatus.isCoreReady ? Color.green : Color.orange).opacity(0.15)
                        )
                    )
            }

            VStack(spacing: 9) {
                engineStatusRow(title: "GTCRN 神经网络语音降噪", subtitle: "内置声学抗噪前端", ready: vm.modelStatus.denoiserReady)
                engineStatusRow(title: "SenseVoice 多语种离线识别", subtitle: "中 / 英 / 日 / 韩 / 粤语自动识别", ready: vm.modelStatus.asrReady)
                engineStatusRow(title: "Qwen2.5-1.5B 多语流式直译", subtitle: "Clean mmap 零脏页防闪退引擎", ready: vm.modelStatus.llmReady)
                engineStatusRow(title: "Kokoro v1.1 温婉中文女声", subtitle: "24kHz 真人女声 (含系统女声兜底)", ready: vm.modelStatus.kokoroZhTtsReady)
                engineStatusRow(title: "Supertonic-3 多国真人女声", subtitle: "44.1kHz 日 / 韩 / 英 / 法等 31 语种", ready: vm.modelStatus.supertonicMultiTtsReady)
            }
            .padding(.vertical, 2)

            if let _ = vm.modelStatus.pendingZipPackagePath {
                Button(action: { vm.importDetectedUsbZip() }) {
                    HStack {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                        Text(String(format: "发现待解压模型包 (%.0f MB) · 点击一键解压", vm.modelStatus.pendingZipSizeMB))
                            .font(.system(size: 13.5, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.green))
                }
                .disabled(vm.isImportingOrDownloading)
            }

            if vm.isImportingOrDownloading || !vm.progressDetailText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if vm.isImportingOrDownloading {
                        ProgressView(value: vm.progressFraction)
                            .tint(AppTheme.primaryAccent)
                    }
                    Text(vm.progressDetailText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(AppTheme.primaryAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.28)))
            }

            // 若核心模型已全部就绪，默认折叠导入按钮保持界面清爽；未就绪时自动展开
            if !vm.modelStatus.isCoreReady || showManageTools {
                VStack(spacing: 10) {
                    Button(action: { showZipFilePicker = true }) {
                        HStack {
                            Image(systemName: "folder.fill.badge.plus")
                            Text("从「文件」App 导入模型 (支持 ZIP 或解压文件夹)")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                    }
                    .disabled(vm.isImportingOrDownloading)

                    Button(action: { vm.startOrStopOnlineDownload() }) {
                        HStack {
                            Image(systemName: vm.isImportingOrDownloading ? "pause.circle.fill" : "icloud.and.arrow.down.fill")
                            Text(vm.isImportingOrDownloading ? "暂停下载 (支持断点续传)" : "Wi-Fi 一键下载 / 更新 int8 省内存模型")
                                .font(.system(size: 13.5, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(vm.isImportingOrDownloading ? LinearGradient(colors: [.orange, .orange], startPoint: .leading, endPoint: .trailing) : AppTheme.emeraldGradient)
                        )
                    }

                    Button(action: { vm.openAppSystemSettings() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "gearshape.fill")
                            Text("若无法联网下载：点此去系统设置开启「无线局域网」权限")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.62))
                        .padding(.top, 2)
                    }
                }
            } else {
                Button(action: { withAnimation { showManageTools = true } }) {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath.circle")
                        Text("重新导入或更新离线模型包")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .glassCard(radius: 18)
    }

    private func engineStatusRow(title: String, subtitle: String, ready: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 17))
                .foregroundColor(ready ? Color(red: 0.25, green: 0.92, blue: 0.65) : .orange)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.95))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.48))
            }

            Spacer()

            Text(ready ? "已就绪" : "未安装")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(ready ? Color(red: 0.28, green: 0.94, blue: 0.66) : .white.opacity(0.45))
        }
        .padding(.vertical, 3)
    }
}
