import SwiftUI
import AVFoundation

// MARK: - 閱讀模式
//
// 從目前分頁的 WKWebView 萃取正文，以護眼配色呈現，
// 並提供 AVSpeechSynthesizer 朗讀。設定（配色/字體/字級/倍速）
// 以 @AppStorage 持久化，下次開啟沿用。

// MARK: 設定列舉

private enum ReaderTheme: String, CaseIterable {
    case paper   // 紙白
    case sepia   // 米黃
    case dark    // 深灰

    var label: String {
        switch self {
        case .paper: return "紙白"
        case .sepia: return "米黃"
        case .dark: return "深灰"
        }
    }

    var background: Color {
        switch self {
        case .paper: return Color(red: 0.99, green: 0.99, blue: 0.98)
        case .sepia: return Color(red: 0.96, green: 0.91, blue: 0.80)
        case .dark: return Color(red: 0.13, green: 0.13, blue: 0.14)
        }
    }

    var cardBackground: Color {
        switch self {
        case .paper: return Color.white
        case .sepia: return Color(red: 0.98, green: 0.94, blue: 0.85)
        case .dark: return Color(red: 0.19, green: 0.19, blue: 0.21)
        }
    }

    var text: Color {
        switch self {
        case .paper: return Color(red: 0.13, green: 0.13, blue: 0.15)
        case .sepia: return Color(red: 0.28, green: 0.21, blue: 0.12)
        case .dark: return Color(red: 0.90, green: 0.90, blue: 0.92)
        }
    }

    var secondaryText: Color {
        switch self {
        case .paper: return Color(red: 0.45, green: 0.45, blue: 0.48)
        case .sepia: return Color(red: 0.52, green: 0.43, blue: 0.30)
        case .dark: return Color(red: 0.62, green: 0.62, blue: 0.66)
        }
    }

    var accent: Color {
        switch self {
        case .paper: return .indigo
        case .sepia: return Color(red: 0.72, green: 0.42, blue: 0.16)
        case .dark: return .cyan
        }
    }

    var divider: Color {
        text.opacity(0.12)
    }
}

private enum ReaderFont: String, CaseIterable {
    case system  // 系統
    case serif   // 襯線
    case rounded // 圓體

    var label: String {
        switch self {
        case .system: return "系統"
        case .serif: return "襯線"
        case .rounded: return "圓體"
        }
    }

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }
}

// MARK: 朗讀控制器

/// 包裝 AVSpeechSynthesizer：依段落逐句排入佇列，
/// 狀態以 @Published 暴露給畫面（播放/暫停/停止、等化器動畫）。
private final class ReaderSpeechController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum State {
        case idle
        case speaking
        case paused
    }

    @Published private(set) var state: State = .idle

    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// 依文字內容猜語言：中文字夠多用 zh-TW，否則 en-US。
    static func languageCode(for text: String) -> String {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars.prefix(4000) {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                cjk += 1
            case 0x41...0x5A, 0x61...0x7A:
                latin += 1
            default:
                break
            }
        }
        // 中文一字約等於英文數個字母，門檻放寬一點
        return (cjk >= 10 && cjk * 4 >= latin) ? "zh-TW" : "en-US"
    }

    /// multiplier 0.5–2.0；AVSpeechUtteranceDefaultSpeechRate (0.5) 即 1.0 倍。
    func speak(title: String, text: String, rateMultiplier: Double) {
        stop()
        let language = Self.languageCode(for: title + text)
        let voice = AVSpeechSynthesisVoice(language: language)
        let rate = Float(min(
            max(AVSpeechUtteranceDefaultSpeechRate * Float(rateMultiplier),
                AVSpeechUtteranceMinimumSpeechRate),
            AVSpeechUtteranceMaximumSpeechRate))

        activateAudioSession()

        var chunks: [String] = []
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { chunks.append(trimmedTitle) }
        chunks.append(contentsOf: text
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
        guard !chunks.isEmpty else { return }

        for chunk in chunks {
            let utterance = AVSpeechUtterance(string: chunk)
            utterance.voice = voice
            utterance.rate = rate
            utterance.pitchMultiplier = 1.0
            utterance.postUtteranceDelay = 0.25
            synthesizer.speak(utterance)
        }
        state = .speaking
    }

    func pause() {
        guard state == .speaking else { return }
        synthesizer.pauseSpeaking(at: .word)
        state = .paused
    }

    func resume() {
        guard state == .paused else { return }
        synthesizer.continueSpeaking()
        state = .speaking
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        state = .idle
        deactivateAudioSession()
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           didFinish utterance: AVSpeechUtterance) {
        // 佇列裡還有下一段時 isSpeaking 仍為 true；全部唸完才回到 idle
        DispatchQueue.main.async { [weak self] in
            guard let self, !synthesizer.isSpeaking, !synthesizer.isPaused else { return }
            self.state = .idle
            self.deactivateAudioSession()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !synthesizer.isSpeaking, !synthesizer.isPaused else { return }
            self.state = .idle
        }
    }
}

// MARK: 萃取結果

private struct ReaderPayload: Decodable {
    let title: String
    let text: String
}

// MARK: - 主畫面

struct ReaderSheet: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var store: BrowserStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // 持久化設定
    @AppStorage("reader.theme") private var themeRaw: String = ReaderTheme.paper.rawValue
    @AppStorage("reader.font") private var fontRaw: String = ReaderFont.system.rawValue
    @AppStorage("reader.fontSize") private var fontSize: Double = 18
    @AppStorage("reader.speechRate") private var speechRate: Double = 1.0

    private enum Phase {
        case loading
        case loaded(title: String, text: String)
        case failed(message: String)
    }

    @State private var phase: Phase = .loading
    @State private var didStartExtraction = false
    @State private var appeared = false
    @State private var contentAppeared = false
    @State private var showSettings = false
    @State private var addedToReadingList = false

    @StateObject private var speech = ReaderSpeechController()

    private var theme: ReaderTheme {
        ReaderTheme(rawValue: themeRaw) ?? .paper
    }

    private var readerFont: ReaderFont {
        ReaderFont(rawValue: fontRaw) ?? .system
    }

    private var themeBinding: Binding<ReaderTheme> {
        Binding(get: { theme }, set: { themeRaw = $0.rawValue })
    }

    private var fontBinding: Binding<ReaderFont> {
        Binding(get: { readerFont }, set: { fontRaw = $0.rawValue })
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background
                    .ignoresSafeArea()
                    .animation(reduceMotion ? Anim.reduced : Anim.morph, value: themeRaw)

                content
            }
            .navigationTitle("閱讀模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom) {
                if case .loaded(let title, let text) = phase {
                    bottomPanel(title: title, text: text)
                }
            }
        }
        .preferredColorScheme(theme == .dark ? .dark : .light)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            appeared = true
            if !didStartExtraction {
                didStartExtraction = true
                extract()
            }
        }
        .onDisappear {
            speech.stop()
        }
    }

    // MARK: 內容區

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                    .tint(theme.accent)
                Text("正在萃取正文…")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)

        case .failed(let message):
            ContentUnavailableView {
                Label("找不到正文", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(message)
            } actions: {
                Button {
                    Haptics.tap()
                    extract()
                } label: {
                    Label("重新萃取", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
            }
            .foregroundStyle(theme.text)
            .transition(.opacity)

        case .loaded(let title, let text):
            articleScrollView(title: title, text: text)
                .transition(.opacity)
        }
    }

    private func articleScrollView(title: String, text: String) -> some View {
        let paragraphs = text
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 標題與資訊列
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.system(size: fontSize + 10, weight: .bold, design: readerFont.design))
                        .foregroundStyle(theme.text)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    metaRow(text: text)
                }
                .staggerIn(index: 0, appeared: contentAppeared)

                Divider()
                    .overlay(theme.divider)
                    .padding(.vertical, 20)
                    .staggerIn(index: 1, appeared: contentAppeared)

                // 正文段落
                VStack(alignment: .leading, spacing: fontSize * 0.95) {
                    ForEach(paragraphs.indices, id: \.self) { index in
                        Text(paragraphs[index])
                            .font(.system(size: fontSize, design: readerFont.design))
                            .foregroundStyle(theme.text)
                            .lineSpacing(fontSize * 0.55)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .staggerIn(index: index + 2, appeared: contentAppeared)
                    }
                }

                // 文末標記
                HStack(spacing: 8) {
                    Rectangle().fill(theme.divider).frame(height: 1)
                    Image(systemName: "book.closed")
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryText)
                    Rectangle().fill(theme.divider).frame(height: 1)
                }
                .padding(.top, 36)
                .staggerIn(index: paragraphs.count + 2, appeared: contentAppeared)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? Anim.reduced : Anim.morphFast, value: fontSize)
            .animation(reduceMotion ? Anim.reduced : Anim.morphFast, value: fontRaw)
        }
        .scrollIndicators(.hidden)
    }

    private func metaRow(text: String) -> some View {
        let charCount = text.count
        let minutes = max(1, Int((Double(charCount) / 400.0).rounded(.up)))
        return HStack(spacing: 8) {
            if let host = tab.currentURL?.host() {
                Label(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host,
                      systemImage: "globe")
            }
            Label("\(charCount) 字", systemImage: "textformat.size")
            Label("約 \(minutes) 分鐘", systemImage: "clock")
            if tab.isPrivate {
                Label("私密", systemImage: "eye.slash.fill")
            }
        }
        .font(.caption)
        .foregroundStyle(theme.secondaryText)
        .lineLimit(1)
    }

    // MARK: 工具列

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                speech.stop()
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(theme.secondaryText)
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("關閉閱讀模式")
        }

        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 4) {
                if case .loaded(let title, let text) = phase {
                    Button {
                        addToReadingList(title: title, text: text)
                    } label: {
                        Image(systemName: addedToReadingList
                              ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(addedToReadingList ? theme.accent : theme.text)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(addedToReadingList)
                    .accessibilityLabel(addedToReadingList ? "已加入閱讀列表" : "加入閱讀列表")

                    shareButton(title: title, text: text)
                }

                Button {
                    withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
                        showSettings.toggle()
                    }
                    Haptics.select()
                } label: {
                    Image(systemName: showSettings ? "textformat.alt" : "textformat")
                        .foregroundStyle(showSettings ? theme.accent : theme.text)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("閱讀設定")
            }
        }
    }

    @ViewBuilder
    private func shareButton(title: String, text: String) -> some View {
        if let url = tab.currentURL {
            ShareLink(item: url,
                      subject: Text(title),
                      message: Text(String(text.prefix(200)))) {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(theme.text)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("分享")
        } else {
            ShareLink(item: "\(title)\n\n\(text)") {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(theme.text)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("分享")
        }
    }

    private func addToReadingList(title: String, text: String) {
        store.addToReadingList(
            title: title,
            url: tab.currentURL?.absoluteString ?? tab.urlString,
            text: text)
        withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
            addedToReadingList = true
        }
        Haptics.success()
    }

    // MARK: 底部面板（設定 + 朗讀）

    private func bottomPanel(title: String, text: String) -> some View {
        VStack(spacing: 0) {
            if showSettings {
                settingsPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            speechBar(title: title, text: text)
        }
        .background {
            theme.cardBackground
                .opacity(0.92)
                .background(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    Rectangle().fill(theme.divider).frame(height: 0.5)
                }
        }
        .animation(reduceMotion ? Anim.reduced : Anim.morph, value: showSettings)
        .staggerIn(index: 1, appeared: appeared)
    }

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 護眼配色
            VStack(alignment: .leading, spacing: 8) {
                settingsLabel("護眼配色", icon: "paintpalette")
                HStack(spacing: 10) {
                    ForEach(ReaderTheme.allCases, id: \.self) { option in
                        themeSwatch(option)
                    }
                }
            }

            // 字體
            VStack(alignment: .leading, spacing: 8) {
                settingsLabel("字體", icon: "textformat")
                Picker("字體", selection: fontBinding) {
                    ForEach(ReaderFont.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: fontRaw) { _, _ in Haptics.select() }
            }

            // 字級
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    settingsLabel("字級", icon: "textformat.size")
                    Spacer()
                    Text("\(Int(fontSize))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(theme.secondaryText)
                }
                HStack(spacing: 12) {
                    Text("A").font(.system(size: 13)).foregroundStyle(theme.secondaryText)
                    Slider(value: $fontSize, in: 14...26, step: 1)
                        .tint(theme.accent)
                    Text("A").font(.system(size: 22)).foregroundStyle(theme.secondaryText)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private func settingsLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.text)
    }

    private func themeSwatch(_ option: ReaderTheme) -> some View {
        let selected = theme == option
        return Button {
            withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
                themeRaw = option.rawValue
            }
            Haptics.select()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(option.background)
                    VStack(spacing: 3) {
                        Capsule().fill(option.text.opacity(0.75))
                            .frame(width: 26, height: 3)
                        Capsule().fill(option.text.opacity(0.45))
                            .frame(width: 20, height: 3)
                        Capsule().fill(option.text.opacity(0.45))
                            .frame(width: 23, height: 3)
                    }
                }
                .frame(height: 44)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? theme.accent : theme.divider,
                                      lineWidth: selected ? 2 : 1)
                }
                Text(option.label)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.accent : theme.secondaryText)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("配色\(option.label)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func speechBar(title: String, text: String) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                // 播放 / 暫停
                Button {
                    toggleSpeech(title: title, text: text)
                } label: {
                    Image(systemName: speech.state == .speaking
                          ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(theme.accent)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(speech.state == .speaking ? "暫停朗讀"
                                    : (speech.state == .paused ? "繼續朗讀" : "開始朗讀"))

                // 停止
                Button {
                    speech.stop()
                    Haptics.tap()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(speech.state == .idle
                                         ? theme.secondaryText.opacity(0.4)
                                         : theme.secondaryText)
                }
                .buttonStyle(PressableStyle())
                .disabled(speech.state == .idle)
                .accessibilityLabel("停止朗讀")

                // 聲波視覺化 / 狀態文字
                if speech.state != .idle {
                    EqualizerView(isAnimating: speech.state == .speaking,
                                  color: theme.accent)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    Text(speech.state == .speaking ? "朗讀中" : "已暫停")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                } else {
                    Text("朗讀全文")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                }

                Spacer()

                Text(String(format: "%.1f×", speechRate))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 44, alignment: .trailing)
            }

            // 倍速
            HStack(spacing: 12) {
                Image(systemName: "tortoise")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                Slider(value: $speechRate, in: 0.5...2.0, step: 0.1)
                    .tint(theme.accent)
                    .accessibilityLabel("朗讀倍速")
                    .accessibilityValue(String(format: "%.1f 倍", speechRate))
                Image(systemName: "hare")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .animation(reduceMotion ? Anim.reduced : Anim.morphFast, value: speech.state)
    }

    private func toggleSpeech(title: String, text: String) {
        switch speech.state {
        case .idle:
            speech.speak(title: title, text: text, rateMultiplier: speechRate)
        case .speaking:
            speech.pause()
        case .paused:
            speech.resume()
        }
        Haptics.tap()
    }

    // MARK: 正文萃取

    private func extract() {
        speech.stop()
        addedToReadingList = false
        contentAppeared = false
        withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
            phase = .loading
        }

        tab.webView.evaluateJavaScript(Self.extractionScript) { result, error in
            DispatchQueue.main.async {
                if let error {
                    self.fail(message: "萃取時發生錯誤，請確認頁面已載入完成後再試一次。\n（\(error.localizedDescription)）")
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let payload = try? JSONDecoder().decode(ReaderPayload.self, from: data)
                else {
                    self.fail(message: "這個頁面沒有可萃取的內容。")
                    return
                }

                let text = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.count >= 50 else {
                    self.fail(message: "這個頁面似乎沒有足夠的正文內容，可能需要等頁面載入完成，或換一篇文章再試。")
                    return
                }

                let extractedTitle = payload.title
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = extractedTitle.isEmpty ? self.tab.displayTitle : extractedTitle

                withAnimation(self.reduceMotion ? Anim.reduced : Anim.morph) {
                    self.phase = .loaded(title: title, text: text)
                }
                // 下一個 runloop 再觸發段落 stagger 彈入
                DispatchQueue.main.async {
                    self.contentAppeared = true
                }
            }
        }
    }

    private func fail(message: String) {
        withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
            phase = .failed(message: message)
        }
    }

    /// 萃取腳本：優先 article / main / [role=main]，
    /// 否則挑段落文字量最大（並扣掉連結與雜訊）的區塊；
    /// 移除 nav/footer/aside/script/style 等，過濾過短段落，
    /// 回傳 JSON 字串 {title, text}，段落以 \n\n 分隔。
    private static let extractionScript = #"""
    (function () {
      try {
        function clean(s) {
          return (s || '').replace(/\s+/g, ' ').trim();
        }
        function isVisible(el) {
          if (!el || el.hidden) return false;
          var style = window.getComputedStyle(el);
          return style.display !== 'none' && style.visibility !== 'hidden';
        }
        function paragraphTextLength(el) {
          var total = 0;
          var nodes = el.querySelectorAll('p, blockquote, pre');
          for (var i = 0; i < nodes.length; i++) {
            total += clean(nodes[i].textContent).length;
          }
          return total;
        }
        function linkTextLength(el) {
          var total = 0;
          var links = el.querySelectorAll('a');
          for (var i = 0; i < links.length; i++) {
            total += clean(links[i].textContent).length;
          }
          return total;
        }
        function score(el) {
          var para = paragraphTextLength(el);
          if (para < 120) return -1;
          var total = clean(el.textContent).length;
          var links = linkTextLength(el);
          // 段落越多越好；連結與非段落雜訊越多越扣分，
          // 讓內層的正文容器贏過包著導覽列的外層 wrapper。
          return para - links * 2 - Math.max(0, total - para) * 0.3;
        }

        var root = null;
        var bestScore = -1;

        // 1) 語意標籤優先
        var semantic = document.querySelectorAll('article, main, [role="main"]');
        for (var i = 0; i < semantic.length; i++) {
          if (!isVisible(semantic[i])) continue;
          var s = score(semantic[i]);
          if (s > bestScore) { bestScore = s; root = semantic[i]; }
        }

        // 2) 沒有像樣的語意區塊時，掃 section/div 找文字量最大的
        if (!root) {
          var candidates = document.querySelectorAll('section, div');
          var limit = Math.min(candidates.length, 400);
          for (var j = 0; j < limit; j++) {
            var el = candidates[j];
            if (!isVisible(el)) continue;
            var sc = score(el);
            if (sc > bestScore) { bestScore = sc; root = el; }
          }
        }

        if (!root) root = document.body;

        // 標題：h1 → og:title → document.title
        var title = '';
        var h1 = root.querySelector ? root.querySelector('h1') : null;
        if (!h1) h1 = document.querySelector('h1');
        if (h1) title = clean(h1.textContent);
        if (!title) {
          var og = document.querySelector('meta[property="og:title"]');
          if (og) title = clean(og.getAttribute('content'));
        }
        if (!title) title = clean(document.title);

        // 複製後清掉雜訊節點，不動原頁面
        var clone = root.cloneNode(true);
        var junk = clone.querySelectorAll(
          'nav, footer, aside, header, script, style, noscript, form, ' +
          'button, iframe, svg, figure, [role="navigation"], ' +
          '[role="banner"], [role="contentinfo"], [aria-hidden="true"], [hidden]');
        for (var k = 0; k < junk.length; k++) {
          if (junk[k].parentNode) junk[k].parentNode.removeChild(junk[k]);
        }

        // 收集段落：標題保留短的，正文過濾過短段落，去重
        var paragraphs = [];
        var seen = {};
        var nodes = clone.querySelectorAll('h2, h3, h4, p, blockquote, pre, li');
        for (var m = 0; m < nodes.length; m++) {
          var node = nodes[m];
          var tag = node.tagName.toLowerCase();
          var text = clean(node.textContent);
          if (!text) continue;
          var isHeading = (tag === 'h2' || tag === 'h3' || tag === 'h4');
          if (isHeading ? text.length < 2 : text.length < 18) continue;
          if (text === title) continue;
          if (seen[text]) continue;
          seen[text] = true;
          paragraphs.push(text);
        }

        var bodyText = paragraphs.join('\n\n');

        // 段落太少時退回整塊文字逐行過濾
        if (bodyText.length < 120) {
          var lines = (clone.textContent || '').split(/\n+/);
          var kept = [];
          var seenLine = {};
          for (var n = 0; n < lines.length; n++) {
            var line = clean(lines[n]);
            if (line.length < 18 || line === title || seenLine[line]) continue;
            seenLine[line] = true;
            kept.push(line);
          }
          if (kept.join('\n\n').length > bodyText.length) {
            bodyText = kept.join('\n\n');
          }
        }

        // 上限保護，避免超大頁面把字串塞爆
        if (bodyText.length > 60000) bodyText = bodyText.slice(0, 60000);

        return JSON.stringify({ title: title, text: bodyText });
      } catch (e) {
        return JSON.stringify({ title: document.title || '', text: '' });
      }
    })()
    """#
}

// MARK: - 聲波視覺化（等化器柱狀動畫）

private struct EqualizerView: View {
    let isAnimating: Bool
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let barCount = 5
    /// Reduce Motion / 暫停時的靜態高度
    private let staticHeights: [CGFloat] = [10, 18, 24, 15, 8]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: !isAnimating || reduceMotion)) { timeline in
            let t = (isAnimating && !reduceMotion)
                ? timeline.date.timeIntervalSinceReferenceDate
                : 0
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: 4, height: barHeight(index: index, time: t))
                }
            }
            .frame(height: 28)
        }
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, time: TimeInterval) -> CGFloat {
        guard isAnimating, !reduceMotion else {
            return staticHeights[index % staticHeights.count]
        }
        // 不同相位與頻率的正弦疊加，看起來像聲波而非整齊跳動
        let phase = Double(index) * 1.15
        let wave = sin(time * 7.0 + phase) * 0.6
            + sin(time * 11.3 + phase * 2.1) * 0.4
        return CGFloat(15 + wave * 10)
    }
}
